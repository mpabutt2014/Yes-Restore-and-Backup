# Yes Restore & Backup

**Standalone Intel Mac (`x86_64`) macOS Restore, Target Disk Mode, APFS SSV ASR Backup & Official macOS Downloader Suite**

> **Version:** `2.0.0`  
> **Author:** Muhammad Muzammal Ashraf  
> **Target Hardware:** Intel Mac Series (`x86_64`) exclusively (Apple Silicon models excluded by design)  
> **Host Requirements:** macOS 14.0+ (SwiftUI App) & macOS Recovery (`zsh` CLI) — **zero external dependencies**  
> **User & Recovery Guide (PDF):** [docs/Yes_Restore_and_Backup_User_Guide.pdf](docs/Yes_Restore_and_Backup_User_Guide.pdf)

---

## Documentation

- **[How-To Use Guide (PDF — macOS App & Recovery Environment)](docs/Yes_Restore_and_Backup_User_Guide.pdf)** — Complete 8-page operational manual covering:
  - **Part 1:** macOS Desktop App setup, 6-point Permission Manager, SSD deployment, Image Library, Official macOS Downloader, APFS SSV Backup Capture, Target Disk Mode (TDM) restore, Intel Model Rules, Audit History, and Auto App Updater.
  - **Part 2:** macOS Recovery Environment (`⌘R` / `⌥⌘R`) Terminal launch, Interactive Recovery Menu walkthrough, complete non-interactive CLI reference, safe OOBE `sysprep`, troubleshooting, and a bench technician quick cheat sheet.

---

## Overview

**Yes Restore & Backup** is a self-contained macOS SwiftUI application paired with a bundled, Recovery-ready CLI engine (`macdeploy.sh` & `sysprep.sh`). Everything required to inspect Intel Mac models, download official macOS full installers, build verified ASR-ready `.dmg` restore images, capture error-proof APFS Sealed System Volume (SSV) backups, restore Macs locally in Recovery or over **Target Disk Mode (TDM)**, manage macOS permissions, and self-update is built directly into the app bundle—no Homebrew, Python, `jq`, or third-party packages required.

---

## Key Features

### 1. Intel-Only Model Auto-Selection Engine
- Bundled catalog of **44 Intel Mac models** (`MyApp/Resources/intel_models.json` & Recovery-safe `intel_models.tsv`, spanning 2013–2020 models from macOS Big Sur through macOS Tahoe).
- Automatically detects `hw.model` (or accepts manual/TDM target selection) and maps each Intel Mac to its **latest supported macOS version** and matching `.dmg` restore image.
- Strictly enforces Intel-only guardrails to prevent accidental targeting of Apple Silicon hardware.

### 2. Dual-Mode Operation: macOS SwiftUI App + Recovery CLI
- **Native macOS App (`Yes Restore & Backup.app`)**: Full SwiftUI dashboard, menu bar monitor, live streaming console, hot-plug disk detection (`DiskArbitration`), and one-click **Deploy to External Drive**.
- **Recovery CLI Engine (`macdeploy.sh`)**: Runs directly inside macOS Recovery Terminal (where `.app` bundles cannot launch) with an interactive menu and full non-interactive subcommands:
  - `info` — Inspect Mac hardware, model ID, serial, battery cycles, and resolved macOS version
  - `restore` — Erase/format and ASR restore local internal drive with automatic model matching
  - `tdm` — Target Disk Mode restore from a host Mac onto an attached Intel Mac disk
  - `backup` — Error-proof APFS SSV ASR backup capture (`.dmg` + `asr imagescan` + SHA-256 checksum)
  - `download` / `package-installer` — Fetch official Apple full macOS installers via `softwareupdate` and package them into verified `.dmg` images
  - `sysprep` — Safe OOBE ("Hello" setup screen) preparation via `sysprep.sh`
  - `verify` / `logs` — Image integrity verification and CSV audit history

### 3. Target Disk Mode (TDM) Restore & Disk Safety Locks
- Real-time external/Thunderbolt/TDM disk discovery via `DiskArbitration` and `diskutil -plist`.
- Strict safety protections lock out the host boot disk (`/`), internal system containers, and the imaging source volume so accidental erases are blocked in both the GUI and CLI.

### 4. Merged Image Library, Backup Capture & Official macOS Downloader
- Scan external drives for `.dmg` restore images and verify integrity with native `CryptoKit` SHA-256 hashing.
- Capture clean, bootable, `asr imagescan`-verified APFS SSV backups from live or target macOS volumes.
- Discover and download official Apple full macOS installers (`softwareupdate --list-full-installers`) and convert existing `/Applications/Install macOS*.app` bundles into ASR-ready `.dmg` images.

### 5. Permission Manager
- 6-point built-in macOS diagnostics and permission manager (`PermissionManagerService.swift`):
  1. Full Disk Access (FDA)
  2. Removable Volumes Access
  3. Notification Permissions
  4. Administrator Elevation (`osascript`) test
  5. Bundled CLI executable (`+x`) verification & one-click repair
  6. External Imaging Drive write verification

### 6. Native Zero-Dependency Auto App Updater
- Built-in updater (`AppUpdateService.swift`) with no third-party updater frameworks:
  - Supports **GitHub Releases API** (`https://api.github.com/repos/mpabutt2014/Yes-Restore-and-Backup/releases/latest`), custom `update.json` feeds, and offline `.zip`/`.dmg` packages on external drives.
  - Verifies downloads with `CryptoKit` SHA-256 checksums and performs atomic self-replacement and relaunch.

---

## Project Structure

```text
Untitled Project.xcodeproj     # Xcode project (macOS App + Unit Test target)
docs/
└── Yes_Restore_and_Backup_User_Guide.pdf  # 8-page User & Recovery Environment PDF Guide
MyApp/
├── MyApp.swift                # App entry point & MenuBarExtra
├── ContentView.swift          # Main NavigationSplitView shell
├── Models/
│   └── AppModels.swift        # Data models for disks, rules, backups, permissions & updates
├── Resources/
│   ├── intel_models.json      # Intel Mac model catalog (JSON)
│   ├── intel_models.tsv       # Recovery-safe Intel Mac catalog (TSV)
│   ├── macdeploy.sh           # Standalone Recovery & macOS CLI engine
│   └── sysprep.sh             # Safe OOBE / Hello-screen preparation script
├── Services/
│   ├── AppController.swift
│   ├── AppUpdateService.swift
│   ├── AuditAndSyncService.swift
│   ├── CommandExecutionService.swift
│   ├── DiskDiscoveryService.swift
│   ├── ImageLibraryAndDownloaderService.swift
│   ├── ModelCatalogService.swift
│   └── PermissionManagerService.swift
└── Views/
    ├── AppUpdaterView.swift
    ├── AuditHistoryView.swift
    ├── BackupAndImagesView.swift
    ├── DashboardView.swift
    ├── LiveConsoleView.swift
    ├── MenuBarMonitorView.swift
    ├── ModelRulesView.swift
    ├── PermissionsView.swift
    ├── SettingsAndCLIView.swift
    └── TargetDiskRestoreView.swift
YesRestoreBackupTests/
└── YesRestoreBackupTests.swift # Swift Testing unit test suite (10 tests)
```

---

## Building & Testing in Xcode

1. Open `Untitled Project.xcodeproj` in Xcode on macOS 14.0+.
2. Select the **`MyApp`** scheme (builds `Yes Restore & Backup.app`) and press **⌘R** to build and run.
3. Run the unit test suite (`YesRestoreBackupTests`) with **⌘U**.

---

## Author & License

Created by **Muhammad Muzammal Ashraf**.  
Copyright © 2025–2026 Muhammad Muzammal Ashraf. All rights reserved.
