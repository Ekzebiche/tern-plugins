--!strict
-- Tests for the pure modules in lib/. Run: luau tests/run.luau (from the package dir).
-- They need no tern stub: lib/ never touches tern.

local paths = require("../lib/paths")
local vaults = require("../lib/vaults")
local state = require("../lib/state")
local agents_md = require("../lib/agents_md")
local exclude = require("../lib/exclude")

local failures, count = 0, 0
local function check(name: string, cond: boolean, detail: any?)
	count += 1
	if not cond then
		failures += 1
		print("FAIL " .. name .. (if detail ~= nil then ": " .. tostring(detail) else ""))
	end
end

-- paths
do
	check("trim_slash", paths.trim_slash("/a/b//") == "/a/b")
	check("trim_slash root", paths.trim_slash("/") == "/" and paths.trim_slash("//") == "/")
	check("join", paths.join("/a/", "b") == "/a/b" and paths.join("/", "b") == "/b" and paths.join("/a", "") == "/a")
	check("parent", paths.parent("/a/b") == "/a" and paths.parent("/a") == "/" and paths.parent("/") == nil)
	check("parent rel", paths.parent("x/y") == "x" and paths.parent("x") == nil)
	check("basename", paths.basename("/a/My Notes/") == "My Notes")
	check("inside", paths.is_inside("/v/a/b", "/v") and paths.is_inside("/v", "/v/"))
	check("not inside sibling", not paths.is_inside("/v2/a", "/v"))
	check("relative", paths.relative("/v/a/b", "/v") == "a/b" and paths.relative("/v", "/v") == "")
	check("relative outside", paths.relative("/w", "/v") == nil)
	local anc = paths.ancestors("/a/b/c")
	check("ancestors", #anc == 4 and anc[1] == "/a/b/c" and anc[4] == "/", #anc)
	local kids = paths.children_from_find("/v/b\n/v/A\n/v/c d\n/elsewhere\n/v/x/y\n", "/v")
	check("children", #kids == 3 and kids[1] == "A" and kids[2] == "b" and kids[3] == "c d", table.concat(kids, ","))
	check("url_encode", paths.url_encode("Мой vault&x") == "%D0%9C%D0%BE%D0%B9%20vault%26x", paths.url_encode("Мой vault&x"))
end

-- vaults
do
	local doc = { vaults = { a = { path = "/home/u/Documents/Obsidian/", ts = 1, open = true }, b = { path = 5 }, c = {} } }
	local list = vaults.parse(doc)
	check("parse", #list == 1 and list[1].name == "Obsidian" and list[1].path == "/home/u/Documents/Obsidian")
	check("parse junk", #vaults.parse(nil) == 0 and #vaults.parse({ vaults = "x" }) == 0)
	local merged = vaults.merge({ list, { { name = "alpha", path = "/z/alpha" }, { name = "Obsidian", path = "/home/u/Documents/Obsidian" } } })
	check("merge", #merged == 2 and merged[1].name == "alpha", #merged)
	check("candidates flatpak first", string.find(vaults.config_candidates("/h", "linux")[1], "flatpak", 1, true) == nil
		and string.find(vaults.config_candidates("/h", "linux")[1], ".var/app/md.obsidian.Obsidian", 1, true) ~= nil)
	local nested = { { name = "outer", path = "/v" }, { name = "inner", path = "/v/inner" } }
	check("owner deepest", (vaults.owner(nested, "/v/inner/x") :: any).name == "inner")
	check("owner none", vaults.owner(nested, "/w") == nil)
end

-- state
do
	local s = state.decode({ v = 1, links = { ["/p/"] = { target = "/v/a", vault = "/v", agents_created = true }, ["/bad"] = { target = 1 } } })
	check("decode", s.links["/p"] ~= nil and s.links["/p"].agents_created == true and s.links["/bad"] == nil)
	check("decode junk", next(state.decode("x").links) == nil and next(state.decode(nil).links) == nil)
	check("decode future fields", state.decode({ v = 2, links = { ["/q"] = { target = "/v", vault = "/v", extra = 1 } } }).links["/q"] ~= nil)
	check("find self", state.find_project(s, "/p") == "/p")
	check("find up", state.find_project(s, "/p/src/x") == "/p")
	check("find none", state.find_project(s, "/q") == nil and state.find_project(s, "") == nil)
	check("find not prefix", state.find_project(s, "/pp") == nil)
	local s2 = state.set_link(s, "/q/", { target = "/v/b", vault = "/v" })
	check("set immutable", s.links["/q"] == nil and s2.links["/q"] ~= nil)
	local s3 = state.drop_link(s2, "/p")
	check("drop", s3.links["/p"] == nil and s2.links["/p"] ~= nil)
	local list = state.projects(s2)
	check("projects sorted", #list == 2 and list[1] == "/p" and list[2] == "/q")
end

-- agents_md
do
	local B, E = agents_md.BEGIN, agents_md.END
	check("create", agents_md.upsert(nil, "Hello") == B .. "\n" .. "Hello" .. "\n" .. E .. "\n")
	local base = "# Project\n\nRules.\n"
	local one = agents_md.upsert(base, "v1")
	check("append", one == "# Project\n\nRules.\n\n" .. B .. "\nv1\n" .. E .. "\n", one)
	local two = agents_md.upsert(one, "v2\n")
	check("replace in place", two == "# Project\n\nRules.\n\n" .. B .. "\nv2\n" .. E .. "\n", two)
	check("idempotent", agents_md.upsert(two, "v2") == two)
	local mid = B .. "\nold\n" .. E .. "\n\n## Tail\n"
	check("replace keeps tail", agents_md.upsert(mid, "new") == B .. "\nnew\n" .. E .. "\n\n## Tail\n")
	local removed, found = agents_md.remove(two)
	check("remove", found and removed == base, removed)
	local _, nf = agents_md.remove(base)
	check("remove absent", not nf)
	local crlf = "# P\r\n\r\nR\r\n"
	local c1 = agents_md.upsert(crlf, "a\nb")
	check("crlf kept", c1 == "# P\r\n\r\nR\r\n\r\n" .. B .. "\r\na\r\nb\r\n" .. E .. "\r\n", c1)
	local c2 = agents_md.remove(c1)
	check("crlf remove", c2 == crlf, c2)
	local only = agents_md.upsert(nil, "x")
	check("blank after remove", agents_md.is_blank((agents_md.remove(only))))
	check("half marker appends", agents_md.has(agents_md.upsert(B .. "\nbroken\n", "x")))
	check("no trailing newline", agents_md.upsert("text", "x") == "text\n\n" .. B .. "\nx\n" .. E .. "\n")
end

-- exclude
do
	local added = exclude.add(nil)
	check("add empty", added == exclude.COMMENT .. "\n/docs\n", added)
	check("add existing", exclude.add("# git\n/docs/\n") == nil and exclude.add("docs") == nil)
	local mine = exclude.add("*.log") :: string
	check("add no newline", mine == "*.log\n" .. exclude.COMMENT .. "\n/docs\n", mine)
	check("add idempotent", exclude.add(mine) == nil)
	check("remove ours", exclude.remove(mine) == "*.log\n", exclude.remove(mine))
	check("remove keeps user line", exclude.remove("/docs\n") == nil)
	check("remove to empty", exclude.remove(added :: string) == "")
end

print(string.format("%d checks, %d failed", count, failures))
if failures > 0 then
	error("tests failed")
end
