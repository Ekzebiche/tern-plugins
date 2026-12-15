--!strict
-- AI Limits, host half: Claude Code read from its own config directories,
-- every login at once. One directory is one login, and CLAUDE_CONFIG_DIR
-- (often set per folder by a direnv `.envrc`) picks the one a `claude`
-- started there uses. For each directory this reads the usage Claude Code's
-- `/usage` shows, with the token its `.credentials.json` holds, and the
-- sessions running from it (`sessions/<pid>.json`), with the end of each one's
-- transcript: how full its context is and how long its prompt cache lasts.
-- The parsing is in claude.luau.

local PT = tern.kv.get("lang") == "pt"
local function t(en: string, pt: string): string
	return if PT then pt else en
end

local claude = require("./claude")

local M = {}

local USAGE_URL = "https://api.anthropic.com/api/oauth/usage"
local USAGE_TIMEOUT_MS = 15 * 1000
-- The usage endpoint is rate limited per account, and Claude Code polls it
-- too: one request per account at most this often, across reloads.
-- One request per account at most this often; the usage endpoint is rate
-- limited per account, and Claude Code asks it too.
local MIN_GAP_MS = 60 * 1000
-- A request whose answer a reload lost may go out again after this.
local PENDING_MS = 60 * 1000
-- While the status line reports (one newer than this), the API is asked
-- only this often, for the model windows the status line lacks.
local LIVE_FRESH_MS = 3 * 60 * 1000
local SCOPED_EVERY_MS = 5 * 60 * 1000
-- A login no local session is working with is asked at most this often
-- (its limits move only with use elsewhere, claude.ai say).
local IDLE_LOGIN_EVERY_MS = 5 * 60 * 1000
-- After a 429 (or 5xx, or no connection) without a Retry-After, wait this
-- long, doubling with each failure in a row.
local BACKOFF_MS = 2 * 60 * 1000
local BACKOFF_MAX_MS = 60 * 60 * 1000
-- Panes come and go, and with them the `.envrc` files that name directories.
local DIRS_EVERY_MS = 60 * 1000
-- The last turns of a transcript fit in far less; a single answer with a big
-- tool result can still be hundreds of KiB.
local TAIL_BYTES = 1024 * 1024
local TAIL_TIMEOUT_MS = 10 * 1000
local MAX_ENTRIES = 60
-- A busy session's transcript is read again this often; an idle one only
-- when its sessions file changes (Claude Code rewrites it as the state flips).
local BUSY_EVERY_MS = 20 * 1000
local CATALOG_EVERY_MS = 10 * 60 * 1000
-- Session totals: a transcript is read whole once (by awk, it can be tens of
-- MiB), then only the bytes added since. Past this many new bytes, it is read
-- whole again.
local GROWTH_MAX_BYTES = 8 * 1024 * 1024
local TOTALS_TIMEOUT_MS = 30 * 1000
-- Prints "<id> <input> <output> <cache write> <cache read>" per answer of the
-- main conversation, then "# <bytes read>"; claude.usage_records reads it.
-- Run with LC_ALL=C, so length() counts bytes.
local USAGE_AWK = [[
index($0, "\"type\":\"assistant\"") && !index($0, "\"isSidechain\":true") {
	u = index($0, "\"usage\":{")
	if (u && match($0, /"id":"msg_[A-Za-z0-9_]+"/)) {
		id = substr($0, RSTART + 6, RLENGTH - 7)
		s = substr($0, u)
		print id, num(s, "\"input_tokens\":"), num(s, "\"output_tokens\":"), num(s, "\"cache_creation_input_tokens\":"), num(s, "\"cache_read_input_tokens\":")
	}
}
{ bytes += length($0) + 1 }
END { print "# " bytes + 0 }
function num(s, key,   i, rest) {
	i = index(s, key)
	if (!i) return 0
	rest = substr(s, i + length(key))
	if (match(rest, /^[0-9]+/)) return substr(rest, 1, RLENGTH)
	return 0
}
]]
local MAX_SESSIONS = 12
local DAY_MS = 24 * 60 * 60 * 1000

local function home(): string?
	return tern.getenv("HOME") or tern.getenv("USERPROFILE")
end

local function read(path: string, max_bytes: number?): string?
	local ok, text = pcall(tern.fs.read, path, max_bytes)
	return if ok then text else nil
end

local function read_json(path: string, max_bytes: number): any
	local text = read(path, max_bytes)
	if text == nil then
		return nil
	end
	local ok, doc = pcall(tern.json.decode, text)
	return if ok then doc else nil
end

local function exists(path: string): boolean
	local ok, yes = pcall(tern.fs.exists, path)
	return ok and yes == true
end

local function list(path: string): { string }
	local ok, names = pcall(tern.fs.list, path)
	return if ok then names else {}
end

local function basename(path: string): string
	return string.match(path, "([^/\\]+)[/\\]*$") or path
end

-- Directories.

local dirs_cache: { string } = {}
local dirs_at = -math.huge

local function add_dir(out: { string }, seen: { [string]: boolean }, dir: string)
	dir = string.gsub(dir, "[/\\]+$", "")
	if dir ~= "" and not seen[dir] and exists(dir) then
		seen[dir] = true
		table.insert(out, dir)
	end
end

-- CLAUDE_CONFIG_DIR from the `.envrc` files in the folders panes run in and
-- their parents: what direnv sets for a `claude` started there. The daemon's
-- own environment never has it, since direnv only changes the shell's.
local function envrc_dirs(out: { string }, seen: { [string]: boolean }, h: string)
	local ok, panes = pcall(tern.pane.list)
	if not ok then
		return
	end
	local checked: { [string]: boolean } = {}
	for _, p in panes do
		local dir = p.cwd
		while type(dir) == "string" and dir ~= "" and not checked[dir] do
			checked[dir] = true
			local path = dir .. "/.envrc"
			if exists(path) then
				local text = read(path, 64 * 1024)
				local found = if text then claude.envrc_dir(text, h, dir) else nil
				if found then
					add_dir(out, seen, found)
				end
			end
			dir = string.match(dir, "^(.*)/[^/]*$")
		end
	end
end

-- Every config directory with a login or sessions: the daemon's
-- CLAUDE_CONFIG_DIR, `~/.claude` and every `~/.claude-*`, the ones `.envrc`
-- files name, and kv `claude_dirs` (a list of paths) for any other place.
function M.dirs(): { string }
	if tern.now() - dirs_at < DIRS_EVERY_MS then
		return dirs_cache
	end
	dirs_at = tern.now()
	local out: { string } = {}
	local seen: { [string]: boolean } = {}
	local env = tern.getenv("CLAUDE_CONFIG_DIR")
	if env and env ~= "" then
		add_dir(out, seen, env)
	end
	local h = home()
	if h then
		for _, name in list(h) do
			if (name == ".claude" or string.match(name, "^%.claude[-_.]")) and not string.find(name, ".json", 1, true) then
				local dir = h .. "/" .. name
				if exists(dir .. "/.credentials.json") or exists(dir .. "/sessions") then
					add_dir(out, seen, dir)
				end
			end
		end
		envrc_dirs(out, seen, h)
	end
	local extra = tern.kv.get("claude_dirs")
	if type(extra) == "table" then
		for _, dir in extra do
			if type(dir) == "string" then
				add_dir(out, seen, dir)
			end
		end
	end
	dirs_cache = out
	return out
end

-- Usage.

-- Directory → its login's e-mail, for the session rows.
local emails: { [string]: string } = {}
-- Directory → its login: the account, and what is wrong with it if anything.
type LoginInfo = { account: string?, email: string?, cause: string? }
local logins: { [string]: LoginInfo } = {}

-- Claude Code keeps `.claude.json` in CLAUDE_CONFIG_DIR, or next to
-- `~/.claude` when that is unset.
local function profile_of(dir: string, h: string?): claude.Profile
	local path = dir .. "/.claude.json"
	if h and dir == h .. "/.claude" and not exists(path) then
		path = h .. "/.claude.json"
	end
	return claude.profile(read_json(path, 32 * 1024 * 1024))
end

local function problem(email: string?, cause: string): any
	return { reports = {}, disabledCredentials = { { provider = "anthropic", email = email, cause = cause } } }
end

-- Per directory: the API's last answer (`body`, as it came) and what it was
-- read with, when, when the next request may go out and how many failed in
-- a row. Kept in kv `claude_usage` (format 2) so a reload neither asks again
-- nor forgets the numbers; it holds usage, plan and e-mail, never a token.
type Usage = { at: number?, body: any, meta: any, next: number, fails: number }
local usage: { [string]: Usage } = {}
do
	local ok, stored = pcall(tern.kv.get, "claude_usage")
	if ok and type(stored) == "table" and stored.v == 2 and type(stored.dirs) == "table" then
		for dir, u in stored.dirs do
			if type(dir) == "string" and type(u) == "table" then
				usage[dir] = { at = tonumber(u.at), body = u.body, meta = u.meta, next = tonumber(u.next) or 0, fails = tonumber(u.fails) or 0 }
			end
		end
	end
end

local function save_usage()
	pcall(tern.kv.set, "claude_usage", { v = 2, dirs = usage })
end

-- How long to wait after a failed request: the server's Retry-After (in
-- seconds) when it gives one, else the backoff.
local function retry_ms(result: any, fails: number): number
	local header = if type(result.headers) == "table" then result.headers["retry-after"] else nil
	local seconds = tonumber(header)
	if seconds then
		return math.clamp((seconds :: number) * 1000, MIN_GAP_MS, BACKOFF_MAX_MS)
	end
	return math.min(BACKOFF_MS * 2 ^ math.max(fails - 1, 0), BACKOFF_MAX_MS)
end

-- What Claude Code's status line last passed in a directory
-- (`tern-statusline.json`, written by statusline-tern.sh there): the 5-hour
-- and weekly windows as of the latest response, with no request of ours,
-- and the prompt cache of the session that drew it.
type Live = { at: number, rate_limits: any, session: string?, cache_until: number?, ttl_ms: number? }
local live: { [string]: Live } = {}

local function read_live(dir: string): boolean
	local doc = read_json(dir .. "/tern-statusline.json", 256 * 1024)
	local at = if type(doc) == "table" then tonumber(doc.at) else nil
	local status = if type(doc) == "table" then doc.status else nil
	if at == nil or type(status) ~= "table" then
		return false
	end
	local at_ms = (at :: number) * 1000
	local old = live[dir]
	if old and old.at == at_ms then
		return false
	end
	local cache = status.prompt_cache
	local expires = if type(cache) == "table" then tonumber(cache.expires_at) else nil
	live[dir] = {
		at = at_ms,
		rate_limits = status.rate_limits,
		session = if type(status.session_id) == "string" then status.session_id else nil,
		cache_until = if expires then (expires :: number) * 1000 else nil,
		ttl_ms = if type(cache) == "table" then (if cache.ttl == "1h" then 3600000 elseif cache.ttl == "5m" then 300000 else nil) else nil,
	}
	return true
end

-- Directories with a busy session, filled in by the session scan below.
local busy_now: { [string]: boolean } = {}
local function busy_dirs(): { [string]: boolean }
	return busy_now
end

-- Where documents go: fetch's `done`, kept so a status line update can show
-- without a request.
local sink: ((string, any) -> ())? = nil
-- Directories this round shows (one per account).
local shown: { [string]: boolean } = {}

local function report_doc(report: any): any
	return { reports = { report }, disabledCredentials = {} }
end

-- A directory's document: the API's answer with the status line's newer
-- windows laid over it, or the status line alone before any answer.
local function compose(dir: string): any?
	local u = usage[dir]
	local l = live[dir]
	local body = if u then u.body else nil
	if l and (u == nil or u.at == nil or l.at > (u.at :: number)) then
		body = claude.merge_live(body, l.rate_limits)
	end
	local meta = if u and u.meta then u.meta else nil
	if meta == nil then
		local info = logins[dir]
		meta = { email = if info then info.email else nil, account = if info then info.account else nil }
	end
	local report = claude.report(body, meta)
	return if report then report_doc(report) else nil
end

-- Reads the usage of every directory's login. `done(name, doc)` gets one
-- omp-style document per directory as its answer comes (nil: nothing to
-- show there); the result names this round's directories, so the caller
-- can drop the documents of the ones that went away. A directory in
-- `force` (a session just started there) asks even if it asked a moment
-- ago, unless it is waiting out a failure.
function M.fetch(done: (string, any) -> (), force: { [string]: boolean }?): { [string]: boolean }
	sink = done
	shown = {}
	local now = os.time() * 1000
	local h = home()
	local names: { [string]: boolean } = {}
	local asked: { [string]: boolean } = {}
	for _, dir in M.dirs() do
		local name = "claude:" .. dir
		names[name] = true
		local login = claude.login(read_json(dir .. "/.credentials.json", 256 * 1024), now)
		if login.state == "none" then
			-- No subscription login here (an API key, or sessions only).
			usage[dir] = nil
			logins[dir] = nil
			done(name, nil)
			continue
		end
		local profile = profile_of(dir, h)
		local email = profile.email
		local account = login.account or profile.account
		if email then
			emails[dir] = email
		end
		local label = claude.dir_label(dir)
		local expired = string.format(
			t("login in %s expired: start claude there to renew it", "login em %s expirou: abra o claude lá para renovar"),
			label
		)
		logins[dir] = { account = account, email = email }
		if login.state == "signed_out" then
			local cause = if login.reason == "time_limit"
				then string.format(t("login in %s reached its time limit: run /login in claude there", "login em %s atingiu o limite de tempo: rode /login no claude lá"), label)
				else string.format(t("signed out of %s: run claude there and /login", "sessão encerrada em %s: rode claude lá e /login"), label)
			logins[dir].cause = cause
			done(name, problem(email, cause))
			continue
		elseif login.state == "expired" then
			logins[dir].cause = expired
			done(name, problem(email, expired))
			continue
		end
		-- Two directories logged in to one account report it once.
		if account then
			if asked[account] then
				done(name, nil)
				continue
			end
			asked[account] = true
		end
		shown[dir] = true
		local forced = force ~= nil and (force[dir] == true or force["*"] == true)
		local u = usage[dir]
		local l = live[dir]
		local age = if u and u.at then now - (u.at :: number) else math.huge
		-- The status line keeps 5h and the week current: the API is asked
		-- only now and then, for the model windows (Fable) it lacks. A login
		-- no session here works with is asked only now and then too.
		local flowing = not forced and (
			(l ~= nil and now - l.at < LIVE_FRESH_MS and age < SCOPED_EVERY_MS)
			or (not busy_dirs()[dir] and age < IDLE_LOGIN_EVERY_MS)
		)
		-- Asked a moment ago (maybe before a reload), or waiting out a 429:
		-- the stored numbers stand in.
		local waiting = u ~= nil and now < u.next and not (forced and u.fails == 0)
		if flowing or waiting then
			local doc = compose(dir)
			if doc then
				done(name, doc)
			elseif u and u.fails > 0 then
				done(name, problem(email, string.format(
					t("api.anthropic.com did not answer: next try at %s", "api.anthropic.com não respondeu: nova tentativa às %s"),
					os.date("%H:%M", u.next // 1000)
				)))
			else
				done(name, problem(email, string.format(
					t("usage not read yet: next try at %s", "uso ainda não lido: nova tentativa às %s"),
					os.date("%H:%M", u.next // 1000)
				)))
			end
			continue
		end
		local meta = { email = email, account = account, plan = login.plan }
		local old_doc = compose(dir)
		local headers = {
			Authorization = "Bearer " .. (login.token :: string),
			["anthropic-beta"] = "oauth-2025-04-20",
			Accept = "application/json",
		}
		-- Set before the answer, so a reload while it is out does not ask again.
		local last: Usage = u or { at = nil, body = nil, meta = meta, next = 0, fails = 0 }
		last.next = now + PENDING_MS
		usage[dir] = last
		save_usage()
		local ok, err = pcall(function()
			tern.fetch(USAGE_URL, { headers = headers, timeout_ms = USAGE_TIMEOUT_MS }, function(result, _)
				local at = os.time() * 1000
				local doc: any
				if result.status == 200 then
					local decoded, body = pcall(tern.json.decode, result.body)
					local report = if decoded then claude.report(body, meta) else nil
					if report then
						usage[dir] = { at = at, body = body, meta = meta, next = at + MIN_GAP_MS, fails = 0 }
						doc = compose(dir)
					else
						usage[dir] = { at = last.at, body = last.body, meta = meta, next = at + MIN_GAP_MS, fails = 0 }
						doc = old_doc or problem(email, t("Claude did not report usage", "o Claude não informou o uso"))
					end
				elseif result.status == 401 or result.status == 403 then
					doc = problem(email, expired)
					if logins[dir] then
						logins[dir].cause = expired
					end
					usage[dir] = { at = last.at, body = nil, meta = meta, next = at + MIN_GAP_MS, fails = 0 }
				else
					-- Rate limited, a server error or no connection: wait, and
					-- keep the last numbers meanwhile; the "updated at" line
					-- tells how old they are.
					local fails = last.fails + 1
					local next_at = at + retry_ms(result, fails)
					usage[dir] = { at = last.at, body = last.body, meta = meta, next = next_at, fails = fails }
					if result.status == 429 then
						tern.log.info("ai-limits: Claude usage rate limited", claude.dir_label(dir), (next_at - at) // 60000)
					end
					local kept = compose(dir)
					if kept then
						save_usage()
						done(name, kept)
						return
					end
					local why = if result.error then t("no connection", "sem conexão")
						elseif result.status == 429 then t("429, too many requests", "429, pedidos demais")
						else tostring(result.status)
					doc = problem(email, string.format(
						t("api.anthropic.com did not answer (%s): next try at %s", "api.anthropic.com não respondeu (%s): nova tentativa às %s"),
						why,
						os.date("%H:%M", next_at // 1000)
					))
				end
				save_usage()
				done(name, doc)
			end)
		end)
		if not ok then
			tern.log.warn("ai-limits: Claude usage request did not start", tostring(err))
		end
	end
	return names
end

-- A status line update in `dir`: shows its windows at once, no request.
local function live_changed(dir: string)
	if sink and shown[dir] then
		local doc = compose(dir)
		if doc then
			(sink :: (string, any) -> ())("claude:" .. dir, doc)
		end
	end
end

-- Sessions.

type Seen = {
	stamp: string,
	read_at: number,
	reading: boolean,
	path: string?,
	turn: claude.Turn?,
	-- Session totals and how far into the transcript they reach.
	totals: claude.Totals?,
	offset: number,
	counting: boolean,
}

type Row = { dir: string, s: any, seen: Seen }

local seen: { [string]: Seen } = {}
local rows: { Row } = {}
-- Activity, for when the host asks the API: sessions seen so far (nil
-- before the first scan) and the directories where one started since the
-- host last looked.
local known: { [string]: boolean }? = nil
local started: { [string]: boolean } = {}
local catalogs: { [string]: { at: number, doc: any } } = {}
local current: { any } = {}
local published: string? = nil

-- Claude Code's cached model catalog, for each model's context window.
local function catalog(dir: string): any
	local cached = catalogs[dir]
	if cached and tern.now() - cached.at < CATALOG_EVERY_MS then
		return cached.doc
	end
	local folder = dir .. "/cache/model-catalog"
	local pick: string? = nil
	for _, name in list(folder) do
		if string.match(name, "%-cc%.json$") then
			pick = name
			break
		elseif pick == nil and string.match(name, "^published%-.*%.json$") and not string.find(name, "floor", 1, true) then
			pick = name
		end
	end
	local doc = if pick then read_json(folder .. "/" .. pick, 4 * 1024 * 1024) else nil
	catalogs[dir] = { at = tern.now(), doc = doc }
	return doc
end

-- Claude Code leaves its sessions file behind when it crashes, and the
-- system hands the pid on. On Linux /proc tells whether that process still
-- runs and started when the file says (`procStart`); elsewhere, a file that
-- has not changed in a day is taken for a leftover.
local function alive(s: any): boolean
	local pid = tonumber(s.pid)
	if pid == nil then
		return false
	end
	if tern.runtime.os == "linux" then
		-- /proc files report no size, so they are read without max_bytes; they
		-- answer at once, unlike a FIFO.
		local stat = read("/proc/" .. tostring(pid) .. "/stat")
		if stat == nil then
			return false
		end
		return s.procStart == nil or tostring(s.procStart) == claude.proc_start(stat :: string)
	end
	local updated = tonumber(s.updatedAt)
	return updated ~= nil and os.time() * 1000 - updated < DAY_MS
end

local function transcript(dir: string, s: any): string?
	local name = tostring(s.sessionId) .. ".jsonl"
	local path = dir .. "/projects/" .. claude.slug(s.cwd) .. "/" .. name
	if exists(path) then
		return path
	end
	-- Claude Code shortens the folder names of long paths; look for the file.
	for _, folder in list(dir .. "/projects") do
		local p = dir .. "/projects/" .. folder .. "/" .. name
		if exists(p) then
			return p
		end
	end
	return nil
end

local function read_tail(path: string, done: (string?) -> ())
	if tern.runtime.os == "windows" then
		-- No `tail` there: a transcript up to 16 MiB is read whole.
		local text = read(path, 16 * 1024 * 1024)
		done(if text then string.sub(text :: string, -TAIL_BYTES) else nil)
		return
	end
	local ok = pcall(function()
		tern.process.run({ "tail", "-c", tostring(TAIL_BYTES), path }, { timeout_ms = TAIL_TIMEOUT_MS }, function(result, _)
			done(if result.status == 0 then result.stdout else nil)
		end)
	end)
	if not ok then
		done(nil)
	end
end

-- Brings a session's totals up to the end of its transcript: the whole file
-- the first time (or when it grew a lot), then only what was added.
local function count_tokens(e: Seen, done: () -> ())
	local path = e.path
	if path == nil or e.counting then
		return
	end
	e.counting = true
	local function finish()
		e.counting = false
		done()
	end
	local ok = pcall(function()
		if tern.runtime.os == "windows" then
			-- No awk or tail there: a transcript up to 16 MiB is read whole.
			local text = read(path :: string, 16 * 1024 * 1024)
			if text then
				local acc = claude.totals()
				claude.usage_text(acc, text :: string)
				e.totals = acc
			end
			finish()
		elseif e.totals == nil then
			tern.process.run({ "awk", USAGE_AWK, path :: string }, { env = { LC_ALL = "C" }, timeout_ms = TOTALS_TIMEOUT_MS }, function(result, _)
				if result.status == 0 then
					local acc = claude.totals()
					local bytes = claude.usage_records(acc, result.stdout)
					if bytes then
						e.totals = acc
						e.offset = bytes :: number
					end
				end
				finish()
			end)
		else
			tern.process.run({ "tail", "-c", "+" .. tostring(e.offset + 1), path :: string }, { timeout_ms = TOTALS_TIMEOUT_MS }, function(result, _)
				if result.status == 0 and e.totals then
					if #result.stdout > GROWTH_MAX_BYTES then
						e.totals = nil
					else
						e.offset += claude.usage_text(e.totals :: claude.Totals, result.stdout)
					end
				end
				finish()
			end)
		end
	end)
	if not ok then
		e.counting = false
	end
end

-- The transcript lines claude.last_turn reads, newest first. Only those two
-- kinds are decoded: tool results and request blobs can be large. The first
-- line may be cut by the byte count; it fails to decode and is skipped.
local function entries_of(text: string): { any }
	local lines: { string } = {}
	for line in string.gmatch(text, "[^\n]+") do
		table.insert(lines, line)
	end
	local out: { any } = {}
	for i = #lines, 1, -1 do
		local line = lines[i]
		if string.find(line, '"type":"assistant",', 1, true) or string.find(line, '"type":"api-request",', 1, true) then
			local ok, doc = pcall(tern.json.decode, line)
			if ok and type(doc) == "table" then
				table.insert(out, doc)
				if #out >= MAX_ENTRIES then
					break
				end
			end
		end
	end
	return out
end

local function publish(on_change: () -> ())
	local out: { any } = {}
	for _, row in rows do
		-- A `claude` that has not sent a message yet has no transcript, no
		-- context and no cache: nothing to show but a name.
		if row.seen.path == nil then
			continue
		end
		local s = row.s
		local item: { [string]: any } = {
			key = s.sessionId,
			name = if type(s.name) == "string" and s.name ~= "" then s.name else basename(s.cwd),
			cwd = s.cwd,
			status = tostring(s.status or ""),
			login = claude.dir_label(row.dir),
			email = emails[row.dir],
			updated = tonumber(s.updatedAt),
		}
		local totals = row.seen.totals
		if totals then
			item.sent = totals.input + totals.cache_write + totals.cache_read
			item.fresh = totals.input
			item.cache_write = totals.cache_write
			item.cache_read = totals.cache_read
			item.received = totals.output
		end
		local turn = row.seen.turn
		-- The status line names the cache's end exactly; it describes the
		-- session that drew it last.
		local l = live[row.dir]
		local exact = l and l.session == s.sessionId and l.cache_until ~= nil and (turn == nil or l.at >= turn.at)
		if turn then
			local limit = claude.context_limit(catalog(row.dir), turn.model)
			item.model = turn.model
			item.tokens = turn.tokens
			item.limit = limit
			item.used = math.clamp(turn.tokens / limit, 0, 1)
			item.at = turn.at
			item.ttl_ms = turn.ttl_ms
			item.cache_until = turn.cache_from + turn.ttl_ms
		end
		if exact and l then
			item.cache_until = l.cache_until
			item.ttl_ms = l.ttl_ms or item.ttl_ms
		end
		table.insert(out, item)
	end
	-- Working sessions first, then the latest turn.
	table.sort(out, function(a, b)
		local ab, bb = a.status == "busy", b.status == "busy"
		if ab ~= bb then
			return ab
		end
		local at, bt = a.at or a.updated or 0, b.at or b.updated or 0
		if at ~= bt then
			return at > bt
		end
		return tostring(a.key) < tostring(b.key)
	end)
	while #out > MAX_SESSIONS do
		table.remove(out)
	end
	local text = tern.json.encode(tern.json.array(out))
	if text == published then
		return
	end
	published = text
	current = out
	-- The window half's status line reads it here.
	tern.kv.set("claude_sessions", { at = os.time() * 1000, list = tern.json.array(out) })
	on_change()
end

-- Looks for live sessions and reads the transcripts that moved;
-- `on_change` runs when what the views show changed.
function M.scan(on_change: () -> ())
	local now = tern.now()
	local alive_now: { [string]: boolean } = {}
	local found: { Row } = {}
	for _, dir in M.dirs() do
		if read_live(dir) then
			live_changed(dir)
		end
		local folder = dir .. "/sessions"
		for _, file in list(folder) do
			if not string.match(file, "^%d+%.json$") then
				continue
			end
			local s = read_json(folder .. "/" .. file, 256 * 1024)
			if type(s) ~= "table" or type(s.sessionId) ~= "string" or type(s.cwd) ~= "string" or not alive(s) then
				continue
			end
			local sid = s.sessionId :: string
			alive_now[sid] = true
			if known ~= nil and not (known :: { [string]: boolean })[sid] then
				started[dir] = true
			end
			local entry = seen[sid]
			if entry == nil then
				local fresh: Seen = { stamp = "", read_at = -math.huge, reading = false, path = nil, turn = nil, totals = nil, offset = 0, counting = false }
				entry = fresh
				seen[sid] = fresh
			end
			local e = entry :: Seen
			local stamp = tostring(s.updatedAt) .. "|" .. tostring(s.status)
			local due = e.stamp ~= stamp or (s.status == "busy" and now - e.read_at >= BUSY_EVERY_MS)
			if due and not e.reading then
				e.path = e.path or transcript(dir, s)
				if e.path then
					e.reading = true
					e.stamp = stamp
					e.read_at = now
					read_tail(e.path :: string, function(text: string?)
						e.reading = false
						if text then
							local ok, turn = pcall(claude.last_turn, entries_of(text :: string))
							if ok and turn then
								e.turn = turn
							end
						end
						publish(on_change)
					end)
					count_tokens(e, function()
						publish(on_change)
					end)
				end
			end
			table.insert(found, { dir = dir, s = s, seen = e })
		end
	end
	for sid in seen do
		if not alive_now[sid] then
			seen[sid] = nil
		end
	end
	known = alive_now
	rows = found
	busy_now = {}
	for _, row in found do
		if row.s.status == "busy" then
			busy_now[row.dir] = true
		end
	end
	publish(on_change)
end

-- The config directory a `claude` started in `cwd` uses: a live session's
-- there, else the CLAUDE_CONFIG_DIR of the nearest `.envrc` up the tree
-- (what direnv would set), else the daemon's, else `~/.claude`.
local function dir_for(cwd: string): string?
	for _, row in rows do
		if row.s.cwd == cwd then
			return row.dir
		end
	end
	local h = home()
	local dir: string? = cwd
	while dir and dir ~= "" do
		local path = (dir :: string) .. "/.envrc"
		if h and exists(path) then
			local text = read(path, 64 * 1024)
			local found = if text then claude.envrc_dir(text, h, dir :: string) else nil
			if found then
				return found
			end
		end
		dir = string.match(dir :: string, "^(.*)/[^/]*$")
	end
	local env = tern.getenv("CLAUDE_CONFIG_DIR")
	if env and env ~= "" then
		return (string.gsub(env, "[/\\]+$", ""))
	end
	return if h then h .. "/.claude" else nil
end

-- The Claude login a pane in `cwd` works with, for the views to put in
-- front: its account key as model.luau builds it, or why it has none.
function M.focus(cwd: string): any?
	local dir = dir_for(cwd)
	if dir == nil then
		return nil
	end
	local label = claude.dir_label(dir :: string)
	local info = logins[dir :: string]
	if info == nil then
		return { cwd = cwd, label = label, cause = string.format(t("no Claude Code login in %s", "nenhum login do Claude Code em %s"), label) }
	end
	return {
		cwd = cwd,
		label = label,
		key = if info.account then "anthropic:" .. info.account else nil,
		email = info.email,
		cause = info.cause,
	}
end

-- Whether a Claude Code session is working now, and the directories where
-- one started since the last call (each reported once).
function M.activity(): (boolean, { [string]: boolean })
	local busy = false
	for _, row in rows do
		if row.s.status == "busy" then
			busy = true
			break
		end
	end
	local fresh = started
	started = {}
	return busy, fresh
end

-- The sessions as last published, for the views.
function M.sessions(): { any }
	return current
end

return M
