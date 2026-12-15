# Yes Restore & Backup

**Standalone Intel Mac (`x86_64`) macOS Restore, Mixed-Model Parallel Target Disk Mode, APFS SSV ASR Backup, Master DMG Downloader & Local Installer Workbench**

> **Version:** `2.2.0`  
> **Author:** Muhammad Muzammal Ashraf  
> **Target Hardware:** Intel Mac Series (`x86_64`) exclusively (Apple Silicon models excluded by design)  
> **Host Requirements:** macOS 14.0+ (SwiftUI App) & macOS Recovery (`zsh` CLI) — **zero external dependencies**  
> **User & Recovery Guide (PDF):** [docs/Yes_Restore_and_Backup_User_Guide.pdf](docs/Yes_Restore_and_Backup_User_Guide.pdf)

---

## Documentation

- **[How-To Use Guide (PDF — macOS App & Recovery Environment)](docs/Yes_Restore_and_Backup_User_Guide.pdf)** — Complete operational manual covering:
  - **Part 1:** macOS Desktop App setup, 6-point Permission Manager, SSD deployment, Image Library, Master Downloader, Local Installers & USB Builder, APFS SSV Backup Capture, Target Disk Mode (TDM) restore, Intel Model Rules, Audit History & PDF QC Certificates, and Auto App Updater.
  - **Part 2:** macOS Recovery Environment (`⌘R` / `⌥⌘R`) Terminal launch, Interactive Recovery Menu walkthrough, complete non-interactive CLI reference, safe OOBE `sysprep`, troubleshooting, and a bench technician quick cheat sheet.

---

## Overview

**Yes Restore & Backup** is a self-contained macOS SwiftUI application paired with a bundled, Recovery-ready CLI engine (`macdeploy.sh` & `sysprep.sh`). Everything required to inspect Intel Mac models, download verified *"Hello"*-screen Golden Master `.dmg` restore images, select local `.app` / `.pkg` / `.dmg` macOS installers or fetch official Apple installers, flash bootable USB drives or install clean macOS to external disks, capture error-proof APFS Sealed System Volume (SSV) backups, restore multiple Intel Macs simultaneously over **Target Disk Mode (TDM)** or locally in Recovery, generate printable PDF QC certificates, manage macOS permissions, and self-update is built directly into the app bundle—no Homebrew, Python, `jq`, or third-party packages required.

---

## Key Features

### 1. Intel-Only Model Auto-Selection Engine
- Bundled catalog of **44 Intel Mac models** (`MyApp/Resources/intel_models.json` & Recovery-safe `intel_models.tsv`, spanning 2013–2020 models from macOS Big Sur through macOS Tahoe).
- Automatically detects `hw.model` (or auto-infers per-disk model hints on attached TDM disks) and maps each Intel Mac to its **latest supported macOS version** and matching `.dmg` restore image.
- Strictly enforces Intel-only guardrails to prevent accidental targeting of Apple Silicon hardware.

### 2. Mixed-Model Parallel Target Disk Mode (TDM) Restore & Live Progress
- Restore **1–4 different Intel Mac models simultaneously** over Thunderbolt with per-disk model & image assignment, real-time **`asr --puppetstrings` 1%–100% live progress & ETA**, and **single-prompt batch Administrator authorization**.
- **Built-in Safety & Handoff Controls:** Pre-restore disk capacity vs. image size guard, Host Boot/Internal/Imaging drive safety locks, **Complete Security Erase** for FileVault-locked SSDs (no password or Recovery Key required), optional **Strict Checksum Verification (`--verify`)**, automatic `Macintosh HD` volume naming, and optional **Auto-Eject When Finished**.
- Includes an integrated collapsible **Target Disk Mode Quick Guide** with a one-click shortcut to macOS Privacy & Security accessory settings.

### 3. Four-Tab Backup, Master Downloader & Local Installer Suite
- **Image Library:** Batch SHA-256 verification (`CryptoKit`), sidecar `.json` manifest inspector, drag-and-drop `.dmg` import, rename/delete, `ULFO`/`UDZO` re-compression, and 1-click **Stale Temp Staging Cleaner** with a Dashboard Storage Breakdown bar.
- **Backup & Capture:** Parallel ASR APFS SSV backup capture with **Non-Destructive Clean OOBE (`--clean-oobe`)**, Overwrite Protection, and single-prompt Administrator authorization.
- **Master Downloader (*True "Hello"-Screen Golden Master `.dmg`s*):** Resumable streaming downloads (`fetch-master`) from your private workshop NAS/S3/R2 `images.json` catalog feed, direct `.dmg` URLs, or local Master `.dmg` imports—complete with live MB/s progress, SHA-256 verification, automatic `asr imagescan`, and **1-click Export My Drive as `images.json`**.
- **Installers & USB Builder (*Local `.app` / `.pkg` / `.dmg` + Apple Catalog*):** Select or drag-and-drop local `Install macOS *.app`, `InstallAssistant.pkg` (auto-expanded via built-in `pkgutil`), or installer `.dmg` files from any folder—plus auto-scanning `/Applications` and `<drive>/installers/`, clean Apple Software Update fetching (`fetch-installer`), **Direct Full macOS Install → Disk (`install-os`)**, and **Bootable USB Creation (`create-usb`)** with a built-in 3-step Golden Master Quick Guide.

### 4. Audit History & Batch PDF QC Certificates
- Logs Recovery Mode, Target Disk Mode, Master Downloads, and ASR Backup captures into `<drive>/logs/restore_history.csv`.
- Filter by Mode (`All Modes / TDM / Recovery / Backup`), Status, Date, or Search text, export filtered CSVs, or **Batch Export 1-page printable PDF QC Certificates** for all matching records in one click.

### 5. Permission Manager & Native Zero-Dependency Auto App Updater
- **6-Point Permission Manager (`PermissionManagerService.swift`):** Full Disk Access, Removable Volumes, Notifications, Administrator Elevation test, CLI `+x` auto-repair, and Imaging Drive write verification.
- **Native Auto App Updater (`AppUpdateService.swift`):** Supports GitHub Releases (`mpabutt2014/Yes-Restore-and-Backup`), custom `update.json` feeds, and offline `.zip`/`.dmg` packages with `CryptoKit` SHA-256 verification and atomic self-relaunch.

---

## Project Structure

```text
Untitled Project.xcodeproj     # Xcode project (macOS App + Unit Test target)
docs/
└── Yes_Restore_and_Backup_User_Guide.pdf  # Complete User & Recovery Environment PDF Guide
MyApp/
├── MyApp.swift                # App entry point & MenuBarExtra
├── ContentView.swift          # Main NavigationSplitView shell
├── Models/
│   └── AppModels.swift        # Data models for disks, rules, backups, master feeds, installers & updates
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
│   ├── PermissionManagerService.swift
│   └── SystemPowerAndReportService.swift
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
└── YesRestoreBackupTests.swift # Swift Testing unit test suite (24 tests)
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
