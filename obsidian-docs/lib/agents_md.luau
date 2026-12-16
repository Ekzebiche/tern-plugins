--!strict
-- Keeps one marked section in AGENTS.md: inserted, replaced in place or removed,
-- never touching the user's text around it.

local M = {}

M.BEGIN = "<!-- obsidian-docs:begin -->"
M.END = "<!-- obsidian-docs:end -->"

local function eol_of(text: string): string
	if string.find(text, "\r\n", 1, true) then
		return "\r\n"
	end
	return "\n"
end

local function section(body: string, eol: string): string
	local b = string.gsub(body, "\r\n", "\n")
	b = string.gsub(b, "^%s+", "")
	b = string.gsub(b, "%s+$", "")
	b = string.gsub(b, "\n", eol)
	return M.BEGIN .. eol .. b .. eol .. M.END
end

-- Start and end of the marked section, nil when there is no complete one.
local function find(text: string): (number?, number?)
	local s = string.find(text, M.BEGIN, 1, true)
	if s == nil then
		return nil, nil
	end
	local _, e = string.find(text, M.END, s, true)
	if e == nil then
		return nil, nil
	end
	return s, e
end

function M.has(text: string): boolean
	local s = find(text)
	return s ~= nil
end

-- The text with the section set to `body`: replaced where it is, else appended
-- after a blank line.
function M.upsert(text: string?, body: string): string
	local t = text or ""
	local eol = eol_of(t)
	local sec = section(body, eol)
	local s, e = find(t)
	if s ~= nil and e ~= nil then
		return string.sub(t, 1, s - 1) .. sec .. string.sub(t, e + 1)
	end
	if string.match(t, "^%s*$") then
		return sec .. eol
	end
	local trimmed = string.gsub(t, "[\r\n]+$", "")
	return trimmed .. eol .. eol .. sec .. eol
end

-- The text without the section (and the blank line that set it apart); the
-- second result says whether there was one.
function M.remove(text: string): (string, boolean)
	local s, e = find(text)
	if s == nil or e == nil then
		return text, false
	end
	local before = string.sub(text, 1, s - 1)
	local after = string.sub(text, e + 1)
	after = string.gsub(after, "^\r?\n", "")
	before = string.gsub(before, "\r?\n\r?\n$", function(m: string): string
		return if string.find(m, "\r", 1, true) then "\r\n" else "\n"
	end)
	return before .. after, true
end

function M.is_blank(text: string): boolean
	return string.match(text, "^%s*$") ~= nil
end

return M
