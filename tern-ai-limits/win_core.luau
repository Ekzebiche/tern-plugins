--!strict
-- AI Limits, window half: showing, hiding and keeping the side panel in place,
-- and the "Limites" tab. The helpers it uses live in win_place, which
-- window.luau loads in an earlier timer call, so compiling each file gets its
-- own 50 ms budget.

local P = require("./win_place")

local M = {}

local KIND = P.KIND
local DASH = P.DASH
local S = P.S
local t = P.t
local mode = P.mode
local side = P.side
local corner = P.corner
local is_open = P.is_open
local find_kind = P.find_kind
local panels = P.panels
local drop = P.drop
local per_tab = P.per_tab
local in_tab = P.in_tab
local pick = P.pick
local panel = P.panel
local active_tab = P.active_tab
local edge_leaf = P.edge_leaf
local neighbour = P.neighbour
local fix_width = P.fix_width
local start_width = P.start_width
local place = P.place

-- Where focus goes back to when the drawer closes.
local drawer_return: number? = nil

local function show(cx: WindowCx, focus_panel: boolean)
	tern.kv.set("open", true)
	if mode() == "off" then
		return
	end
	-- The "Limites" tab already shows everything; the panel comes back on
	-- the next tab (ensure places it there).
	local dash = find_kind(cx, DASH)
	if dash and dash.tab ~= nil and dash.tab == active_tab(cx) then
		return
	end
	local keep = cx.session:focused()
	local tab = active_tab(cx)
	local info = pick(panels(cx), tab)
	if info then
		if keep == info.pane then
			keep = nil
		end
		if focus_panel then
			drawer_return = keep
		end
		place(cx, info, tab, keep, focus_panel)
		return
	end
	local target = if tab then edge_leaf(cx, tab, side(), nil) else keep
	if target == nil then
		return
	end
	if tab then
		S.made[tab] = tern.now()
	end
	local pane = cx.layout:split(target, side(), { block = KIND }, { focus = false })
	if pane == nil then
		cx:toast("error", t("AI Limits did not load on this host", "AI Limits não carregou neste host"), t("Run `tern plugin list` to see the error.", "Rode `tern plugin list` para ver o erro."))
		return
	end
	S.ours[pane] = true
	if focus_panel then
		drawer_return = keep
	end
	start_width()
	-- The new pane reaches this window's replica after the call returns.
	tern.timer(200, function(later: WindowCx?)
		local lcx = later :: WindowCx
		local found = panel(lcx)
		if found then
			place(lcx, found, active_tab(lcx), keep, focus_panel)
		end
	end)
end

local function hide(cx: WindowCx)
	local list = panels(cx)
	local info = panel(cx)
	-- A free block hides in its own tab only while another tab still shows
	-- one; the last one parks, as the other modes do.
	if mode() == "free" and info and not info.parked then
		for _, other in list do
			if other.pane ~= info.pane and not other.parked then
				drop(cx, info.pane)
				return
			end
		end
	end
	tern.kv.set("open", false)
	if info and not info.parked then
		local back = drawer_return
		drawer_return = nil
		cx.layout:park(info.pane)
		if back and cx.session:pane(back) then
			cx.layout:focus(back)
		end
	end
end

local function shown_here(cx: WindowCx, info: PaneInfo?): boolean
	return info ~= nil and not info.parked and info.tab == active_tab(cx)
end

local function toggle(cx: WindowCx)
	if mode() == "off" then
		tern.kv.set("mode", "drawer")
	end
	local info = panel(cx)
	if is_open() and shown_here(cx, info) then
		hide(cx)
	else
		show(cx, mode() == "drawer")
	end
end

-- Keeps the panel where the mode says: recreated when missing, in the active
-- tab, at its edge (or floating in its corner).
-- Whether each panel was parked when this window last looked.
local was_parked: { [number]: boolean } = {}
-- Until when a closed panel is left alone (see M.pane_closed).
local closing_until = -math.huge

-- Rebuilding a tab's splits (another plugin regrouping its panes, a pane
-- opened or closed) hands the column a new share; measure it again when the
-- tab's panes change. Ratios are left out of the key, so a column the user
-- dragged wider stays that way.
local trees_seen: { [number]: string } = {}

local function tree_key(tree: TabTree): string
	if tree.pane then
		return tostring(tree.pane)
	end
	local a, b = tree[1], tree[2]
	return "(" .. (tree.split or "") .. " " .. (if a then tree_key(a) else "") .. " " .. (if b then tree_key(b) else "") .. ")"
end

-- The column (or strip) changed size while the tab's panes stayed the same:
-- the user dragged its divider. That size becomes the one to keep, so the
-- next move does not shrink it back.
local function adopt_size(pane: number)
	if S.width_due ~= nil then
		return
	end
	local report = tern.kv.get("panel_size")
	if type(report) ~= "table" or report.pane ~= pane then
		return
	end
	local down = side() == "down"
	local have = tonumber(if down then report.rows else report.cols)
	if have == nil then
		return
	end
	local want = if down then P.height() else P.width()
	if math.abs((have :: number) - want) <= 1 then
		return
	end
	if down then
		tern.kv.set("height", math.clamp(have :: number, 4, 40))
	else
		tern.kv.set("width", math.clamp(have :: number, 20, 120))
	end
end

local function watch_tree(cx: WindowCx, tab: number, pane: number)
	local layout = cx.session:layout(tab)
	if layout == nil then
		return
	end
	local key = tree_key(layout.root)
	local seen = trees_seen[tab]
	trees_seen[tab] = key
	if seen ~= nil and seen ~= key and S.width_due == nil then
		start_width()
	elseif seen == key then
		adopt_size(pane)
	end
end

local function ensure(cx: WindowCx)
	local m = mode()
	local list = panels(cx)
	local tab = active_tab(cx)
	-- Tern shows a parked panel as a chip at the bottom of the window; clicking
	-- it unparks the pane, which means "open", not something to park again.
	-- Parking one from Tern's own pane menu means "hide": do not deal it back.
	local unparked, parked_by_user, shown = false, false, false
	local now_parked: { [number]: boolean } = {}
	for _, p in list do
		local was = was_parked[p.pane]
		local parked = p.parked == true
		if was == true and not parked then
			unparked = true
		elseif was == false and parked and is_open() then
			parked_by_user = true
		end
		if not parked then
			shown = true
		end
		now_parked[p.pane] = parked
	end
	was_parked = now_parked
	-- A free block parked in one tab leaves the others showing theirs.
	if parked_by_user and not (m == "free" and shown) then
		tern.kv.set("open", false)
	end
	if unparked and not is_open() then
		if m == "off" then
			tern.kv.set("mode", "drawer")
			m = "drawer"
		end
		tern.kv.set("open", true)
	end
	local info = if per_tab() then in_tab(list, tab) else pick(list, tab)
	-- The pane header's float and dock buttons pick the mode, so the next
	-- placement does not undo them.
	if info and not info.parked and not unparked and S.was_floating ~= nil and m ~= "off" and m ~= "free" and is_open() then
		local floating = info.floating == true
		if floating ~= S.was_floating and floating ~= (m == "pip") then
			m = if floating then "pip" else "column"
			tern.kv.set("mode", m)
			local layout = if floating and info.tab then cx.session:layout(info.tab) else nil
			if layout then
				for _, float in layout.floats do
					if float.pane == info.pane then
						tern.kv.set("corner", float.corner)
					end
				end
			end
		end
	end
	if info then
		S.was_floating = if info.parked then nil else info.floating == true
	end
	-- The host measures the panel of the active tab (see fix_width).
	local here = if info and not info.parked then info.pane else nil
	if tern.kv.get("panel_here") ~= here then
		tern.kv.set("panel_here", here)
	end
	if m == "off" or not is_open() then
		for _, p in list do
			if not p.parked then
				cx.layout:park(p.pane)
			end
		end
		return
	end
	-- The drawer and the floating card are one panel: extra ones left from a
	-- per-tab mode go.
	if not per_tab() and info then
		for _, p in list do
			if p.pane ~= info.pane then
				drop(cx, p.pane)
			end
		end
	end
	if info == nil then
		-- pane_closed is still deciding whether the user closed it, or a new
		-- panel has not reached this window yet.
		if tern.now() < closing_until or (tab ~= nil and tern.now() - (S.made[tab] or -math.huge) < 3000) then
			return
		end
		-- A free block appears where the user asks for it; only the first one
		-- comes by itself.
		if m == "free" and shown then
			return
		end
		show(cx, false)
		return
	end
	-- A free block stays wherever the user put it, at the size they gave it.
	if m == "free" then
		return
	end
	if tab == nil then
		return
	end
	-- The "Limites" tab already shows everything.
	local dash = find_kind(cx, DASH)
	if dash and dash.tab == tab then
		return
	end
	local focused = cx.session:focused()
	local keep = focused
	if keep == info.pane then
		keep = neighbour(cx, info.pane, info.tab, nil)
	end
	if m == "pip" then
		if info.parked or info.tab ~= tab or not info.floating then
			place(cx, info, tab, keep, false)
			return
		end
		-- Right after this window floats the panel, Tern may land it in another
		-- corner: move it to ours. Later, another corner means the user dragged
		-- it there, and that becomes the saved corner.
		local layout = cx.session:layout(tab)
		if layout then
			for _, float in layout.floats do
				if float.pane == info.pane and float.corner ~= corner() then
					if tern.now() - S.floated_at < 3000 then
						cx.layout:float(info.pane, float.over, corner(), { focus = false })
					else
						tern.kv.set("corner", float.corner)
					end
				end
			end
		end
		return
	end
	if info.parked or info.floating or info.tab ~= tab or edge_leaf(cx, tab, side(), nil) ~= info.pane then
		place(cx, info, tab, keep, false)
	else
		watch_tree(cx, tab, info.pane)
	end
end

local function safe_ensure(cx: WindowCx)
	local ok, err = pcall(function(): any
		ensure(cx)
		return nil
	end)
	if not ok then
		tern.log.warn("ai-limits: ensure failed", err)
	end
end

-- The "Limites" tab.

local function open_dashboard(cx: WindowCx)
	local dash = find_kind(cx, DASH)
	if dash then
		if dash.parked then
			cx.layout:unpark(dash.pane)
		end
		cx.layout:focus(dash.pane)
		return
	end
	local tab, err = cx.layout:tab({ name = t("Limits", "Limites"), launch = { block = DASH } })
	if tab == nil then
		cx:toast("error", t("Could not open the Limits tab", "Não consegui abrir a aba Limites"), err)
	end
end

-- Closing the last panel by hand hides it until the next show or toggle (a
-- column closed in one tab comes back while others show). A window
-- that is going down (Tern quitting or crashing) also reports its panes
-- closed, so decide a moment later, when no panel of ours is left.
function M.pane_closed(ev: PaneEvent, cx: WindowCx)
	if not S.ours[ev.pane] or cx.session:pane(ev.pane) ~= nil then
		return
	end
	S.ours[ev.pane] = nil
	closing_until = tern.now() + 1500
	tern.timer(1500, function(later: WindowCx?)
		if later and find_kind(later :: WindowCx, KIND) == nil then
			tern.kv.set("open", false)
		end
	end)
end

local width_checked = false

function M.tick(cx: WindowCx)
	safe_ensure(cx)
	if not width_checked then
		-- Check a column left from before a reload once.
		width_checked = true
		if mode() == "column" or mode() == "drawer" then
			start_width()
		end
	end
	fix_width(cx)
end

M.MODES = P.MODES
M.MODE_ORDER = P.MODE_ORDER
M.CORNERS = P.CORNERS
M.mode = mode
M.side = side
M.width = P.width
M.height = P.height
M.corner = corner
M.panel = panel
M.neighbour = neighbour
M.start_width = start_width
M.show = show
M.hide = hide
M.toggle = toggle
M.safe_ensure = safe_ensure
M.open_dashboard = open_dashboard

return M
