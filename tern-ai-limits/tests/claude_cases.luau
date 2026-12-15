-- Fixture tests for claude.luau, appended to cases.luau's bundle by
-- tests/run.sh and tests/run.ps1, where `claude` and `check` already exist.

do
	check("iso Z", claude.iso_ms("1970-01-01T00:00:01.250Z") == 1250)
	check("iso offset", claude.iso_ms("2026-12-15T11:00:00.347510+00:00") == claude.iso_ms("2026-12-15T11:00:00.347Z"))
	check("iso +03:00", claude.iso_ms("2026-12-15T14:00:00+03:00") == claude.iso_ms("2026-12-15T11:00:00Z"))
	check("iso leap day", claude.iso_ms("2024-02-29T00:00:00Z") == 1709164800000)
	check("iso junk", claude.iso_ms("yesterday") == nil and claude.iso_ms(nil) == nil)
end

do
	check("slug", claude.slug("/home/u/Projects/tern_plugins") == "-home-u-Projects-tern-plugins")
	check("label work", claude.dir_label("/home/u/.claude-work") == "work")
	check("label default", claude.dir_label("/home/u/.claude/") == "default")
	check("label other", claude.dir_label("/opt/agents/acme") == "acme")
end

-- .envrc: the last assignment wins, comments and quotes are dropped, $HOME
-- and ~ expand, and a value that needs a shell is not guessed.
do
	local home, base = "/home/u", "/home/u/Projects"
	check("envrc export", claude.envrc_dir("# export CLAUDE_CONFIG_DIR=$HOME/.claude-a\nexport CLAUDE_CONFIG_DIR=$HOME/.claude-work\n", home, base) == "/home/u/.claude-work")
	check("envrc last wins", claude.envrc_dir("CLAUDE_CONFIG_DIR=~/.a\nexport CLAUDE_CONFIG_DIR=\"${HOME}/.b\"", home, base) == "/home/u/.b")
	check("envrc comment", claude.envrc_dir("export CLAUDE_CONFIG_DIR=~/.c # personal", home, base) == "/home/u/.c")
	check("envrc relative", claude.envrc_dir("export CLAUDE_CONFIG_DIR=./.claude", home, base) == "/home/u/Projects/.claude")
	check("envrc shell", claude.envrc_dir("export CLAUDE_CONFIG_DIR=$(pwd)/x", home, base) == nil)
	check("envrc none", claude.envrc_dir("export FOO=1", home, base) == nil)
end

do
	local now = 1797331000000
	local ok = claude.login({ claudeAiOauth = { accessToken = "tok", expiresAt = now + 3600000, subscriptionType = "team", accountUuid = "a1" } }, now)
	check("login ok", ok.state == "ok" and ok.token == "tok" and ok.plan == "team" and ok.account == "a1")
	check("login expired", claude.login({ claudeAiOauth = { accessToken = "tok", expiresAt = now + 1000 } }, now).state == "expired")
	local ended = claude.login({ claudeAiOauth = { accessToken = "", expiresAt = 0, loginEnded = "time_limit" } }, now)
	check("login signed out", ended.state == "signed_out" and ended.reason == "time_limit")
	check("login none", claude.login({}, now).state == "none" and claude.login(nil, now).state == "none")
	local p = claude.profile({ oauthAccount = { emailAddress = "a@x.com", accountUuid = "a1", organizationName = "Org" } })
	check("profile", p.email == "a@x.com" and p.account == "a1" and p.org == "Org")
end

-- The usage API: the `limits` list when there is one, the fixed windows of
-- older answers otherwise; model.luau groups the labels into families.
do
	local u = {
		five_hour = { utilization = 39.0, resets_at = "2026-12-15T11:00:00.347510+00:00" },
		limits = {
			{ kind = "session", percent = 39, percent_precise = 38.7, resets_at = "2026-12-15T11:00:00.347510+00:00" },
			{ kind = "weekly_all", percent = 26, resets_at = "2026-12-17T18:00:00.347530+00:00" },
			{ kind = "weekly_scoped", percent = 100, resets_at = "2026-12-17T18:00:00+00:00", scope = { model = { display_name = "Fable" } } },
			{ kind = "mystery", percent = 5 },
		},
	}
	local r = claude.report(u, { email = "a@x.com", account = "a1", plan = "team" })
	check("report limits", r ~= nil and #r.limits == 3)
	local snap = model.from_omp({ reports = { r } })
	local p = provider(snap, "anthropic")
	check("report provider", p ~= nil and p.accounts[1].email == "a@x.com" and p.accounts[1].plan == "team")
	local w = windows(p.accounts[1])
	check("report 5h", w["5h"] ~= nil and math.abs(w["5h"].used - 0.387) < 1e-9)
	check("report 7d", w["7d"] ~= nil and w["7d"].used == 0.26)
	check("report scoped family", w["Fable/7d"] ~= nil and w["Fable/7d"].exhausted)
	check("report resets", w["5h"].resets == claude.iso_ms("2026-12-15T11:00:00.347Z"))
	local old = claude.report({ five_hour = { utilization = 10 }, seven_day_opus = { utilization = 50 } }, {})
	check("report old shape", old ~= nil and #old.limits == 2 and old.limits[2].label == "Opus Weekly")
	check("report empty", claude.report({ limits = {} }, {}) == nil and claude.report(nil, {}) == nil)
end

do
	local catalog = { catalog = { config = { models = {
		{ id = "claude-opus-5-5", runtime = { max_input_tokens = 1000000 } },
		{ id = "claude-haiku-4-5-20251001", runtime = { max_input_tokens = 200000 } },
	} } } }
	check("context exact", claude.context_limit(catalog, "claude-opus-5-5") == 1000000)
	check("context dated alias", claude.context_limit(catalog, "claude-haiku-4-5") == 200000)
	check("context unknown", claude.context_limit(catalog, "claude-next") == 200000)
	check("context 1m tag", claude.context_limit(nil, "claude-sonnet-4-5[1m]") == 1000000)
end

do
	local stat = "88931 (claude (x) y) S 1 88931 88931 0 -1 4194560 1 0 0 0 5 1 0 0 20 0 9 0 529332 100 200"
	check("proc start", claude.proc_start(stat) == "529332")
	check("proc junk", claude.proc_start("garbage") == nil)
end

-- The last turn: tokens the last answer's request sent, the cache clock from
-- the request, and the TTL from the latest cache write (older when the last
-- answer only read the cache). Subagent lines don't count.
do
	local function usage(read, created, ttl1h)
		return {
			input_tokens = 2,
			cache_read_input_tokens = read,
			cache_creation_input_tokens = created,
			cache_creation = if created > 0
				then { ephemeral_1h_input_tokens = if ttl1h then created else 0, ephemeral_5m_input_tokens = if ttl1h then 0 else created }
				else { ephemeral_1h_input_tokens = 0, ephemeral_5m_input_tokens = 0 },
		}
	end
	local entries = { -- newest first
		{ type = "assistant", timestamp = "2026-12-15T10:13:00Z", message = { model = "<synthetic>", usage = usage(0, 0, false) } },
		{ type = "assistant", isSidechain = true, timestamp = "2026-12-15T10:12:00Z", message = { model = "claude-haiku-4-5", usage = usage(5, 0, false) } },
		{ type = "assistant", timestamp = "2026-12-15T10:10:09Z", message = { model = "claude-opus-5-5", usage = usage(190611, 0, false) } },
		{ type = "api-request", querySource = "agent:explore", timestamp = "2026-12-15T10:11:00Z" },
		{ type = "api-request", querySource = "repl_main_thread", timestamp = "2026-12-15T10:09:57Z" },
		{ type = "assistant", timestamp = "2026-12-15T10:05:00Z", message = { model = "claude-opus-5-5", usage = usage(180000, 4016, true) } },
	}
	local turn = claude.last_turn(entries)
	check("turn found", turn ~= nil)
	if turn then
		check("turn tokens", turn.tokens == 190613, tostring(turn.tokens))
		check("turn model", turn.model == "claude-opus-5-5")
		check("turn ttl from older write", turn.ttl_ms == 3600000)
		check("turn cache from request", turn.cache_from == claude.iso_ms("2026-12-15T10:09:57Z"))
	end
	-- No request lines (older Claude Code), a 5-minute write: the answer's time.
	local plain = claude.last_turn({
		{ type = "assistant", timestamp = "2026-12-15T10:00:00Z", message = { usage = usage(100, 50, false) } },
	})
	check("turn plain", plain ~= nil and plain.ttl_ms == 300000 and plain.cache_from == claude.iso_ms("2026-12-15T10:00:00Z"))
	check("turn none", claude.last_turn({ { type = "user" } }) == nil)
end

do
	check("tokens k", claude.tokens_text(194629) == "195k")
	check("tokens M", claude.tokens_text(1000000) == "1M" and claude.tokens_text(1260000) == "1.3M")
	check("tokens small", claude.tokens_text(950) == "950")
end

do
	local function line(id: string, i: number, o: number, w: number, r: number, side: boolean?): string
		return string.format(
			'{"isSidechain":%s,"message":{"id":"%s","content":[{"type":"text","text":"a \\"usage\\":{\\"input_tokens\\":999}"}],"usage":{"input_tokens":%d,"output_tokens":%d,"cache_creation_input_tokens":%d,"cache_read_input_tokens":%d}},"type":"assistant"}',
			if side then "true" else "false", id, i, o, w, r
		)
	end
	local acc = claude.totals()
	local text = line("msg_a", 10, 5, 100, 1000) .. "\n"
		.. line("msg_a", 10, 40, 100, 1000) .. "\n" -- the same message, more output
		.. line("msg_b", 3, 7, 0, 2000) .. "\n"
		.. line("msg_c", 50, 50, 50, 50, true) .. "\n" -- a subagent's
		.. '{"type":"user","message":{"content":"\\"input_tokens\\":5"}}' .. "\n"
		.. string.sub(line("msg_d", 1, 1, 1, 1), 1, 40) -- still being written
	local used = claude.usage_text(acc, text)
	check("totals input", acc.input == 13, tostring(acc.input))
	check("totals output once per message", acc.output == 47, tostring(acc.output))
	check("totals cache", acc.cache_write == 100 and acc.cache_read == 3000)
	check("totals stop at the last whole line", used == #text - 40, tostring(used))
	local recs = claude.totals()
	local bytes = claude.usage_records(recs, "msg_x 1 2 3 4\nmsg_x 1 5 3 4\nmsg_y 10 10 10 10\n# 1234\n")
	check("records", recs.input == 11 and recs.output == 15 and recs.cache_read == 14 and bytes == 1234)
end

do
	local live = { five_hour = { used_percentage = 51, resets_at = 1797350400 }, seven_day = { used_percentage = 32, resets_at = 1797530400 } }
	local api = {
		limits = {
			{ kind = "session", percent = 20, resets_at = "2026-12-15T15:00:00Z" },
			{ kind = "weekly_all", percent = 28, resets_at = "2026-12-17T21:00:00Z" },
			{ kind = "weekly_scoped", percent = 3, resets_at = "2026-12-17T21:00:00Z", scope = { model = { display_name = "Fable" } } },
		},
	}
	local merged = claude.merge_live(api, live)
	local r = claude.report(merged, {})
	check("live over api", r ~= nil and #r.limits == 3)
	if r then
		check("live 5h", math.abs(r.limits[1].amount.usedFraction - 0.51) < 1e-9 and r.limits[1].window.resetsAt == 1797350400000)
		check("live 7d", math.abs(r.limits[2].amount.usedFraction - 0.32) < 1e-9)
		check("api fable kept", r.limits[3].label == "Fable Weekly" and math.abs(r.limits[3].amount.usedFraction - 0.03) < 1e-9)
	end
	check("api untouched", api.limits[1].percent == 20)
	local alone = claude.report(claude.merge_live(nil, live), {})
	check("live alone", alone ~= nil and #alone.limits == 2 and alone.limits[1].label == "5 Hour")
	check("no live", claude.merge_live(api, nil) == api and claude.merge_live(api, {}) == api)
end
