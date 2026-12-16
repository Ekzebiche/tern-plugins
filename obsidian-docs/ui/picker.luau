--!strict
-- The centered dialog of obsidian-docs, mounted in the window's overlay.modal slot.
-- Two modes: "tree" (folders open in place, level under level; a row only selects,
-- the Connect button at the bottom links) and "list" (a short action menu).
-- It only filters, selects and reports; the window entry lists folders and links.

type Item = {
	id: string,
	label: string,
	detail: string?,
	icon: string?,
	-- Tree rows: nesting level, "open" | "closed" | "leaf" | "loading", and the path shown below.
	depth: number?,
	state: string?,
	path: string?,
}

type Model = {
	gen: number,
	mode: string,
	title: string,
	placeholder: string,
	hint: string,
	empty: string,
	items: { Item },
	selected: string?,
	confirm: string?,
	cancel: string?,
	none: string?,
	chosen: string?,
}

-- The Obsidian mark redrawn as an outline (silhouette and facet edges, from the
-- official logo with its colors removed), stroked in the text color like Tern's icons.
local LOGO = [[<svg xmlns="http://www.w3.org/2000/svg" viewBox="46 34 420 440" fill="none" stroke="currentColor" stroke-width="26" stroke-linejoin="round" stroke-linecap="round"><path d="arrow"/><path d="M182.7 436.4c33.9-68.7 33-118 18.5-153-13.2-32.4-37.9-52.8-57.3-65.5-.4 1.9-1 3.7-1.8 5.4L96.5 324.8a27.9 27.9 0 0 0 5.5 31l72.9 75c2.3 2.3 5 4.2 7.8 5.6Z"/><path d="M274.9 297c9.1.9 18 2.9 26.8 6.1 27.8 10.4 53.1 33.8 74 78.9 1.5-2.6 3-5.1 4.6-7.5a1222 1222 0 0 0 36.7-57.9 14 14 0 0 0-1-15.7 303 303 0 0 1-35.7-58.5c-9.6-23-11-58.9-11.1-76.3 0-6.6-2.1-13.1-6.2-18.3l-72.5-92-1.2-1.5c5.3 17.5 5 31.5 1.7 44.2-3 11.8-8.6 22.5-14.5 33.8-2 3.8-4 7.7-5.9 11.7a140 140 0 0 0-15.8 58c-1 24.2 3.9 54.5 20 95Z"/><path d="M274.8 297c-16.1-40.5-21-70.8-20-95 1-24 8-42 15.8-58l6-11.7c5.8-11.3 11.3-22 14.4-33.8a78.5 78.5 0 0 0-1.7-44.2 28 28 0 0 0-39.4-2l-86.2 77.5a28 28 0 0 0-9 16.6L144.2 216c0 .7-.2 1.3-.3 2 19.4 12.6 44 33 57.3 65.3 2.6 6.4 4.8 13.1 6.4 20.4a200 200 0 0 1 67.2-6.8Z"/><path d="M320 463.2c18.6 5.1 37.3-9.8 39.9-29a153 153 0 0 1 15.9-52.2c-21-45.1-46.3-68.5-74-78.9-29.5-11-61.6-7.3-94.2.6 7.3 33.1 3 76.4-24.8 132.7 3.1 1.6 6.6 2.5 10.1 2.8l43.9 3.3c23.8 1.7 59.3 14 83.2 20.7Z"/></svg>]]

local MAX_DEPTH = 12

local model: Model? = nil
local gen = -1
local query = ""
local shown: { Item } = {}
local sel_id: string? = nil
-- The row to select once it shows up (the linked folder, while its parents load).
local pending: string? = nil
local rows = 0

-- string.lower knows ASCII only; folder names here are often Cyrillic.
local function lower(s: string): string
	local out = string.lower(s)
	out = string.gsub(out, "\xD0([\x90-\xAF])", function(c: string): string
		local b = string.byte(c)
		if b < 0xA0 then
			return "\xD0" .. string.char(b + 0x20)
		end
		return "\xD1" .. string.char(b - 0x20)
	end)
	out = string.gsub(out, "\xD0\x81", "\xD1\x91")
	return out
end

local function is_tree(): boolean
	local m = model
	return m ~= nil and m.mode == "tree"
end

local function sel_index(): number
	for i, it in shown do
		if it.id == sel_id then
			return i
		end
	end
	return 0
end

-- Rows that match the filter; in the tree, their parents stay so the place shows.
local function filter()
	shown = {}
	local m = model
	if m == nil then
		return
	end
	local q = lower(query)
	if q == "" then
		for _, it in m.items do
			table.insert(shown, it)
		end
	else
		local keep: { [number]: boolean } = {}
		for i, it in m.items do
			if string.find(lower(it.label), q, 1, true) then
				keep[i] = true
				local depth = it.depth or 0
				local j = i - 1
				while j >= 1 and depth > 0 do
					local d = m.items[j].depth or 0
					if d < depth then
						keep[j] = true
						depth = d
					end
					j -= 1
				end
			end
		end
		for i, it in m.items do
			if keep[i] then
				table.insert(shown, it)
			end
		end
	end
	if sel_index() == 0 then
		local first = shown[1]
		sel_id = if first ~= nil then first.id else nil
	end
end

local function chosen_text(): string
	local m = model
	if m == nil then
		return ""
	end
	local it = shown[sel_index()]
	if it == nil or it.path == nil then
		return m.none or ""
	end
	return string.gsub(m.chosen or "{path}", "{path}", function(): string
		return it.path :: string
	end)
end

local function render(ui: PaneUI)
	local m = model
	if m == nil then
		return
	end
	local tree = m.mode == "tree"
	local si = sel_index()
	for i, it in shown do
		local k = "r" .. i
		if i > rows then
			ui.el(k, "rows", "div")
			ui.bind(k, "click")
			ui.bind(k, "dblclick")
			ui.el(k .. "c", k, "span")
			ui.classes(k .. "c", "od-chev")
			ui.el(k .. "i", k, "span")
			ui.classes(k .. "i", "od-ic")
			ui.el(k .. "l", k, "span")
			ui.classes(k .. "l", "od-label")
			ui.el(k .. "d", k, "span")
			ui.classes(k .. "d", "od-detail")
		end
		local state = it.state or "leaf"
		if tree and state == "open" then
			ui.icon(k .. "c", "chev")
		elseif tree and state == "closed" then
			ui.icon(k .. "c", "chev-r")
		elseif tree and state == "loading" then
			ui.icon(k .. "c", "more")
		else
			ui.text(k .. "c", "")
		end
		ui.icon(k .. "i", it.icon or (if state == "open" then "folder-open" else "folder"))
		ui.text(k .. "l", it.label)
		ui.text(k .. "d", it.detail or "")
		local cls = "od-row d" .. math.min(it.depth or 0, MAX_DEPTH)
		if not tree then
			cls ..= " flat"
		end
		if i == si then
			cls ..= " sel"
		end
		ui.classes(k, cls)
	end
	for i = #shown + 1, rows do
		ui.remove("r" .. i)
	end
	rows = #shown
	ui.text("empty", if #shown == 0 then m.empty else "")
	ui.classes("empty", if #shown == 0 then "od-empty" else "od-empty off")
	if si > 0 then
		ui.scroll_into_view("r" .. si, "nearest")
	end
	-- Footer: the chosen folder and the buttons in the tree; title and keys in the menu.
	ui.text("chosen", if tree then chosen_text() else m.title)
	ui.classes("chosen", if tree and si > 0 then "od-chosen" else "od-chosen muted")
	ui.text("hint", if tree then "" else m.hint)
	ui.text("group", if tree then m.hint else m.title)
	ui.classes("actions", if tree then "od-actions" else "od-actions off")
	ui.classes("ok", if si > 0 then "btn accent sm" else "btn accent sm off")
end

local function apply(ui: PaneUI, m: Model)
	local fresh = m.gen ~= gen
	model = m
	if fresh then
		-- A new dialog (another mode, another project) starts clean.
		gen = m.gen
		query = ""
		ui.field("q", "")
		sel_id = m.selected
		pending = m.selected
	end
	if pending ~= nil then
		for _, it in m.items do
			if it.id == pending then
				sel_id = pending
				pending = nil
				break
			end
		end
	end
	ui.attr("q", "placeholder", m.placeholder)
	ui.text("ok-label", m.confirm or "")
	ui.text("cancel", m.cancel or "")
	filter()
	render(ui)
end

local function move(ui: PaneUI, delta: number)
	if #shown == 0 then
		return
	end
	local i = math.clamp(sel_index() + delta, 1, #shown)
	sel_id = shown[i].id
	pending = nil
	render(ui)
end

local function activate(ui: PaneUI)
	local it = shown[sel_index()]
	if it == nil then
		return
	end
	ui.send("root", if is_tree() then "confirm" else "choose", it.id)
end

local function toggle(ui: PaneUI, it: Item)
	if it.state == "open" or it.state == "closed" then
		ui.send("root", "toggle", it.id)
	end
end

-- ← closes an open folder, else goes to its parent; → opens, else steps inside.
local function horizontal(ui: PaneUI, right: boolean)
	local i = sel_index()
	local it = shown[i]
	if it == nil or not is_tree() then
		return
	end
	if right then
		if it.state == "closed" then
			toggle(ui, it)
		elseif it.state == "open" and shown[i + 1] ~= nil and (shown[i + 1].depth or 0) > (it.depth or 0) then
			sel_id = shown[i + 1].id
			render(ui)
		end
	else
		if it.state == "open" then
			toggle(ui, it)
		else
			local depth = it.depth or 0
			for j = i - 1, 1, -1 do
				if (shown[j].depth or 0) < depth then
					sel_id = shown[j].id
					render(ui)
					return
				end
			end
		end
	end
end

return {
	mount = function(ui: PaneUI, m: Model)
		-- "wrap" is the backdrop and holds the card, so the card is above it for the
		-- pointer too (as siblings, the backdrop took every click). A press on the
		-- backdrop itself closes the dialog, as outside Tern's own pickers.
		ui.el("wrap", "", "div")
		ui.classes("wrap", "od-wrap")
		ui.bind("wrap", "click")
		ui.bind("wrap", "dismiss")
		-- Laid out like Tern's command palette (.cmdk).
		ui.el("root", "wrap", "div")
		ui.classes("root", "od")
		ui.attr("root", "role", "dialog")
		ui.el("top", "root", "div")
		ui.classes("top", "od-top")
		ui.el("logo", "top", "span")
		ui.classes("logo", "od-logo")
		ui.svg("logo", LOGO)
		ui.el("q", "top", "input")
		ui.classes("q", "od-q")
		ui.attr("q", "type", "text")
		ui.attr("q", "spellcheck", "false")
		ui.bind("q", "input")
		ui.el("list", "root", "div")
		ui.classes("list", "od-list")
		ui.el("group", "list", "div")
		ui.classes("group", "od-group")
		ui.el("rows", "list", "div")
		ui.attr("rows", "tabindex", "0")
		ui.classes("rows", "od-rows")
		ui.el("empty", "root", "div")
		ui.classes("empty", "od-empty")
		ui.el("foot", "root", "div")
		ui.classes("foot", "od-foot")
		ui.el("chosen", "foot", "span")
		ui.classes("chosen", "od-chosen")
		ui.el("hint", "foot", "span")
		ui.classes("hint", "od-hint")
		ui.el("actions", "foot", "span")
		ui.classes("actions", "od-actions")
		-- Tern's own button classes, so they match its dialogs in every theme.
		ui.el("cancel", "actions", "button")
		ui.classes("cancel", "btn quiet sm")
		ui.bind("cancel", "click")
		ui.el("ok", "actions", "button")
		ui.classes("ok", "btn accent sm")
		ui.bind("ok", "click")
		ui.el("ok-label", "ok", "span")
		ui.el("ok-key", "ok", "span")
		ui.classes("ok-key", "od-key")
		ui.text("ok-key", "⏎")
		-- Claimed anywhere in the dialog; in the filter field ← → stay its own.
		local chords: { [string]: string } = {
			up = "up",
			down = "down",
			left = "left",
			right = "right",
			space = "toggle",
			enter = "enter",
			escape = "close",
		}
		for chord, act in chords do
			ui.shortcut("root", chord, act)
		end
		-- A modal layer keeps focus and the pointer in the dialog. The tree starts in
		-- the rows (arrows open folders); the menu starts in the filter.
		ui.layer("wrap", "modal", { trap = "modal", focus = if m.mode == "tree" then "rows" else "q" })
		apply(ui, m)
	end,
	update = apply,
	event = function(ui: PaneUI, ev: PaneEvent)
		if ev.key == "q" and ev.ev == "input" then
			query = ev.value
			filter()
			render(ui)
		elseif ev.ev == "shortcut" then
			local a = ev.value
			if a == "up" then
				move(ui, -1)
			elseif a == "down" then
				move(ui, 1)
			elseif a == "left" or a == "right" then
				horizontal(ui, a == "right")
			elseif a == "toggle" then
				local it = shown[sel_index()]
				if it ~= nil then
					toggle(ui, it)
				end
			elseif a == "enter" then
				activate(ui)
			elseif a == "close" then
				ui.send("root", "close", "")
			end
		elseif ev.ev == "dismiss" then
			ui.send("root", "close", "")
		elseif ev.key == "wrap" and ev.ev == "click" then
			-- Only a press on the backdrop itself; presses in the card bubble here too.
			if ev.target == "wrap" then
				ui.send("root", "close", "")
			end
		elseif ev.key == "ok" and ev.ev == "click" then
			activate(ui)
		elseif ev.key == "cancel" and ev.ev == "click" then
			ui.send("root", "close", "")
		elseif string.sub(ev.key, 1, 1) == "r" and (ev.ev == "click" or ev.ev == "dblclick") then
			local i = tonumber(string.sub(ev.key, 2))
			local it = if i ~= nil then shown[i] else nil
			if it == nil then
				return
			end
			if not is_tree() then
				ui.send("root", "choose", it.id)
				return
			end
			sel_id = it.id
			pending = nil
			render(ui)
			-- The chevron or a double click opens the folder; a click only selects it.
			if ev.ev == "dblclick" or ev.target == ev.key .. "c" then
				toggle(ui, it)
			end
		end
	end,
}
