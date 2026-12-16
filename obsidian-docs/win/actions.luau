--!strict
-- What the commands, the Files button and the widget do: link, change, unlink,
-- open in Obsidian, and the quiet restore of a link that went missing.

local paths = require("../lib/paths")
local state = require("../lib/state")
local core = require("./core")
local picker = require("./picker")
local modal = require("./modal")

local t = core.t

local M = {}

-- The project a folder belongs to: the linked folder above it, else itself.
function M.project_of(dir: string?): (string?, boolean)
	if dir == nil or dir == "" then
		return nil, false
	end
	local found = state.find_project(core.load(), dir)
	if found ~= nil then
		return found, true
	end
	return paths.trim_slash(dir), false
end

function M.focused_dir(cx: WindowCx): string?
	local p = cx.session:pane("@focused")
	if p == nil or p.cwd == nil or p.cwd == "" then
		return nil
	end
	return p.cwd
end

local function apply(cx: WindowCx, project: string, vault: string, target: string, replace: boolean)
	local docs = core.docs_path(project)
	core.run(core.ln_argv(target, docs, replace), function(ok: boolean, err: string, cx2: WindowCx?)
		if not ok then
			if cx2 then
				cx2:toast("error", t("err.ln"), err)
			end
			return
		end
		local s = core.load()
		local prev = s.links[project]
		local link: state.Link = { target = target, vault = vault }
		local created, agents_err = core.agents_upsert(project, link)
		link.agents_created = if created or (prev ~= nil and prev.agents_created) then true else nil
		core.exclude_add(project)
		core.save(state.set_link(s, project, link))
		core.status[project] = "ok"
		core.refresh()
		if cx2 then
			cx2:toast("info", t("toast.linked", { folder = core.folder_label(link) }), t("toast.linked_sub", { path = docs }))
			if agents_err ~= nil then
				cx2:toast("warning", t("warn.agents"), agents_err)
			end
		end
	end)
end

-- Link flow: refuse a docs/ that is not ours, else let the user pick a folder.
function M.start(cx: WindowCx, project: string)
	if not tern.fs.exists(project) then
		cx:toast("error", t("err.not_local"), project)
		return
	end
	local list = core.vaults()
	if #list == 0 then
		cx:toast("error", t("err.no_vaults"), t("err.no_vaults_sub"))
		return
	end
	local docs = core.docs_path(project)
	core.probe(docs, function(kind: string, target: string?, cx2: WindowCx?)
		if cx2 == nil then
			return
		end
		if kind == "other" then
			cx2:toast("error", t("err.docs_taken"), t("err.docs_taken_sub", { path = docs }))
			return
		end
		if kind == "symlink" and not core.is_ours(project, target) then
			cx2:toast("error", t("err.docs_foreign"), t("err.docs_foreign_sub", { target = target or "?" }))
			return
		end
		local start = if kind == "symlink" then target else nil
		local title = t("modal.title", { project = paths.basename(project) })
		picker.choose(cx2, list, start, title, function(cx3: WindowCx, vault, chosen: string)
			apply(cx3, project, vault.path, chosen, kind == "symlink")
		end)
	end)
end

function M.unlink(cx: WindowCx, project: string)
	local s = core.load()
	local link = s.links[project]
	local docs = core.docs_path(project)
	core.probe(docs, function(kind: string, target: string?, cx2: WindowCx?)
		local function cleanup(cx3: WindowCx?)
			local agents_err = core.agents_remove(project, link ~= nil and link.agents_created == true)
			core.exclude_remove(project)
			core.save(state.drop_link(core.load(), project))
			core.status[project] = nil
			core.refresh()
			if cx3 then
				cx3:toast("info", t("toast.unlinked"), project)
				if agents_err ~= nil then
					cx3:toast("warning", t("warn.agents"), agents_err)
				end
			end
		end
		if kind == "symlink" and core.is_ours(project, target) then
			-- rm without -r removes the link itself and refuses a directory.
			core.run({ "rm", "--", docs }, function(ok: boolean, err: string, cx3: WindowCx?)
				if not ok then
					if cx3 then
						cx3:toast("error", t("err.rm"), err)
					end
					return
				end
				cleanup(cx3)
			end)
			return
		end
		if kind ~= "absent" and cx2 then
			cx2:toast("warning", t("warn.not_ours"), t("warn.not_ours_sub", { path = docs }))
		end
		cleanup(cx2)
	end)
end

function M.open_obsidian(cx: WindowCx, project: string)
	local link = core.load().links[project]
	if link == nil then
		cx:toast("warning", t("err.not_linked"), t("err.not_linked_sub"))
		return
	end
	-- Obsidian's URI opens files, not folders; the vault is the closest target.
	local url = "obsidian://open?vault=" .. paths.url_encode(paths.basename(link.vault))
	local os = tern.runtime.os
	if os == "linux" or os == "macos" then
		core.run({ if os == "linux" then "xdg-open" else "open", url }, function(ok: boolean, err: string, cx2: WindowCx?)
			if not ok and cx2 then
				cx2:toast("error", t("err.open"), err)
			end
		end)
	else
		cx:open(url)
	end
end

-- The project's menu when linked; the link flow when not.
function M.menu(cx: WindowCx, project: string?, linked: boolean)
	if project == nil then
		cx:toast("warning", t("err.no_project"), t("err.no_project_sub"))
		return
	end
	if not linked then
		M.start(cx, project)
		return
	end
	local link = core.load().links[project]
	if link == nil then
		M.start(cx, project)
		return
	end
	local broken = core.status[project] == "broken"
	local items: { modal.Item } = {
		{ id = "open", label = t("act.open"), detail = paths.basename(link.vault), icon = "open" },
		{ id = "change", label = t("act.change"), detail = core.folder_label(link), icon = "folder-open" },
		{ id = "unlink", label = t("act.unlink"), detail = t("act.unlink_detail"), icon = "folder-minus" },
	}
	if broken then
		-- The folder is gone: choosing another one is what the user most likely needs.
		table.insert(items, 1, table.remove(items, 2) :: modal.Item)
	end
	modal.show(cx, {
		mode = "list",
		title = t("pick.actions", { folder = core.folder_label(link), project = paths.basename(project) }),
		items = items,
		choose = function(cx2: WindowCx, id: string)
			modal.close()
			M.act(cx2, project, id)
		end,
	})
end

function M.act(cx: WindowCx, project: string, act: string)
	if act == "open" then
		M.open_obsidian(cx, project)
	elseif act == "change" then
		M.start(cx, project)
	elseif act == "unlink" then
		M.unlink(cx, project)
	end
end

-- Restore: recreate a docs/ link that went missing (git clean, a fresh checkout),
-- re-add the AGENTS.md section and the exclude entry once git appears.
local last_check: { [string]: number } = {}

function M.check(project: string)
	local link = core.load().links[project]
	if link == nil then
		return
	end
	last_check[project] = os.time()
	local docs = core.docs_path(project)
	core.probe(docs, function(kind: string, _target: string?, _cx: WindowCx?)
		if kind == "symlink" then
			core.status[project] = if tern.fs.exists(link.target) then "ok" else "broken"
			if core.status[project] == "ok" then
				core.exclude_add(project)
			end
			core.refresh()
			return
		end
		if kind == "other" then
			core.status[project] = "conflict"
			core.refresh()
			return
		end
		if not tern.fs.exists(project) then
			-- The project folder itself is gone (moved or deleted); keep the record.
			core.status[project] = nil
			return
		end
		if not tern.fs.exists(link.target) then
			core.status[project] = "broken"
			core.refresh()
			return
		end
		core.run(core.ln_argv(link.target, docs, false), function(ok: boolean, err: string, cx2: WindowCx?)
			if not ok then
				-- Another window may have restored it first.
				tern.log.warn("obsidian-docs: restore failed", project, err)
				return
			end
			core.agents_upsert(project, link)
			core.exclude_add(project)
			core.status[project] = "ok"
			core.refresh()
			if cx2 then
				cx2:toast("info", t("toast.restored"), t("toast.linked", { folder = core.folder_label(link) }))
			end
		end)
	end)
end

-- Checks the project a folder belongs to, at most every 30 s per project.
function M.maybe_check(dir: string?)
	if dir == nil or dir == "" then
		return
	end
	local project = state.find_project(core.load(), dir)
	if project ~= nil and os.time() - (last_check[project] or 0) >= 30 then
		M.check(project)
	end
end

-- Startup sweep, one project per timer tick; windows opened together share one.
function M.sweep()
	local now = os.time()
	local ok, at = pcall(tern.kv.get, "sweep_at")
	if ok and type(at) == "number" and now - at < 60 then
		return
	end
	tern.kv.set("sweep_at", now)
	local list = state.projects(core.load())
	local i = 0
	local function step()
		i += 1
		if list[i] == nil then
			return
		end
		M.check(list[i])
		tern.timer(250, step)
	end
	step()
end

return M
