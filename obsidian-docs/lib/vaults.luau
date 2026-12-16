--!strict
-- Finds Obsidian vaults from the app's obsidian.json, wherever the install keeps it.

local paths = require("./paths")

local M = {}

export type Vault = { name: string, path: string }

-- Where obsidian.json lives for each kind of install, most specific first.
function M.config_candidates(home: string, os: string): { string }
	if os == "macos" then
		return { home .. "/Library/Application Support/obsidian/obsidian.json" }
	end
	if os == "windows" then
		return { home .. "/AppData/Roaming/obsidian/obsidian.json" }
	end
	return {
		-- Flatpak keeps its config inside the sandbox's own XDG dir.
		home .. "/.var/app/md.obsidian.Obsidian/config/obsidian/obsidian.json",
		home .. "/.config/obsidian/obsidian.json",
		-- Snap.
		home .. "/snap/obsidian/current/.config/obsidian/obsidian.json",
	}
end

-- Vaults listed in one decoded obsidian.json; anything malformed is skipped.
function M.parse(doc: any): { Vault }
	local out: { Vault } = {}
	if type(doc) ~= "table" or type(doc.vaults) ~= "table" then
		return out
	end
	for _, v in doc.vaults do
		if type(v) == "table" and type(v.path) == "string" and v.path ~= "" then
			local p = paths.trim_slash(v.path)
			table.insert(out, { name = paths.basename(p), path = p })
		end
	end
	return out
end

-- Joins vault lists, dropping repeated paths and sorting by name.
function M.merge(lists: { { Vault } }): { Vault }
	local seen: { [string]: boolean } = {}
	local out: { Vault } = {}
	for _, list in lists do
		for _, v in list do
			if not seen[v.path] then
				seen[v.path] = true
				table.insert(out, v)
			end
		end
	end
	table.sort(out, function(a: Vault, b: Vault): boolean
		local la, lb = string.lower(a.name), string.lower(b.name)
		if la == lb then
			return a.path < b.path
		end
		return la < lb
	end)
	return out
end

-- The vault holding `target` (the deepest one, for nested vaults), or nil.
function M.owner(list: { Vault }, target: string): Vault?
	local best: Vault? = nil
	for _, v in list do
		if paths.is_inside(target, v.path) and (best == nil or #v.path > #best.path) then
			best = v
		end
	end
	return best
end

return M
