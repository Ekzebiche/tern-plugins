--!strict
-- AI Limits, window half: the palette peek and the status line and window
-- title summaries. Threshold toasts live in win_toasts, which uses the text
-- helpers exported here.

local PT = tern.kv.get("lang") == "pt"
local function t(en: string, pt: string): string
	return if PT then pt else en
end

local M = {}

local TOGGLE = "plugin.ai-limits.toggle"

local segments: { StatusSegment } = {}
-- The limit windows of the account in front (the focused tab's Claude login,
-- else the first provider's first account), for the limit widgets.
type Limit = { label: string, used: number, text: string, resets: number?, blocked: boolean }
local front_limits: { Limit } = {}
local front_name = ""
local title_alert: string? = nil
local seen_at: number? = nil
-- Live Claude Code sessions by working directory (kv `claude_sessions`,
-- written by the host half), for the focused pane's segment.
local sessions_by_cwd: { [string]: any } = {}
local sessions_seen: any = nil
local minute_seen = -1

-- Copies of model.luau's level, redact and until_text.

local function level(used: number, blocked: boolean?): string
	if blocked or used >= 0.9 then
		return "bad"
	elseif used >= 0.7 then
		return "warn"
	end
	return "ok"
end

local function redact(email: string): string
	local user, domain = string.match(email, "^([^@]+)@(.+)$")
	if user == nil or domain == nil then
		return string.sub(email, 1, 3) .. "…"
	end
	return string.sub(user, 1, 3) .. "…@" .. domain
end

local function until_text(resets: number, now_ms: number): string
	local s = math.max(0, (resets - now_ms) // 1000)
	if s < 3600 then
		return tostring(math.max(1, s // 60)) .. "m"
	elseif s < 86400 then
		return string.format("%dh%02d", s // 3600, (s % 3600) // 60)
	end
	return string.format("%dd%dh", s // 86400, (s % 86400) // 3600)
end

-- Text helpers for the peek, toasts and title.

local function who(email: string?): string
	if email == nil then
		return ""
	end
	return if tern.kv.get("redact") == true then redact(email) else email
end

local function window_label(provider: any, account: any, family: any, w: any): string
	local label = provider.name
	if #provider.accounts > 1 and account.email then
		label ..= " · " .. who(account.email)
	end
	if family.name ~= "" and #account.families > 1 then
		label ..= " · " .. family.name
	end
	return label .. " · " .. (if w.short == "plano" then t("plan", "plano") else w.short)
end

-- Palette peek; `open_dashboard` comes from win_core.
function M.peek(cx: WindowCx, open_dashboard: (WindowCx) -> ())
	local snap = tern.kv.get("snapshot")
	if type(snap) ~= "table" or type(snap.providers) ~= "table" then
		cx:toast("info", t("No limits data yet", "Ainda sem dados de limites"), t("Usage is being read in the background.", "O omp usage roda em segundo plano."))
		return
	end
	local now_ms = os.time() * 1000
	local items: { PickItem } = {}
	for _, provider in snap.providers do
		for _, account in provider.accounts do
			local parts: { string } = {}
			for _, family in account.families do
				for _, w in family.windows do
					local text = (if w.short == "plano" then t("plan", "plano") else w.short) .. " " .. w.text
					if family.name ~= "" and #account.families > 1 then
						text = family.name .. " " .. text
					end
					if w.resets then
						text ..= " ↻" .. until_text(w.resets, now_ms)
					end
					table.insert(parts, text)
				end
			end
			table.insert(items, {
				label = if account.email then who(account.email) else provider.name,
				detail = table.concat(parts, "  ·  "),
				group = provider.name,
				icon = if account.blocked then "warn" else "gauge",
				dashboard = true,
			})
		end
	end
	for _, item in snap.disabled or {} do
		table.insert(items, {
			label = item.name .. (if item.email then " · " .. who(item.email) else ""),
			detail = item.cause,
			group = t("Logins with problems", "Logins com problema"),
			icon = "warn",
			dashboard = true,
		})
	end
	cx:pick({ items = items, placeholder = t("AI Limits", "Limites de IA"), icon = "gauge", action = t("open the Limits tab", "abrir aba Limites") })
		:next(function(choice, _err, later)
			if choice and later then
				open_dashboard(later :: WindowCx)
			end
		end)
end

-- Toasts when a window crosses 80%, 90% or runs out, when it resets, and when
-- a login expires. The last seen state lives in kv, so reloads stay quiet.

-- Status line and window title.

local TONES: { [string]: string } = { ok = "ok", warn = "warn", bad = "error" }

-- The focused tab's Claude login (kv `claude_focus`, from the host half):
-- the Claude segment shows that account, or that it has no usable login.
local function focus_segment(provider: any, show: any): StatusSegment?
	local f = tern.kv.get("claude_focus")
	if provider.id ~= "anthropic" or type(f) ~= "table" then
		return nil
	end
	local name = tostring(provider.short or provider.name or provider.id)
	if type(f.cause) == "string" then
		return { text = name .. " " .. tostring(f.label or "") .. t(": no login", ": sem login"), icon = "warn", tone = "error", command = TOGGLE }
	end
	for _, account in provider.accounts or {} do
		if (f.key ~= nil and account.key == f.key) or (f.email ~= nil and account.email == f.email) then
			local worst = tonumber(account.worst) or 0
			local lv = level(worst, account.blocked == true)
			if show == "alert" and lv == "ok" then
				return nil
			end
			local text = string.format("%s %d%%", name, math.floor(worst * 100 + 0.5))
			if #provider.accounts > 1 then
				text ..= " · " .. tostring(f.label or "")
			end
			return { text = text, tone = TONES[lv], command = TOGGLE }
		end
	end
	return nil
end

-- Every window of `account`, in the order the panel draws them: 5h, 7d,
-- then each model family's (Fable 7d).
local function limits_of(provider: any, account: any)
	front_limits = {}
	front_name = tostring(provider.short or provider.name or provider.id)
	if account.email then
		front_name ..= " · " .. who(account.email)
	end
	for _, family in account.families or {} do
		for _, w in family.windows or {} do
			local label = if w.short == "plano" then t("plan", "plano") else tostring(w.short or "")
			if family.name ~= nil and family.name ~= "" then
				label = family.name .. " " .. label
			end
			table.insert(front_limits, {
				label = label,
				used = tonumber(w.used) or 0,
				text = tostring(w.text or ""),
				resets = tonumber(w.resets),
				blocked = w.exhausted == true or account.blocked == true,
			})
		end
	end
end

local function pick_front(snap: any)
	front_limits = {}
	front_name = ""
	local f = tern.kv.get("claude_focus")
	local first: any = nil
	for _, provider in snap.providers do
		for _, account in provider.accounts or {} do
			if first == nil then
				first = { provider, account }
			end
			if provider.id == "anthropic" and type(f) == "table" and f.cause == nil
				and ((f.key ~= nil and account.key == f.key) or (f.email ~= nil and account.email == f.email)) then
				limits_of(provider, account)
				return
			end
		end
	end
	if first then
		limits_of(first[1], first[2])
	end
end

local function build(snap: any)
	segments = {}
	title_alert = nil
	if type(snap) ~= "table" or type(snap.providers) ~= "table" then
		front_limits = {}
		return
	end
	pick_front(snap)
	-- kv `status_show`: nil every provider, "alert" only those past 70%,
	-- "top3" the first three in the user's order.
	local show = tern.kv.get("status_show")
	local alerting: { string } = {}
	for _, provider in snap.providers do
		local best = tonumber(provider.best) or 0
		local lv = level(best, provider.blocked == true)
		local name = tostring(provider.short or provider.name or provider.id)
		local text = string.format("%s %d%%", name, math.floor(best * 100 + 0.5))
		local wanted = if show == "alert" then lv ~= "ok" elseif show == "top3" then #segments < 3 else true
		local own = focus_segment(provider, show)
		if own then
			own.icon = if #segments == 0 then (own.icon or "gauge") else own.icon
			table.insert(segments, own)
		elseif wanted then
			table.insert(segments, {
				text = text,
				icon = if #segments == 0 then "gauge" else nil,
				tone = TONES[lv],
				command = TOGGLE,
			})
		end
		if lv ~= "ok" then
			table.insert(alerting, text)
		end
	end
	if #segments == 0 and #snap.providers > 0 then
		-- Nothing in alert: keep one quiet segment as the way into the panel.
		table.insert(segments, { text = t("AI ok", "IA ok"), icon = "gauge", tone = "ok", command = TOGGLE })
	end
	if #alerting > 0 then
		title_alert = table.concat(alerting, " · ")
	end
end

local function reload_summary()
	local stamp = tern.kv.get("snapshot_at")
	if stamp ~= nil and stamp == seen_at then
		return
	end
	-- Decoding the snapshot gets its own timer budget, and comparing alerts
	-- (which rewrites kv and raises toasts) another one.
	tern.timer(0, function(_cx: WindowCx?)
		if stamp ~= nil and stamp == seen_at then
			return
		end
		local ok, snap = pcall(tern.kv.get, "snapshot")
		if not ok then
			return
		end
		seen_at = stamp
		build(snap)
		tern.chrome.refresh()
		tern.timer(0, function(cx: WindowCx?)
			if cx then
				require("./win_toasts").check_alerts(cx :: WindowCx, snap)
			end
		end)
	end)
end

-- Reads the sessions again when the host wrote new ones, or a minute went by
-- (the cache countdown); true when the status line should be drawn again.
local function reload_sessions(): boolean
	local ok, v = pcall(tern.kv.get, "claude_sessions")
	if not ok then
		return false
	end
	local at = if type(v) == "table" then v.at else nil
	local minute = os.time() // 60
	if at == sessions_seen and minute == minute_seen then
		return false
	end
	sessions_seen = at
	minute_seen = minute
	sessions_by_cwd = {}
	if tern.kv.get("sessions_off") ~= true and type(v) == "table" and type(v.list) == "table" then
		-- The list comes busy first, then by the latest turn: the first one
		-- in a folder is the one its pane most likely shows.
		for _, s in v.list do
			if type(s) == "table" and type(s.cwd) == "string" and sessions_by_cwd[s.cwd] == nil then
				sessions_by_cwd[s.cwd] = s
			end
		end
	end
	return true
end

-- The focused terminal's folder, for the host half to work out which Claude
-- login that tab uses. Our own panel and other blocks keep the last one.
local focus_cwd: string? = nil
function M.note_focus(cx: WindowCx)
	local id = cx.session:focused()
	local info = if id then cx.session:pane(id) else nil
	if info == nil or (info.kind ~= nil and info.kind ~= "terminal" and info.kind ~= "agent") then
		return
	end
	local cwd = info.cwd
	if type(cwd) ~= "string" or cwd == "" or cwd == focus_cwd then
		return
	end
	focus_cwd = cwd
	tern.kv.set("focus_cwd", cwd)
end

-- Whether an AI coding tool is at work in any pane, for the host half to
-- read usage only then (kv `llm_busy`). Written when it changes, and every
-- half minute while busy so the host can tell a live report from a stalled
-- window's last one.
local AI_TOOLS = { "claude", "codex", "opencode", "gemini", "cursor-agent", "droid", "grok", "aider", "crush", "amp", "goose", "qwen", "kimi", "omp" }
local llm_busy_sent: boolean? = nil
local llm_busy_at = -math.huge

local function is_ai_tool(program: string?, kind: string?): boolean
	if kind == "agent" then
		return true
	end
	local p = string.lower(program or "")
	for _, name in AI_TOOLS do
		if string.find(p, name, 1, true) then
			return true
		end
	end
	return false
end

function M.note_activity(cx: WindowCx)
	local busy = false
	for _, p in cx.session:panes() do
		if p.busy == true and is_ai_tool(p.program, p.kind) then
			busy = true
			break
		end
	end
	local now = tern.now()
	if busy ~= llm_busy_sent or (busy and now - llm_busy_at >= 30 * 1000) then
		llm_busy_sent = busy
		llm_busy_at = now
		tern.kv.set("llm_busy", { busy = busy, at = os.time() * 1000 })
	end
end

-- A pane running Claude Code: its context fill and how long the prompt cache
-- stays warm, matched to a session by working directory.
local function session_segment(pane: StatusPaneInfo): StatusSegment?
	if not string.find(string.lower(pane.program or ""), "claude", 1, true) then
		return nil
	end
	local s = sessions_by_cwd[pane.cwd or ""]
	local used = if s then tonumber(s.used) else nil
	if used == nil then
		return nil
	end
	local lv = level(used :: number)
	local text = string.format(t("ctx %d%%", "ctx %d%%"), math.floor((used :: number) * 100 + 0.5))
	local tone = TONES[lv]
	local until_ms = tonumber(s.cache_until)
	if until_ms then
		local now_ms = os.time() * 1000
		if (until_ms :: number) > now_ms then
			text ..= t(" · cache ", " · cache ") .. until_text(until_ms :: number, now_ms)
			if (until_ms :: number) - now_ms <= 5 * 60 * 1000 and lv == "ok" then
				tone = "warn"
			end
		else
			text ..= t(" · cache cold", " · cache frio")
		end
	end
	return { text = text, icon = "app-claude", tone = tone, command = TOGGLE }
end

-- Widgets (window.luau offers them; the user places them in the widget bar).
-- The tone is the fill in tenths: ai-limits.css colors the bar from green
-- through yellow to red by it.
local function heat(fraction: number): string
	return "h" .. tostring(math.clamp(math.floor(fraction * 10 + 0.5), 0, 10))
end

local function pct(used: number): string
	return tostring(math.floor(used * 100 + 0.5)) .. "%"
end

local function claude_session(pane: StatusPaneInfo?): any
	if pane == nil or not string.find(string.lower(pane.program or ""), "claude", 1, true) then
		return nil
	end
	return sessions_by_cwd[pane.cwd or ""]
end

function M.widget(id: string, pane: StatusPaneInfo?): WidgetView?
	if id == "context" then
		local s = claude_session(pane)
		local used = if s then tonumber(s.used) else nil
		if used == nil then
			return nil
		end
		local title = string.format(t("Context: %s used", "Contexto: %s usado"), pct(used :: number))
		if s.tokens and s.limit then
			title ..= string.format(" (%dk / %dk)", (tonumber(s.tokens) or 0) // 1000, (tonumber(s.limit) or 0) // 1000)
		end
		return { text = t("ctx ", "ctx ") .. pct(used :: number), value = used, tone = heat(used :: number), title = title, command = TOGGLE }
	elseif id == "cache" then
		local s = claude_session(pane)
		local until_ms = if s then tonumber(s.cache_until) else nil
		if until_ms == nil then
			return nil
		end
		local ttl = tonumber(s.ttl_ms) or 300000
		local now_ms = os.time() * 1000
		local left = (until_ms :: number) - now_ms
		if left <= 0 then
			return {
				text = t("cache cold", "cache frio"),
				value = 0,
				tone = "h10",
				title = t("Prompt cache is cold: the next message sends the whole context again", "Cache do prompt frio: a próxima mensagem reenvia todo o contexto"),
				command = TOGGLE,
			}
		end
		local share = math.clamp(left / ttl, 0, 1)
		local warmth = if left <= 5 * 60 * 1000 then math.max(1 - share, 0.8) else 1 - share
		return {
			text = t("cache ", "cache ") .. until_text(until_ms :: number, now_ms),
			value = share,
			tone = heat(warmth),
			title = string.format(t("Prompt cache (TTL %s) stays warm for %s", "Cache do prompt (TTL %s) quente por mais %s"), if ttl == 3600000 then "1h" else "5m", until_text(until_ms :: number, now_ms)),
			command = TOGGLE,
		}
	end
	local n = tonumber(string.match(id, "^limit%-(%d)$"))
	local l = if n then front_limits[n :: number] else nil
	if l == nil then
		return nil
	end
	local title = front_name .. " · " .. l.label .. " " .. pct(l.used)
	if l.resets then
		title ..= " · ↻ " .. until_text(l.resets :: number, os.time() * 1000)
	end
	return {
		text = l.label .. " " .. l.text,
		value = l.used,
		tone = if l.blocked then "h10" else heat(l.used),
		title = title,
		command = TOGGLE,
	}
end

function M.status(pane: StatusPaneInfo?): { StatusSegment }?
	local own = if pane then session_segment(pane :: StatusPaneInfo) else nil
	if own == nil then
		return if #segments == 0 then nil else segments
	end
	local out: { StatusSegment } = { own :: StatusSegment }
	for _, seg in segments do
		table.insert(out, seg)
	end
	return out
end

function M.title(win: WindowInfo): string?
	if title_alert == nil then
		return nil
	end
	local base = if type(win.space) == "string" and win.space ~= "" then win.space else "Tern"
	return base .. " · " .. (title_alert :: string)
end

M.reload_summary = reload_summary
M.reload_sessions = reload_sessions
-- After the sessions command: read them again on the next loop.
function M.forget_sessions()
	sessions_seen = nil
	minute_seen = -1
end
M.t = t
M.who = who
M.until_text = until_text
M.window_label = window_label

return M
