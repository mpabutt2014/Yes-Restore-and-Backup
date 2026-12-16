# Yes Restore & Backup

**Standalone Intel Mac (`x86_64`) macOS Restore, External Hard Drive / SSD & Single-Partition Installer Engine, Mixed-Model Parallel Target Disk Mode, APFS SSV ASR Backup & Master DMG Downloader Workbench**

> **Version:** `2.2.4`  
> **Author:** Muhammad Muzammal Ashraf  
> **Target Hardware:** Intel Mac Series (`x86_64`) exclusively (Apple Silicon M-series target Macs excluded by design; **both Apple Silicon & Intel Macs can run the Host Desktop App**)  
> **Host Requirements:** macOS 14.0+ (SwiftUI App) & macOS Recovery (`zsh` CLI) — **zero external dependencies**  
> **How-To Use & Recovery Guide (PDF):** [docs/Yes_Restore_and_Backup_User_Guide.pdf](docs/Yes_Restore_and_Backup_User_Guide.pdf)

---

## Documentation

- **[Complete How-To Use & Technician Guide (PDF — macOS App, External Hard Drives & Recovery CLI)](docs/Yes_Restore_and_Backup_User_Guide.pdf)** — Full 10-page operational manual covering:
  - **Part 1 (macOS Desktop App):** First launch, 6-point Permission Manager, SSD deployment, the 4-Tab **Backup & Images** hub (Image Library, Parallel APFS SSV Backup & Capture, Master DMG Downloader, and Local Installers / External Hard Drive / USB Builder), **External Hard Drive, SSD & Single-Partition macOS Installs**, Mixed-Model Parallel Target Disk Mode (TDM) & External SSD Restore, Intel Model Rules, Audit History & Batch PDF QC Certificates, and Native Auto App Updater.
  - **Part 2 (macOS Recovery Environment):** Booting Recovery (`⌘R` / `⌥⌘R`), launching `/Volumes/os/macdeploy`, Interactive Recovery Menu walkthrough, complete non-interactive CLI reference, safe OOBE `sysprep`, troubleshooting, and a bench technician quick cheat sheet.

---

## Overview

**Yes Restore & Backup** is a self-contained macOS SwiftUI application paired with a bundled, Recovery-ready CLI engine (`macdeploy.sh` & `sysprep.sh`). Everything required to inspect Intel Mac models, download verified *"Hello"*-screen Golden Master `.dmg` restore images, install macOS onto external USB/Thunderbolt hard drives, SSDs, or single partitions, flash bootable USB installers from local `.app` / `.pkg` / `.dmg` files or official Apple updates, capture error-proof APFS Sealed System Volume (SSV) backups, restore 1–4 Intel Macs or external SSDs simultaneously, generate printable PDF QC certificates, manage macOS permissions, and self-update is built directly into the app bundle—no Homebrew, Python, `jq`, or third-party packages required.

---

## Key Features

### 1. External Hard Drive, SSD & Single-Partition macOS Install Support (Apple Silicon & Intel Hosts)
Open **Backup & Images → Installers & USB Builder** and click **`Install → External Drive`** (or **`Flash → USB / Drive`**) on any local `.app`, `InstallAssistant.pkg`, or `.dmg` installer. Choose from **3 external drive install modes** (plus direct 3–5 min Master `.dmg` restore):
- **Prepare Drive + Open Installer (`--mode gui`):** Erases the external USB/Thunderbolt hard drive or SSD to APFS (GPT) with your custom volume name (default `Macintosh HD`), keeps unpacked `.pkg`/`.dmg` installers alive, and opens Apple's official `Install macOS *.app` GUI so you can pick the external drive via *Show All Disks…*. **Works with SIP enabled on both Apple Silicon and Intel Host Macs.**
- **Bootable External Drive (`create-usb`):** Writes a full bootable macOS installer to either a **Whole External Drive (Erase All)** OR a **Single External Partition (Keep Other Partitions Safe)** via `--volume /Volumes/<Part>`. **Works for ANY macOS version** — including older installers (e.g., macOS Monterey 12) on an Apple Silicon Mac running a newer macOS.
- **Direct CLI (`startosinstall`, `--mode cli`):** Pre-checks `startosinstall --usage` for `--volume` support *before* erasing the disk (preventing accidental wipes when SIP hides `--volume`), with optional Apple Silicon Volume Owner (`--user`) support.
- **3–5 Minute Master `.dmg` Restore to External Hard Drive / SSD:** Use **Target Disk Restore** to restore any Golden Master `.dmg` (Big Sur through Tahoe) directly onto an external USB/Thunderbolt SSD or hard drive in 3–5 minutes regardless of Host CPU or macOS version.

### 2. Intel-Only Model Auto-Selection Engine
- Bundled catalog of **44 Intel Mac models** (`MyApp/Resources/intel_models.json` & Recovery-safe `intel_models.tsv`, spanning 2013–2020 models from macOS 11 Big Sur through macOS 26 Tahoe).
- Automatically detects `hw.model` (or auto-infers per-disk model hints on attached TDM disks) and maps each Intel Mac to its **latest supported macOS version** and matching `.dmg` restore image.
- Strictly enforces Intel-only guardrails to prevent accidental targeting of Apple Silicon target Macs.

### 3. Mixed-Model Parallel Target Disk Mode (TDM) & External Drive Restore
- Restore **1–4 Intel Macs in Target Disk Mode (Thunderbolt) OR External USB/Thunderbolt Hard Drives & SSDs** simultaneously with per-disk model & image assignment, real-time **`asr --puppetstrings` 1%–100% live progress & ETA**, and **single-prompt batch Administrator authorization**.
- **Built-in Safety & Handoff Controls:** Pre-restore disk capacity vs. image size guard, Host Boot / Internal / Root (`/`) / Active Imaging Drive hard safety locks, **Complete Security Erase** for FileVault-locked SSDs (no password or Recovery Key required), optional **Strict Checksum Verification (`--verify`)**, automatic `Macintosh HD` volume naming, and optional **Auto-Eject When Finished**.
- Includes a collapsible **Target Disk Mode Quick Guide** with a 1-click shortcut to macOS Privacy & Security accessory settings.

### 4. Four-Tab Backup, Master Downloader & Local Installer Hub
- **Tab 1 — Image Library:** Batch SHA-256 verification (`CryptoKit`), sidecar `.json` manifest inspector, drag-and-drop `.dmg` import, rename/delete, `ULFO`/`UDZO` re-compression, and 1-click **Stale Temp Staging Cleaner** with a Dashboard Storage Breakdown bar.
- **Tab 2 — Backup & Capture:** Multi-volume parallel ASR APFS SSV backup capture with **Non-Destructive Clean OOBE (`--clean-oobe`)** inside the captured image only, Overwrite Protection, and single-prompt Administrator authorization.
- **Tab 3 — Master Downloader (*True "Hello"-Screen Golden Master `.dmg`s*):** Resumable streaming downloads (`fetch-master`) from your private workshop NAS/S3/R2 `images.json` catalog feed, direct `.dmg` URLs, or local Master `.dmg` imports—complete with live MB/s progress, SHA-256 verification, automatic `asr imagescan`, and **1-click Export My Drive as `images.json`**.
- **Tab 4 — Installers & USB Builder:** Auto-scans `/Applications` and `<drive>/installers/` plus local `.app` / `.pkg` / `.dmg` picker & drag-and-drop, clean Apple Software Update fetching (`fetch-installer`), **`Install → External Drive`** (all 3 modes), and **`Flash → USB / Drive`** (whole disk or single partition).

### 5. Audit History, Batch PDF QC Certificates, Permissions & Auto App Updater
- **Audit History & Batch PDF QC Certificates:** Logs Recovery, TDM, External Drive, Master Download, and ASR Backup operations to `<drive>/logs/restore_history.csv`, with Mode/Status/Date/Search filters, CSV export, and **1-click Batch 1-Page PDF QC Certificates**.
- **6-Point Permission Manager (`PermissionManagerService.swift`):** Full Disk Access, Removable Volumes, Notifications, Administrator Elevation test, CLI `+x` auto-repair, and Imaging Drive write verification.
- **Native Auto App Updater (`AppUpdateService.swift`):** Supports GitHub Releases (`mpabutt2014/Yes-Restore-and-Backup`), custom `update.json` feeds, and offline `.zip`/`.dmg` packages with `CryptoKit` SHA-256 verification and atomic self-relaunch.

---

## Quick How-To Use Guide

### A. First-Time Setup (Desktop App)
1. Launch **`Yes Restore & Backup.app`** on any Host Mac (macOS 14.0+, Apple Silicon or Intel).
2. Open **Permissions** in the sidebar and grant **Full Disk Access**, **Removable Volumes**, and **Notifications**, then click **Test Admin Auth**.
3. Connect your external imaging SSD (e.g., `/Volumes/os`), open **Dashboard**, and click **Deploy App & CLI to Drive**. This copies the app, creates `imgs/`, `installers/`, and `logs/`, and writes the Recovery launcher `/Volumes/os/macdeploy`.

### B. Installing macOS onto an External Hard Drive, SSD, or Single Partition
1. Open **Backup & Images → Installers & USB Builder**.
2. Select or drag-and-drop a local installer (`.app`, `InstallAssistant.pkg`, or `.dmg`), use one already in `/Applications`, or click **Check Apple Updates → Download Installer (.app)**.
3. Click **`Install → External Drive`**:
   - **Same or newer macOS version on external HDD/SSD:** Choose **Prepare Drive + Open Installer** → select your external drive → enter a Volume Name (e.g., `Macintosh HD`) → click **Erase Drive & Open macOS Installer**, then pick the drive in Apple's installer via *Show All Disks…*.
   - **Older macOS version (e.g., Monterey on Apple Silicon) or multi-partition external hard drive:** Choose **Bootable External Drive** → pick either **Whole External Drive (Erase All)** or **Single External Partition (Keep Others)** → click **Erase & Create Bootable Installer**.
   - **Fastest 3–5 minute clean "Hello"-screen install of ANY macOS version onto an external SSD:** Open **Target Disk Restore**, select your external SSD, pick any Golden Master `.dmg` in `imgs/`, and click **Erase & Restore**.

### C. Restoring Intel Macs in Target Disk Mode (Host Mac → 1–4 Intel Macs)
1. Shut down the Intel Mac completely, connect a **Thunderbolt 3/4/5 data cable** to your Host Mac, press Power and immediately hold **`T`** until the Thunderbolt icon appears.
2. Open **Target Disk Restore**, select 1–4 attached targets, confirm auto-matched Intel models/images (or pick a manual override), and click **Erase & Restore**.
3. For FileVault-locked SSDs, cancel any macOS password prompt and enable **Complete Security Erase** (no password or Recovery Key needed).

### D. Restoring an Intel Mac Directly in macOS Recovery (`⌘R`)
1. Connect your prepared imaging SSD (`/Volumes/os`), boot the Intel Mac holding **`⌘ + R`** (or **`⌥ + ⌘ + R`** for Internet Recovery), and open **Utilities → Terminal**.
2. Launch the interactive Recovery menu or run a direct command:
```zsh
# Interactive Recovery Menu
/Volumes/os/macdeploy

# Auto-detect Intel model and restore latest matching .dmg (preview safely first with --dry-run)
/Volumes/os/macdeploy restore --dry-run
/Volumes/os/macdeploy restore --yes
```

### E. Essential CLI Quick Reference (Host Terminal & Recovery)
```zsh
# Prepare external hard drive & open Apple's GUI installer (SIP-safe on Apple Silicon & Intel)
/Volumes/os/macdeploy install-os --installer "/Applications/Install macOS Sequoia.app" --disk /dev/diskN --mode gui --volume-name "Macintosh HD" --yes

# Direct headless CLI install to external drive (pre-checks SIP --volume support before erasing)
sudo /Volumes/os/macdeploy install-os --installer "/path/to/InstallAssistant.pkg" --disk /dev/diskN --mode cli --volume-name "Macintosh HD" --yes

# Bootable external drive (whole disk OR single partition preserving other partitions)
sudo /Volumes/os/macdeploy create-usb --installer "/Applications/Install macOS Monterey.app" --disk /dev/diskN --yes
sudo /Volumes/os/macdeploy create-usb --installer "/Applications/Install macOS Monterey.app" --volume "/Volumes/MyPartition" --yes

# Target Disk Mode / External SSD restore with FileVault security erase & strict verification
sudo /Volumes/os/macdeploy tdm --disk /dev/diskN --model MacBookPro16,1 --force-erase-locked --verify --yes

# APFS SSV ASR backup capture with non-destructive Clean OOBE ("Hello" screen inside image only)
sudo /Volumes/os/macdeploy backup --drive /Volumes/os --source "/Volumes/Macintosh HD" --out /Volumes/os/imgs/Sequoia_Master.dmg --format ULFO --clean-oobe --yes
```

> See **[docs/Yes_Restore_and_Backup_User_Guide.pdf](docs/Yes_Restore_and_Backup_User_Guide.pdf)** for full screenshots-free print-ready instructions, all 14 CLI subcommands, safety locks, and troubleshooting tables.

---

## Project Structure

```text
Untitled Project.xcodeproj     # Xcode project (macOS App + Unit Test target)
docs/
└── Yes_Restore_and_Backup_User_Guide.pdf  # Complete v2.2.2 User, External Drive & Recovery PDF Guide
MyApp/
├── MyApp.swift                # App entry point & MenuBarExtra
├── ContentView.swift          # Main NavigationSplitView shell
├── Models/
│   └── AppModels.swift        # Data models for disks, rules, backups, external install modes, master feeds & updates
├── Resources/
│   ├── intel_models.json      # Intel Mac model catalog (44 models, JSON)
│   ├── intel_models.tsv       # Recovery-safe Intel Mac catalog (44 models, TSV)
│   ├── macdeploy.sh           # Standalone Recovery & macOS CLI engine (v2.2.4)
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
└── YesRestoreBackupTests.swift # Swift Testing unit test suite (29 tests)
```

---

## Building & Testing in Xcode

1. Open `Untitled Project.xcodeproj` in Xcode on macOS 14.0+.
2. Select the **`MyApp`** scheme (builds `Yes Restore & Backup.app`) and press **⌘R** to build and run.
3. Run the unit test suite (`YesRestoreBackupTests`) with **⌘U** (29/29 tests).

---

## Author & License

Created by **Muhammad Muzammal Ashraf**.  
Copyright © 2025–2026 Muhammad Muzammal Ashraf. All rights reserved.
