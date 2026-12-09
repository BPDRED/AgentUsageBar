<p align="center">
  <img src="Resources/icons/app-icon.svg" width="84" alt="Agent Usage Bar icon" />
</p>

<h1 align="center">Agent Usage Bar</h1>

<p align="center">
  Native macOS menu bar tracker for <strong>Claude</strong>, <strong>Codex</strong>, and <strong>Antigravity</strong> — live 5-hour &amp; weekly quotas, multi-account support, daily banked-reset ledger, smart running-app polling, and a built-in zero-permission menu bar icon hider.
</p>

<p align="center">
  <code>macOS 14+</code> &nbsp;·&nbsp; <code>SwiftUI &amp; AppKit</code> &nbsp;·&nbsp; <code>0.0% Idle CPU</code> &nbsp;·&nbsp; <code>~12 MB RAM</code> &nbsp;·&nbsp; <code>100% Local</code> &nbsp;·&nbsp; <code>Zero Permissions</code>
</p>

<p align="center">
  <a href="#glanceable-menu-bar">Menu Bar</a> ·
  <a href="#built-in-menu-bar-icon-hider">Icon Hider</a> ·
  <a href="#panel-views--features">Panel Views</a> ·
  <a href="#performance--resource-usage">Performance</a> ·
  <a href="#privacy--security">Privacy</a> ·
  <a href="#requirements--install">Install</a>
</p>

<p align="center">
  <img src="docs/screenshots/demo-panel-walkthrough.gif" width="384" alt="Agent Usage Bar panel walkthrough" />
</p>

---

## Glanceable Menu Bar

Live quotas sit unobtrusively in your macOS menu bar with appearance-adaptive rendering across light and dark bars. Corner dots warn when a 5-hour window is winding down, red indicators flag quotas under 30% or banked resets expiring within 6 days, and depleted slots swap cleanly to their exact reset time.

<p align="center">
  <img src="docs/screenshots/menubar-guide.png" width="760" alt="How the Agent Usage Bar menu bar label works across light/dark bars, hour dots, weekly progress bars, and warnings" />
</p>

---

## Built-In Menu Bar Icon Hider

Keep extra status icons out of sight without running a separate menu bar manager app. Enabling **Hide other icons** adds a subtle `‹` divider to your menu bar that collapses any icons to its left off-screen by widening a native `NSStatusItem` spacer — with zero background polling.

<p align="center">
  <img src="docs/screenshots/hider-step-1-setup.png" width="760" alt="Step 1: Hold Command and drag icons left of the divider, then click it to hide" /><br />
  <img src="docs/screenshots/hider-step-2-hidden.png" width="760" alt="Step 2: Divider widens across the display width, pushing hidden icons cleanly off-screen" /><br />
  <img src="docs/screenshots/hider-step-3-reveal.png" width="760" alt="Step 3: Right-click or Option-click the usage bar to reveal icons, with optional auto-rehide" />
</p>

| Action | How It Works |
|---|---|
| **Add icons to hide** | Turn on **Show hidden icons / Hide other icons** in Settings (or click the footer divider button) to place `‹` in your menu bar. Then hold **`⌘`** and drag any menu bar icon **to the left of `‹`** to add it to the hidden group (`⌘`-drag it back to the right of `‹` anytime to keep it always visible). |
| **Hide** | Click `‹` in the menu bar (or `›` in the panel footer). The divider widens across the full display width, pushing every icon to its left cleanly off-screen. |
| **Reveal** | **Right-click** or **`⌥`-click** the Agent Usage Bar menu bar item (or click `‹` in the panel footer). |
| **Auto-rehide** | Pick `10s`, `15s`, `30s`, or `Never` in Settings to collapse hidden icons automatically after you finish using them. |
| **Zero permissions** | Stores icon positions natively via macOS `NSStatusItem Preferred Position` defaults — no Accessibility, Screen Recording, or event taps needed. |

---

## Panel Views & Features

| Priority Dashboard | All Usage |
|:---:|:---:|
| ![Priority View](docs/screenshots/panel-priority.png) | ![All Usage View](docs/screenshots/panel-all-usage.png) |

| Settings &amp; Profiles | Add Account (Installed CLIs Only) |
|:---:|:---:|
| ![Settings View](docs/screenshots/panel-settings.png) | ![Add Account Provider Selection](docs/screenshots/panel-add-account.png) |

- **Priority & All Usage Views** — Pin key accounts to **Priority** for a compact dashboard with weekly progress rings with the weekly percentage shown inline beside each provider name, drag-to-reorder handles, reset timestamps, and banked reset pills — or switch to **All Usage** for full Session, Weekly, and expandable Antigravity **Claude & GPT** buckets.
- **Subtle Subscription Expiry Tracking** — A centered, low-contrast `X days · dd Mon` footer on each **All Usage** card (muted red when under 7 days remain). Codex's plan end date is read automatically from its local `auth.json` ID token; Claude and Antigravity support recurring monthly due days (`1–31`) or exact dates per account. **Double-click** any card to hide or reveal that card's date individually; **hold 2 seconds** on Claude or Antigravity to edit its monthly due day inline (or on Codex to show an auto-sync hint), or manage dates anytime via the calendar button in **Settings**.
- **Guided Multi-Account Setup** — Click `+` to open **Add Account**: only providers whose CLI (`claude`, `codex`, or `agy`) is installed on your Mac appear in the list. Select one, enter a unique label, and launch its isolated local config directory (`~/.config/agent-usage-bar/...`) directly from the panel. Manage visibility, ordering, renaming, and menu bar grouping per profile.
- **Banked Reset Tracking with Daily Local Ledger** — Logs banked limit resets locally in `~/Library/Application Support/AgentUsageBar/resets-log.json`, calculating remaining expiration days offline and reconciling remotely at most once per day (or when you click Refresh / press `⌘R`). Expiring resets under 7 days highlight in red.
- **Smart Running-App-Aware Polling** — Detects open AI desktop apps and active CLI processes with zero subprocess overhead. Running providers refresh on your chosen cadence (`30m`, `15m`, `5m`, `3m`, `1m`, or `Live`), while idle providers throttle down to 15 minutes with per-account failure backoff.
- **Auto-Start for 5-Hour Windows** — Per-account `5h` auto-start buttons can trigger the next 5-hour session automatically when one opens using that agent's own CLI, guarded against exhausted weekly quotas, stale cached readings, duplicate sends, macOS wake events, and retries, with distinct status/warning indicators when sign-in is required (and `--test-autostart` dry-run verification).
- **Disconnected CLI Detection & One-Click Reconnect** — Whenever **Claude**, **Codex**, or **Antigravity** CLI is signed out (including when Claude falls back to app history), its card in **All Usage** and row in **Priority** visibly gray out with a **Signed out** indicator and a full-contrast **Reconnect** button that opens Terminal and immediately executes the provider's sign-in command (`claude auth login`, `codex login`, or `agy`, preserving any sandboxed profile directories).

---

## Performance & Resource Usage

Built natively in SwiftUI and AppKit to stay completely quiet between checks:

| Metric | Measured Idle Impact |
|---|---:|
| **CPU** | `0.0%` |
| **GPU** | `0%` |
| **Memory (RAM)** | `~12 MB` *(~23 MB post-panel)* |
| **Disk I/O** | `0 B/s` |
| **Energy Impact** | `0.0` |

- **Event-driven menu bar scheduling** — Arms a single one-shot timer for the next real visual boundary (countdown minute tick, hour-dot transition, day rollover, or midnight) instead of polling every 60 seconds.
- **Pre-rendered appearance-adaptive 2x sRGB bitmaps** — Draws light and dark status bar images once per state change with snapshot equality checks, avoiding CoreUI redraw loops and KVO overhead.
- **Lazy panel teardown & display-width hider** — Creates the SwiftUI panel only while open, releases its window and backing store immediately on close, and sizes the menu bar hider spacer to the active display width.
- **14-day CLI path & plan caches + daily ledger** — Caches resolved executable paths, Node tool folders, and Antigravity plan metadata across launches (bypassed immediately on manual `⌘R` refresh) and skips redundant banked-reset API calls.

---

## Privacy & Security

- **100% Local** — Runs entirely on your Mac using your own installed CLIs and existing local sessions.
- **Zero Telemetry & Zero Backend** — No analytics, crash reporters, remote servers, or third-party data collection.
- **No Plaintext Credential Storage** — Never stores or logs API keys, passwords, or OAuth tokens. Read-only banked-reset checks use your existing local Keychain/CLI auth in-memory without refreshing or persisting secrets.
- **Read-Only Quota Checks** — Reading usage limits never spends a Codex or Claude banked reset.
- **Minimal Permissions** — Requires zero Accessibility, Screen Recording, or Input Monitoring permissions.

---

## How Each Agent Is Read

| Agent | Local Data Source | Quotas &amp; Reset Times |
|---|---|---|
| **Codex** | `codex app-server` JSON-RPC over stdin/stdout (`initialize` → `account/read {refreshToken: false}` → `account/rateLimits/read`) | Exact 5h &amp; Weekly (`resetsAt`) + banked resets + subscription expiry (local `auth.json`) |
| **Claude** *(primary)* | Signed-in `claude` CLI with `--input-format stream-json` (`initialize` → `get_usage`; no prompt, tools, MCP, or hooks) + local Keychain banked-grant read | Exact 5h &amp; Weekly (`resets_at`) + banked resets |
| **Claude** *(fallback)* | `~/Library/Application Support/Claude/plan-usage-history.json` (written by the Claude app while its menu bar icon is enabled) | Estimated from local history (`~`) |
| **Antigravity** | Local CLI / language server status (`GetUserStatus`) discovered via `~/.gemini/antigravity/daemon/hub_*.json` | Exact per-model `resetTime` (Gemini + optional Claude/GPT) |

---

## Requirements & Install

### Requirements

- **macOS 14.0 (Sonoma)** or later
- **Swift 5.9+** / Xcode Command Line Tools (`xcode-select --install`)
- One or more signed-in CLIs: `claude`, `codex`, or `antigravity`

### Quick Build & Install

```bash
git clone https://github.com/BPDRED/AgentUsageBar.git
cd AgentUsageBar
./build.sh --install
```

`./build.sh --install` compiles a release build, packages `build/Agent Usage Bar.app` with app and provider icons, installs it to `~/Applications`, and launches it.

### Useful Commands

```bash
./build.sh                                    # Build ./build/Agent Usage Bar.app without installing
.build/release/AgentUsageBar --dump           # Print live quota readings in the terminal
.build/release/AgentUsageBar --test-autostart # Run the auto-start scheduler self-test (sends nothing)
```

---

## License

Released under the **MIT License** — see [LICENSE](LICENSE) for full details. Third-party asset notice: `Resources/icons/codex-mark.svg` is sourced from `@lobehub/icons-static-svg` (MIT).
