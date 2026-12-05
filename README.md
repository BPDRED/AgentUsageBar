# Agent Usage Bar

A small macOS menu bar app that shows your plan limits and reset times for
**Claude**, **Codex** and **Antigravity**. It is modelled on the AI-agents part of
[vorssaint-utils](https://github.com/vorssaint/vorssaint-utils) and parts of the
code (the CLI line channel, the Claude/Codex readers, tool-folder discovery) are adapted
from it, so those files keep its GPL-3.0-or-later license. Antigravity support is new
and not in that repo.

## Build & run

```bash
./build.sh            # builds ./build/Agent Usage Bar.app
./build.sh --install  # also copies to ~/Applications and launches it
.build/release/AgentUsageBar --dump   # print readings in the terminal
```

## How each agent is read (all local, no passwords or tokens read by this app)

| Agent | Source | Reset times |
|---|---|---|
| Codex | Runs `codex app-server` (JSON-RPC over stdin/stdout): `initialize` → `account/read {refreshToken:false}` → `account/rateLimits/read` | Exact (`resetsAt`), plus banked resets |
| Claude (1st choice) | Runs a standalone, signed-in `claude` CLI with `--input-format stream-json` and sends control requests `initialize` → `get_usage` (same data as `/usage`). No prompt, tools, MCP or hooks run | Exact (`resets_at`) |
| Claude (fallback) | `~/Library/Application Support/Claude/plan-usage-history.json`, which the Claude app writes every ~15 min **only while its menu bar icon is on** | Estimated from history (shown with `~`) |
| Antigravity | `~/.gemini/antigravity/daemon/hub_*.json` gives the local language server's port + per-run CSRF token → `POST /exa.language_server_pb.LanguageServerService/GetUserStatus` | Exact per-model `resetTime` (only while Antigravity is open; undocumented API) |

The app refreshes every 5 minutes, and again when you open the panel if the last
reading is over a minute old. It never spends a Codex banked reset.

## Auto-start of the 5-hour window

When a 5-hour window is free, the app sends `Reply with exactly: OK` through that agent's own CLI, so the next window starts right away. It remembers each start (`autoStart.lastStarts` in its defaults) and checks again 15 s after each reset and when the Mac wakes. It never sends twice inside 5 hours, and after a failure it waits 30 minutes before trying again.

`AgentUsageBar --test-autostart` runs the scheduler against fake readings and records what it would send, without sending anything.

## Hiding other menu bar icons

This uses Ice's divider technique: ⌘-drag icons to the left of the `‹` divider and click it to hide them. Hiding widens the divider to 10,000 pt, which pushes those icons off-screen. Right-click or ⌥-click the usage label to show them again. There's no polling, and no Accessibility or Screen Recording permission.

## Banked resets

Only Codex has banked resets (`rateLimitResetCredits`). Claude has paid "extra usage" and Antigravity has "AI credits"; neither is a reset.
