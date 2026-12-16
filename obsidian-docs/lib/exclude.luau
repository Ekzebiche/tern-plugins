--!strict
-- Our entry in .git/info/exclude: docs/ is a personal link, so it stays out of
-- the shared .gitignore.

local M = {}

M.COMMENT = "# obsidian-docs: docs/ links to an Obsidian folder"
M.LINE = "/docs"

local function lines(text: string): { string }
	local out = {}
	for line in string.gmatch(text, "([^\n]*)\n?") do
		table.insert(out, (string.gsub(line, "\r$", "")))
	end
	-- gmatch yields a final empty match after the last newline.
	if out[#out] == "" then
		table.remove(out)
	end
	return out
end

local IGNORES_DOCS = { ["/docs"] = true, ["/docs/"] = true, ["docs"] = true, ["docs/"] = true }

-- The new file text, or nil when docs is already ignored there.
function M.add(text: string?): string?
	local t = text or ""
	for _, l in lines(t) do
		if IGNORES_DOCS[(string.gsub(l, "^%s+", ""):gsub("%s+$", ""))] then
			return nil
		end
	end
	local sep = if t == "" or string.sub(t, -1) == "\n" then "" else "\n"
	return t .. sep .. M.COMMENT .. "\n" .. M.LINE .. "\n"
end

-- The new file text without our two lines, or nil when they are not there; a
-- /docs line the user wrote without our comment stays.
function M.remove(text: string): string?
	local ls = lines(text)
	local out = {}
	local found = false
	local i = 1
	while i <= #ls do
		if ls[i] == M.COMMENT and ls[i + 1] == M.LINE then
			found = true
			i += 2
		else
			table.insert(out, ls[i])
			i += 1
		end
	end
	if not found then
		return nil
	end
	if #out == 0 then
		return ""
	end
	return table.concat(out, "\n") .. "\n"
end

return M
