--!strict
-- Window-side I/O shared by the flows: kv state, vault discovery, probing docs/,
-- and the AGENTS.md and .git/info/exclude edits. Logic lives in lib/.

local paths = require("../lib/paths")
local state = require("../lib/state")
local vaults = require("../lib/vaults")
local agents_md = require("../lib/agents_md")
local exclude = require("../lib/exclude")

local M = {}

M.ACTION_MENU = "plugin.obsidian-docs.menu"

-- What the last check saw per project: "ok", "broken" (the Obsidian folder is gone)
-- or "conflict" (docs/ is something else now). Only the widget reads it.
M.status = {} :: { [string]: string }

local function t(key: string, args: { [string]: any }?): string
	return tern.i18n.t(key, args)
end
M.t = t

function M.load(): state.State
	local ok, raw = pcall(tern.kv.get, state.KEY)
	if not ok then
		tern.log.warn("obsidian-docs: kv read failed", raw)
		return state.empty()
	end
	return state.decode(raw)
end

function M.save(s: state.State)
	tern.kv.set(state.KEY, s)
end

-- obsidian.json changes only when a vault is added, so a short cache keeps
-- repeated menu opens off the disk.
local vault_cache: { vaults.Vault }? = nil
local vault_at = 0

function M.vaults(): { vaults.Vault }
	local now = os.time()
	if vault_cache ~= nil and now - vault_at < 30 then
		return vault_cache
	end
	local home = tern.getenv("HOME") or tern.getenv("USERPROFILE") or ""
	local lists = {}
	for _, p in vaults.config_candidates(home, tern.runtime.os) do
		if tern.fs.exists(p) then
			local ok, text = pcall(tern.fs.read, p, 262144)
			if ok then
				local ok2, doc = pcall(tern.json.decode, text)
				if ok2 then
					table.insert(lists, vaults.parse(doc))
				end
			end
		end
	end
	local out = {}
	for _, v in vaults.merge(lists) do
		if tern.fs.exists(v.path) then
			table.insert(out, v)
		end
	end
	vault_cache, vault_at = out, now
	return out
end

function M.docs_path(project: string): string
	return paths.join(project, "docs")
end

-- What `path` is, without following a symlink: "absent", "symlink" (with its
-- target made absolute) or "other". readlink runs as a process: tern.fs follows links.
function M.probe(path: string, cb: (kind: string, target: string?, cx: WindowCx?) -> ())
	tern.process.run({ "readlink", "--", path }, { timeout_ms = 5000 }, function(r: ProcessResult, cx: WindowCx?)
		if r.status == 0 then
			local target = string.gsub(r.stdout, "\r?\n$", "")
			if string.sub(target, 1, 1) ~= "/" then
				target = paths.join(paths.parent(path) or "/", target)
			end
			cb("symlink", target, cx)
		elseif tern.fs.exists(path) then
			cb("other", nil, cx)
		else
			cb("absent", nil, cx)
		end
	end)
end

-- A docs/ symlink is ours when it is the one we recorded or points into a vault.
function M.is_ours(project: string, target: string?): boolean
	if target == nil then
		return false
	end
	local link = M.load().links[project]
	if link ~= nil and paths.trim_slash(link.target) == paths.trim_slash(target) then
		return true
	end
	return vaults.owner(M.vaults(), target) ~= nil
end

-- ln argv that never writes into an existing directory: -T on GNU; BSD ln has
-- no -T, there -n keeps it from following an existing link.
function M.ln_argv(target: string, link: string, replace: boolean): { string }
	if tern.runtime.os == "linux" then
		return { "ln", if replace then "-sfnT" else "-sT", "--", target, link }
	end
	return { "ln", if replace then "-sfn" else "-s", "--", target, link }
end

function M.run(argv: { string }, cb: (ok: boolean, err: string, cx: WindowCx?) -> ())
	local ok, err = pcall(function()
		tern.process.run(argv, { timeout_ms = 10000 }, function(r: ProcessResult, cx: WindowCx?)
			local msg = paths.trim(r.stderr)
			if r.timed_out then
				msg = "timeout"
			end
			cb(r.status == 0, msg, cx)
		end)
	end)
	if not ok then
		cb(false, tostring(err), nil)
	end
end

function M.folder_label(link: state.Link): string
	local rel = paths.relative(link.target, link.vault)
	if rel == nil or rel == "" then
		return paths.basename(link.vault)
	end
	return rel
end

function M.agents_body(link: state.Link): string
	local rel = paths.relative(link.target, link.vault)
	local vault = paths.basename(link.vault)
	local where = if rel == nil or rel == ""
		then t("agents.where_vault", { vault = vault })
		else t("agents.where_folder", { vault = vault, folder = rel })
	return t("agents.body", { where = where })
end

-- Sets our AGENTS.md section. Returns whether the file was created, or an error.
function M.agents_upsert(project: string, link: state.Link): (boolean, string?)
	local file = paths.join(project, "AGENTS.md")
	local existed = tern.fs.exists(file)
	local text = ""
	if existed then
		local ok, res = pcall(tern.fs.read, file, 1048576)
		if not ok then
			return false, tostring(res)
		end
		text = res
	end
	local next_text = agents_md.upsert(text, M.agents_body(link))
	if next_text ~= text then
		local ok, err = pcall(function() tern.fs.write(file, next_text) end)
		if not ok then
			return false, tostring(err)
		end
	end
	return not existed, nil
end

-- Drops our section; a file we created and that is now empty goes too.
function M.agents_remove(project: string, created: boolean): string?
	local file = paths.join(project, "AGENTS.md")
	if not tern.fs.exists(file) then
		return nil
	end
	local ok, text = pcall(tern.fs.read, file, 1048576)
	if not ok then
		return tostring(text)
	end
	local rest, found = agents_md.remove(text)
	if not found then
		return nil
	end
	local ok2, err
	if created and agents_md.is_blank(rest) then
		ok2, err = pcall(function() tern.fs.remove(file) end)
	else
		ok2, err = pcall(function() tern.fs.write(file, rest) end)
	end
	return if ok2 then nil else tostring(err)
end

-- .git/info/exclude of a plain checkout; a worktree's .git is a file and is left alone.
local function exclude_file(project: string): string?
	local git = paths.join(project, ".git")
	if not tern.fs.exists(paths.join(git, "HEAD")) then
		return nil
	end
	return paths.join(git, "info/exclude")
end

local function read_small(file: string): string?
	if not tern.fs.exists(file) then
		return ""
	end
	local ok, text = pcall(tern.fs.read, file, 262144)
	return if ok then text else nil
end

function M.exclude_add(project: string)
	local file = exclude_file(project)
	if file == nil then
		return
	end
	local text = read_small(file)
	if text == nil then
		return
	end
	local next_text = exclude.add(text)
	if next_text ~= nil then
		pcall(tern.fs.mkdir, paths.parent(file) or file)
		local ok, err = pcall(function() tern.fs.write(file, next_text) end)
		if not ok then
			tern.log.warn("obsidian-docs: exclude write failed", err)
		end
	end
end

function M.exclude_remove(project: string)
	local file = exclude_file(project)
	if file == nil or not tern.fs.exists(file) then
		return
	end
	local text = read_small(file)
	if text == nil then
		return
	end
	local next_text = exclude.remove(text)
	if next_text ~= nil then
		pcall(function() tern.fs.write(file, next_text) end)
	end
end

function M.refresh()
	if tern.chrome then
		tern.chrome.refresh()
	end
end

return M
