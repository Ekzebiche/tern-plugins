--!strict
-- Pure path helpers (POSIX paths only: the plugin links local folders with ln -s).

local M = {}

function M.trim(s: string): string
	return (string.gsub(s, "^%s+", ""):gsub("%s+$", ""))
end

-- Drops trailing slashes but keeps the root "/" intact.
function M.trim_slash(p: string): string
	local out = string.gsub(p, "/+$", "")
	if out == "" and string.sub(p, 1, 1) == "/" then
		return "/"
	end
	return out
end

function M.join(a: string, b: string): string
	if b == "" then
		return M.trim_slash(a)
	end
	local base = M.trim_slash(a)
	if base == "/" then
		return "/" .. b
	end
	return base .. "/" .. b
end

-- The parent directory, nil for the root or a bare name.
function M.parent(p: string): string?
	local s = M.trim_slash(p)
	if s == "/" or s == "" then
		return nil
	end
	local head = string.match(s, "^(.*)/[^/]*$")
	if head == nil then
		return nil
	end
	if head == "" then
		return "/"
	end
	return head
end

function M.basename(p: string): string
	local s = M.trim_slash(p)
	return string.match(s, "([^/]*)$") or s
end

-- Whether `child` is `root` or lies under it, compared by whole components
-- so /a/bc is not inside /a/b.
function M.is_inside(child: string, root: string): boolean
	local c, r = M.trim_slash(child), M.trim_slash(root)
	if c == r then
		return true
	end
	if r == "/" then
		return string.sub(c, 1, 1) == "/"
	end
	return string.sub(c, 1, #r + 1) == r .. "/"
end

-- `child` relative to `root` ("" when equal), nil when outside it.
function M.relative(child: string, root: string): string?
	if not M.is_inside(child, root) then
		return nil
	end
	local c, r = M.trim_slash(child), M.trim_slash(root)
	if c == r then
		return ""
	end
	if r == "/" then
		return string.sub(c, 2)
	end
	return string.sub(c, #r + 2)
end

-- `p` and every directory above it, nearest first.
function M.ancestors(p: string): { string }
	local out = {}
	local cur: string? = M.trim_slash(p)
	while cur ~= nil and cur ~= "" do
		table.insert(out, cur)
		cur = M.parent(cur)
	end
	return out
end

-- Names of the directories `find <dir> -mindepth 1 -maxdepth 1` printed, sorted
-- ignoring case. Lines outside `dir` are dropped: find output is untrusted text.
function M.children_from_find(stdout: string, dir: string): { string }
	local names = {}
	for line in string.gmatch(stdout, "[^\n]+") do
		local rel = M.relative(line, dir)
		if rel ~= nil and rel ~= "" and not string.find(rel, "/", 1, true) then
			table.insert(names, rel)
		end
	end
	table.sort(names, function(a: string, b: string): boolean
		local la, lb = string.lower(a), string.lower(b)
		if la == lb then
			return a < b
		end
		return la < lb
	end)
	return names
end

-- Percent-encodes everything but unreserved characters (RFC 3986), for obsidian:// URIs.
function M.url_encode(s: string): string
	return (string.gsub(s, "[^%w%-%._~]", function(c: string): string
		return string.format("%%%02X", string.byte(c))
	end))
end

return M
