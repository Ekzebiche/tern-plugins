--!strict
-- Claude Code read straight from its own files, for every login at once: what
-- the usage API's answer means as an omp-style report, which config directory
-- an `.envrc` picks, and how full a live session's context is and when its
-- prompt cache goes cold. Pure: claude_src.luau reads the files and passes
-- decoded tables in, so tests/run.sh runs these without Tern.

local claude = {}

local H5 = 18000000
local WEEK = 604800000
local FIVE_MIN = 5 * 60 * 1000
local HOUR = 60 * 60 * 1000
-- Claude Code's own fallback when its model catalog names no window.
local DEFAULT_CONTEXT = 200000

-- Epoch ms of an ISO 8601 time ("2026-12-15T10:10:09.749Z",
-- "2026-12-15T11:00:00.347510+00:00"); nil when it does not parse. os.time
-- reads a date as local time, so the days are counted here instead.
function claude.iso_ms(s: any): number?
	if type(s) ~= "string" then
		return nil
	end
	local y, mo, d, h, mi, sec, rest = string.match(s, "^(%d%d%d%d)%-(%d%d)%-(%d%d)[T ](%d%d):(%d%d):(%d%d)(.*)$")
	if y == nil then
		return nil
	end
	local frac = 0
	local digits = string.match(rest :: string, "^%.(%d+)")
	if digits then
		frac = tonumber("0." .. digits) :: number
		rest = string.sub(rest :: string, #digits + 2)
	end
	local offset = 0
	if rest ~= "Z" and rest ~= "" then
		local sign, oh, om = string.match(rest :: string, "^([+-])(%d%d):?(%d%d)$")
		if sign == nil then
			return nil
		end
		offset = ((tonumber(oh) :: number) * 60 + (tonumber(om) :: number)) * 60 * (if sign == "-" then -1 else 1)
	end
	-- Days since 1970-01-01 of a civil date (H. Hinnant's days_from_civil).
	local year = tonumber(y) :: number
	local month = tonumber(mo) :: number
	local day = tonumber(d) :: number
	if month <= 2 then
		year -= 1
	end
	local era = year // 400
	local yoe = year - era * 400
	local mp = (month + 9) % 12
	local doy = (153 * mp + 2) // 5 + day - 1
	local doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
	local days = era * 146097 + doe - 719468
	local seconds = days * 86400 + (tonumber(h) :: number) * 3600 + (tonumber(mi) :: number) * 60 + (tonumber(sec) :: number) - offset
	return math.floor((seconds + frac) * 1000)
end

-- The folder name Claude Code keeps a working directory's transcripts under:
-- every character but a letter or digit becomes "-".
function claude.slug(path: string): string
	return (string.gsub(path, "[^%w]", "-"))
end

-- "work" for ~/.claude-work, "default" for ~/.claude: how a session names
-- its login when there is no e-mail to show.
function claude.dir_label(dir: string): string
	local base = string.match(dir, "([^/\\]+)[/\\]*$") or dir
	local rest = string.match(base, "^%.?claude[-_.](.+)$")
	if rest then
		return rest
	end
	if base == ".claude" or base == "claude" then
		return "default"
	end
	return base
end

local function unquote(value: string): string
	local q = string.sub(value, 1, 1)
	if q == '"' or q == "'" then
		local inner = string.match(value, "^" .. q .. "(.-)" .. q)
		return inner or string.sub(value, 2)
	end
	-- An unquoted value ends at a comment.
	return (string.gsub(value, "%s+#.*$", ""))
end

-- The CLAUDE_CONFIG_DIR a direnv `.envrc` sets (the last assignment wins),
-- with $HOME, ${HOME}, ~, $PWD and ${PWD} expanded; a relative path is taken
-- from `base`, the folder of the file. nil when it sets none, or one that
-- needs a shell to work out.
function claude.envrc_dir(text: string, home: string, base: string): string?
	local found: string? = nil
	for line in string.gmatch(text, "[^\r\n]+") do
		local value = string.match(line, "^%s*export%s+CLAUDE_CONFIG_DIR%s*=%s*(.-)%s*$")
			or string.match(line, "^%s*CLAUDE_CONFIG_DIR%s*=%s*(.-)%s*$")
		if value then
			found = unquote(value)
		end
	end
	if found == nil or found == "" then
		return nil
	end
	local dir = found :: string
	dir = string.gsub(dir, "%${HOME}", function()
		return home
	end)
	dir = string.gsub(dir, "%$HOME", function()
		return home
	end)
	dir = string.gsub(dir, "%${PWD}", function()
		return base
	end)
	dir = string.gsub(dir, "%$PWD", function()
		return base
	end)
	if string.sub(dir, 1, 2) == "~/" or dir == "~" then
		dir = home .. string.sub(dir, 2)
	end
	if string.find(dir, "$", 1, true) or string.find(dir, "`", 1, true) then
		return nil
	end
	if string.sub(dir, 1, 1) ~= "/" and not string.match(dir, "^%a:[/\\]") then
		dir = base .. "/" .. dir
	end
	dir = string.gsub(dir, "/%./", "/")
	dir = string.gsub(dir, "[/\\]+$", "")
	return dir
end

export type Login = {
	state: string, -- "ok", "none", "expired", "signed_out"
	reason: string?, -- why a login ended ("time_limit"), as Claude Code wrote it
	token: string?,
	plan: string?,
	account: string?,
}

-- What `.credentials.json` holds. The token is only read: Claude Code renews
-- it, and a refresh from here would rotate the refresh token under it.
function claude.login(creds: any, now_ms: number): Login
	local o = if type(creds) == "table" then creds.claudeAiOauth else nil
	if type(o) ~= "table" then
		return { state = "none" }
	end
	local plan = if type(o.subscriptionType) == "string" then o.subscriptionType else nil
	local account = if type(o.accountUuid) == "string" then o.accountUuid else nil
	local ended = type(o.loginEnded) == "string" or o.loginEnded == true
	local token = o.accessToken
	if ended or type(token) ~= "string" or token == "" then
		return {
			state = if ended then "signed_out" else "none",
			reason = if type(o.loginEnded) == "string" then o.loginEnded else nil,
			plan = plan,
			account = account,
		}
	end
	local expires = tonumber(o.expiresAt)
	if expires and expires > 0 and expires < now_ms + 60000 then
		return { state = "expired", plan = plan, account = account }
	end
	return { state = "ok", token = token, plan = plan, account = account }
end

export type Profile = { email: string?, account: string?, org: string? }

-- The account behind a config directory, from its `.claude.json`.
function claude.profile(doc: any): Profile
	local a = if type(doc) == "table" then doc.oauthAccount else nil
	if type(a) ~= "table" then
		return {}
	end
	return {
		email = if type(a.emailAddress) == "string" then a.emailAddress else nil,
		account = if type(a.accountUuid) == "string" then a.accountUuid else nil,
		org = if type(a.organizationName) == "string" then a.organizationName else nil,
	}
end

local function limit_of(kind: string, label: string, duration: number, percent: number, resets: any, index: number): any
	local used = math.clamp(percent / 100, 0, 1)
	return {
		id = "anthropic:" .. kind .. ":" .. tostring(index),
		label = label,
		window = { id = kind, durationMs = duration, resetsAt = claude.iso_ms(resets) },
		amount = { usedFraction = used, unit = "percent" },
		status = if percent >= 100 then "exhausted" else nil,
	}
end

-- The name a scoped weekly limit is for ("Fable", "Opus").
local function scope_name(scope: any): string
	if type(scope) == "table" then
		for _, key in { "model", "surface" } do
			local s = scope[key]
			if type(s) == "table" and type(s.display_name) == "string" and s.display_name ~= "" then
				return s.display_name
			end
		end
	end
	return "Scoped"
end

-- `GET https://api.anthropic.com/api/oauth/usage` as one omp-style report
-- (labels end in omp's window words, so model.luau groups them into families
-- the way it does omp's). nil when the answer has no limit in it.
function claude.report(u: any, meta: { email: string?, account: string?, plan: string? }): any?
	if type(u) ~= "table" then
		return nil
	end
	local limits: { any } = {}
	-- The current answer lists every limit under `limits`; older ones only
	-- had the fixed windows below.
	if type(u.limits) == "table" then
		for _, l in u.limits do
			if type(l) ~= "table" then
				continue
			end
			local percent = tonumber(l.percent_precise) or tonumber(l.percent)
			if percent == nil then
				continue
			end
			local kind = tostring(l.kind)
			if kind == "session" then
				table.insert(limits, limit_of(kind, "5 Hour", H5, percent :: number, l.resets_at, #limits + 1))
			elseif kind == "weekly_all" then
				table.insert(limits, limit_of(kind, "Weekly", WEEK, percent :: number, l.resets_at, #limits + 1))
			elseif kind == "weekly_scoped" then
				table.insert(limits, limit_of(kind, scope_name(l.scope) .. " Weekly", WEEK, percent :: number, l.resets_at, #limits + 1))
			end
		end
	end
	if #limits == 0 then
		for _, w in { { "five_hour", "5 Hour", H5 }, { "seven_day", "Weekly", WEEK }, { "seven_day_sonnet", "Sonnet Weekly", WEEK }, { "seven_day_opus", "Opus Weekly", WEEK } } do
			local win = u[w[1]]
			local percent = if type(win) == "table" then tonumber(win.utilization) else nil
			if percent ~= nil then
				table.insert(limits, limit_of(w[1] :: string, w[2] :: string, w[3] :: number, percent :: number, win.resets_at, #limits + 1))
			end
		end
	end
	if #limits == 0 then
		return nil
	end
	return {
		provider = "anthropic",
		metadata = { email = meta.email, accountId = meta.account, planType = meta.plan },
		limits = limits,
	}
end

-- A model's context window from Claude Code's cached model catalog
-- (`<dir>/cache/model-catalog/*.json`); 200k when it is not listed.
function claude.context_limit(catalog: any, model: string?): number
	if model == nil then
		return DEFAULT_CONTEXT
	end
	if string.find(model :: string, "[1m]", 1, true) then
		return 1000000
	end
	local root = if type(catalog) == "table" then catalog.catalog else nil
	local config = if type(root) == "table" then root.config else nil
	local models = if type(config) == "table" then config.models else nil
	if type(models) ~= "table" then
		return DEFAULT_CONTEXT
	end
	local best: number? = nil
	for _, m in models do
		if type(m) == "table" and type(m.id) == "string" and type(m.runtime) == "table" then
			local id = m.id :: string
			local size = tonumber(m.runtime.max_input_tokens)
			-- An exact id wins; a dated id ("claude-haiku-4-5-20251001") also
			-- answers for its undated alias.
			if id == model and size then
				return size :: number
			elseif best == nil and size and string.sub(id, 1, #(model :: string)) == model then
				best = size
			end
		end
	end
	return best or DEFAULT_CONTEXT
end

-- Field 22 of /proc/<pid>/stat, the start time Claude Code saves as
-- `procStart`: a pid the system handed to another program starts at another
-- time. The name in field 2 may hold spaces and parentheses, so the fields
-- are counted after the last ")".
function claude.proc_start(stat: string): string?
	local after = string.match(stat, "^.*%)%s+(.*)$")
	if after == nil then
		return nil
	end
	local i = 2
	for field in string.gmatch(after :: string, "%S+") do
		i += 1
		if i == 22 then
			return field
		end
	end
	return nil
end

export type Turn = {
	model: string?,
	tokens: number, -- what the last request sent: the context in use
	at: number, -- epoch ms of that answer
	cache_from: number, -- epoch ms a request last wrote or read the prompt cache
	ttl_ms: number, -- how long the cache lives after that (5 min or 1 h)
}

local function ttl_of(usage: any): number?
	local c = if type(usage) == "table" then usage.cache_creation else nil
	if type(c) ~= "table" then
		return nil
	end
	if (tonumber(c.ephemeral_1h_input_tokens) or 0) > 0 then
		return HOUR
	elseif (tonumber(c.ephemeral_5m_input_tokens) or 0) > 0 then
		return FIVE_MIN
	end
	return nil
end

-- A main-thread request: subagents and side queries cache other prompts.
local function main_request(e: any): boolean
	if e.type ~= "api-request" then
		return false
	end
	local source = e.querySource
	return source == nil or (type(source) == "string" and string.find(source, "main_thread", 1, true) ~= nil)
end

-- The session's last turn from its transcript's entries, newest first (only
-- `assistant` and `api-request` lines matter). The cache lives `ttl_ms` from
-- the last request that read or wrote it; the TTL is the one the latest cache
-- write used, since a read keeps the TTL the prefix was written with.
function claude.last_turn(entries: { any }): Turn?
	local turn: Turn? = nil
	local request_at: number? = nil
	local ttl: number? = nil
	for _, e in entries do
		if type(e) ~= "table" then
			continue
		end
		if request_at == nil and main_request(e) then
			request_at = claude.iso_ms(e.timestamp)
		end
		local msg = e.message
		if e.type ~= "assistant" or e.isSidechain == true or type(msg) ~= "table" or type(msg.usage) ~= "table" then
			continue
		end
		-- Claude Code writes answers no request made (an interrupted turn, an
		-- API error) as model "<synthetic>" with zero usage.
		if msg.model == "<synthetic>" then
			continue
		end
		local u = msg.usage
		if turn == nil then
			local at = claude.iso_ms(e.timestamp)
			if at == nil then
				continue
			end
			turn = {
				model = if type(msg.model) == "string" then msg.model else nil,
				tokens = (tonumber(u.input_tokens) or 0) + (tonumber(u.cache_creation_input_tokens) or 0)
					+ (tonumber(u.cache_read_input_tokens) or 0),
				at = at :: number,
				cache_from = at :: number,
				ttl_ms = FIVE_MIN,
			}
		end
		if ttl == nil then
			ttl = ttl_of(u)
		end
		if ttl and request_at then
			break
		end
	end
	if turn == nil then
		return nil
	end
	local t = turn :: Turn
	t.ttl_ms = ttl or FIVE_MIN
	-- The cache's clock restarts when a request reaches it, not when the
	-- answer ends, which can be minutes later; a request still waiting for
	-- its answer has read it too. Older Claude Code versions log no requests,
	-- and a request from long before the answer belongs to another turn.
	if request_at and (request_at > t.at or t.at - request_at < 10 * 60 * 1000) then
		t.cache_from = request_at :: number
	end
	return t
end

-- "195k", "1.2M": a token count in a narrow column.
function claude.tokens_text(n: number): string
	if n >= 1000000 then
		local m = n / 1000000
		return (if m >= 10 or m == math.floor(m) then string.format("%dM", math.floor(m)) else string.format("%.1fM", m))
	elseif n >= 1000 then
		return string.format("%dk", math.floor(n / 1000 + 0.5))
	end
	return tostring(math.floor(n))
end

-- Session totals: the tokens every request of the main conversation sent
-- and got back. Claude Code writes one transcript line per content block,
-- each with its message's usage so far, so a message counts once, by id,
-- with its last line's numbers.

export type Totals = {
	by_id: { [string]: { number } },
	input: number, -- fresh input tokens
	output: number,
	cache_write: number,
	cache_read: number,
}

function claude.totals(): Totals
	return { by_id = {}, input = 0, output = 0, cache_write = 0, cache_read = 0 }
end

function claude.add_usage(acc: Totals, id: string, input: number, output: number, cache_write: number, cache_read: number)
	local old = acc.by_id[id]
	if old then
		acc.input -= old[1]
		acc.output -= old[2]
		acc.cache_write -= old[3]
		acc.cache_read -= old[4]
	end
	acc.by_id[id] = { input, output, cache_write, cache_read }
	acc.input += input
	acc.output += output
	acc.cache_write += cache_write
	acc.cache_read += cache_read
end

local function field(usage: string, key: string): number
	local digits = string.match(usage, '"' .. key .. '":(%d+)')
	return if digits then tonumber(digits) or 0 else 0
end

-- One transcript line: an answer of the main conversation adds its usage.
-- Keys are matched with their quotes, so the same words inside a message's
-- text (escaped there) do not count.
function claude.usage_line(acc: Totals, line: string)
	if not string.find(line, '"type":"assistant"', 1, true) or string.find(line, '"isSidechain":true', 1, true) then
		return
	end
	local at = string.find(line, '"usage":{', 1, true)
	local id = string.match(line, '"id":"(msg_[%w_]+)"')
	if at == nil or id == nil then
		return
	end
	local usage = string.sub(line, at :: number)
	claude.add_usage(acc, id :: string, field(usage, "input_tokens"), field(usage, "output_tokens"), field(usage, "cache_creation_input_tokens"), field(usage, "cache_read_input_tokens"))
end

-- New transcript bytes: every whole line is counted; returns how many bytes
-- that took, so a line still being written is read again with the rest.
function claude.usage_text(acc: Totals, text: string): number
	local last = 0
	local pos = 1
	while true do
		local nl = string.find(text, "\n", pos, true)
		if nl == nil then
			break
		end
		claude.usage_line(acc, string.sub(text, pos, nl - 1))
		last = nl
		pos = nl + 1
	end
	return last
end

-- What claude_src.luau's awk pass prints, one answer a line:
-- "<id> <input> <output> <cache write> <cache read>", then "# <bytes>".
function claude.usage_records(acc: Totals, text: string): number?
	local bytes: number? = nil
	for line in string.gmatch(text, "[^\n]+") do
		local n = string.match(line, "^# (%d+)$")
		if n then
			bytes = tonumber(n)
		else
			local id, i, o, w, r = string.match(line, "^(msg_[%w_]+) (%d+) (%d+) (%d+) (%d+)$")
			if id then
				claude.add_usage(acc, id, tonumber(i) :: number, tonumber(o) :: number, tonumber(w) :: number, tonumber(r) :: number)
			end
		end
	end
	return bytes
end

-- Claude Code's status line input (`rate_limits`: `five_hour` and
-- `seven_day`, each `used_percentage` and `resets_at` in epoch seconds)
-- laid over the usage API's answer `u` (nil when there is none): the status
-- line knows those two windows from every response, the API also knows the
-- model-scoped ones (Fable). Returns what claude.report reads.
function claude.merge_live(u: any, rate_limits: any): any
	if type(rate_limits) ~= "table" then
		return u
	end
	local function live(key: string): (number?, string?)
		local w = rate_limits[key]
		if type(w) ~= "table" then
			return nil, nil
		end
		local percent = tonumber(w.used_percentage)
		local resets = tonumber(w.resets_at)
		return percent, if resets then os.date("!%Y-%m-%dT%H:%M:%SZ", math.floor(resets :: number)) :: string else nil
	end
	local h5, h5_resets = live("five_hour")
	local week, week_resets = live("seven_day")
	if h5 == nil and week == nil then
		return u
	end
	local out: { [string]: any } = {}
	if type(u) == "table" then
		for k, v in u do
			out[k] = v
		end
	end
	if type(out.limits) == "table" then
		local limits: { any } = {}
		local seen: { [string]: boolean } = {}
		for _, l in out.limits do
			local copy = l
			if type(l) == "table" and (l.kind == "session" or l.kind == "weekly_all") then
				local percent, resets = if l.kind == "session" then h5 else week, if l.kind == "session" then h5_resets else week_resets
				if percent then
					copy = {}
					for k, v in l do
						copy[k] = v
					end
					copy.percent = percent
					copy.percent_precise = nil
					copy.resets_at = resets or l.resets_at
					seen[l.kind] = true
				end
			end
			table.insert(limits, copy)
		end
		if h5 and not seen.session then
			table.insert(limits, 1, { kind = "session", percent = h5, resets_at = h5_resets })
		end
		if week and not seen.weekly_all then
			table.insert(limits, { kind = "weekly_all", percent = week, resets_at = week_resets })
		end
		out.limits = limits
	else
		if h5 then
			out.five_hour = { utilization = h5, resets_at = h5_resets }
		end
		if week then
			out.seven_day = { utilization = week, resets_at = week_resets }
		end
	end
	return out
end

return claude
