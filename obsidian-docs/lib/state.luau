--!strict
-- The kv record of linked projects. Readers accept any version they know, so a
-- newer plugin can still read what an older one saved.

local paths = require("./paths")

local M = {}

M.KEY = "state"
M.VERSION = 1

export type Link = {
	-- Absolute folder docs/ points at.
	target: string,
	-- Absolute vault root the target lies in.
	vault: string,
	-- AGENTS.md did not exist before linking: unlinking may delete it when empty.
	agents_created: boolean?,
}

export type State = { v: number, links: { [string]: Link } }

function M.empty(): State
	return { v = M.VERSION, links = {} }
end

-- Validates a stored value; unknown or broken entries are dropped, not fatal.
function M.decode(raw: any): State
	local s = M.empty()
	if type(raw) ~= "table" or type(raw.links) ~= "table" then
		return s
	end
	for project, l in raw.links do
		if type(project) == "string" and type(l) == "table" and type(l.target) == "string" and type(l.vault) == "string" then
			s.links[paths.trim_slash(project)] = {
				target = l.target,
				vault = l.vault,
				agents_created = if l.agents_created == true then true else nil,
			}
		end
	end
	return s
end

local function copy(s: State): State
	local out = M.empty()
	for k, v in s.links do
		out.links[k] = v
	end
	return out
end

function M.set_link(s: State, project: string, link: Link): State
	local out = copy(s)
	out.links[paths.trim_slash(project)] = link
	return out
end

function M.drop_link(s: State, project: string): State
	local out = copy(s)
	out.links[paths.trim_slash(project)] = nil
	return out
end

-- The linked project `dir` is in: `dir` itself or the nearest linked folder above it.
function M.find_project(s: State, dir: string): string?
	if dir == "" then
		return nil
	end
	for _, p in paths.ancestors(dir) do
		if s.links[p] ~= nil then
			return p
		end
	end
	return nil
end

-- Linked projects in a stable order (for the restore sweep).
function M.projects(s: State): { string }
	local out = {}
	for k in s.links do
		table.insert(out, k)
	end
	table.sort(out)
	return out
end

return M
