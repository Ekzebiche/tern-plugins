--!strict
-- One centered dialog for every step: the bundle ui/picker.luau in the window's
-- overlay.modal slot. cx:pick would open over the focused pane, which may be a
-- narrow split at the window's edge. Older Tern without window mounts falls
-- back to cx:pick.

local core = require("./core")

local t = core.t

local M = {}

export type Item = {
	id: string,
	label: string,
	detail: string?,
	icon: string?,
	depth: number?,
	state: string?,
	path: string?,
}

export type Step = {
	-- "tree": rows select, the Connect button confirms; "list": a row acts at once.
	mode: string,
	title: string,
	placeholder: string?,
	items: { Item },
	selected: string?,
	-- list: a row was chosen; tree: Connect was pressed on the selected row.
	choose: (cx: WindowCx, id: string) -> (),
	-- tree: open or close a folder.
	toggle: ((cx: WindowCx, id: string) -> ())?,
}

local MOUNT = "picker"
local step: Step? = nil
local gen = 0
local mounted = false

local function on_event(ev: { key: string, ev: string, value: string, [string]: any }, cx: WindowCx)
	local s = step
	if s == nil then
		return
	end
	if ev.ev == "choose" or ev.ev == "confirm" then
		s.choose(cx, ev.value)
	elseif ev.ev == "toggle" then
		if s.toggle ~= nil then
			s.toggle(cx, ev.value)
		end
	elseif ev.ev == "close" then
		M.close()
	end
end

local function on_closed(reason: string, err: string?, cx: WindowCx)
	mounted = false
	step = nil
	if reason == "failed" then
		tern.log.warn("obsidian-docs: picker failed", err)
		cx:toast("error", t("err.picker"), err)
	end
end

local function fallback(cx: WindowCx, s: Step)
	local items: { PickItem } = {}
	for _, it in s.items do
		table.insert(items, { label = it.path or it.label, detail = it.detail, icon = it.icon or "folder", id = it.id })
	end
	cx:pick({ items = items, placeholder = s.title, icon = "note" }):next(function(item: PickItem?, _err: string?, cx2: WindowCx?)
		if item ~= nil and cx2 ~= nil then
			s.choose(cx2, item.id)
		end
	end)
end

local function model_of(s: Step): { [string]: any }
	local tree = s.mode == "tree"
	return {
		gen = gen,
		mode = s.mode,
		title = s.title,
		placeholder = s.placeholder or (if tree then t("modal.filter") else t("modal.filter_actions")),
		hint = if tree then t("modal.tree_hint") else t("modal.hint"),
		empty = t("modal.empty"),
		items = tern.json.array(s.items),
		selected = s.selected,
		confirm = t("modal.connect"),
		cancel = t("modal.cancel"),
		none = t("modal.none"),
		chosen = t("modal.chosen"),
	}
end

-- Opens the dialog with `s` as a new step (filter and selection start over).
function M.show(cx: WindowCx, s: Step)
	gen += 1
	step = s
	if mounted then
		tern.ui.update(MOUNT, model_of(s))
		return
	end
	if tern.ui == nil or tern.ui.mount == nil then
		step = nil
		fallback(cx, s)
		return
	end
	local model = model_of(s)
	local ok, err = pcall(function()
		tern.ui.mount(MOUNT, { ui = "picker", slot = "overlay.modal", model = model, event = on_event, closed = on_closed })
	end)
	if ok then
		mounted = true
	else
		tern.log.warn("obsidian-docs: picker mount failed", err)
		step = nil
		fallback(cx, s)
	end
end

-- Redraws the open step (a folder opened or finished loading), keeping the
-- user's filter and selection. False when the dialog is gone.
function M.refresh(s: Step): boolean
	if not mounted then
		return false
	end
	step = s
	tern.ui.update(MOUNT, model_of(s))
	return true
end

function M.is_open(): boolean
	return mounted
end

function M.close()
	step = nil
	if mounted then
		mounted = false
		tern.ui.unmount(MOUNT)
	end
end

return M
