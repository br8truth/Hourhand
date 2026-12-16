# Hourhand

A native macOS 26+ time tracker built with SwiftUI Liquid Glass, animated perceptual `MeshGradient` themes, durable SQLite WAL + append-only event ledger storage, invoice-ready CSV/PDF/JSON export, a companion CLI (`hourhand-cli`), and optional background auto-tracking for Orca agent worktrees.

Inspired by native macOS time trackers and designed from the ground up for macOS 26 Tahoe with zero external Swift package dependencies.

<p align="center">
  <img src="docs/screenshots/timelog.png" alt="Hourhand Time Log — macOS 26 Liquid Glass UI with live active timer, multi-day entries, and Auto-tracked badges" width="900" />
</p>

## Download for macOS

<p align="center">
  <a href="https://github.com/br8truth/Hourhand/releases/latest/download/Hourhand-1.1.0-arm64.dmg">
    <img src="https://img.shields.io/badge/Download_for_macOS-Hourhand_v1.1.0_(.dmg)-0A84FF?style=for-the-badge&logo=apple&logoColor=white" alt="Download Hourhand v1.1.0 for macOS (.dmg)" />
  </a>
</p>

<p align="center">
  <a href="https://github.com/br8truth/Hourhand/releases/latest/download/Hourhand-1.1.0-arm64.dmg"><strong>Direct Download: Hourhand-1.1.0-arm64.dmg</strong></a>
  &nbsp;·&nbsp;
  <a href="https://github.com/br8truth/Hourhand/releases/latest">All Releases &amp; SHA-256 Checksum</a>
  <br />
  <sub>Requires macOS 26.0+ (Tahoe) on Apple Silicon. Includes <code>hourhand-cli</code> bundled inside <code>Hourhand.app/Contents/Helpers/</code>.</sub>
</p>

### Install in 3 Steps

1. **Download** [`Hourhand-1.1.0-arm64.dmg`](https://github.com/br8truth/Hourhand/releases/latest/download/Hourhand-1.1.0-arm64.dmg).
2. **Open the `.dmg`** and drag **Hourhand** into your **Applications** folder.
3. **First launch:** Because the prebuilt `.dmg` is ad-hoc signed (not notarized with a paid Apple Developer ID), macOS Gatekeeper may warn on first open. Either **Right-click → Open** on `/Applications/Hourhand.app`, or clear the quarantine attribute in Terminal:
   ```bash
   xattr -cr /Applications/Hourhand.app
   ```

> **Optional CLI symlink:** To use the bundled `hourhand-cli` from your terminal, symlink it onto your `PATH`:
> ```bash
> mkdir -p ~/.local/bin && ln -sf /Applications/Hourhand.app/Contents/Helpers/hourhand-cli ~/.local/bin/hourhand-cli
> ```

---

### Or Build from Source

Install Hourhand on **macOS 26+ (Tahoe)** with a single command (requires Xcode Command Line Tools — `xcode-select --install`):

```bash
curl -fsSL https://raw.githubusercontent.com/br8truth/Hourhand/main/install.sh | bash
```

This builds Release binaries from source and installs:
- **`/Applications/Hourhand.app`** — Native macOS 26 Liquid Glass app with HIG-aligned themed Dock icons
- **`~/.local/bin/hourhand-cli`** — Companion CLI for scripting, status, exports, and vault maintenance
- **Optional Orca auto-tracker LaunchAgent** ([`Scripts/orca-watcher.py`](./Scripts/orca-watcher.py)) — Installed automatically only if Orca is detected on your Mac

> Want to inspect the script before running it? Read [`install.sh`](./install.sh) directly.

#### Manual Clone & Build

Prefer to clone and build yourself?

```bash
git clone https://github.com/br8truth/Hourhand.git
cd Hourhand
./Scripts/bundle-app.sh
```

To package a standalone drag-to-Applications `.dmg` installer yourself:

```bash
./Scripts/build-dmg.sh --version 1.1.0
```

> **Note:** On macOS setups with Command Line Tools only (without full Xcode), `bundle-app.sh` and `build-dmg.sh` automatically select `/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk` if present. To sign with a custom Developer ID certificate instead of ad-hoc signing, set `HOURHAND_CODESIGN_IDENTITY="Developer ID Application: ..."`.

## Screenshots

| **Time Log & Active Timer** | **Interactive Period Analytics** |
| :---: | :---: |
| ![Time Log](docs/screenshots/timelog.png) | ![Analytics](docs/screenshots/analytics.png) |
| **Live Export Preview & Custom Columns** | **Themes, Appearance & Durability Vault** |
| ![Export](docs/screenshots/export.png) | ![Settings](docs/screenshots/settings.png) |

## Features

- **macOS 26+ Liquid Glass UI & Live 1-Second Menu Bar Clock** — Native SwiftUI interface with unified Liquid Glass toolbars, an isolated 1-second live ticking menu bar timer (`MenuBarClockModel`), quick switcher (`⌘K`), and undo/redo support (`⌘Z` / `⇧⌘Z`).
- **Drag-and-Drop Timer Merge** — Drag any time entry onto another same-client, same-day entry to combine them atomically with a live Liquid Glass hover preview and 1-click Undo.
- **Auto-Save Popovers** — Zero Save buttons: inline editor popovers across Time Log, Clients, Log Templates, and Automation Rules save live and on click-away, paired with a compact hover-red Delete icon.
- **6 Animated Perceptual `MeshGradient` Themes & Matching Dock Icons** — *Aurora*, *Ocean*, *Dusk*, *Forest*, *Warm Sand*, and *System* themes with procedurally generated, macOS HIG-aligned Concept B Dock icons (`Scripts/generate-icon.swift`) that update dynamically with your active theme.
- **49 Custom Phosphor Duotone Icons** — Hand-crafted SwiftUI `Shape` vector icons (`Sources/HourhandApp/PhosphorIcons.swift`) rendered with duotone depth and crisp Retina fidelity.
- **Simultaneous Multi-Timer Support & Resume Today** — Run manual and automated timers concurrently without overwriting each other, pause/resume individually, or click **Resume Today** on any completed entry to continue tracking seamlessly.
- **Log Templates, Clients & Analytics** — Organize work by client and reusable Log Templates with per-client or per-task hourly rates, configurable billing rounding intervals, and interactive period analytics.
- **Customizable CSV, PDF & JSON Exports** — Live-preview timesheet exporter with drag-and-drop column ordering, editable column titles, configurable time formatting/grouping, CSV formula-injection neutralization, and client-aware filenames.
- **Crash-Safe Durability Vault** —
  - SQLite in `WAL` mode with `PRAGMA foreign_keys = ON` and strict `0600`/`0700` file permissions.
  - Append-only `events.jsonl` audit ledger flushed with `F_FULLFSYNC` on every mutation.
  - Automated 14-snapshot tiered backups (local + optional iCloud Drive) with one-click integrity verification (`PRAGMA integrity_check`).
- **Companion CLI (`hourhand-cli`)** — Scriptable timer control, seeding, status queries, exports, backups, and database verification.
- **Optional Orca Auto-Tracker (`Scripts/orca-watcher.py`)** — Lightweight background `LaunchAgent` that polls `orca worktree ps` (no Accessibility permissions or screen capture), starts/stops auto timers per rule, summarizes session work into concise invoice-ready notes, and strictly obeys the **Hands-Off Rule** (never modifies or stops manual timers).

## Requirements

- **macOS 26.0+** (Tahoe)
- **Swift 6.2+** / Xcode Command Line Tools (`swift build`, `swift test`)
- **Python 3** (standard library only — required only if using the optional Orca auto-tracker)

## Running Tests

```bash
# Swift unit & integration tests (HourhandCore, CLI security, durability, billing parity, exporters)
swift test

# Python unit tests for the optional Orca auto-tracker
python3 -m unittest Scripts/test_orca_watcher.py
```

## CLI Usage (`hourhand-cli`)

`hourhand-cli` operates directly on the shared Hourhand SQLite database and event ledger:

```bash
# Check active timers (human-readable or JSON)
hourhand-cli status
hourhand-cli status --json

# Seed clients, tasks, and automation rules from a JSON file
hourhand-cli seed --file examples/seed.example.json

# Start, pause, resume, and stop timers
hourhand-cli start --client "Acme Corp" --task "Feature Development" --note "Implement checkout flow"
hourhand-cli pause
hourhand-cli resume
hourhand-cli stop

# Log a completed entry directly
hourhand-cli add \
  --client "Globex" \
  --task "Design Review" \
  --start "2026-12-15T14:00:00Z" \
  --end "2026-12-15T15:30:00Z" \
  --note "Review Q1 component specs"

# Export reports (csv | json | summary | pdf)
hourhand-cli export --format csv --out ./timesheet.csv --client "Acme Corp"
hourhand-cli export --format pdf --out ./timesheet.pdf --from "2026-12-01T00:00:00Z" --to "2026-12-31T23:59:59Z"

# Vault maintenance
hourhand-cli backup --json
hourhand-cli verify --json
```

See [`examples/seed.example.json`](examples/seed.example.json) for a sample seed payload.

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `⌘N` | New Time Entry |
| `⌘K` | Quick Switcher |
| `⌘E` | Open Export View |
| `⇧⌘E` | Quick Export CSV |
| `⇧⌘B` | Back Up Vault Now |
| `⌘Z` / `⇧⌘Z` | Undo / Redo |
| `⌘,` | Settings & Vault |
| `⌘1` | Time Log |
| `⌘2` | Log Templates |
| `⌘3` | Clients |
| `⌘4` | Export |
| `⌘5` | Analytics |

## Architecture Overview

Hourhand is structured as a zero-dependency Swift Package (`Package.swift`) with three targets and a companion script suite:

```text
Hourhand/
├── install.sh               # One-line macOS quick installer
├── Package.swift
├── Sources/
│   ├── HourhandCore/        # Shared domain library (linked against system libsqlite3)
│   │   ├── Models.swift     # Clients, Tasks, TimeEntries, AutomationRules, ExportConfig
│   │   ├── Database.swift   # SQLite WAL engine, schema migrations, integrity checks
│   │   ├── EventLedger.swift# Append-only F_FULLFSYNC events.jsonl audit log
│   │   ├── BackupManager.swift # 14-snapshot tiered local + iCloud Drive backups
│   │   ├── HourhandStore.swift # Multi-timer state machine, Hands-Off Rule, Resume Today
│   │   ├── Exporters.swift  # CSV (formula-safe), PDF (CoreGraphics), JSON, Summary
│   │   └── DurationParser.swift # Natural duration parsing ("1h 30m", "1.5h", "90m")
│   ├── HourhandApp/         # Native macOS 26 SwiftUI Liquid Glass application
│   │   ├── HourhandApp.swift, ContentView.swift, AppViewModel.swift
│   │   ├── TimeLogView.swift, ClientsTasksView.swift, AnalyticsView.swift
│   │   ├── ExportView.swift, AutomationView.swift, VaultSettingsView.swift
│   │   ├── ThemeBackgroundView.swift, PhosphorIcons.swift, ColorHex.swift
│   └── HourhandCLI/         # Companion CLI executable (`hourhand-cli`)
│       └── main.swift
├── Scripts/
│   ├── build-dmg.sh         # Release .dmg drag-to-Applications installer packager
│   ├── bundle-app.sh        # Release build, icon generation, codesign, install
│   ├── generate-icon.swift  # Procedural macOS HIG Concept B .icns & theme PNG generator
│   ├── orca-watcher.py      # Optional Orca worktree auto-tracker daemon
│   └── test_orca_watcher.py # Unit tests for watcher summarization & Hands-Off Rule
├── Tests/HourhandCoreTests/ # Comprehensive Swift Testing suite
└── examples/
    └── seed.example.json    # Sample clients, tasks, and automation rule config
```

## Attribution

- **Phosphor Icons** — Duotone icon vector paths are adapted from [Phosphor Icons](https://phosphoricons.com), licensed under the [MIT License](https://github.com/phosphor-icons/core/blob/main/LICENSE).

## License

MIT License — see [`LICENSE`](LICENSE) for details.
