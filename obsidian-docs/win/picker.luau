--!strict
-- The folder tree of the link dialog: every vault is a root row, folders open in
-- place under their parent (levels stay), a click only selects, and Connect at
-- the bottom links the selected folder. Each folder's children are listed once,
-- by a process, so nothing walks the vault on the UI thread.

local paths = require("../lib/paths")
local vaults = require("../lib/vaults")
local core = require("./core")
local modal = require("./modal")

local M = {}

type Done = (cx: WindowCx, vault: vaults.Vault, target: string) -> ()

type Tree = {
	list: { vaults.Vault },
	title: string,
	done: Done,
	expanded: { [string]: boolean },
	kids: { [string]: { string } },
	loading: { [string]: boolean },
	selected: string?,
	shown: boolean,
}

-- Row ids: "<vault index>:<path inside the vault>", "" for the vault itself.
local function key(vi: number, rel: string): string
	return vi .. ":" .. rel
end

local function parse(k: string): (number?, string)
	local vi, rel = string.match(k, "^(%d+):(.*)$")
	return tonumber(vi), rel or ""
end

local function flatten(tree: Tree): { modal.Item }
	local items: { modal.Item } = {}
	local function add(vi: number, v: vaults.Vault, rel: string, depth: number)
		local k = key(vi, rel)
		local kids = tree.kids[k]
		local state = if tree.loading[k]
			then "loading"
			elseif kids ~= nil and #kids == 0 then "leaf"
			elseif tree.expanded[k] then "open"
			else "closed"
		table.insert(items, {
			id = k,
			label = if rel == "" then v.name else paths.basename(rel),
			detail = if rel == "" and #tree.list > 1 then v.path else nil,
			depth = depth,
			state = state,
			path = if rel == "" then v.name else v.name .. "/" .. rel,
		})
		if state == "open" and kids ~= nil then
			for _, name in kids do
				add(vi, v, if rel == "" then name else rel .. "/" .. name, depth + 1)
			end
		end
	end
	for vi, v in tree.list do
		add(vi, v, "", 0)
	end
	return items
end

local function step_of(tree: Tree): modal.Step
	return {
		mode = "tree",
		title = tree.title,
		items = flatten(tree),
		selected = tree.selected,
		choose = function(cx: WindowCx, id: string)
			local vi, rel = parse(id)
			local v = if vi ~= nil then tree.list[vi] else nil
			if v ~= nil then
				modal.close()
				tree.done(cx, v, paths.join(v.path, rel))
			end
		end,
		toggle = function(_cx: WindowCx, id: string)
			if tree.expanded[id] then
				tree.expanded[id] = nil
				modal.refresh(step_of(tree))
			else
				M.open(tree, id)
			end
		end,
	}
end

local function draw(cx: WindowCx?, tree: Tree)
	if not tree.shown then
		if cx == nil then
			return
		end
		tree.shown = true
		modal.show(cx, step_of(tree))
	else
		modal.refresh(step_of(tree))
	end
end

-- Opens a folder: at once when its children are known, else after listing them.
function M.open(tree: Tree, k: string, cx: WindowCx?)
	tree.expanded[k] = true
	if tree.kids[k] ~= nil or tree.loading[k] then
		draw(cx, tree)
		return
	end
	local vi, rel = parse(k)
	local v = if vi ~= nil then tree.list[vi] else nil
	if v == nil then
		return
	end
	local dir = paths.join(v.path, rel)
	tree.loading[k] = true
	draw(cx, tree)
	-- Hidden folders (.obsidian, .trash, .git) are vault machinery, not notes.
	local argv = { "find", dir, "-mindepth", "1", "-maxdepth", "1", "-type", "d", "-not", "-name", ".*" }
	tern.process.run(argv, { timeout_ms = 10000 }, function(r: ProcessResult, cx2: WindowCx?)
		tree.loading[k] = nil
		if r.status ~= 0 then
			tree.kids[k] = {}
			if cx2 then
				cx2:toast("error", core.t("err.list"), paths.trim(r.stderr))
			end
		else
			tree.kids[k] = paths.children_from_find(r.stdout, dir)
		end
		if tree.shown and not modal.is_open() then
			return
		end
		draw(cx2, tree)
	end)
end

-- Shows the tree; with `start` (the folder linked now) the path to it is open
-- and it is selected. One vault opens at once; several start folded.
function M.choose(cx: WindowCx, list: { vaults.Vault }, start: string?, title: string, done: Done)
	local tree: Tree = {
		list = list,
		title = title,
		done = done,
		expanded = {},
		kids = {},
		loading = {},
		selected = nil,
		shown = false,
	}
	local owner = if start ~= nil then vaults.owner(list, start) else nil
	if start ~= nil and owner ~= nil then
		local vi = table.find(list, owner) or 1
		local rel = paths.relative(start, owner.path) or ""
		tree.selected = key(vi, rel)
		-- Open every level above the linked folder; their listings run side by side.
		local up = paths.parent(rel)
		local chain = { "" }
		local acc = ""
		for part in string.gmatch(up or "", "[^/]+") do
			acc = if acc == "" then part else acc .. "/" .. part
			table.insert(chain, acc)
		end
		if rel == "" then
			chain = {}
		end
		tree.shown = true
		modal.show(cx, step_of(tree))
		for _, r in chain do
			M.open(tree, key(vi, r))
		end
		return
	end
	tree.selected = key(1, "")
	if #list == 1 then
		M.open(tree, key(1, ""), cx)
	else
		tree.shown = true
		modal.show(cx, step_of(tree))
	end
end

return M
