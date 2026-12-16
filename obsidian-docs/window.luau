--!strict
-- obsidian-docs, window half: wiring only. Links a folder of an Obsidian vault
-- into the project as docs/ (a symlink) so agents in that project read the notes.

local core = require("./win/core")
local actions = require("./win/actions")
local paths = require("./lib/paths")

local t = core.t

local function focused(cx: WindowCx): (string?, boolean)
	return actions.project_of(actions.focused_dir(cx))
end

tern.command({
	id = "menu",
	title = t("cmd.menu"),
	icon = "note",
	group = "Obsidian",
	keys = { "ctrl+alt+o" },
	run = function(cx: WindowCx)
		local project, linked = focused(cx)
		actions.menu(cx, project, linked)
	end,
})

tern.command({
	id = "link",
	title = t("cmd.link"),
	icon = "folder-plus",
	group = "Obsidian",
	run = function(cx: WindowCx)
		local project = focused(cx)
		if project == nil then
			cx:toast("warning", t("err.no_project"), t("err.no_project_sub"))
			return
		end
		actions.start(cx, project)
	end,
})

local function linked_command(id: string, title: string, icon: string, act: string)
	tern.command({
		id = id,
		title = title,
		icon = icon,
		group = "Obsidian",
		run = function(cx: WindowCx)
			local project, linked = focused(cx)
			if project == nil or not linked then
				cx:toast("warning", t("err.not_linked"), t("err.not_linked_sub"))
				return
			end
			actions.act(cx, project, act)
		end,
	})
end

linked_command("change", t("cmd.change"), "folder-open", "change")
linked_command("unlink", t("cmd.unlink"), "folder-minus", "unlink")
linked_command("open", t("cmd.open"), "open", "open")

if tern.files then
	tern.files.button({
		id = "docs",
		title = t("files.button"),
		icon = "note",
		run = function(files: FilesInfo, cx: WindowCx)
			if files.root == nil then
				cx:toast("warning", t("err.no_project"), t("err.no_project_sub"))
				return
			end
			local project, linked = actions.project_of(files.root)
			actions.menu(cx, project, linked)
		end,
	})
end

local function widget_view(pane: StatusPaneInfo?): WidgetView?
	if pane == nil or pane.cwd == nil or pane.cwd == "" then
		return nil
	end
	local project, linked = actions.project_of(pane.cwd)
	local link = if linked and project ~= nil then core.load().links[project] else nil
	if project == nil or link == nil then
		return { text = t("widget.none"), tone = "muted", title = t("widget.none_title"), command = core.ACTION_MENU }
	end
	local status = core.status[project] or "ok"
	local folder = core.folder_label(link)
	return {
		text = "docs → " .. paths.basename(link.target),
		tone = if status == "broken" then "error" elseif status == "conflict" then "warn" else nil,
		command = core.ACTION_MENU,
		card = {
			{ label = t("card.vault"), text = paths.basename(link.vault) },
			{ label = t("card.folder"), text = folder },
			{ label = t("card.project"), text = project, href = "file://" .. project },
			{
				label = t("card.state"),
				text = t("state." .. status),
				tone = if status == "ok" then "ok" elseif status == "broken" then "error" else "warn",
			},
			{
				id = "actions",
				label = t("card.actions"),
				text = "",
				actions = {
					{ id = "open", label = t("act.open_short") },
					{ id = "change", label = t("act.change_short") },
					{ id = "unlink", label = t("act.unlink_short") },
				},
			},
		},
	}
end

if tern.chrome and tern.chrome.widget then
	tern.chrome.widget("docs", {
		name = t("widget.name"),
		description = t("widget.desc"),
		icon = "note",
		render = widget_view,
	})
end

tern.on("widget_action", function(ev: WidgetActionEvent, cx: WindowCx): boolean?
	if ev.widget ~= "docs" then
		return nil
	end
	local project, linked = focused(cx)
	if project == nil or not linked then
		cx:toast("warning", t("err.not_linked"), t("err.not_linked_sub"))
		return true
	end
	actions.act(cx, project, ev.act)
	return true
end)

-- Restore checks follow the user around instead of polling.
tern.on("cwd", function(ev: CwdEvent, _cx: WindowCx)
	actions.maybe_check(ev.path)
end)

tern.on("focus", function(ev: FocusEvent, cx: WindowCx)
	local p = cx.session:pane(ev.pane)
	if p ~= nil then
		actions.maybe_check(p.cwd)
	end
end)

tern.on("locale", function(_ev: LocaleEvent)
	core.refresh()
end)

-- The startup sweep waits so it stays out of the window's first frames.
tern.timer(2500, function()
	actions.sweep()
end)
