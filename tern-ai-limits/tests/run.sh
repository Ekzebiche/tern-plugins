#!/usr/bin/env bash
# Runs tests/cases.luau and tests/claude_cases.luau against model.luau,
# prefs.luau, history.luau and claude.luau with the Luau CLI
# (https://github.com/luau-lang/luau/releases). Pass its path, or put luau on
# PATH:  tests/run.sh [/path/to/luau]
# Plain Luau cannot give a required module the `tern` global, so the modules
# are bundled after a stub into one file outside the package (Tern reloads
# every plugin when a file in the package changes).
set -euo pipefail
luau="${1:-luau}"
root="$(cd "$(dirname "$0")/.." && pwd)"
out="$(mktemp "${TMPDIR:-/tmp}/ai-limits-tests.XXXXXX")"
trap 'rm -f "$out"' EXIT

body() {
	sed -e '/^--!strict[[:space:]]*$/d' -e 's/require("\.\/model")/model/' "$root/$1"
}

{
	cat <<'EOF'
local store: { [string]: any } = {}
local tern = {
	json = { array = function(t) return t end, encode = function(_v) return "{}" end, decode = function(_s) return {} end },
	kv = {
		get = function(key: string) return store[key] end,
		set = function(key: string, value: any) store[key] = value end,
	},
	plugin = { data = "memory" },
	fs = {
		exists = function(_p) return false end,
		read = function(_p, _n) return "{}" end,
		write = function(_p, _text) end,
		mkdir = function(_p) end,
	},
	log = { warn = function(...) end },
}
EOF
	for m in model prefs history claude; do
		echo "local $m = (function()"
		body "$m.luau"
		echo "end)()"
	done
	cat "$root/tests/cases.luau" "$root/tests/claude_cases.luau"
	cat <<'EOF'
print(string.format("%d checks, %d failed", count, failures))
if failures > 0 then
	error("tests failed")
end
EOF
} >"$out"

"$luau" "$out"
