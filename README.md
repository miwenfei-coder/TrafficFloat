<p align="center">
  <img src="Resources/AppIcon.png" width="112" height="112" alt="FLOW icon" />
</p>

<h1 align="center">FLOW</h1>

<p align="center">
  A lightweight macOS menu bar monitor for AI model activity, subscription quotas, Codex pool health, and optional VPN throughput.
</p>

<p align="center">
  <strong>English</strong> | <a href="README.zh-CN.md">简体中文</a>
</p>

---

## Memory on one or two Macs

The optional watcher runs independently every 30 seconds, even after FLOW quits. It requires macOS Command Line Tools with `/usr/bin/python3`. Install FLOW.app in your Applications folder first. Quit FLOW before setup and reopen it after each change. Adjust the path if installed in /Applications.

```sh
setup="$HOME/Applications/FLOW.app/Contents/Resources/memory/setup_flow.py"
/usr/bin/python3 -IB "$setup" install
```

This starts **local-only** monitoring. Each Mac shows pressure, RAM capacity, swap in use and the three largest processes by macOS top MEM. That footprint can exceed physical RAM. A failed peer read shows Offline and clears the previous reading. Samples older than 90 seconds are stale and cannot alert.

Failed measurements get one retry. Three consecutive incomplete samples trigger a monitor fault. Two consecutive successful samples confirm recovery and trigger one recovery notice. Critical memory pressure can still alert without a process list. The local diagnostics file `~/.local/state/flow-memory/diagnostics.jsonl` holds up to 128 entries with timestamps, stage, duration, outcome and attempt number. It omits process names, PIDs, command lines and error text.

For two-way monitoring, install the watcher on both Macs. Use existing trusted SSH aliases that already work without prompts in each direction. Check host keys separately before connecting. On A choose B’s alias and on B choose A’s alias. Replace the example below with the actual alias on each machine.

```sh
/usr/bin/python3 -IB "$setup" peer other-mac
```

FLOW does not edit SSH settings, grant access, or open a listener. The alias uses your existing SSH configuration and permissions. Every 20 seconds, FLOW requests only the peer's fixed summary. It contains sample time, pressure, RAM, swap, the three process names, PIDs and footprints, plus short alerts that may name another process. No command lines or file paths are collected. Peer alerts arrive only while connected. The local watcher stores private summaries under `~/.local/state/flow-memory/` and notifies independently if FLOW does not claim an alert within five seconds. It never stops a process.

Critical pressure alerts immediately, warning pressure after two samples. Process alerts cover growth of at least 2 GiB in about a minute at 8 GiB or more, two samples at 24 GiB or more, or a footprint over RAM capacity. Swap alone does not trigger alerts. Repeated alerts have a 30-minute cooldown unless severity increases.

To stop reading the other Mac, quit FLOW and run the first command. To remove the watcher instead, run the second. Uninstall archives the job and state in Trash. Uninstall before upgrading the watcher, then reinstall and reselect your peer.

```sh
/usr/bin/python3 -IB "$setup" local
/usr/bin/python3 -IB "$setup" uninstall
```

## Features

- **Menu bar dual-arc rings (`F O G C`)**: Each enabled model renders a crisp dual-arc ring (upper arc = 5h window, lower arc = 7d window) that lights up when active — blue (working), orange (waiting for confirmation), green (just completed), red (error).
- **Per-ring hover preview card**: Move your cursor over any ring in the menu bar to inspect that model's active/waiting conversations, quotas, and Codex account status **without clicking or stealing window focus**.
- **One-screen dashboard popover**: Left-click the menu bar icon to see active threads directly inside each model card (click any row to bring T3 Code or Antigravity to the front), quota bars, today's model usage, and service egress countries.
- **Codex pool & 429 alerts**: Optional integration with Magpie watches for blocked pools, unrecovered Codex 429s within 15 minutes (even if a request falls back to Gemini), and near-cap enabled accounts — with a 25-second startup/wake grace period to avoid false alarms.
- **Configurable & bilingual**: Toggle individual model rings, customize badges and display names, switch UI language (`System Default` / `中文` / `English`), and turn off any data source you don't use.
- **Optional desktop float**: Menu-bar-only by default; toggle the floating glass strip back on anytime from Settings or the popover footer.

## Requirements

- macOS 26.0+
- Xcode 26+ Command Line Tools (required for macOS 26 Liquid Glass `glassEffect`)
- **All data sources are optional** — FLOW runs cleanly even if you only use one or two of the tools below.

## Quick Start

### Downloads and compatibility

Download the Apple Silicon archive from [FLOW v1.1.1](https://github.com/miwenfei-coder/TrafficFloat/releases/tag/v1.1.1) and verify its SHA-256. Quit the old version and copy FLOW.app to your user Applications folder. Keep the previous app for rollback. Both share preferences and an instance lock. The app is ad-hoc signed and not notarized.

### Option B — Build from Source

```sh
git clone https://github.com/miwenfei-coder/TrafficFloat.git
cd TrafficFloat

# Run unit tests
swift test

# Build, ad-hoc sign, and install into ~/Applications/
./build-app.sh ~/Applications/FLOW.app

# Launch
open ~/Applications/FLOW.app
```

Optional: enable or disable Launch at Login from the CLI (or inside **Settings**):

```sh
~/Applications/FLOW.app/Contents/MacOS/TrafficFloat --login-item on
~/Applications/FLOW.app/Contents/MacOS/TrafficFloat --login-item off
```

## Configure for Your Own Models & Tools

Open **Settings…** from the popover footer or right-click menu.

### 1. Model Rings (Enable / Rename / Customize Badges)

You can independently enable/disable each of the 4 ring slots, change its 1–2 character menu bar badge, and rename its card title (click **Reset Defaults** anytime):

| Default Badge | Slot Key | Default Title | Typical Data Source |
| --- | --- | --- | --- |
| `F` | `factory` | `Factory` | Magpie quota & usage + T3 Code active runs |
| `O` | `codex` | `OpenAI` | Magpie Codex pool, 429 logs & T3 Code active runs |
| `G` | `agy-cli` | `Gemini` | Local Antigravity daemon & T3 Code active runs |
| `C` | `seoul-claude` | `Claude` | Local `~/.claude` or optional remote host over SSH |

### 2. Optional Data Sources

Every integration degrades gracefully when absent — no crashes and no false red alerts:

| Data Source | What It Provides | Required? |
| --- | --- | --- |
| **Magpie** (`~/.local/bin/magpie`, `~/.config/magpie/`) | Subscription quotas, today's request/token counts, Codex pool & 429 alerts | Optional |
| **T3 Code** (`~/.t3/userdata/statev2.sqlite`, read-only) | Active/waiting conversation titles & local turn counts | Optional |
| **Antigravity** (local daemon) | Live Gemini 5h/7d quotas and running status | Optional |
| **Claude Code** (local `~/.claude` or remote SSH) | Live session status & today's turn count (timestamps only) | Optional |
| **FlClash** (`com.oixcloud.clash` / `com.follow.clash`) | VPN plan cache, live throughput (controller or TUN fallback), active egress node | Optional |

### 3. Optional: Remote Claude Code over SSH

By default, **Remote Claude SSH host** is blank, so FLOW reads your local `~/.claude` folder directly without using SSH.

To monitor Claude Code running on a remote machine:

1. Copy [`scripts/remote-claude-status.example.py`](scripts/remote-claude-status.example.py) to the remote host as `~/.claude/scripts/read-trafficfloat-status.py`.
2. Lock down permissions:
   ```sh
   chmod 0500 ~/.claude/scripts/read-trafficfloat-status.py
   ```
3. Ensure passwordless SSH works (`ssh -o BatchMode=yes your-host "python3 ~/.claude/scripts/read-trafficfloat-status.py"`).
4. In FLOW **Settings → Data Sources**, enter `your-host` and the script path. Configure custom SSH ports or options in `~/.ssh/config` (the host field accepts safe aliases or `user@host` without `:port`).

### 4. Language & Privacy Settings

- **Language**: `System Default`, `中文`, or `English` under **Settings → Appearance & Language**.
- **Codex Account Aliases** (advanced): By default, accounts display generic labels (`Account 1` / `Account 2` in English, `1 号` / `2 号` in Chinese) with zero plaintext emails anywhere in UI, logs, or state files (numbering follows current enabled/disabled pool order). To assign fixed friendly labels, add `codexAccountAliases` mapping the 16-char lowercase SHA-256 hex prefix of each normalized email inside `~/Library/Application Support/TrafficFloat/settings.json`:
  ```json
  {
    "codexAccountAliases": {
      "<first-16-hex-of-sha256(lowercase-email)>": "Account 1"
    }
  }
  ```
- **Local Claude Quota Cache** (optional): When monitoring local Claude Code without SSH, FLOW checks `~/.claude/state/claude-quota.json` with schema `{"readAt": "<ISO8601|epoch>", "model": "<name>", "windows": [{"name": "5 hours", "usedPercent": 42.5, "resetsAt": "<ISO8601|epoch|null>"}]}` (optional; session status and today's turn count work without it).

## Privacy & Security

- **Local config parsing only**: Never reads `~/.claude/.credentials.json`. Reads only specific fields from `~/.config/magpie/providers.json` (cap settings), `~/.claude.json` (plan type and masked email prefix), and numeric `timestamp` values from `~/.claude/history.jsonl` (ignoring message bodies).
- **Local daemon tokens stay local**: If FlClash or Antigravity is running, their local controller secret / CSRF token is read solely in memory to authenticate `127.0.0.1` requests and is never stored, logged, or sent externally.
- **Email redaction**: Dynamic titles, tooltips, and state files mask emails automatically.
- **Strict input validation**: Remote SSH hosts and script paths are character-allowlisted and passed after `--` to avoid flag/shell injection.
- **Read-only local databases**: T3 Code and FlClash SQLite databases are opened strictly with `SQLITE_OPEN_READONLY`.
- **Single-instance lock**: Uses `flock` on `~/Library/Application Support/TrafficFloat/instance.lock`.

## Runtime Data

All user settings and logs live locally in `~/Library/Application Support/TrafficFloat/`:

- `settings.json` (`0600`) — UI preferences, model slots, data source toggles, optional SSH host & aliases
- `events.jsonl` (`0600`) — alert history
- `quota-alerts.json` / `codex-alert-state.json` (`0600`) — deduplication & cooldown state

## Development

```sh
swift test
git diff --check
python3 -m py_compile scripts/remote-claude-status.example.py
```

See [`AGENTS.md`](AGENTS.md) for repository layout, [`work-log.md`](work-log.md) for release notes, and [`LICENSE`](LICENSE) (MIT) for licensing.
