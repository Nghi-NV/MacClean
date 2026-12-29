# MacClean

A fast, lightweight, native macOS utility for disk cleanup, storage exploration, RAM inspection, and hardware health monitoring — built with SwiftUI and a parallel C scanner with zero external dependencies.

![MacClean — Smart Cleanup](docs/screenshots/clean.png)

## Screenshots

| Disk Explorer (Ổ đĩa) | RAM & Swap (RAM) |
| :---: | :---: |
| ![Disk Explorer](docs/screenshots/explorer.png) | ![RAM Monitor](docs/screenshots/memory.png) |

<p align="center">
  <img src="docs/screenshots/health.png" alt="Hardware Health (Sức khỏe)" width="85%" />
</p>

## Features

### Dọn dẹp (Clean)
- Categorizes reclaimable space into **Nên xóa** (safe, regenerable items pre-selected) and **Cân nhắc** (review before deleting).
- Recognizes developer & macOS clutter out of the box:
  - Trash, app caches & logs (`~/Library/Caches`, `~/Library/Logs`), stale temporary files
  - Xcode `DerivedData`, `iOS`/`watchOS` DeviceSupport (mapped to real device names), CoreSimulator devices & runtimes (removed safely via `xcrun simctl`)
  - Build artifacts: Rust `target/` (verified via `CACHEDIR.TAG` + `Cargo.toml`), Swift `.build`, Next.js `.next`, Flutter `.dart_tool`, and `node_modules`
  - Package manager caches: npm, pnpm, Bun, Gradle, Python `uv`, Flutter pub, CocoaPods
  - Browser automation caches & stale temp profiles: Playwright, Puppeteer, Selenium, Chromium
  - Android NDK, system images & AVDs
  - AI tools & local model caches: Claude, Codex, Gemini, Antigravity, Ollama, LM Studio, Hugging Face
  - Unused apps (>3 months), iPhone backups, large Downloads (>50 MB), and large files (>1 GB via Spotlight)
- **Safety checks before every deletion:**
  - Inspects running processes' working directories, arguments, and environment to skip items currently in use.
  - Only regenerable caches, build artifacts, and Trash items are permanently deleted; personal files and apps are moved to Trash.
  - Shows exact bytes reclaimed by measuring APFS container usage before and after cleanup.

### Ổ đĩa (Disk Explorer)
- Parallel, clone- and hardlink-aware scanner written in C (`getattrlistbulk`) that walks `/System/Volumes/Data` and counts APFS-cloned or hardlinked blocks only once.
- Keeps the directory tree in memory for instant drill-down navigation without re-reading the disk.
- Interactive squarified treemap color-coded by recommendation (delete / consider / keep / neutral).
- Quick-delete sheets for non-deletable parent rows, multi-select deletion, per-folder rescan, and optional administrator-privileged measurement (`du -skx`) for root-owned folders.
- Never triggers iCloud downloads while scanning (`IOPOL_MATERIALIZE_DATALESS_FILES_OFF`).

### RAM (Memory)
- Live overview of physical RAM usage (`app`, `wired`, `compressed`, `cached`) and swap overflow to disk.
- Aggregates per-app memory together with helper and system web processes via responsible PID.
- Highlights idle/swapped background processes and allows graceful quit, force quit, or `launchctl bootout` for launchd-managed services.

### Sức khỏe (Health)
- At-a-glance status tiles for free disk space, RAM pressure, NVMe SSD wear & temperature (via IOKit SMART), thermal state, battery health & cycle count, and uptime.
- Live per-core CPU utilization bars and top CPU-consuming apps/processes.
- Real-time disk read/write throughput sparklines, top I/O processes, daily write estimate, and an on-demand 1 GB uncached sequential read/write benchmark (`F_NOCACHE` + `F_FULLFSYNC`).

## Requirements

- **macOS 14.0 (Sonoma)** or later
- **Swift 5.10+** (Xcode 15.3+ or Xcode Command Line Tools) to build from source

## Download

Download the latest universal binary (Apple Silicon & Intel) from [GitHub Releases](https://github.com/Nghi-NV/MacClean/releases).

If macOS Gatekeeper blocks the first launch of an ad-hoc signed release, clear the quarantine attribute after moving **MacClean.app** to `/Applications`:

```bash
xattr -cr /Applications/MacClean.app
```

## Build & Install

```bash
# Build build/MacClean.app
./build.sh

# Build universal binary (arm64 + x86_64)
./build.sh --universal

# Build and launch
./build.sh --open

# Build, install to /Applications/MacClean.app, and launch
./build.sh --install
```

You can also override the code-signing identity (useful to keep macOS Full Disk Access permissions across rebuilds):

```bash
SIGN_ID="Apple Development: Your Name (TEAMID)" ./build.sh --install
```

To launch directly into a specific tab:

```bash
open -a MacClean --args -section explorer   # clean | memory | health | explorer
```

## Permissions

- **Full Disk Access (Recommended):** Required to measure protected folders such as `~/Library/Containers`, `~/Library/Group Containers`, and `~/Library/Safari`. Without it, MacClean skips app containers to avoid repeated macOS privacy prompts and reports unread space separately.
  - Enable in **System Settings → Privacy & Security → Full Disk Access**.
- **Administrator Privileges (Optional):** Requested via a standard macOS prompt only if you click the key button on the "Không có quyền đọc" row in Disk Explorer to measure root-owned folders using read-only `du`.

## Project Structure

```text
MacClean/
├── Package.swift               # SwiftPM manifest (CScan + MacClean, zero external deps)
├── build.sh                    # Release build, .app bundling, signing & /Applications install
├── Resources/
│   ├── Info.plist              # Bundle metadata
│   └── AppIcon.icns            # App icon
├── scripts/
│   └── make_icon.swift         # Generates AppIcon.icns programmatically
└── Sources/
    ├── CScan/                  # High-speed C engine (getattrlistbulk scanner + IOKit NVMe/disk stats)
    │   ├── include/
    │   │   ├── cscan.h
    │   │   └── chealth.h
    │   ├── cscan.c
    │   └── chealth.c
    └── MacClean/               # SwiftUI macOS app
        ├── MacCleanApp.swift   # App entry point, sidebar & navigation
        ├── CleanView.swift     # Smart cleanup UI
        ├── ExplorerView.swift  # Storage treemap & folder explorer
        ├── QuickDelete.swift   # Quick-delete sheet & feedback toast
        ├── MemoryView.swift    # RAM & swap monitor
        ├── HealthView.swift    # Hardware health, CPU & disk benchmark
        ├── Stores.swift        # ExplorerStore, MemoryStore & AppState
        ├── DiskScan.swift      # Swift wrapper over CScan + HeavyGroup definitions
        ├── Picks.swift         # Cleanup recommendation collector
        ├── Advice.swift        # Safety rules, deletion policies & InUse process check
        ├── Scanner.swift       # Path heuristics, Spotlight queries & deletion guardrails
        ├── Simulators.swift    # Xcode Simulator integration via xcrun simctl
        ├── SystemInfo.swift    # Mach/sysctl/libproc/IOKit system metrics
        ├── Models.swift        # Formatters & section definitions
        ├── Components.swift    # Reusable UI components & design tokens
        ├── Visuals.swift       # Animated RAM tank & squarified treemap
        └── WindowChrome.swift  # Custom frameless window chrome & traffic lights
```
