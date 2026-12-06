<p align="center">
  <img src="Resources/icons/app-icon.svg" width="76" alt="Agent Usage Bar icon" />
</p>

<h1 align="center">Agent Usage Bar</h1>

<p align="center">
  A lightweight native macOS menu bar tracker for <strong>Claude</strong>, <strong>Codex</strong>, and <strong>Antigravity</strong> — live 5-hour &amp; weekly quotas, banked reset tracking, multi-account support, and a built-in menu bar icon hider with virtually zero idle overhead.
</p>

---

## Screenshots

### Menu Bar

| Dark Menu Bar | Light Menu Bar |
|---|---|
| ![Dark menu bar](docs/screenshots/menubar-dark.png) | ![Light menu bar](docs/screenshots/menubar-light.png) |

### Panel Views

| Priority View | All Usage View |
|---|---|
| ![Priority view](docs/screenshots/panel-priority.png) | ![All Usage view](docs/screenshots/panel-all-usage.png) |

---

## Features

- **Live 5-Hour & Weekly Quotas** — Tracks remaining percentage, progress bars, exact reset countdowns, and per-model buckets across **Claude**, **Codex**, and **Antigravity** (native Gemini limits with optional collapsible Claude & GPT limits).
- **Priority & All Usage Views** — Pin key accounts to the compact **Priority** dashboard with weekly progress rings and drag-to-reorder handles, or inspect every account and quota window in **All Usage**.
- **Multi-Account Support** — Add, label, reorder, hide/show, or pin multiple accounts per provider using separate local config directories, with per-account auto-start toggles.
- **Banked Reset Tracking with Daily Local Ledger** — Records banked limit resets locally in `~/Library/Application Support/AgentUsageBar/resets-log.json`, computing expiration countdowns locally and reconciling remotely at most once per day (or when you trigger a manual refresh). Expiring resets under 7 days highlight in red.
- **Smart Running-App-Aware Polling** — Detects open AI desktop apps and active CLI processes with zero subprocess overhead, polling running providers at your chosen interval while throttling closed ones to 15 minutes with per-account failure backoff and instant `⌘R` manual refresh.
- **Auto-Start for 5-Hour Windows** — Optionally starts the next 5-hour window automatically as soon as one opens using each agent's own CLI, with duplicate-send guards, wake handling, failure cooldowns, and a `--test-autostart` dry-run mode.
- **Built-In Menu Bar Icon Hider** — Uses the `‹` divider technique: `⌘`-drag icons left of the divider and click it to collapse them off-screen; right-click or `⌥`-click the usage bar (or press the `›` button) to reveal them again. No polling, and no Accessibility or Screen Recording permissions required.

---

## Performance & Resource Usage

Built natively in SwiftUI and AppKit to stay silent in the background until something changes:

| Metric | Measured Idle Usage |
|---|---|
| **CPU** | `0.0%` |
| **GPU** | `0%` |
| **Memory (RAM)** | `~18 MB` |
| **Disk I/O** | `0 B/s` |
| **Energy Impact** | `0.0` |

**How it stays near zero at idle:**
- **Event-driven menu bar updates** — Schedules a single one-shot timer for the next real visual boundary (countdown minute tick, hour-dot change, day rollover, or midnight) instead of waking on a fixed loop.
- **Appearance-adaptive 2x bitmap caching** — Pre-renders crisp light and dark sRGB bitmaps only when the visual snapshot actually changes, avoiding CoreUI redraw loops and KVO churn.
- **14-day CLI & plan caching** — Caches resolved executable paths, Node tool folders, and plan metadata across launches (overridden immediately on manual `⌘R` refresh).
- **Running-app awareness & daily ledger** — Skips unnecessary subprocess spawns for inactive providers and avoids polling banked reset endpoints more than once a day.

---

## Privacy & Security

- **100% Local Execution** — Runs completely on your Mac using your own installed CLIs and existing local sessions.
- **Zero Telemetry & Zero Backend** — No analytics, crash reporters, external servers, or third-party data transmission.
- **No Plaintext Credential Storage** — Never stores or logs API keys, passwords, or OAuth tokens. Banked-reset reads rely on your local CLI session/Keychain read-only and never refresh or persist secrets.
- **Read-Only Quota Checks** — Fetching usage metrics never spends a Codex or Claude banked reset.
- **Minimal Permissions** — Does not request Accessibility, Screen Recording, or Input Monitoring permissions.

---

## How Each Agent Is Read

| Agent | Source | Reset Times |
|---|---|---|
| **Codex** | Runs `codex app-server` (JSON-RPC over stdin/stdout): `initialize` → `account/read {refreshToken: false}` → `account/rateLimits/read` | Exact (`resetsAt`) + banked resets |
| **Claude** *(primary)* | Runs a standalone signed-in `claude` CLI with `--input-format stream-json` (`initialize` → `get_usage`). No prompt, tools, MCP servers, or hooks run; banked grants use the local Keychain credential read-only | Exact (`resets_at`) + banked resets |
| **Claude** *(fallback)* | `~/Library/Application Support/Claude/plan-usage-history.json`, written by the Claude desktop app while its menu bar icon is enabled | Estimated from history (marked with `~`) |
| **Antigravity** | Local CLI / language server status (`GetUserStatus`) using `~/.gemini/antigravity/daemon/hub_*.json` | Exact per-model `resetTime` |

---

## Requirements & Quick Build / Install

### Requirements

- **macOS 14.0 (Sonoma)** or later
- **Swift 5.9+** / Xcode Command Line Tools (`xcode-select --install`)
- One or more signed-in CLIs: `claude`, `codex`, or `antigravity`

### Build & Install

```bash
git clone https://github.com/BPDRED/AgentUsageBar.git
cd AgentUsageBar
./build.sh --install
```

`./build.sh --install` compiles a release binary, bundles `./build/Agent Usage Bar.app` with app and provider icons, copies it to `~/Applications`, and launches it.

### Other Useful Commands

```bash
./build.sh                                    # Build ./build/Agent Usage Bar.app without installing
.build/release/AgentUsageBar --dump           # Print live readings to the terminal
.build/release/AgentUsageBar --test-autostart # Run the auto-start scheduler self-test (sends nothing)
```

---

## License

Modelled on the AI-agents module of [vorssaint-utils](https://github.com/vorssaint/vorssaint-utils). Parts of the codebase adapted from it (the CLI line channel, Claude/Codex readers, and tool-folder discovery) retain the **GPL-3.0-or-later** license. Antigravity support, the Priority dashboard, banked-reset ledger, and UI redesign are original additions.
