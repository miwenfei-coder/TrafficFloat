# FLOW work log

## v1.1.1

Added bounded retries, private diagnostic records, independent pressure alerts and two-sample recovery. Updated panel states and regression coverage.

## v1.1.0

FLOW adds an optional local memory watcher, peer summaries over existing SSH, offline timestamps and alert deduplication. See both READMEs for setup and removal.

## 2026-12-24 — v1.0.0 public release

- **Menu bar status rings & hover preview**: Persistent macOS top menu bar item (`NSStatusItem` + `NSPopover`) displaying up to 4 dual-arc progress rings (`F` / `O` / `G` / `C`, customizable badges/names/toggles) with live ambient states (idle, working, waiting, completed, error). Hovering any ring shows a non-activating preview card without stealing focus; left-click opens the one-screen dashboard popover; right-click opens quick actions.
- **Integrated Codex pool & 429 alerts**: Optional Magpie integration monitors blocked pools, unrecovered Codex 429s within 15 minutes (even across fallbacks), and near-cap enabled accounts, with a 25-second startup/wake grace period and SHA-256-anonymized account labels.
- **Configurable & bilingual EN/ZH**: Added `Localization.swift` (`auto`, `zh`, `en`), `CoreLanguage`, `ModelSlotConfig`, and data source toggles (`enableCodexAlerts`, `showVpnPlan`, optional local or SSH Claude monitoring via `scripts/remote-claude-status.example.py`), plus optional desktop glass float parity (`FloatView`).
- **Egress & privacy hardening**: Unified active FlClash bundle resolution, full `HTTPSProxy` host/port + IPv6 support on a dedicated background `egressQueue`, strict `autoEgressCheck` gating, confirmed-TUN-only direct probing, per-host SSH `ControlMaster` isolation with strict host/path validation, incremental `history.jsonl` timestamp-only cursor (invalid UTF-8 tolerant), email redaction across metadata/window names/reasons, `QuotaAlertTracker.rearmKeys` re-arming, and distributed login-item sync.
- **App icon & docs**: Added monochrome white-on-black `F O G C` macOS app icon (`Resources/AppIcon.icns`), bilingual `README.md` / `README.zh-CN.md`, and MIT `LICENSE`.
- **Verified**: 54/54 Swift unit tests passing (including zero-CJK English parity, `SystemProxyParser`, incremental cursor, redaction, and alert re-arm tests), `git diff --check` clean, Python remote template compile check passed, release build ad-hoc signed and verified.

## File map

- `Sources/TrafficFloat/` — macOS menu bar app, hover card, popover dashboard, optional desktop float, settings, and monitors.
- `Sources/TrafficCore/` — platform-independent parsers, alert trackers, `CoreLanguage`, `SystemProxyParser`, `MenuBarRingLayout`, and `LocalHistoryCursor`.
- `Tests/TrafficCoreTests/` — 54 unit tests covering core logic, privacy redaction, English parity, and edge cases.
- `scripts/` — optional remote Claude status script template (`remote-claude-status.example.py`) and visual check helpers.
- `Resources/` — macOS app icon (`AppIcon.icns`, `AppIcon.png`).
- `README.md`, `README.zh-CN.md`, `项目总结.md` — bilingual documentation and project summary.
