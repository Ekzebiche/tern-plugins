--!strict
-- Views shared by the side panel, the "Limites" tab and the `omp usage` lens.
-- Layout follows CodexBar's menu card: a header with the provider's logo,
-- name and account, then one ring per limit window. Every tree hangs under an
-- `.ail-root` element so ai-limits.css styles it wherever it is drawn.

local PT = tern.kv.get("lang") == "pt"
local function t(en: string, pt: string): string
	return if PT then pt else en
end

local model = require("./model")
local claude = require("./claude")
local ui = tern.ui
local el = ui.el

local view = {}

-- "summary": one row per provider (a resting floating card). "panel": stacked
-- cards (side column). "dashboard": a grid of large cards (its own tab).
-- "lens": cards under a command's output.
export type Layout = "summary" | "panel" | "dashboard" | "lens"

export type Opts = {
	layout: Layout,
	now_ms: number,
	redact: boolean,
	loading: boolean?,
	problem: string?,
	note: string?, -- a muted line under the cards
	only: string?, -- show this provider only
	density: string?, -- "lines" draws one row per limit instead of rings
	empty: string?, -- what to say when no provider is left to show
	featured: { [string]: string }?, -- provider id → account key the user put in front
	stale_ms: number?, -- data older than this reads as old (two missed polls)
	glance: boolean?, -- a resting floating card: no bottom bar, it cannot be clicked
	sessions: { any }?, -- live Claude Code sessions (claude_src.luau), nil when hidden
	focus: any?, -- the focused tab's Claude login: { label, key?, email?, cause? }
	strip: boolean?, -- a wide, short panel (the bottom strip): cards and their bars in a row
}


local function pct(used: number): string
	return tostring(math.floor(used * 100 + 0.5)) .. "%"
end

local function ring_tone(level: string): string
	if level == "bad" then
		return "error"
	elseif level == "warn" then
		return "warning"
	end
	return "accent"
end

local function who(email: string?, redact: boolean): string
	if email == nil then
		return t("account", "conta")
	end
	return if redact then model.redact(email) else email
end

-- How far along green → yellow → red a fill sits, in tenths: ai-limits.css
-- colors each step with color-mix, so a bar warms as it fills.
local function heat(fraction: number): string
	return tostring(math.clamp(math.floor(fraction * 10 + 0.5), 0, 10))
end

-- A bar `value` long, colored by `warmth` (its fill, unless the bar shows
-- what is left, like the cache's time).
local function bar(value: number, warmth: number, size: string): Node
	return el("div", { class = "ail-bar", attrs = { ["data-heat"] = heat(warmth), ["data-size"] = size } }, {
		ui.node("meter", { value = math.clamp(value, 0, 1), style = "bar", size = size }),
	})
end

-- The small bar of a summary or account row; the name is kept from the
-- rings it replaced.
local function ring(used: number, _level: string, _size: string): Node
	return bar(used, used, "sm")
end

-- One measure as a block: its name and numbers on a line, the bar under them.
local function bar_row(key: string, name: string, value: number, warmth: number, text: string, note: string?, title: string?, extra: Node?): Node
	local kids: { Node } = {
		el("div", { class = "ail-row-head" }, {
			el("span", { class = "ail-row-name", text = name }),
			el("span", { class = "ail-row-note", text = note or "" }),
			el("span", { class = "ail-row-val", text = text }),
		}),
		bar(value, warmth, "md"),
	}
	if extra then
		table.insert(kids, extra)
	end
	return el("div", { class = "ail-row", key = key, title = title, attrs = { ["data-heat"] = heat(warmth) } }, kids)
end

-- A window's length as shown: "plano" is also an id, kept as is in data.
local function short_of(w: model.Window): string
	return if w.short == "plano" then t("plan", "plano") else w.short
end

-- Set by view.body and view.dock from their opts: the strip only restyles.
local strip_now = false

local function root(layout: Layout, kids: { Node }): Node
	return el("div", { class = "ail-root ail-" .. layout .. (if strip_now then " ail-strip" else ""), key = "root" }, kids)
end

-- The focused tab's Claude account among `provider`'s, if it is there.
local function focus_account(provider: model.Provider, opts: Opts): model.Account?
	local f = opts.focus
	if provider.id ~= "anthropic" or type(f) ~= "table" or f.cause ~= nil then
		return nil
	end
	for _, account in provider.accounts do
		if (f.key ~= nil and account.key == f.key) or (f.email ~= nil and account.email == f.email) then
			return account
		end
	end
	return nil
end

-- The account a card puts in front: the one the user picked, else the one
-- the focused tab works with, else the most available (accounts come sorted
-- that way).
local function front(provider: model.Provider, opts: Opts): (model.Account?, boolean)
	local pick = if opts.featured then opts.featured[provider.id] else nil
	if pick then
		for _, account in provider.accounts do
			if account.key == pick then
				return account, true
			end
		end
	end
	return focus_account(provider, opts) or provider.accounts[1], false
end

-- The most used window of an account: what limits it next.
function view.tightest(account: model.Account): model.Window?
	local found: model.Window? = nil
	for _, family in account.families do
		for _, w in family.windows do
			if found == nil or w.used > (found :: model.Window).used then
				found = w
			end
		end
	end
	return found
end

-- "esgota em 3h" when the recent pace runs the window out before its reset.
local function eta_text(w: model.Window, now_ms: number): string?
	if w.eta == nil then
		return nil
	end
	return t("runs out in ", "esgota em ") .. model.until_text(w.eta :: number, now_ms)
end

local function window_title(label: string, w: model.Window, now_ms: number): string
	local title = label .. ": " .. w.text .. t(" used", " usado")
	if w.resets then
		title ..= t(" · resets in ", " · reseta em ") .. model.until_text(w.resets, now_ms)
	end
	local eta = eta_text(w, now_ms)
	if eta then
		title ..= t(" · at the pace of the last hours, ", " · no ritmo das últimas horas, ") .. eta
	end
	return title
end

-- The last day's hourly readings as a one-line chart.
local function spark(w: model.Window, level: string): Node?
	if w.spark == nil or #(w.spark :: { number }) < 2 then
		return nil
	end
	local series: { any } = {}
	for _, u in w.spark :: { number } do
		table.insert(series, { value = math.max(u, 0.001), title = pct(u) })
	end
	return ui.node("chart", { kind = "spark", token = ring_tone(level), series = series })
end

-- Every limit window of an account as a bar, one under another: 5h, 7d,
-- then each family's (Fable 7d).
local function limits_of(account: model.Account, opts: Opts): { Node }
	local rows: { Node } = {}
	for _, family in account.families do
		for _, w in family.windows do
			local label = short_of(w)
			if family.name ~= "" then
				label = family.name .. " " .. label
			end
			local note = if w.resets then "↻ " .. model.until_text(w.resets, opts.now_ms) else nil
			local eta = eta_text(w, opts.now_ms)
			local chart = if opts.layout == "dashboard" then spark(w, model.level(w.used, w.exhausted)) else nil
			table.insert(rows, bar_row(
				family.key .. ":" .. w.key,
				label,
				w.used,
				w.used,
				w.text,
				if eta then eta else note,
				window_title(label, w, opts.now_ms),
				if chart then el("div", { class = "ail-spark" }, { chart :: Node }) else nil
			))
		end
	end
	return { el("div", { class = "ail-rows", key = "rows", attrs = { ["data-density"] = opts.density or "auto" } }, rows) }
end

-- One line per extra account: name, its tightest window as a small ring.
-- Clicking it puts that account in front.
local function account_row(provider: model.Provider, account: model.Account, now_ms: number, redact: boolean): Node
	local w = view.tightest(account)
	local kids: { Node } = { el("span", { class = "ail-acct-name", text = who(account.email, redact) }) }
	if w then
		local level = model.level(w.used, account.blocked)
		table.insert(kids, ring(w.used, level, "md"))
		table.insert(kids, el("span", { class = "ail-acct-pct", text = pct(w.used) }))
		table.insert(kids, el("span", {
			class = "ail-acct-reset",
			text = if w.resets then model.until_text(w.resets, now_ms) else short_of(w),
		}))
	end
	return el("button", {
		class = "ail-acct",
		key = account.key,
		title = t("Put this account in front", "Mostrar esta conta em destaque"),
		actions = { click = "feature:" .. provider.id .. "|" .. account.key },
		attrs = { ["data-blocked"] = if account.blocked then "true" else "false" },
	}, kids)
end

-- The dashboard shows every account with its rings; the panel shows the
-- account in front with rings and the rest as rows.
-- Tern blocks get no drag events, so a card moves by these buttons; they
-- show while the card is hovered or one of them has focus.
local function move_buttons(provider: model.Provider, index: number, count: number): Node
	local function button(delta: number, glyph: string, title: string): Node
		return el("button", {
			class = "ail-move",
			key = "move" .. delta,
			text = glyph,
			title = title,
			disabled = (delta < 0 and index == 1) or (delta > 0 and index == count),
			actions = { click = "move:" .. provider.id .. "|" .. delta },
		})
	end
	return el("div", { class = "ail-moves" }, {
		button(-1, "↑", t("Move up", "Mover para cima")),
		button(1, "↓", t("Move down", "Mover para baixo")),
	})
end

local function provider_card(provider: model.Provider, opts: Opts, index: number, count: number): Node
	local main, pinned = front(provider, opts)
	if opts.layout == "dashboard" then
		main, pinned = provider.accounts[1], false
	end
	local level = model.level(provider.best, provider.blocked)
	local head_right: { Node } = {}
	if main and main.plan then
		table.insert(head_right, el("span", { class = "ail-plan", text = main.plan }))
	end
	if #provider.accounts > 1 then
		local free = 0
		for _, a in provider.accounts do
			if not a.blocked then
				free += 1
			end
		end
		-- A person icon, not the word "free": next to a plan pill that read as
		-- the Free tier, and a word crowded the provider's name.
		table.insert(head_right, el("span", {
			class = "ail-count",
			title = string.format(t("%d of %d accounts with limit left", "%d de %d contas com limite livre"), free, #provider.accounts),
		}, {
			ui.node("icon", { name = "user" }),
			el("span", { text = string.format("%d/%d", free, #provider.accounts) }),
		}))
	end
	if pinned then
		table.insert(head_right, el("button", {
			class = "ail-unpin",
			title = t("Back to the most available account", "Voltar para a conta mais livre"),
			actions = { click = "unfeature:" .. provider.id },
		}, { ui.node("icon", { name = "pin" }) }))
	end
	if count > 1 and opts.only == nil and (opts.layout == "panel" or opts.layout == "dashboard") then
		table.insert(head_right, move_buttons(provider, index, count))
	end
	local sub = if main then who(main.email, opts.redact) else ""
	if main and main == focus_account(provider, opts) and #provider.accounts > 1 then
		sub ..= t(" · this tab", " · esta aba")
	end
	local kids: { Node } = {
		el("div", { class = "ail-head" }, {
			el("span", { class = "ail-logo", attrs = { ["data-provider"] = provider.id } }),
			el("div", { class = "ail-title" }, {
				el("span", { class = "ail-name", text = provider.name }),
				el("span", { class = "ail-sub", text = sub }),
			}),
			el("div", { class = "ail-meta" }, head_right),
		}),
	}
	-- The focused tab's login cannot be read: say so on its card, not only in
	-- the list at the bottom, since the numbers below are another account's.
	local f = opts.focus
	if provider.id == "anthropic" and type(f) == "table" and type(f.cause) == "string" then
		table.insert(kids, el("div", { class = "ail-alert ail-focus-alert", key = "focus" }, {
			ui.node("icon", { name = "warn", tone = "warning" }),
			el("span", { class = "ail-alert-text", text = t("This tab: ", "Esta aba: ") .. f.cause }),
		}))
	end
	if opts.layout == "dashboard" then
		for i, account in provider.accounts do
			local block: { Node } = {}
			if i > 1 then
				table.insert(block, el("div", { class = "ail-acct-head" }, {
					el("span", { class = "ail-acct-name", text = who(account.email, opts.redact) }),
					el("span", { class = "ail-plan", text = account.plan or "", hidden = account.plan == nil }),
				}))
			end
			for _, node in limits_of(account, opts) do
				table.insert(block, node)
			end
			table.insert(kids, el("div", { class = "ail-acct-block", key = account.key }, block))
		end
	else
		if main then
			-- Keyed by account: putting another account in front mounts a new
			-- block, which eases in (ai-limits.css) instead of swapping at once.
			table.insert(kids, el("div", { class = "ail-front", key = "front:" .. main.key }, limits_of(main, opts)))
		end
		if #provider.accounts > 1 then
			local rows: { Node } = {}
			for _, account in provider.accounts do
				if account ~= main then
					table.insert(rows, account_row(provider, account, opts.now_ms, opts.redact))
				end
			end
			table.insert(kids, el("div", { class = "ail-accts" }, rows))
		end
	end
	return el("div", {
		class = "ail-card",
		key = provider.id,
		attrs = { ["data-level"] = level, ["data-provider"] = provider.id },
	}, kids)
end

local function alerts(snap: model.Snapshot, opts: Opts): Node?
	if #snap.disabled == 0 and #snap.idle == 0 then
		return nil
	end
	local rows: { Node } = {}
	for i, item in snap.disabled do
		table.insert(rows, el("div", { class = "ail-alert", key = "d" .. i }, {
			ui.node("icon", { name = "warn", tone = "warning" }),
			el("span", { class = "ail-alert-name", text = item.name }),
			el("span", { class = "ail-alert-text", text = item.cause }),
			el("span", { class = "ail-alert-who", text = if item.email then who(item.email, opts.redact) else "" }),
		}))
	end
	if #snap.idle > 0 then
		local names = {}
		for _, item in snap.idle do
			table.insert(names, item.name)
		end
		table.insert(rows, el("div", { class = "ail-alert ail-idle", key = "idle" }, {
			ui.node("icon", { name = "minus", tone = "muted" }),
			el("span", { class = "ail-alert-text", text = t("no usage data: ", "sem dados de uso: ") .. table.concat(names, ", ") }),
		}))
	end
	return el("div", { class = "ail-alerts", key = "alerts" }, rows)
end

-- Claude Code sessions: how full a context is, and how long its prompt
-- cache stays warm. A message after that sends the whole context again at
-- full price, which shows in the 5h limit.
local CACHE_WARN_MS = 5 * 60 * 1000

-- What is left of a session's cache: the share of its TTL (the bar), how
-- warm to draw it, the text and its tooltip line; nil before the first turn.
local function cache_of(s: any, now: number): (number?, number, string?, string?)
	local until_ms = tonumber(s.cache_until)
	if until_ms == nil then
		return nil, 0, nil, nil
	end
	local ttl = tonumber(s.ttl_ms) or 300000
	local ttl_text = if ttl == 3600000 then "1h" else "5m"
	local left = (until_ms :: number) - now
	if left <= 0 then
		return 0, 1, t("cold", "frio"), string.format(
			t("prompt cache (%s): cold since %s; the next message sends the whole context again", "cache do prompt (%s): frio desde %s; a próxima mensagem reenvia todo o contexto"),
			ttl_text,
			os.date("%H:%M", (until_ms :: number) // 1000)
		)
	end
	local share = math.clamp(left / ttl, 0, 1)
	local text = model.until_text(until_ms :: number, now)
	-- The last minutes read as hot whatever the TTL: that is when to act.
	local warmth = if left <= CACHE_WARN_MS then math.max(1 - share, 0.8) else 1 - share
	return share, warmth, text, string.format(t("prompt cache (%s): warm for %s more", "cache do prompt (%s): quente por mais %s"), ttl_text, text)
end

local function login_of(s: any, opts: Opts): string
	local login = tostring(s.login or "")
	if type(s.email) == "string" then
		return who(s.email, opts.redact) .. " (" .. login .. ")"
	end
	return login
end

-- The context and cache bars of one session, one under the other.
local function context_rows(s: any, opts: Opts): { Node }
	local rows: { Node } = {}
	local used = tonumber(s.used)
	if used then
		local tokens = tonumber(s.tokens)
		local limit = tonumber(s.limit)
		local amount = if tokens and limit
			then claude.tokens_text(tokens :: number) .. " / " .. claude.tokens_text(limit :: number)
			else nil
		local title = string.format(t("context: %s used", "contexto: %s usado"), pct(used :: number))
			.. (if amount then " (" .. amount .. ")" else "")
			.. (if type(s.model) == "string" then " · " .. s.model else "")
		table.insert(rows, bar_row("ctx", t("Context", "Contexto"), used :: number, used :: number, pct(used :: number), amount, title))
	end
	local share, warmth, text, title = cache_of(s, opts.now_ms)
	if share == nil and s.idle then
		-- No session yet: the bar stays empty so the block keeps its shape.
		share, warmth, text, title = 0, 0, "—", t("prompt cache: no Claude Code session yet", "cache do prompt: ainda nenhuma sessão do Claude Code")
	end
	if share then
		local ttl_note = if s.idle then nil elseif tonumber(s.ttl_ms) == 3600000 then "TTL 1h" else "TTL 5m"
		table.insert(rows, bar_row("cache", t("Cache", "Cache"), share :: number, warmth, text or "", ttl_note, title))
	end
	-- The session's tokens so far, in and out, one line split in two halves.
	-- Input counts everything sent: fresh tokens and the cache's writes and
	-- reads, which make up nearly all of it once the cache is warm.
	local sent, received = tonumber(s.sent), tonumber(s.received)
	if sent and received then
		local io_title = string.format(
			t("This session: %s tokens in (fresh %s, cache writes %s, cache reads %s), %s out", "Esta sessão: %s tokens de entrada (novos %s, gravações no cache %s, leituras do cache %s), %s de saída"),
			claude.tokens_text(sent :: number),
			claude.tokens_text(tonumber(s.fresh) or 0),
			claude.tokens_text(tonumber(s.cache_write) or 0),
			claude.tokens_text(tonumber(s.cache_read) or 0),
			claude.tokens_text(received :: number)
		)
		local function half(name: string, n: number): Node
			return el("div", { class = "ail-io-half" }, {
				el("span", { class = "ail-io-name", text = name }),
				el("span", { class = "ail-io-val", text = claude.tokens_text(n) }),
			})
		end
		table.insert(rows, el("div", { class = "ail-row ail-io", key = "io", title = io_title }, {
			half(t("Input", "Entrada"), sent :: number),
			half(t("Output", "Saída"), received :: number),
		}))
	end
	return rows
end

-- Another session, in one line: its name, context bar and cache time.
local function session_line(s: any, opts: Opts, logins: number): Node
	local used = tonumber(s.used) or 0
	local _, _, cache_text, cache_title = cache_of(s, opts.now_ms)
	local title: { string } = { tostring(s.name or "?") }
	if type(s.cwd) == "string" then
		table.insert(title, s.cwd)
	end
	table.insert(title, t("login: ", "login: ") .. login_of(s, opts))
	table.insert(title, string.format(t("context: %s used", "contexto: %s usado"), pct(used)))
	if cache_title then
		table.insert(title, cache_title :: string)
	end
	local kids: { Node } = { el("span", { class = "ail-sess-name", text = tostring(s.name or "?") }) }
	if logins > 1 then
		table.insert(kids, el("span", { class = "ail-sess-who", text = tostring(s.login or "") }))
	end
	table.insert(kids, bar(used, used, "sm"))
	table.insert(kids, el("span", { class = "ail-sess-pct", text = pct(used) }))
	table.insert(kids, el("span", { class = "ail-sess-cache", text = cache_text or "—" }))
	return el("div", {
		class = "ail-sess",
		key = "s:" .. tostring(s.key),
		title = table.concat(title, "\n"),
		attrs = { ["data-busy"] = if s.status == "busy" then "true" else "false" },
	}, kids)
end

-- The "Context" block: the focused tab's session as two bars (context, then
-- cache), and the other live sessions one line each under them.
local function context_card(list: { any }, opts: Opts): Node?
	local f = opts.focus
	local main: any = nil
	local others: { any } = {}
	local logins: { [string]: boolean } = {}
	local login_count = 0
	for _, s in list do
		if s.used == nil then
			continue
		end
		local login = tostring(s.login or "")
		if not logins[login] then
			logins[login] = true
			login_count += 1
		end
		if main == nil and type(f) == "table" and s.cwd == f.cwd then
			main = s
		else
			table.insert(others, s)
		end
	end
	local sub = if main
		then tostring(main.name or "") .. (if login_count > 1 then " · " .. tostring(main.login or "") else "")
		else t("no Claude Code session in this tab", "nenhuma sessão do Claude Code nesta aba")
	local kids: { Node } = {
		el("div", { class = "ail-head" }, {
			el("span", { class = "ail-logo", attrs = { ["data-provider"] = "anthropic" } }),
			el("div", { class = "ail-title" }, {
				el("span", { class = "ail-name", text = t("Context", "Contexto") }),
				el("span", { class = "ail-sub", text = sub, title = if main then main.cwd else nil }),
			}),
		}),
	}
	if main then
		table.insert(kids, el("div", { class = "ail-rows", key = "main:" .. tostring(main.key) }, context_rows(main, opts)))
	else
		-- No session in this tab (or none at all, before the first `claude`
		-- of the day): the same bars at zero, so the block does not come and go.
		-- No model to ask yet: 1M, the window of the current models.
		local idle = { idle = true, used = 0, tokens = 0, limit = 1000000, sent = 0, received = 0 }
		table.insert(kids, el("div", { class = "ail-rows", key = "main:idle" }, context_rows(idle, opts)))
	end
	-- The column keeps to a few; the tab shows them all.
	local room = if opts.layout == "dashboard" then #others
		elseif opts.strip then math.min(#others, 2)
		else math.min(#others, 3)
	if room > 0 then
		local lines: { Node } = {}
		for i = 1, room do
			table.insert(lines, session_line(others[i], opts, login_count))
		end
		table.insert(kids, el("div", { class = "ail-sess-rows", key = "others" }, lines))
	end
	return el("div", { class = "ail-card ail-ctx-card", key = "claude-context", attrs = { ["data-provider"] = "anthropic" } }, kids)
end

local function icon_button(icon: string, act: string, title: string): Node
	return el("button", { class = "ail-btn", title = title, actions = { click = act } }, {
		ui.node("icon", { name = icon }),
	})
end

-- One row per provider: logo, name, and the tightest window of its most
-- available account.
local function summary(snap: model.Snapshot, opts: Opts): Node
	local rows: { Node } = {}
	for _, provider in snap.providers do
		local main = front(provider, opts)
		local w = if main then view.tightest(main) else nil
		local level = model.level(if w then w.used else provider.best, provider.blocked)
		local reset = if w and w.resets then model.until_text(w.resets, opts.now_ms) else "—"
		if w and w.eta then
			reset = "!" .. model.until_text(w.eta :: number, opts.now_ms)
		end
		local title = if w then window_title(provider.name .. " · " .. short_of(w), w, opts.now_ms) else provider.name
		table.insert(rows, el("div", {
			class = "ail-sum",
			key = provider.id,
			title = title,
			attrs = { ["data-level"] = level, ["data-eta"] = if w and w.eta then "true" else "false" },
		}, {
			el("span", { class = "ail-logo", attrs = { ["data-provider"] = provider.id } }),
			el("span", { class = "ail-sum-name", text = provider.name }),
			el("span", { class = "ail-sum-win", text = if w then short_of(w) else "" }),
			ring(if w then w.used else 0, level, "sm"),
			el("span", { class = "ail-sum-pct", text = if w then pct(w.used) else "—" }),
			el("span", { class = "ail-sum-reset", text = reset }),
		}))
	end
	if #snap.disabled > 0 then
		table.insert(rows, el("div", { class = "ail-sum ail-sum-alert", key = "alerts" }, {
			ui.node("icon", { name = "warn", tone = "warning" }),
			el("span", { class = "ail-sum-name", text = #snap.disabled .. t(" login(s) with problems", " login(s) com problema") }),
		}))
	end
	return el("div", { class = "ail-summary-rows", key = "summary" }, rows)
end

local function updated_text(snap: model.Snapshot?, opts: Opts): Node
	if opts.loading then
		return ui.node("spinner", { style = "dots", label = "atualizando" })
	elseif opts.problem and snap then
		return el("span", { class = "ail-updated ail-warn", text = opts.problem :: string, title = opts.problem })
	elseif snap then
		local at = (snap :: model.Snapshot).at
		local text = t("updated at ", "atualizado às ") .. os.date("%H:%M", at // 1000)
		-- Two missed polls: say so instead of passing old numbers off as current.
		if opts.stale_ms and opts.now_ms - at > opts.stale_ms then
			return el("span", {
				class = "ail-updated ail-warn",
				text = text .. t(" (old)", " (antigo)"),
				title = t("The last reads failed; press r to try again.", "O omp não respondeu nas últimas consultas; pressione r para tentar de novo."),
			})
		end
		return el("span", { class = "ail-updated", text = text })
	end
	return el("span", { class = "ail-updated", text = "" })
end

local function actions(opts: Opts): Node
	return el("div", { class = "ail-actions" }, {
		icon_button(if opts.redact then "eye" else "eye-off", "redact", if opts.redact
			then t("Show e-mails (e)", "Mostrar e-mails (e)")
			else t("Hide e-mails (e)", "Ocultar e-mails (e)")),
		icon_button("redo", "refresh", t("Refresh now (r)", "Atualizar agora (r)")),
		icon_button("sliders", "configure", t("Settings (c)", "Configurar (c)")),
	})
end

local function filtered(snap: model.Snapshot, only: string?): model.Snapshot
	if only == nil then
		return snap
	end
	local providers: { model.Provider } = {}
	for _, p in snap.providers do
		if p.id == only then
			table.insert(providers, p)
		end
	end
	return { at = snap.at, providers = providers, disabled = snap.disabled, idle = snap.idle }
end

-- The cards (or the summary rows) for `snap`, or the loading/error state.
function view.body(snap: model.Snapshot?, opts: Opts): Node
	strip_now = opts.strip == true
	if snap == nil then
		if opts.problem then
			return root(opts.layout, {
				el("div", { class = "ail-empty", key = "error" }, {
					ui.node("icon", { name = "error", tone = "error" }),
					el("span", { class = "ail-empty-title", text = t("Could not read the limits", "Não consegui ler os limites") }),
					el("span", { class = "ail-empty-text", text = opts.problem :: string }),
					el("span", {
						class = "ail-empty-text",
						text = t("Check that omp is installed and logged in (omp login), or that a direct source is set up, then press r.", "Confira se o omp está instalado e logado (omp login), depois pressione r."),
					}),
				}),
			})
		end
		return root(opts.layout, {
			el("div", { class = "ail-empty", key = "loading" }, {
				ui.node("spinner", { style = "dots", label = t("Reading limits…", "Lendo limites do omp…") }),
			}),
		})
	end
	local s = filtered(snap :: model.Snapshot, opts.only)
	if opts.layout == "summary" then
		return root("summary", { summary(s, opts) })
	end
	local kids: { Node } = {}
	if opts.layout == "dashboard" then
		table.insert(kids, el("div", { class = "ail-dash-head", key = "head" }, {
			el("div", { class = "ail-title" }, {
				el("span", { class = "ail-dash-title", text = t("AI Limits", "Limites de IA") }),
				updated_text(s, opts),
			}),
			actions(opts),
		}))
	end
	local cards: { Node } = {}
	for i, provider in s.providers do
		table.insert(cards, provider_card(provider, opts, i, #s.providers))
	end
	if #cards == 0 then
		table.insert(cards, el("div", {
			class = "ail-empty",
			key = "none",
			text = opts.empty or t("No logged-in account has limits to show.", "Nenhuma conta logada no omp tem limites para mostrar."),
		}))
	end
	-- The context block comes first: it is about the tab in front.
	local sessions = opts.sessions
	if sessions and opts.only == nil and (opts.layout == "panel" or opts.layout == "dashboard") then
		local card = context_card(sessions, opts)
		if card then
			table.insert(cards, 1, card :: Node)
		end
	end
	table.insert(kids, el("div", { class = "ail-grid", key = "grid" }, cards))
	local extra = if opts.only then nil else alerts(s, opts)
	if extra then
		table.insert(kids, extra)
	end
	if opts.note then
		table.insert(kids, el("span", { class = "ail-note", key = "note", text = opts.note }))
	end
	return root(opts.layout, kids)
end

-- The panel's bottom bar: when the data is from, and the actions.
function view.dock(snap: model.Snapshot?, opts: Opts): Node
	strip_now = opts.strip == true
	return root(opts.layout, {
		el("div", { class = "ail-dock" }, { updated_text(snap, opts), actions(opts) }),
	})
end

-- A block's regions: the region roots are containers, as Tern requires.
function view.block(snap: model.Snapshot?, opts: Opts): BlockView
	local main = ui.col({ view.body(snap, opts) })
	-- The strip keeps its few rows for the bars.
	if opts.layout == "dashboard" or opts.strip or (opts.glance and snap ~= nil) then
		return { main = main }
	end
	return { main = main, dock = ui.col({ view.dock(snap, opts) }) }
end

return view
