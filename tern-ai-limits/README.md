# AI Limits for Tern

A Tern plugin that shows how much of your AI coding plans you have left: every limit window (5-hour, weekly, monthly, plan period) as a bar that turns from green through yellow to red as it fills, with the time until it resets. It lives in a side column, a strip along the bottom, a drawer, a floating card, its own tab, the widget bar, the status bar and the window title, and it can warn you before a limit runs out.

![The Limits tab: every account, its limit windows and the last day of usage](screenshots/dashboard.png)

The interface is in English, with Brazilian Portuguese as an option (**AI Limits: language**).

## Providers

| Provider | Where the usage comes from |
| --- | --- |
| Claude (Claude Code) | your `claude` logins (every config directory), or omp |
| Codex (ChatGPT plan) | your `codex` login, or omp |
| Cursor | the Cursor app or `cursor-agent login` |
| Grok | `grok login` |
| Factory (Droid) | an API key you save in the plugin, or omp |
| OpenCode Go | an API key you save in the plugin, or omp |
| Command Code | an API key you save in the plugin |
| Antigravity, Devin, Gemini CLI, Kimi, z.ai, MiniMax, Copilot | omp (`omp login <provider>`) |

omp is optional. Without it, the plugin reads each tool's own login directly. The plugin only reads those logins: it never refreshes or rewrites another tool's credentials, and each token only goes to its own provider's API.

## Requirements

- Tern 0.9 or later.
- Claude Code is read directly on every system.
- For Codex, Cursor, Grok and saved API keys: Windows, with Windows PowerShell 5.1 (it ships with Windows 10 and 11). Those direct readers are PowerShell scripts; on macOS and Linux those providers come from omp only.
- Optional: omp, logged in to the providers you want.

## Install

```sh
tern plugin install github.com/pfTheTrial/tern-ai-limits
```

Tern reloads its plugins and the **AI Limits** column opens at the right edge of the active tab.

To work on a local copy instead, clone the repository and link it:

```sh
git clone https://github.com/pfTheTrial/tern-ai-limits
tern plugin link tern-ai-limits
```

Check that it loaded with `tern plugin list`. It should report `ai-limits ... ready`.

## Connect your accounts

Log in with the tools you use, then wait for the next refresh or press `r` in the panel:

- **Claude Code:** run `claude` and use `/login`. Each config directory is its own login, so several accounts show at once: `~/.claude`, every `~/.claude-*` (say `~/.claude-work` and `~/.claude-personal`), the `CLAUDE_CONFIG_DIR` that a direnv `.envrc` sets in a folder you have a pane open in (or any folder above it), and any other path you list in the plugin's kv key `claude_dirs`. Claude Code renews its own token; when one has expired, start `claude` with that directory once.
- **Codex:** run `codex` and log in. An expired login shows as *Codex login expired*; open the CLI once and it renews itself.
- **Cursor:** sign in to the Cursor app, or run `cursor-agent login`.
- **Grok:** run `grok login`.
- **Factory, OpenCode Go, Command Code:** open the command palette, run **AI Limits: API keys**, pick the provider and paste the key. Leave the field empty to delete a saved key. Keys are kept in the Windows Credential Manager through Tern's secret store. The key is visible while you type it. Environment variables also work: `FACTORY_API_KEY`, `OPENCODE_API_KEY`, `COMMANDCODE_API_KEY`.
- **Everything else:** `omp login <provider>`.

To stop using omp even when it is installed, run **AI Limits: where limits come from** and choose *Direct reading only, no omp*.

## Use it

Every action is in Tern's command palette: press `Ctrl+Shift+P` and type **ai limits** (or **limites de ia** when the interface is in Portuguese) to list them all.

| Shortcut | Does |
| --- | --- |
| `Ctrl+Alt+Shift+U` | Show or hide the panel |
| `Ctrl+Alt+Shift+I` | Open the **Limits** tab, with every account and the last day of usage |
| `Ctrl+Alt+Shift+Y` | Peek: every account in the palette |

Inside the panel: `r` refreshes, `e` hides or shows e-mails, `c` opens the settings.

### Claude Code sessions

Above the limit cards, the **Context** block shows the `claude` session of the focused tab as two bars, one under the other:

- **Context**: how full its context is (the tokens its last request sent, out of the model's context window from Claude Code's model catalog);
- **Cache**: how much of its prompt cache's life is left: 5 minutes or 1 hour (whichever the last cache write used) from the last request. The bar shrinks and turns red as it runs out, and reads *cold* after that, when the next message sends the whole context again at full price, which counts against the 5-hour limit.

The other live sessions follow, one line each; with several logins, each names the one it uses (`work` for `~/.claude-work`). The Claude card puts the focused tab's account in front (its `.envrc` decides), marked *this tab*.

The third line holds the session's tokens so far, in and out, the line split in two halves. Input counts everything sent: fresh tokens and the prompt cache's writes and reads, which are nearly all of it once the cache is warm (hover for the split).

The status bar shows the same for the focused pane when it runs `claude`: `ctx 19% · cache 47m`.

### When usage is read

Usage is read while an AI tool works: a busy Claude Code session, or a busy pane running another one (Codex, OpenCode, Gemini…). Work starting reads it at once, then every minute (**Refresh interval**); with nothing working nothing is read, since the numbers cannot move, and the resets count down on their own. A Claude Code session that starts reads its login's usage right away. A login no local session works with is read at most every 5 minutes, and `r` reads every login now.

### Claude Code's status line

Claude Code passes its status line command what it learns from every response: the 5-hour and weekly windows, the context and the prompt cache. Point the status line at a script that keeps that JSON next to the login, and the plugin shows those windows the moment they move, with no request of its own; the usage API is then asked only every 5 minutes, for the model windows (Fable) the status line lacks. In each config directory, `statusline-tern.sh`:

```sh
#!/bin/sh
dir=$(dirname "$0")
input=$(cat)
[ -n "$input" ] || exit 0
tmp="$dir/.tern-statusline.$$"
if printf '{"at":%s,"status":%s}\n' "$(date +%s)" "$input" >"$tmp"; then
	mv -f "$tmp" "$dir/tern-statusline.json"
else
	rm -f "$tmp"
fi
```

and in that directory's `settings.json`: `"statusLine": { "type": "command", "command": "/home/you/.claude-work/statusline-tern.sh", "padding": 0 }`. The script prints nothing; to keep a status line of your own, print it after saving. The status line also gives the exact time the prompt cache goes cold. **AI Limits: show/hide Claude Code sessions** turns both off and on.

- **Panel modes:** a fixed column (default), a drawer that opens on the shortcut, a floating card, or off. The pane header's picture-in-picture button switches to the floating card, and its dock button switches back.
- **Hiding:** hiding the panel parks it as a chip at the bottom of the window. Click the chip to bring it back.
- **Floating card:** at rest it shows one line per provider, or a single provider. Click it to focus it: Tern enlarges it and it shows everything.
- **Order:** hover a card and use its ↑/↓ buttons to move the provider, or set the whole order with **AI Limits: settings…**.
- **Several accounts of one provider:** click an account's row to put it in front. The pin icon in the card header goes back to the most available account.

## Screenshots

| Side column | Floating card |
| --- | --- |
| ![The side column next to a terminal](screenshots/column.png) | ![The floating card at rest, one line per provider](screenshots/floating-card.png) |
| **Compact list** | **Command palette** |
| ![The Limits tab with the compact list density](screenshots/compact.png) | ![The plugin's commands in the palette](screenshots/palette.png) |

The screenshots use demo accounts and made-up numbers.

## Settings

Everything is in the palette under **AI Limits: settings…** (or the sliders icon at the bottom of the panel):

- **Language**: English or Português (Brasil). Switching reloads the plugin.
- **Panel mode**: column, drawer, floating card or off.
- **Providers, windows, accounts, order**: hide providers, limit windows or accounts, and choose the order.
- **Card density**: rings, or a compact list. Narrow columns use the list automatically.
- **Status bar**: every provider, only those past 70%, or the first three.
- **Refresh interval**: how often usage is read while an AI tool works, every 1 to 30 minutes (default 1).
- **Limit alerts**: toasts at 50/70/80/90%, when a limit runs out, when it resets, when the recent pace will exhaust it before the reset, and when a login breaks.
- **Floating card content**, **panel side** (right, left or bottom) and **size** (the column's width or the strip's height), **floating card corner**.

By default the panel is a **free block**: drag it by its header and size it like any pane, and it stays where you put it. Each tab (each project) has its own: showing the panel in one tab adds a block there and leaves the others in place, and hiding it closes only that tab's block (the last one parks). Its layout follows its size, wherever it stands: a short, wide block (at most 16 rows, at least 60 columns) puts the cards side by side and each card's bars in a row, all stretching with the width; a taller one stacks them. The other modes keep it in place for you: a column at the right, left or bottom edge of every tab you open (a width or height you drag is kept), or a drawer or a floating card, which are a single panel that follows the active tab.

## Widget bar

The plugin offers widgets for the bar along the window's foot, each a bar colored like the panel's: **context** and **prompt cache** of the focused Claude Code pane, and **1st** to **4th limit** of the account in front (5h, 7d, then the model's 7d for Claude). Tern only offers them: place them with palette › **Edit widgets…**.
- **Where limits come from** and **API keys**, described above.

## History and pace

The plugin keeps one reading per limit window per hour, for a week, in `history.json` in its data folder. The **Limits** tab draws the last 24 hours as a sparkline. When the pace of the last few hours would use a limit up before it resets, the card says *runs out in 3h*, and a toast tells you once.

## Uninstall

```sh
tern plugin remove ai-limits
```

Saved API keys stay in the Windows Credential Manager under `so.stencil.tern/plugin.ai-limits.*`. Delete them from there, or with **AI Limits: API keys** before removing the plugin.

## Notes

- Cursor's and Grok's usage endpoints are the ones their own apps call. They are not documented public APIs and may change without notice.
- Tern tilts floating cards at rest, and the tilt blurs their text. The plugin's stylesheet turns the tilt off for every floating card, not only its own.

## Credits

The provider icons are monochrome versions of [CodexBar](https://github.com/steipete/CodexBar)'s provider icons (MIT, © Peter Steinberger), and its documentation was the reference for most of the direct readers.
