# Yes Restore & Backup

**Standalone Intel Mac (`x86_64`), Intel T2 BridgeOS DFU & Apple Silicon (`M1`–`M5`) macOS Restore, 1-Click DFU / Restart VDM Control, Simultaneous Multi-Mac Port Slot Cards, RBAC & Login Gate, Hardware QC Intake Snapshot, Completion Webhook Sync, Target Disk Sysprep ("Hello" Screen), APFS SSV Backup & Recovery CLI Workbench**

> **Version:** `3.2.0`  
> **Latest Release:** [GitHub Releases (`v3.2.0`)](https://github.com/mpabutt2014/Yes-Restore-and-Backup/releases/latest)  
> **Preserved Archive Releases:** [`v2.5.1 — Core Stable`](https://github.com/mpabutt2014/Yes-Restore-and-Backup/releases/tag/v2.5.1) and [`v2.2.10 — Intel Only`](https://github.com/mpabutt2014/Yes-Restore-and-Backup/releases/tag/v2.2.10) (preserved permanently alongside full Git release history)  
> **Author:** Muhammad Muzammal Ashraf  
> **Target Hardware:** **Intel Mac Series (`x86_64`)** (47 models, 2013–2020, TDM / Recovery / APFS `.dmg`) **+ Dedicated Intel T2 Security Chip DFU Engine** (16 models, 2018–2020, BridgeOS `.ipsw` + USB `CPID:0x8012` / `BDID` hardware probe) **+ Dedicated Isolated Apple Silicon (`M1`–`M5`) Section** (50-model official Apple `120694` DFU port guide with M5 `Mac17,*` readiness, built-in 1-Click `Put Mac into DFU` & `Restart Target Mac` USB-PD VDM engine, 4-Layer `!` iBoot Recovery Rescue, parallel ECID DFU `.ipsw` Restore/Revive, and Zero-USB / Zero-`.app` Host OS Cache Accelerator). **Both Apple Silicon (`arm64`) and Intel (`x86_64`) Macs can run the Host Desktop App**.  
> **Requirements:** macOS 14.0+ (SwiftUI Desktop App) · macOS Recovery (Zsh + Pure Bash 3.2 fallback) · **Zero third-party dependencies** (no Homebrew, Python, `jq`, `macvdmtool`, or `mist-cli`).  
> **Printable User Guide (PDF):** [docs/Yes_Restore_and_Backup_User_Guide.pdf](docs/Yes_Restore_and_Backup_User_Guide.pdf)

---

## What's New in `v3.2.0`

- **Millisecond Forensic DFU Console & Reversible Host Conflict Guard (M-Series + Intel T2):**
  - Captures an unredacted, disk-backed `.forensic.log` combining 4 live sources with `[HH:mm:ss.SSS]` timestamps: `cfgutil`, unredacted `AMRestore` `host.log`, expanded `--info --debug` macOS Unified Log telemetry (`DeviceService`, `AMPDevicesAgent`, `AMPDeviceDiscoveryAgent`, `devicesui`, `MobileDeviceUpdater`, `usbmuxd`, `remoted`, USB/Thunderbolt/`anri*` kernel events), and `anri*` transfer byte throughput.
  - Streams into a 100ms-batched **25,000-line Forensic Console** with instant filter pills (*All*, *Errors*, *Checkpoints*, *USB/AMRestore*, *Guard*), live search, 1-click Reveal `.forensic.log`, and **Passive Forensic Capture** for troubleshooting Finder restores.
  - **Deep Hardware vs. Firmware Fault Classifier (`DFUForensicFaultAnalyzer`)**: deterministically separates NAND/NVMe storage faults (`Error 4013/4014`, `clean_nand`), Secure Enclave faults (`load_sep_os`), USB-C cable/power drops (`Error 21/9/4005`), IPSW BuildManifest mismatches, Host macOS version mismatches (`Error 4010`), Apple TSS signing rejections (`3194`/`3014`), Host process conflicts, and genuine post-flash transition timeouts (`Error 4042` after `RestoreOS` disconnect / `>= 85%`).
  - **Safe Reversible Host Conflict Guard**: optional checkboxes to pause Apple Configurator GUI and Finder DFU takeover during active flashes (guaranteed release on completion, cancellation, or app exit — never touching `usbmuxd` or `DeviceService`).
- **Smart `(!)` Exclamation-Mark Recovery Rescue Engine (Apple Silicon):**
  - Probes USB `CPID` / `BDID` / `SRTG` hardware identifiers and matches them directly against IPSW `BuildManifest.plist` `BuildIdentities` (`ApChipID` + `ApBoardID`), dynamically fetching per-model MESU/CDN feeds with Host macOS compatibility preflight, a hard IPSW mismatch gate + 1-click download, and a 5-stage guided rescue pipeline (*Hardware Probe → 1-Click VDM Force True DFU → Exact IPSW Match/Download → Revive or Clean Restore → Post-Flash Re-enumeration & Hardware Verdict*).
- **Non-Disruptive Panic Log Eraser Popup (`⌘⇧P`):**
  - Accessible anytime from the toolbar or menu bar without disrupting active restores, downloads, or backups. Automatically locks busy (`runningTargetDiskIDs`), FileVault-locked, and Host/Imaging protected drives while supporting independent multi-drive **Scan** and parallel **Erase + Auto-Eject**.
- **Comprehensive 94-Fix Full-App Security, Concurrency & Reliability Audit:**
  - Hardened `macdeploy.sh`, `recovery_restore.sh`, and `sysprep.sh` (`validate_safe_external_disk`, `df -P` Host boot-disk protection, path-traversal guards, canonical `NFSHomeDirectory` resolution), `ZeroPromptAuthService` (single-quoted zsh ERE allowlist + atomic `exit.code`), `CommandExecutionService` (unprivileged process-tree cancellation + `143` status), `DiskDiscoveryService` (`\blocked\b` FileVault word-boundary fix + CoreStorage), `AppUpdateService` (strict HTTPS + 64-hex SHA-256 + explicit `|| rollback`), `AppleSiliconOOBEService` (`SIGTERM→SIGKILL` registry + substring secret redaction), `InternetRecoveryRescueController` (fail-closed RBAC), and FIFO `AsyncStream` parallel job queueing.

### `v3.1.2` Highlights (Included in `v3.2.0`)

- **No-DFU Host OS Content Cache Stale-403 Fix & Auto-Activate USB-C Link Watcher:**
  - Eliminates the false-positive `HTTP 403 • NOT_ACTIVATED ... local IP [] behind public IP unknown` error banner when macOS Content Caching is stopped (`Activated == false`) after an earlier registration failure; active 403 diagnostics now cite the real offending non-RFC 1918 interface without empty brackets.
  - Adds **1-Click `Arm Auto-Activate on USB-C Link`**: on Hosts whose primary Wi-Fi/LAN uses a non-RFC 1918 IP behind NAT with idle `bridge0`/`bridge100`, polls every 4s and automatically binds & activates Content Caching the instant a target Mac connects via USB-C/Thunderbolt (or the Host switches to a `192.168.x` / `10.x` router).
  - Adds non-activating `stage-tb-bridge` and `reset-config-only` Zero-Prompt runner actions plus carrier guards on `bindContentCacheToInterface`, preventing **Fix Bridge NAT** and **Reset Stale Config** from triggering doomed 60-second HTTP 403 activation attempts when no active RFC 1918 link is attached.
  - Adapts the No-DFU Content Cache callout severity, recovery buttons, and primary preset button to live `adaptiveMode`, adding an **Open Network Settings…** shortcut when Internet Sharing is already enabled.

### `v3.1.1` Highlights (Included in `v3.2.0`)

- **Adaptive No-DFU Host OS Content Cache Fix (`_assetcache` + Auto-Adaptive Network):**
  - Eliminates `HTTP 403 MISMATCHED_PUBLIC_ADDRESSES_NOT_SUPPORTED` registration failures by running `AssetCacheManagerUtil deactivate` *before* writing `/Library/Preferences/com.apple.AssetCache.plist` via `sudo -u _assetcache /usr/bin/defaults` + `chown _assetcache:_assetcache`, preventing `_assetcache`'s `cfprefsd` daemon from clobbering `Interface` and `ListenRanges`, followed by post-write read-back verification.
  - Introduces true **Auto-Adaptive Host Network Mode** (`ContentCacheAdaptiveMode`): automatically uses macOS default Auto routing on compliant RFC 1918 LANs, automatically binds an active-carrier RFC 1918 Thunderbolt/USB-C bridge or Ethernet interface when primary Wi-Fi/egress has a non-RFC 1918 IP, or clearly guides the admin when no active RFC 1918 link is attached — plus displays live registered private IPs.
- **Complete Kernel Panic Log Scanner & Eraser (Admin-Only by Default, Grantable Per User):**
  - Scans and permanently erases all macOS & Intel T2 BridgeOS kernel panic artifacts (`DiagnosticReports/*panic*`, `Kernel*.panic`, `ResetCounter*.ips`, `bridge-*.ips`, `Retired/`, `ProxiedDevice-Bridge/`, `PanicReporter/`, `private/var/db/PanicReporter/`, `com.apple.DumpPanic.panicLogPathBreadcrumb`, plus optional Unified Logs) on **Intel Target Disk Mode** (`macdeploy.sh scan-panics` / `erase-panics`) and **Apple Silicon OOBE SSH**, with automatic panic scrubbing integrated into `sysprep.sh`, `sysprep-target`, and post-TDM restores.
  - **Strict Default Isolation:** Hidden and blocked for Standard Users by default (`AppFunctionPermission.erasePanicLogs` is Admin-only unless explicitly granted per user in User Management `⌘8`).
- **Per-User Granular Function Permissions in User Management (`⌘8`):**
  - Administrators can configure exact per-user capabilities across **18 granular function toggles** (Workbenches & Screens, Restore & QC Actions, and Delegated Admin Tools) or apply **4 instant role presets** (*Standard Bench Tech*, *Intel TDM Specialist*, *DFU Specialist*, *Senior QC Tech (+ Panic Eraser & Audit)*).
  - User Management (`⌘8`) remains strictly Admin-only; legacy accounts (`customPermissions == nil`) remain 100% compatible with deterministic Keychain HMAC-SHA256 verification and encrypted `.yesusers` multi-bench roster transfers.

### `v3.1.0` Highlights (Included in `v3.2.0`)

- **No-DFU Host OS Content Cache Overhaul:**
  - Deep pre-flight & live diagnostics combining `AssetCacheManagerUtil canActivate`, `settings --json`, and `/Library/Preferences/SystemConfiguration/com.apple.nat` Internet Sharing telemetry.
  - **1-Click USB-C / Bench Preset & Activate** writes clean `/Library/Preferences/com.apple.AssetCache.plist` settings via `/usr/bin/defaults` with `_assetcache:_assetcache` ownership (zero `PlistBuddy` or `osascript`), distinguishes active-carrier vs. idle bridge interfaces, validates external APFS cache volume ownership (`reset-datapath`), verifies reachability via `AssetCacheLocatorUtil` + **Warm Cache**, displays live **Served MB/s** and **Bandwidth Saved %**, and surfaces read-only Content Cache visibility to Standard Users.
- **Zero-Prompt Root Runner V3 & Hardening:**
  - Upgraded to `YES_ROOT_RUNNER_OK_V3` with fixed `--runner-script` tick-count whitelisting (`ticks >= N` / `cancel_ticks >= N`, preventing spurious `exit 126` rejections), quote-aware backtick validation (so volume names containing backticks inside single quotes are never misclassified), **1-Click Runner V3 Upgrade**, pre-flight bundle compatibility checks, automatic interactive fallback on `exit 126`, and bounded `runSync` command timeouts.
- **Enterprise Bench Reliability & RBAC Polish:**
  - Accurate shift-change operator attribution (`ownerUsername` stamped on every job), lock-screen Menu Bar privacy, Admin-operation Quit protection, `SerialBarcodeNormalizer` 12-char `S...` Intel serial preservation (only stripping `'S'` on 11-char / 13-char Apple box barcodes), `⌘B` barcode routing to Intel T2 DFU & Internet Recovery Rescue, structured Apple Silicon OOBE inspection with Cancel support, and clean Standard User read-only Restore Images Library / Clear Data routing.
- **6 New Refurbishment Features (`F1`–`F6`):**
  - **F1 — `"My Shift Today"` QC/QR Reprint & Silent Direct Thermal Printing:** Standard Users can view their own shift completions and reprint QC Certificates or 2.25″ × 1.25″ QR stickers directly to a configured Dymo / Zebra / Rollo thermal printer without dialogs.
  - **F2 — ECID↔Serial Pairing & Two-Stage T2→TDM Unified Refurb Tickets:** Persists ECID↔Serial mappings (`logs/ecid_serial_map.json`) and automatically joins Stage 1 Intel T2 BridgeOS DFU runs with Stage 2 Intel TDM macOS restores into unified `TwoStageRefurbTicket` records with a 1-page **Combined QC Certificate PDF**.
  - **F3 — Physical Bench Port / Cable Naming:** Assign custom bench port/cable names (e.g., *Port A — Left TB4*) that persist across refreshes and surface across Port Slot Cards and DFU monitors.
  - **F4 — Offline-Resilient Completion Webhook Outbox & Retry:** Persists failed ERP/RMA webhook deliveries to `logs/webhook_outbox.jsonl` with automatic/manual retry and outbox management.
  - **F5 — Hardware Intake Scorecard:** Record structured pre-restore cosmetic grade (`Grade A` / `B` / `C`), Keyboard / Display / Ports checks, MDM, and Activation Lock status directly into QC snapshots, audit logs, webhooks, and Combined QC PDFs.
  - **F6 — Golden Image Coverage & IPSW Signing Matrix:** Cross-references all 3 platform catalogs (47 Intel TDM, 16 Intel T2 DFU, 50 Apple Silicon M1–M5) against local offline DMGs/IPSWs and live signed Apple firmware feeds to spotlight missing or outdated images before a shift starts.

### `v3.0.0` Highlights (Included in `v3.2.0`)

- **Port Slot Cards & Safe-to-Unplug Completion Overlay:**
  - Dedicated **Port Slot Cards** surface every connected Intel TDM, Intel T2 DFU, and Apple Silicon DFU Mac with negotiated bus speed (`THUNDERBOLT 40 Gb/s`, `USB 3.2 10 Gb/s`, or amber **`SLOW CABLE` USB 2.0 480 Mb/s** warning), live `MB/s` transfer speed, elapsed time, and dynamic ETA.
  - When a Mac finishes and cleanly ejects, a high-contrast green **Safe-to-Unplug Overlay** (paired with top-bar ready chips, audible chimes, and optional spoken voice alerts) confirms the exact unit and slot so technicians never unplug an active machine.
- **Hardware QC Intake Snapshot:**
  - Captures a pre-restore hardware fingerprint & intake QC snapshot (model identifier, serial / 12-char Intel `EEEE` decode, storage capacity, SMART health, bus protocol, and link speed) automatically into the audit log and QC certificates.
- **Persistent Bench Health Strip:**
  - Live top-of-window telemetry summarizing Host SSD unallocated free space (`>= 60 GB` recommended for IPSW extraction), Permanent Full Disk Access status, Zero-Prompt Runner readiness, and active concurrent slot load.
- **Completion Webhook Sync (ERP / RMA / Inventory Integration):**
  - Admins can configure an HTTPS webhook endpoint (with optional authorization header/secret) in **Settings** to automatically POST structured JSON completion payloads (`serial`, `modelID`, `osLabel`, `mode`, `status`, `durationSeconds`, `operator`, `timestamp`, `notes`) whenever a restore, DFU flash, Clear Data run, or backup finishes.
- **Apple Silicon M5 Readiness (`Mac17,*`) & `maxOSMajor` Schema:**
  - `AppleSiliconMacModel` now supports optional `maxOSMajor: Int?` (`decodeIfPresent` backwards-compatible) and `apple_silicon_models.json` expands to **50 models** with M5 readiness entries (`Mac17,2`, `Mac17,6`, `Mac17,7` with `minOSMajor: 26`).
- **v3.0 Engine, Helper & Release Hardening:**
  - Shell engine hardening (`macdeploy.sh`, `recovery_restore.sh`, `sysprep.sh`), C helper hardening (`yes-vdm-helper` & `yes-apfs-efi-embed`), inside-out `codesign` (removing deprecated `--deep`), optional Developer ID + `xcrun notarytool` support, CI retry/detach logic for `hdiutil create`, `NSAppleEventsUsageDescription` in `Info.plist`, and full Git tag/release history preservation in CI.

### `v2.6.0` – `v2.9.0` Enterprise Bench Highlights (Included in `v3.2.0`)

- **Mandatory Login Gate, RBAC & Standard User 5-Screen Workspace:**
  - Every launch starts at the **Login Gate** with per-user **PBKDF2-HMAC-SHA512 (100,000 iterations)** password hashing, macOS **Keychain HMAC-SHA256** store tamper detection, self-service **Change My Password**, non-disruptive **Log Out (`⇧⌘L`)** (background jobs continue uninterrupted), automatic `Operator=<username>` attribution, and **AES-256-GCM encrypted `.yesusers` multi-bench roster sync**.
  - **Standard User 5-Screen Workspace:** Streamlined access to **Dashboard (`⌘1`)**, **Intel Target Disk Restore (`⌘2`)**, **Intel T2 DFU (`⌘3`)**, **Apple Silicon DFU (`⌘4`)**, and **Restore Images Library (`⌘5`)**, plus **Clear Data (OOBE / Sysprep)**, **Internet Recovery Rescue (`⇧⌘R`)**, and **Fast Barcode Serial Entry (`⌘B`)**.
  - **Strict Admin Isolation:** **Audit History (`⌘7`)**, **Live Console Output**, **Backup & Images Hub (`⌘5`)**, **Master Drive Builder**, **Model Rules (`⌘6`)**, **Host OS Content Cache**, **Permissions & Zero-Prompt Setup**, **Settings**, **App Updates**, and **User Management (`⌘8`)** are strictly **Admin-only**.
- **Simultaneous Multi-Mac Cross-Mode Execution:**
  - Run **Intel TDM restores**, **Intel T2 BridgeOS DFU restores**, **Apple Silicon M-Series DFU restores**, and **ASR master backups** concurrently on the same Host Mac, monitored uniformly in the top Active Operations Strip and Menu Bar monitor.
- **Permanent Full Disk Access (Free Local Bench Signer) & Zero-Prompt Root Runner:**
  - 1-click **Auto-Fix & Lock Across Updates** creates a trusted local certificate (`Yes Restore & Backup Bench Signer`) in `/Library/Keychains/System.keychain` with a CDHash-free Designated Requirement so macOS Full Disk Access survives every Auto-Update permanently at zero cost, plus MDM `.mobileconfig` export.
  - Optional **Zero-Prompt Admin Access** installs a codesign-verified root runner (`/usr/local/libexec/yes-restore-root-runner`) to eliminate repetitive password dialogs on high-volume benches.
- **Intel T2 Security Chip BridgeOS DFU Engine (16 Models) & Internet Recovery Rescue (`⇧⌘R`):**
  - Dedicated isolated T2 DFU workbench with native USB `CPID:0x8012` / `BDID` blank-Mac identification, official BridgeOS IPSW auto-downloader, 1-click VDM DFU/Restart, seamless T2 DFU → TDM handoff, and the guided **Internet Recovery Rescue Wizard (`⇧⌘R`)**.
- **Barcode Serial Fast-Entry (`⌘B`), Technician Analytics & 2.25"×1.25" Thermal QR Stickers:**
  - Auto-strips Apple retail box `'S'` prefixes, decodes Intel 12-char `EEEE` model codes, tracks per-technician daily/total pass rates (Admin Audit History), exports 1-page PDF QC Certificates, and prints exact `162 × 90 pt` vector QR stickers for Dymo / Zebra / Rollo printers.

### Earlier Milestone Highlights (`v2.2.8` – `v2.5.1`)

- **`v2.5.0`–`v2.5.1`:** Unified large-font **Live Console (`ConsoleTerminalView`)** with `A−`/`A+` zoom, Dark Pro Terminal theme, Pop-Out sheet, and clean `cfgutil` milestone formatter; 4-layer `IntelTDMModelDetector` (works even on FileVault-locked disks via unencrypted APFS `Preboot` Board-IDs); Apple Silicon **Clean User Data (OOBE)** with sole Volume Owner Secure Enclave guard.
- **`v2.4.0`:** Native Pure-C Universal **`yes-apfs-efi-embed`** (`Helpers/yes_apfs_efi_embed.c`) + `bless --noapfsdriver` fixing flashing `?` folder / empty Option Boot Picker on 2013–2017 Non-T2 Intel Macs restored from macOS 26/27 Apple Silicon hosts; 1-click 5-second **`Repair Intel Boot (apfs.efi)`**; Dual Workspace (`~/YesRestoreBackup` ↔ External Drive) with atomic Two-Way Sync; Automated **Master Multi-Boot Bench Drive Builder**.
- **`v2.3.0`–`v2.3.2`:** Isolated **Apple Silicon DFU / VDM / Host OS Cache** workbench (`yes-vdm-helper`, 4-layer `!` iBoot Recovery Rescue, AMRestore telemetry, `error 49197` SSV verification guard).
- **`v2.2.8`–`v2.2.10`:** TCC-preserving `sudo -S -A` elevation, raw `UDRW` `-shadow` restore pathway, and standalone `sysprep-target` ("Hello" screen) cleanup.

---

## Table of Contents

1. [Architecture & Dual-Environment Design](#architecture--dual-environment-design)
2. [Imaging Drive Folder Layout](#imaging-drive-folder-layout)
3. [Method of Use — Full macOS Desktop App (GUI)](#method-of-use--full-macos-desktop-app-gui)
4. [Keyboard Shortcuts Reference](#keyboard-shortcuts-reference)
5. [Method of Use — CLI in Full macOS Terminal](#method-of-use--cli-in-full-macos-terminal)
6. [Method of Use — CLI in macOS Recovery (`⌘R` / `⌥⌘R`)](#method-of-use--cli-in-macos-recovery-r--r)
7. [Complete CLI Command Reference (`macdeploy` / `macdeploy.sh`)](#complete-cli-command-reference-macdeploy--macdeploysh)
8. [Pure Bash 3.2 Recovery Fallback Engine (`recovery_restore.sh`)](#pure-bash-32-recovery-fallback-engine-recovery_restoresh)
9. [Standalone Safe OOBE Sysprep (`sysprep.sh`)](#standalone-safe-oobe-sysprep-sysprepsh)
10. [Built-In Safety Locks & Protections](#built-in-safety-locks--protections)
11. [Troubleshooting & Bench Cheat Sheet](#troubleshooting--bench-cheat-sheet)
12. [Project Structure, Building & Testing](#project-structure-building--testing)

---

## Architecture & Dual-Environment Design

**Yes Restore & Backup** ships as a single self-contained Universal macOS application (`Yes Restore & Backup.app`) with bundled, zero-dependency CLI scripts and two native Universal C helpers inside `Contents/Resources/`:

| Component | Shell / Runtime | Where It Runs | Role |
| :--- | :--- | :--- | :--- |
| **`Yes Restore & Backup.app`** | SwiftUI (`arm64` + `x86_64`) | Full macOS 14.0+ (Apple Silicon & Intel Hosts) | Full RBAC GUI workbench: Login Gate, Bench Health Strip, Port Slot Cards + Safe-to-Unplug Overlay, Simultaneous Intel TDM / Intel T2 DFU / Apple Silicon M1–M5 DFU / ASR Backup, Hardware QC Intake Snapshot, Standard User 5-Screen Workspace + Restore Images Library, Clear Data, Internet Recovery Rescue (`⇧⌘R`), Admin Audit History / PDF QC / Thermal QR Stickers, Completion Webhook Sync, Permanent Bench Signer FDA, Auto Updater |
| **`yes-vdm-helper`** | Pure C + `IOKit` (`arm64` + `x86_64`) | Apple Silicon Host Macs (macOS 14.0+, SIP ON) | Native zero-dependency AppleHPM USB-PD VDM controller powering 1-Click **`Put Mac into DFU (1-Click)`**, **`Restart Target Mac`**, and read-only Host USB-C port (`RID`) enumeration |
| **`yes-apfs-efi-embed`** | Pure C (`arm64` + `x86_64`) | Apple Silicon & Intel Host Macs (macOS 14.0+) | Native zero-dependency APFS EFI Jumpstart (`nx_efi_jumpstart` / `JSDR`) embedder that embeds Apple-signed `apfs.efi` + validates with `fsck_apfs` so 2013–2017 Intel Macs boot cleanly from macOS 26/27 Apple Silicon restores |
| **`/Volumes/<drive>/macdeploy`** | `/bin/bash` smart launcher | Full macOS Terminal & **every** Intel macOS Recovery | Auto-selects `macdeploy.sh` when `/bin/zsh` exists, or transparently falls back to `recovery_restore.sh` (Pure Bash 3.2) on older Recovery images lacking `/bin/zsh` |
| **`macdeploy.sh`** | `/bin/zsh -f` | Full macOS Terminal & modern macOS Recovery (Catalina 10.15+) | Full **20-command** Intel CLI engine (`v3.2.0`) powering both the GUI and terminal automation |
| **`recovery_restore.sh`** | `/bin/bash` (Bash 3.2) | **All** Intel macOS Recovery environments (High Sierra 10.13 – Tahoe 26+) | Lightweight Pure Bash 3.2 Intel Recovery fallback (`v3.2.0`) for `menu`, `info`, `restore`, and `logs` |
| **`sysprep.sh`** | `/bin/zsh` | Full macOS (on a freshly prepared Intel master Mac) | Safe OOBE / *"Hello"* screen reset (removes temp user, `.AppleSetupDone`, NVRAM `boot-args`, local snapshots, Trash) without breaking SIP |

---

## Imaging Drive Folder Layout

When you click **Deploy App & CLI to Drive** in the app (e.g., to `/Volumes/os`), the following self-contained layout is created on your external USB/Thunderbolt imaging SSD:

```text
/Volumes/os/
├── Yes Restore & Backup.app/          # Standalone Universal macOS app + bundled CLI, C helpers & model catalogs
│   └── Contents/Resources/
│       ├── macdeploy.sh               # Full 20-command Zsh Intel CLI engine (v3.2.0)
│       ├── recovery_restore.sh        # Pure Bash 3.2 Intel Recovery fallback engine (v3.2.0)
│       ├── sysprep.sh                 # Safe OOBE "Hello"-screen sysprep script
│       ├── yes-vdm-helper             # Universal arm64+x86_64 AppleHPM USB-PD DFU/Restart helper
│       ├── yes-apfs-efi-embed         # Universal arm64+x86_64 APFS EFI Jumpstart embedder
│       ├── intel_models.json          # 47 Intel Mac models (SwiftUI app)
│       ├── intel_models.tsv           # 47 Intel Mac models (zero-dependency CLI/Recovery)
│       ├── intel_t2_models.json       # 16 Intel T2 Security Chip BridgeOS DFU models
│       └── apple_silicon_models.json  # 50 Apple Silicon M1–M5 models + Apple 120694 DFU port guide
├── macdeploy                          # Executable Recovery & Terminal launcher (+x)
├── imgs/                              # Intel Golden Master .dmg restore images & sidecar .json manifests
│   ├── Sequoia.dmg
│   ├── Sequoia.json
│   └── ...
├── ipsw/                              # Apple Silicon UniversalMac_*_Restore.ipsw & Intel T2 BridgeOS IPSWs
├── installers/                        # Optional local Install macOS *.app, InstallAssistant.pkg, or .dmg files
└── logs/
    ├── restore_history.csv            # Shared 15-column RFC-4180 audit log (Intel TDM + T2 + M-Series DFU + Backup)
    └── jobs/                          # Per-job text transcripts
```

---

## Method of Use — Full macOS Desktop App (GUI)

### 1. First Launch, Login Gate & Permanent Permissions Setup
1. Open **`Yes Restore & Backup.app`** on any Host Mac (Apple Silicon or Intel, macOS 14.0+ — macOS 26/27 Tahoe fully supported).
2. At the **Login Gate**, sign in with the seeded default Admin account (`admin` / `admin123`) and immediately set a strong permanent Admin password.
3. Open **Permissions** (Admin) and review readiness:
   - **Permanent Full Disk Access (Local Bench Signer):** Click **Auto-Fix & Lock Across Updates** once to sign the app with a local trusted certificate in `System.keychain` so macOS never revokes Full Disk Access after updates.
   - **Zero-Prompt Admin Access:** Enable once per bench to install the codesign-verified root runner and eliminate repeated password prompts during batch operations.
   - **Removable Volumes, Notifications, CLI `+x` Bits, and Imaging Drive Write Access:** Verified automatically and surfaced in the persistent **Bench Health Strip**.
4. Open **User Management (`⌘8`)** to create Standard Technician accounts or export/import an encrypted **`.yesusers`** bench roster across additional Host Macs.
5. Open **Dashboard (`⌘1`)**, select your Host Workspace (`~/YesRestoreBackup`) or external imaging SSD (`/Volumes/os`), and click **Deploy & Sync (Host ↔ Drive)**.

### 2. Standard User 5-Screen Bench Workspace vs. Administrator Workspace
- **Standard Users** see a streamlined, mistake-proof 5-screen workspace:
  1. **Dashboard (`⌘1`)** — Bench Health Strip, active jobs, and quick launch cards.
  2. **Intel Target Disk Restore (`⌘2`)** — Port Slot Cards, Hardware QC Intake Snapshot, Zero-⊘ Guard, Erase & Restore, Clear Data (OOBE), and Safe-to-Unplug overlay.
  3. **Intel T2 DFU (`⌘3`)** — 16-model BridgeOS DFU restore/revive, USB `CPID:0x8012`/`BDID` probe, and 1-click VDM DFU/Restart.
  4. **Apple Silicon DFU (`⌘4`)** — 50-model M1–M5 DFU restore/revive, 1-click VDM, `!` iBoot Recovery Rescue, and Clean User Data (OOBE).
  5. **Restore Images (`⌘5`)** — Browse and select verified local `.dmg` and `.ipsw` restore images (read-only selection; library mutations remain Admin-only).
  - Standard Users also have full access to **Clear Data**, **Internet Recovery Rescue (`⇧⌘R`)**, **Fast Barcode Serial Entry (`⌘B`)**, **Change My Password**, and **Log Out (`⇧⌘L`)**.
- **Administrators** additionally unlock **Backup & Images Hub (`⌘5`)**, **Model Rules (`⌘6`)**, **Audit History & PDF QC / Thermal QR Stickers (`⌘7`)**, **User Management (`⌘8`)**, **Live Console Output**, **Host OS Content Cache**, **Completion Webhook Sync**, **Permissions**, **Settings**, and **App Updates**.

### 3. Restoring 1–4 Intel Macs in Target Disk Mode (Simultaneously with DFU / Backup)
1. Shut down each target Intel Mac completely, connect a **Thunderbolt 3/4/5 data cable** (or USB-C/Thunderbolt enclosure) to your Host Mac, press Power on the target Intel Mac, and immediately hold **`T`** until the Thunderbolt icon appears.
2. Open **Intel Target Disk Restore (`⌘2`)** and click **Scan Disks** (or press **`⌘R`**).
3. Review each **Port Slot Card**: verify bus link speed (swap any cable flagged with amber **`SLOW CABLE` 480 Mb/s**), inspect the **Hardware QC Intake Snapshot**, confirm the auto-detected Intel model and highest compatible `.dmg` image, and optionally scan the chassis barcode (**`⌘B`**).
4. Enable **Complete Security Erase** for FileVault-locked Macs, or click **Clean User Data & Sysprep (Hello Screen)** to clear user accounts while keeping macOS intact.
5. Click **Erase & Restore** — wait for the green **Safe-to-Unplug Overlay** and chime/voice announcement before disconnecting.

### 4. Intel T2 DFU (`⌘3`), Apple Silicon M1–M5 DFU (`⌘4`) & Internet Recovery Rescue (`⇧⌘R`)
- **Intel T2 DFU (`⌘3`):** Probe blank/bricked T2 Macs via native USB `CPID:0x8012`/`BDID`, auto-download/reuse cached BridgeOS `.ipsw` packages, trigger DFU/Restart via `yes-vdm-helper`, and hand off the verified model straight to Target Disk Restore.
- **Apple Silicon M1–M5 DFU (`⌘4`):** Run parallel ECID DFU Restore/Revive via `cfgutil` with live `AMRestore` telemetry, 1-Click USB-PD VDM DFU/Restart, 4-Layer `!` iBoot Recovery Rescue, Clean User Data (OOBE), and (Admin) Without-DFU Host OS Content Cache.
- **Internet Recovery Rescue (`⇧⌘R`):** Guided rescue wizard accessible to both Standard Users and Admins for stubborn Intel/T2 units needing `⌥⌘R` Internet Recovery or APFS EFI jumpstart recovery.

### 5. Admin Hub: Backup & Images (`⌘5`), Model Rules (`⌘6`), Audit History (`⌘7`) & Webhook Sync
- **Backup & Images Hub (`⌘5`):** 4-tab Admin suite covering Image Library (import, SHA-256 verify, rename/delete, `ULFO`/`UDZO` recompress, stale staging purge), parallel APFS SSV Golden Master Capture (`--clean-oobe`), Resumable Master Downloader (`images.json`), and Installers / Multi-Boot Master Drive Builder.
- **Model Rules (`⌘6`):** Unified 3-platform rulebook covering **47 Intel Mac models**, **16 Intel T2 DFU models**, and **50 Apple Silicon M1–M5 models** (with custom `.dmg` override pinning and Apple `120694` DFU port locations).
- **Audit History (`⌘7`):** Filter all operations by technician (`Operator`), mode, status, date range, or barcode scan (`⌘B`); export filtered CSV; generate 1-page **PDF QC Certificates**; and print **2.25" × 1.25" Thermal QR Stickers**.
- **Completion Webhook Sync:** Configure an HTTPS webhook endpoint in **Settings** to push real-time JSON job completion records to your shop ERP, RMA tracker, or inventory system.

---

## Keyboard Shortcuts Reference

| Shortcut | Scope | Action |
| :--- | :--- | :--- |
| **`⌘1`** – **`⌘4`** | All Signed-In Users | Switch to **Dashboard (`⌘1`)**, **Intel TDM Restore (`⌘2`)**, **Intel T2 DFU (`⌘3`)**, **Apple Silicon DFU (`⌘4`)** |
| **`⌘5`** | Role-Aware | **Restore Images Library** (Standard User) · **Backup & Images Hub** (Admin) |
| **`⌘6`** – **`⌘8`** | Admin Only | **Model Rules (`⌘6`)**, **Audit History (`⌘7`)**, **User Management (`⌘8`)** |
| **`⌘B`** | All Signed-In Users | Open **Fast Barcode Serial Entry** sheet (auto-strips Apple `'S'` box prefix) |
| **`⇧⌘R`** | All Signed-In Users | Open **Internet Recovery Rescue Wizard** |
| **`⌘R`** | All Signed-In Users | Refresh connected disks, DFU devices, images, and preflight checks |
| **`⇧⌘L`** | All Signed-In Users | Log Out current user (non-disruptive — active background jobs continue) |

---

## Method of Use — CLI in Full macOS Terminal

You can invoke the CLI engine from **Terminal.app** on any macOS host in two ways:

```zsh
# Method 1: Using the deployed launcher on your imaging SSD (recommended)
/Volumes/os/macdeploy <command> [options]

# Method 2: Calling the bundled Zsh engine directly inside the .app bundle
"/Applications/Yes Restore & Backup.app/Contents/Resources/macdeploy.sh" <command> [options]
```

> **Tip:** Add a shell alias (`alias macdeploy='/Volumes/os/macdeploy'`) or run destructive commands with `sudo` (e.g., `sudo /Volumes/os/macdeploy tdm ...`). Use **`--dry-run`** on any command first to preview every action safely without touching any disk.

---

## Method of Use — CLI in macOS Recovery (`⌘R` / `⌥⌘R`)

**No third-party tools, no internet (once images are on your SSD), and works on EVERY Intel Mac from 2013 to 2020.**

### Step-by-Step Recovery Workflow
1. Plug your prepared imaging SSD (e.g., `/Volumes/os`) into the target **Intel Mac**.
2. Power on the Intel Mac and immediately hold:
   - **`⌘ + R`** — Local macOS Recovery, **or**
   - **`⌥ + ⌘ + R`** — Internet Recovery (latest compatible Recovery environment).
   - *(On T2 Intel Macs: if booting from external media is needed, verify Startup Security Utility; note that restoring the **internal** SSD from Recovery Terminal using images on `/Volumes/os/imgs` works even with default T2 settings.)*
3. From the macOS Recovery menu bar, open **Utilities → Terminal**.
4. Verify your imaging drive mount path:
   ```sh
   ls /Volumes
   ```
5. Launch the **Interactive Recovery Menu** (automatically chooses Zsh `macdeploy.sh` or Pure Bash `recovery_restore.sh` depending on what the Recovery image includes):
   ```sh
   /Volumes/os/macdeploy
   ```
   Or run a **1-line unattended auto-restore** directly (auto-detects the Intel Mac's `hw.model`, picks the highest compatible `x86_64` `.dmg` in `/Volumes/os/imgs`, erases the internal SSD to APFS GPT, restores via `asr`, renames to `Macintosh HD`, and logs to `/Volumes/os/logs/restore_history.csv`):
   ```sh
   # Preview safely first (zero disk writes):
   /Volumes/os/macdeploy restore --dry-run

   # Execute full auto-restore (no prompt):
   /Volumes/os/macdeploy restore --yes
   ```
6. When finished, reboot the Intel Mac (`reboot`) — it boots directly into the restored macOS (or straight to the clean *"Hello"* Setup Assistant if you used a Golden Master / `--clean-oobe` / `sysprep-target` workflow).

### Recovery Menu Options
- **Modern Recovery (Zsh — `macdeploy.sh`):**
  1. `Hardware Info & Auto-Detected Latest macOS`
  2. `Auto-Restore This Intel Mac (Recovery Mode)`
  3. `Restore Specific Image Manually`
  4. `Verify Images in <drive>/imgs`
  5. `View Restore Audit Logs`
  6. `Safe Sysprep (Reset to 'Hello' Screen)`
- **Legacy Recovery without `/bin/zsh` (Pure Bash 3.2 — `recovery_restore.sh`):**
  1. `Auto-Restore Recommended macOS`
  2. `Choose Specific .dmg from <drive>/imgs`
  3. `Hardware & Imaging Drive Diagnostics (info)`
  4. `View Recent Restore Logs`

---

## Complete CLI Command Reference (`macdeploy` / `macdeploy.sh`)

### Summary Table of All 18 Subcommands (+ Menu & Help)

| Command | Full macOS | macOS Recovery | Needs `sudo` (Full macOS) | Purpose |
| :--- | :---: | :---: | :---: | :--- |
| `macdeploy` *(no args)* | Yes | Yes (Zsh & Bash) | Optional | Launches the interactive technician menu |
| `info` | Yes | Yes (Zsh & Bash) | No | Displays hardware diagnostics, SMART status, T2 chip, battery cycles, 47-model catalog match & matched `.dmg` |
| `restore` | Yes* | **Primary** (Zsh & Bash) | Yes | Restores an Intel Mac's internal SSD (or explicit `--target`) using auto-matched or chosen `.dmg` |
| `tdm` | **Primary** | Yes (Zsh) | Yes | Restores a Target Disk Mode Intel Mac or external SSD (`/dev/diskN`) with full safety locks, `apfs.efi` Jumpstart embed & Preboot bless |
| `repair-intel-boot` | **Primary** | Yes (Zsh) | Yes | 5-second non-destructive Intel boot repair: embeds `apfs.efi` Jumpstart + `bless --noapfsdriver` + `fsck_apfs` (fixes `?` folder & empty Option menu) |
| `build-master-drive` | **Primary** | No | Yes | Automated whole-disk Master Multi-Boot Bench Drive builder (USB Installers + Live OS partitions + Main `os` library + sync) |
| `backup` | **Primary** | Yes (Zsh) | Yes | Captures an APFS SSV `asr`-scanned master `.dmg` + sidecar `.json` manifest (with optional `--clean-oobe`) |
| `fetch-master` | **Primary** | No | No | Resumable download (`curl -C -`) of a Golden Master `.dmg` via `https://` or `file://` + SHA-256 + `asr imagescan` |
| `fetch-installer` | **Primary** | No | Optional | Downloads an official `Install macOS *.app` into `/Applications` using Apple `softwareupdate` |
| `install-os` | **Primary** | No | Yes (`--mode cli`) | Installs macOS from `.app`/`.pkg`/`.dmg` onto an external drive (`--mode gui` or `--mode cli`) |
| `create-usb` | **Primary** | No | Yes | Creates a bootable macOS installer on a whole external disk (`--disk`) OR single partition (`--volume`) |
| `download` | **Primary** | No | Yes | Downloads official macOS installer and packages it into a compressed `.dmg` in `imgs/` |
| `package-installer` | **Primary** | No | Yes | Packages an existing `Install macOS *.app` into a compressed `.dmg` + `.json` manifest |
| `recompress` | **Primary** | Yes (Zsh) | No | Converts an existing `.dmg` between `ULFO` (LZFSE) and `UDZO` (zlib), re-runs `asr imagescan` & refreshes manifest |
| `reset-oobe` | **Primary** | Yes (Zsh) | Yes | Removes `/var/db/.AppleSetupDone` on a target mounted volume (`/Volumes/...`) so it boots to *"Hello"* Setup Assistant |
| `sysprep-target` | **Primary** | Yes (Zsh) | Yes | Deletes all user accounts (`UID >= 500`) & `/Users/*` data on a restored TDM disk/volume, clears auto-login & Preboot caches, and resets to *"Hello"* Setup Assistant |
| `sysprep` | **Primary** | No | Yes | Runs bundled `sysprep.sh` on a live Intel Mac to wipe temp user & reset to *"Hello"* Setup Assistant |
| `verify` | Yes | Yes (Zsh) | No | Verifies SHA-256 & `hdiutil imageinfo` for one or all `.dmg` images, optionally generating missing `.json` manifests |
| `logs` | Yes | Yes (Zsh & Bash) | No | Displays recent rows from `<drive>/logs/restore_history.csv` |
| `help` / `--help` / `-h` | Yes | Yes (Zsh & Bash) | No | Prints full command usage banner |

*\*Note: `restore` strictly refuses to erase the currently booted macOS root disk (`/`), protecting your Host Mac if invoked outside Recovery.*

---

### Detailed Command Usage & Examples

#### 1. `info` — Hardware, SMART & Intel Catalog Diagnostics
```zsh
macdeploy info [--drive <path>]
```
- `--drive <path>`: Imaging drive root (default: auto-detected `/Volumes/<mount>` or `/Volumes/os` or `$PWD`).
- **Example:**
  ```zsh
  /Volumes/os/macdeploy info --drive /Volumes/os
  ```

#### 2. `restore` — Intel Mac Internal SSD Restore (Recovery Mode Primary)
```zsh
macdeploy restore [--drive <path>] [--image <file.dmg>] [--target </dev/diskN>] [--yes] [--dry-run]
```
- `--drive <path>`: Imaging drive root containing `imgs/` and `logs/`.
- `--image <file.dmg>`: Specific `.dmg` filename inside `<drive>/imgs/` or full path (optional; auto-selected by `hw.model` if omitted).
- `--target </dev/diskN>` (alias `--disk`): Target whole disk (optional; auto-detects internal physical Intel SSD if omitted).
- `--yes` (alias `-y`): Skip interactive `YES` confirmation prompt.
- `--dry-run`: Simulate all commands without erasing or writing disks.
- **Examples:**
  ```zsh
  # Auto-detect Intel model & preview restore safely
  /Volumes/os/macdeploy restore --dry-run

  # Auto-restore internal SSD in macOS Recovery with no confirmation prompt
  /Volumes/os/macdeploy restore --drive /Volumes/os --yes

  # Restore a specific image file
  /Volumes/os/macdeploy restore --drive /Volumes/os --image Sonoma.dmg --yes
  ```

#### 3. `tdm` — Target Disk Mode / External SSD Restore
```zsh
macdeploy tdm --disk </dev/diskN> [--drive <path>] [--model <ModelID>] [--image <file.dmg>] \
  [--snapshot-uuid <UUID>] [--serial <SN>] [--notes <text>] \
  [--force-erase-locked] [--verify] [--no-eject] [--no-rename] [--yes] [--dry-run]
```
- `--disk </dev/diskN>` (alias `--target`, **required**): External or Thunderbolt Target Disk Mode whole disk (Host boot, internal, and imaging drive backing disks are strictly blocked).
- `--drive <path>`: Imaging drive root.
- `--model <ModelID>`: Target Intel Mac Model ID (e.g., `MacBookPro16,1`, `MacBookAir9,1`) for automatic OS/image selection.
- `--image <file.dmg>`: Explicit `.dmg` filename or path (overrides model auto-match).
- `--snapshot-uuid <UUID>`: Optional APFS Sealed System Volume snapshot UUID passed to `asr --toSnapshot`.
- `--serial <SN>` / `--notes <text>`: Optional metadata logged to `logs/restore_history.csv`.
- `--force-erase-locked`: Destroys locked/FileVault-encrypted APFS containers before erasing (no password or Recovery Key required).
- `--verify`: Enables strict post-restore `asr` checksum verification (automatically falls back to `--noverify` if a legacy image lacks embedded UDIF checksums).
- `--no-eject`: Keep target disk attached after restore completes (default auto-ejects).
- `--no-rename`: Skip automatic rename of restored volume to `Macintosh HD`.
- `--yes` (`-y`) / `--dry-run`: Unattended execution or safe simulation.
- **Examples:**
  ```zsh
  # Restore a FileVault-locked 2019 16" MacBook Pro in TDM with strict verification
  sudo /Volumes/os/macdeploy tdm \
    --disk /dev/disk6 \
    --drive /Volumes/os \
    --model MacBookPro16,1 \
    --serial C02TEST12345 \
    --notes "Bench #2 Grade A" \
    --force-erase-locked \
    --verify \
    --yes

  # Dry-run with explicit image and keep mounted afterward
  /Volumes/os/macdeploy tdm --disk /dev/disk6 --image Sequoia.dmg --no-eject --dry-run
  ```

#### 4. `backup` — APFS SSV ASR Master Image Capture
```zsh
macdeploy backup --source <disk_or_vol> --out <out.dmg> [--drive <path>] \
  [--format ULFO|UDZO] [--os-name <name>] [--os-version <ver>] [--os-build <build>] \
  [--clean-oobe] [--yes] [--dry-run]
```
- `--source <disk_or_vol>` (**required**): Mounted Intel macOS volume path (e.g., `/Volumes/Macintosh HD`) or APFS disk device.
- `--out <out.dmg>` (**required**): Output `.dmg` path (also generates sidecar `.json` manifest with SHA-256 and sealed snapshot UUID).
- `--drive <path>`: Imaging drive root for audit logging.
- `--format ULFO|UDZO`: Compression format (`ULFO` LZFSE default; `UDZO` zlib).
- `--os-name`, `--os-version`, `--os-build`: Optional explicit OS metadata overrides (auto-read from source `SystemVersion.plist` if omitted).
- `--clean-oobe`: Non-destructively removes `.AppleSetupDone` inside the captured staging image only (source Mac remains untouched; restored Macs boot straight to *"Hello"*).
- `--yes` (`-y`) / `--dry-run`: Skip prompt or simulate.
- **Example:**
  ```zsh
  sudo /Volumes/os/macdeploy backup \
    --drive /Volumes/os \
    --source "/Volumes/Macintosh HD" \
    --out /Volumes/os/imgs/Sequoia_15_Master.dmg \
    --format ULFO \
    --clean-oobe \
    --yes
  ```

#### 5. `fetch-master` — Resumable Golden Master `.dmg` Downloader
```zsh
macdeploy fetch-master --url <https://...|file://...> [--drive <path>] [--out-name <file.dmg>] \
  [--sha256 <hex>] [--os-name <name>] [--os-version <ver>] [--os-build <build>] [--dry-run]
```
- `--url <URL>` (**required**): Direct `https://`, `http://`, or `file://` URL to a Golden Master `.dmg`.
- `--drive <path>`: Destination imaging drive (`<drive>/imgs/`).
- `--out-name <file.dmg>`: Target filename in `imgs/` (auto-derived from URL if omitted).
- `--sha256 <hex>`: Expected 64-character SHA-256 digest for strict verification before finalizing.
- `--os-name`, `--os-version`, `--os-build`: Optional manifest metadata tags.
- `--dry-run`: Preview download & verification plan.
- **Example:**
  ```zsh
  /Volumes/os/macdeploy fetch-master \
    --url "https://nas.local/macos/Sequoia_15.4_Intel_Master.dmg" \
    --drive /Volumes/os \
    --out-name Sequoia.dmg \
    --sha256 "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
  ```

#### 6. `fetch-installer` — Download Official Apple macOS Installer
```zsh
macdeploy fetch-installer --version <ver> [--dry-run]
```
- `--version <ver>` (**required**): Official Apple macOS version string from `softwareupdate --list-full-installers` (e.g., `15.4.1`, `14.7.5`, `13.7.5`, `12.7.6`). Downloads directly to `/Applications/Install macOS *.app`.
- **Example:**
  ```zsh
  /Volumes/os/macdeploy fetch-installer --version 15.4.1
  ```

#### 7. `install-os` — Install macOS to an External Hard Drive or SSD
```zsh
macdeploy install-os --installer <app|pkg|dmg> --disk </dev/diskN> [--mode gui|cli] \
  [--volume-name <name>] [--user <admin>] [--drive <path>] [--yes] [--dry-run]
```
- `--installer <path>` (alias `--app`, **required**): Path to `Install macOS *.app`, `InstallAssistant.pkg`, or `.dmg` containing an installer.
- `--disk </dev/diskN>` (alias `--target`, **required**): External USB/Thunderbolt whole disk (Host/internal/imaging drives are blocked).
- `--mode gui|cli`:
  - `gui` *(default, SIP-safe on Apple Silicon & Intel)*: Erases the external disk to APFS GPT, unpacks `.pkg`/`.dmg` if needed, and launches Apple's official macOS Installer GUI so you select the drive via *Show All Disks…*.
  - `cli`: Pre-checks `startosinstall --usage` for `--volume` support *before* erasing the disk, then runs headless `startosinstall --agreetolicense --volume`.
- `--volume-name <name>`: APFS volume name (default: `Macintosh HD`).
- `--user <admin>`: Optional Apple Silicon Volume Owner username for `--mode cli`.
- `--drive <path>` / `--yes` (`-y`) / `--dry-run`.
- **Examples:**
  ```zsh
  # SIP-safe GUI mode (recommended on Apple Silicon & Intel hosts)
  /Volumes/os/macdeploy install-os \
    --installer "/Applications/Install macOS Sequoia.app" \
    --disk /dev/disk7 \
    --mode gui \
    --volume-name "Macintosh HD" \
    --yes

  # Headless CLI mode from InstallAssistant.pkg
  sudo /Volumes/os/macdeploy install-os \
    --installer "/Volumes/os/installers/InstallAssistant.pkg" \
    --disk /dev/disk7 \
    --mode cli \
    --volume-name "Macintosh HD" \
    --yes
  ```

#### 8. `create-usb` — Create Bootable macOS Installer (Whole Drive OR Single Partition)
```zsh
macdeploy create-usb --installer <app|pkg|dmg> (--disk </dev/diskN> | --volume </Volumes/Part>) \
  [--volume-name <name>] [--drive <path>] [--yes] [--dry-run]
```
- `--installer <path>` (alias `--app`, **required**): `.app`, `InstallAssistant.pkg`, or `.dmg`.
- `--disk </dev/diskN>` (alias `--target`): Erases the **entire** external USB drive/SSD to JHFS+ GPT and runs Apple's `createinstallmedia`.
- `--volume </Volumes/Part>`: Formats **only that single external partition** (preserving all other partitions on the drive!) and runs `createinstallmedia`. *(Mutually exclusive with `--disk`.)*
- `--volume-name <name>`: Temporary staging volume label before `createinstallmedia` renames it.
- `--drive <path>` / `--yes` (`-y`) / `--dry-run`.
- **Examples:**
  ```zsh
  # Whole USB flash drive (erases entire disk)
  sudo /Volumes/os/macdeploy create-usb \
    --installer "/Applications/Install macOS Monterey.app" \
    --disk /dev/disk8 \
    --yes

  # Single partition on a multi-partition external drive (keeps other partitions safe)
  sudo /Volumes/os/macdeploy create-usb \
    --installer "/Applications/Install macOS Sequoia.app" \
    --volume "/Volumes/BootUSBPart" \
    --yes
  ```

#### 9. `download` & `package-installer` — Package Official Installers into `.dmg`
```zsh
macdeploy download --version <ver> --out-dir <imgs_dir> [--format ULFO|UDZO] [--dry-run]
macdeploy package-installer --app "<Install macOS *.app>" --out-dir <imgs_dir> [--format ULFO|UDZO] [--dry-run]
```
- `download`: Fetches official macOS version `<ver>` via `softwareupdate` and immediately invokes `package-installer`.
- `package-installer`: Packages an existing `Install macOS *.app` into a compressed `.dmg` (`ULFO` or `UDZO`) plus a sidecar `.json` manifest in `--out-dir`.
- **Example:**
  ```zsh
  sudo /Volumes/os/macdeploy package-installer \
    --app "/Applications/Install macOS Ventura.app" \
    --out-dir /Volumes/os/imgs \
    --format ULFO
  ```

#### 10. `recompress` — Convert `.dmg` Between `ULFO` and `UDZO`
```zsh
macdeploy recompress --image <file.dmg> --format ULFO|UDZO [--keep-original] [--dry-run]
```
- `--image <file.dmg>` (alias `--source`, **required**): Existing `.dmg` file to convert.
- `--format ULFO|UDZO`: Target UDIF compression (`ULFO` = LZFSE fast/compact; `UDZO` = zlib legacy compatibility).
- `--keep-original`: Keeps the original `.dmg` and writes a new `_<FORMAT>.dmg` alongside it (default atomically replaces the original after verifying `asr imagescan` & recomputing SHA-256).
- **Example:**
  ```zsh
  /Volumes/os/macdeploy recompress --image /Volumes/os/imgs/Sonoma.dmg --format ULFO
  ```

#### 11. `reset-oobe` — Reset Mounted Target Volume to Clean *"Hello"* Screen
```zsh
macdeploy reset-oobe --volume </Volumes/Target> [--yes] [--dry-run]
```
- Removes `/var/db/.AppleSetupDone` on the specified mounted non-root volume (refuses `/` and `/System`).
- **Example:**
  ```zsh
  sudo /Volumes/os/macdeploy reset-oobe --volume "/Volumes/Macintosh HD" --yes
  ```

#### 12. `sysprep-target` — Clean User Data & Sysprep a Target Disk Mode Mac to *"Hello"* Screen
```zsh
macdeploy sysprep-target (--disk </dev/diskN> | --volume </Volumes/Target>) \
  [--drive <path>] [--no-eject] [--yes] [--dry-run]
```
- `--disk </dev/diskN>` (alias `--target`): Whole disk of a restored Target Disk Mode Intel Mac (auto-resolves the APFS `Data` volume, or single-volume APFS/HFS+ on legacy macOS).
- `--volume </Volumes/Target>`: Explicit mounted target Data volume path (strictly refuses `/` and `/System*`).
- `--drive <path>`: Imaging drive root (hard-blocked from ever being modified).
- `--no-eject`: Keep target disk attached after cleanup (default syncs and cleanly ejects).
- `--yes` (`-y`) / `--dry-run`: Unattended execution or safe simulation.
- **What it cleans (keeps macOS 100% intact):**
  1. Removes all non-system `dslocal` user records (`UID >= 500`) and strips them from `admin.plist` & `staff.plist` (preserves `root`, `_*`, `daemon`, `nobody`, `Guest`).
  2. Deletes user home directories under `/Users/*` (clears `uchg` flags first, preserves `Shared`, `Guest`, `.localized`, `.DS_Store`) and empties target root `.Trash`.
  3. Deletes `.AppleSetupDone`, `.AppleLanguageSetupDone`, `.AppleDiagnosticsSetupDone`, `.AppleBuddySetupDone`, `/private/etc/kcpassword`, Setup Assistant preferences, and clears `autoLoginUser` / `lastUserName`.
  4. Architecture-safely prunes cached `UID >= 500` user plists and `AdminUserRecoveryInfo.plist` on the APFS `Preboot` volume without touching `boot.efi` or `cryptex1`.
- **Examples:**
  ```zsh
  # Clean all user data & reset a restored TDM Intel Mac to the fresh "Hello" screen
  sudo /Volumes/os/macdeploy sysprep-target --disk /dev/disk4 --drive /Volumes/os --yes

  # Preview cleanly without making any changes
  /Volumes/os/macdeploy sysprep-target --disk /dev/disk4 --dry-run
  ```

#### 13. `sysprep` — Full Safe Sysprep on a Live Intel Mac via `macdeploy`
```zsh
macdeploy sysprep [--user <Admin>] [--reboot | --shutdown | --no-power] [--yes] [--dry-run]
```
- Delegates all flags directly to bundled `sysprep.sh` (see [Standalone Safe OOBE Sysprep](#standalone-safe-oobe-sysprep-sysprepsh) below).

#### 14. `verify` — Verify Image Integrity & Generate Missing `.json` Manifests
```zsh
macdeploy verify [--drive <path>] [--all | --image <file.dmg>] [--generate-manifests]
```
- `--all`: Verifies every `.dmg` in `<drive>/imgs/`.
- `--image <file.dmg>`: Verifies a single `.dmg`.
- `--generate-manifests`: Auto-creates sidecar `.json` manifests (with SHA-256, size, and inferred Intel OS version) for any `.dmg` lacking one.
- **Example:**
  ```zsh
  /Volumes/os/macdeploy verify --drive /Volumes/os --all --generate-manifests
  ```

#### 15. `logs` — View Restore & Backup Audit History
```zsh
macdeploy logs [--drive <path>] [--limit <N>]
```
- `--limit <N>`: Number of most recent CSV entries to display (default: `25`).
- **Example:**
  ```zsh
  /Volumes/os/macdeploy logs --drive /Volumes/os --limit 50
  ```

---

## Pure Bash 3.2 Recovery Fallback Engine (`recovery_restore.sh`)

On older Intel Macs booted into **High Sierra (10.13) / Mojave (10.14)** BaseSystem Recovery where `/bin/zsh` is not present, `/Volumes/<drive>/macdeploy` automatically invokes `recovery_restore.sh` using `/bin/bash`. You can also call it directly:

```sh
# Launch interactive Pure Bash 3.2 Recovery menu
/bin/bash "/Volumes/os/Yes Restore & Backup.app/Contents/Resources/recovery_restore.sh"

# Hardware & 47-model Intel catalog diagnostics
/bin/bash "/Volumes/os/Yes Restore & Backup.app/Contents/Resources/recovery_restore.sh" info --drive /Volumes/os

# Auto-restore internal Intel SSD (or specify --image / --target)
/bin/bash "/Volumes/os/Yes Restore & Backup.app/Contents/Resources/recovery_restore.sh" restore --drive /Volumes/os --yes
/bin/bash "/Volumes/os/Yes Restore & Backup.app/Contents/Resources/recovery_restore.sh" restore --drive /Volumes/os --image Monterey.dmg --dry-run

# Inspect recent audit logs
/bin/bash "/Volumes/os/Yes Restore & Backup.app/Contents/Resources/recovery_restore.sh" logs --drive /Volumes/os --limit 20
```

- Shares the exact same 47-model `intel_models.tsv` catalog, APFS backing-disk safety guards (`get_backing_whole_disks`, `disk_matches_any`), Intel-only `.dmg` guard (`is_dmg_intel_compatible`), `Macintosh HD` auto-renaming, and 15-column `logs/restore_history.csv` schema as `macdeploy.sh`.

---

## Standalone Safe OOBE Sysprep (`sysprep.sh`)

Run `sysprep.sh` directly on an Intel Mac you just configured before capturing a Golden Master image (or before handing it off to a customer):

```zsh
sudo "/Volumes/os/Yes Restore & Backup.app/Contents/Resources/sysprep.sh" \
  [--user <username>] [--reboot | --shutdown | --no-power] [--yes] [--dry-run]
```

| Option | Default | Description |
| :--- | :--- | :--- |
| `--user <name>` | `Admin` | Temporary technician user account to remove (strictly refuses `root`, `Shared`, `Guest`, `_` system accounts, UID `< 500`, and path-traversal strings) |
| `--reboot` | *(default)* | Reboot into macOS Setup Assistant (*"Hello"* screen) after completion |
| `--shutdown` | — | Power off after completion (ideal right before booting into Target Disk Mode for master capture) |
| `--no-power` | — | Complete all cleanup steps without rebooting or shutting down |
| `--yes` / `-y` | Off | Skip interactive `YES` confirmation prompt |
| `--dry-run` | Off | Preview every cleanup action safely without modifying the Mac |

**What `sysprep.sh` cleans (SIP-safe — never breaks `/Library/Preferences` system daemons):**
1. Removes the temporary technician user from `admin`, `dscl`, and `/Users/<username>`.
2. Deletes `/var/db/.AppleSetupDone` and `/private/var/db/.AppleSetupDone`.
3. Clears custom NVRAM `boot-args` (gracefully ignored if NVRAM is locked).
4. Purges local Time Machine APFS snapshots (`tmutil deletelocalsnapshots /`).
5. Empties user Trash folders.

---

## Built-In Safety Locks & Protections

- **Strict Platform Isolation:** Intel TDM (`TargetDiskRestoreView`, `DiskDiscoveryService`, `macdeploy.sh`, `recovery_restore.sh`), Intel T2 DFU (`IntelT2DFUController`, `IntelT2DFUService`), and Apple Silicon M1–M5 DFU (`AppleSiliconRestoreView`, `AppleSiliconController`, `AppleSiliconService`, `yes-vdm-helper`) run in isolated pipelines; Apple Silicon DFU hard-blocks non-Mac devices (iPhones, iPads, Watches, TVs) and Intel T2 (`iBridge`) Macs.
- **Host Mac & Imaging Drive Hard Lock:** Both Swift (`DiskDiscoveryService`) and Shell (`get_backing_whole_disks` + `disk_matches_any`) resolve **both** synthesized APFS container disks (`disk3`) **and** their underlying physical store whole disks (`disk0`) so neither `/` (Host OS), any internal disk (in TDM/USB/install-os/sysprep-target mode), nor the active imaging SSD (`/Volumes/os`) can ever be erased or modified.
- **Pre-Restore Capacity & Host Free-Space Guards:** Intel TDM verifies target SSD byte capacity ≥ `.dmg` byte size before erasing; Apple Silicon DFU and the Bench Health Strip verify Host Boot Volume free space (`>= 60 GB` recommended for IPSW extraction) before running `cfgutil`.
- **RBAC & Tamper-Evident User Store:** Mandatory Login Gate, PBKDF2-HMAC-SHA512 hashing, macOS Keychain HMAC-SHA256 tamper protection, and strict Admin gating for Audit History, Console, Backup, Settings, Permissions, and User Management.
- **Permanent Local Bench Signer & TCC-Preserving Elevation:** Local certificate signing preserves Full Disk Access across updates; Zero-Prompt root runner and `sudo -S -A` keep TCC active across `asr` and `hdiutil`.
- **Cross-Architecture Host & macOS 26/27 Support:** Automatically detects Apple Silicon (`arm64`) Host Macs, passes `--no-personalization` to `asr`, embeds Apple-signed `apfs.efi` via `yes-apfs-efi-embed` + `bless --noapfsdriver`, attaches `UDRW`/read-only DMGs with a temporary `-shadow` file (`EROFS`-safe), and verifies APFS Sealed System Volume restores when `APFSContainerEFIEmbed` returns `49197`.
- **Apple Configurator GUI Conflict Guard & Sleep/Quit Protection:** Prevents concurrent USB claim collisions with Apple Configurator GUI, blocks Mac idle sleep (`IOPMAssertion` / `ProcessInfo.beginActivity`), and prompts before quitting while disk or DFU jobs are active.

---

## Troubleshooting & Bench Cheat Sheet

| Symptom | Fix |
| :--- | :--- |
| **FDA prompts reappear after app update** | Open **Permissions → Permanent Full Disk Access** (Admin) and click **Auto-Fix & Lock Across Updates** once, grant FDA once, and relaunch. |
| **Slow Intel TDM restore (~35 MB/s)** | Look for the amber **`SLOW CABLE` (USB 2.0 480 Mb/s)** badge on the Port Slot Card and swap to a Thunderbolt 3/4/5 or USB-3.2 10 Gb/s data cable. |
| **2013–2017 Non-T2 Intel Mac shows `?` folder or empty Option menu** | Connect in TDM and click **`Repair Intel Boot (apfs.efi + Bless)`** (takes ~5 seconds), or run `sudo /Volumes/os/macdeploy repair-intel-boot --disk /dev/diskN --yes`. |
| **Apple Silicon Mac shows `!` (`support.apple.com/mac/restore`) or `Recovery` badge instead of `DFU`** | The Mac is in `iBoot Recovery`, not true `DFU`. Click **`Put Mac into DFU (1-Click)`** (using the exact Apple `120694` DFU port + USB-C data cable), or click **`Fix ! Recovery`** to run the 10-second interactive countdown ring. |
| **Apple Silicon DFU fails with `Error 4042` / `Error 21 (0x15)` / `Error 4013`** | Check the **Smart Diagnostic Card**: `Error 4042` = stuck in `!` Recovery (use 1-Click DFU) or post-flash reconnect timeout (check target screen), `Error 21` = cable/hub/Accessory dialog (plug directly Host→Target and accept *"Allow accessory to connect?"*), `Error 4013` = Host disk space (`>= 60 GB` free) or hardware/cable drop. |
| **Blank Intel T2 Mac model unknown** | Click **`Probe Blank T2 via USB`**, scan the bottom-case barcode (**`⌘B`**), or open **Internet Recovery Rescue (`⇧⌘R`)**. |
| **Restored Intel Mac boots to an old user login instead of the *"Hello"* screen** | Select the restored Intel Mac in **Intel Target Disk Restore** and click **`Clean User Data & Sysprep (Hello Screen)`** (or run `sudo /Volumes/os/macdeploy sysprep-target --disk /dev/diskN --yes`). |
| **Target Intel Mac is FileVault-encrypted / asks for password** | Dismiss the macOS password prompt and enable **Complete Security Erase** (`--force-erase-locked`) to cryptographically wipe locked APFS containers before restore. |
| **Older Intel Mac in Recovery says `zsh: not found`** | Always run `/Volumes/os/macdeploy` (not `macdeploy.sh` directly) — the launcher automatically runs Pure Bash 3.2 `recovery_restore.sh`. |

---

## Project Structure, Building & Testing

```text
Yes Restore & Backup.xcodeproj/        # Xcode project (MyApp + YesRestoreBackupTests + shared scheme)
Helpers/
├── yes_vdm_helper.c                   # Native C + IOKit AppleHPM USB-PD DFU/Restart helper source
└── yes_apfs_efi_embed.c               # Native C APFS EFI Jumpstart (nx_efi_jumpstart / JSDR) embedder source
docs/
└── Yes_Restore_and_Backup_User_Guide.pdf
scripts/
├── build_release.sh                   # Universal arm64 + x86_64 .app, C helpers, inside-out signing, .zip, .dmg, SHA256SUMS.txt & update.json
└── generate_user_guide.swift          # CLI PDF User & Technician Manual generator (v3.2.0)
MyApp/
├── MyApp.swift                        # Single-window app entry, Bench menu shortcuts, MenuBarExtra & quit-guard delegate
├── ContentView.swift                  # Login Gate, NavigationSplitView, Bench Health Strip & Safe-to-Unplug overlay
├── Models/
│   ├── AppAuthModels.swift            # RBAC roles, Standard User 5-screen workspace, PBKDF2/HMAC store models
│   ├── AppModels.swift                # Core data models, Intel catalog types, jobs, QC snapshot, webhook, audit & updates
│   ├── AppleSiliconModels.swift       # Isolated Apple Silicon M1–M5 DFU, VDM, Recovery & Host Cache models
│   └── IntelT2Models.swift            # Isolated Intel T2 Security Chip DFU models
├── Resources/
│   ├── apple_silicon_models.json      # 50 Apple Silicon M1–M5 models + Apple 120694 DFU port guide
│   ├── intel_models.json              # 47 Intel Mac models (JSON)
│   ├── intel_models.tsv               # 47 Intel Mac models (Recovery-safe TSV)
│   ├── intel_t2_models.json           # 16 Intel T2 BridgeOS DFU models
│   ├── macdeploy.sh                   # Full 20-command Zsh Intel CLI engine (v3.2.0)
│   ├── recovery_restore.sh            # Pure Bash 3.2 Intel Recovery fallback engine (v3.2.0)
│   ├── sysprep.sh                     # Safe OOBE "Hello"-screen sysprep script
│   ├── yes-vdm-helper                 # Bundled Universal arm64 + x86_64 AppleHPM VDM helper
│   └── yes-apfs-efi-embed             # Bundled Universal arm64 + x86_64 APFS EFI Jumpstart helper
├── Services/                          # AppController, Auth, BenchCodeSigning, ZeroPrompt, TDM/T2/M-Series DFU, Sync, Audit, Webhooks
└── Views/                             # Dashboard, TargetDiskRestore, IntelT2DFU, AppleSiliconRestore, RestoreImagesLibrary, BackupAndImages, ModelRules, AuditHistory, UserManagement, Permissions, Settings, Updates
YesRestoreBackupTests/
└── YesRestoreBackupTests.swift        # Automated Swift Testing unit & integration test suite
```

### Building & Testing in Xcode
1. Open **`Yes Restore & Backup.xcodeproj`** in Xcode on macOS 14.0+.
2. Select the **`Yes Restore & Backup`** scheme and press **`⌘R`** to build and run.
3. Press **`⌘U`** (or run CLI below) to execute the automated unit & integration test suite:
   ```zsh
   xcodebuild test \
     -project "Yes Restore & Backup.xcodeproj" \
     -scheme "Yes Restore & Backup" \
     -destination "platform=macOS"
   ```

### Rebuilding the Universal Native C Helpers (`Helpers/*.c` → `MyApp/Resources/`)
`scripts/build_release.sh` automatically compiles both Universal (`arm64` + `x86_64`) C helpers during release packaging. When iterating locally in Xcode after editing `Helpers/yes_vdm_helper.c` or `Helpers/yes_apfs_efi_embed.c`, rebuild the bundled Universal binaries into `MyApp/Resources/` with:
```zsh
SDK="$(xcrun --sdk macosx --show-sdk-path)"
for arch in arm64 x86_64; do
  xcrun clang -Wall -Wextra -Werror -O2 -isysroot "$SDK" -mmacosx-version-min=14.0 -arch "$arch" \
    Helpers/yes_vdm_helper.c -framework IOKit -framework CoreFoundation -o "/tmp/yes-vdm-helper_${arch}"
  xcrun clang -Wall -Wextra -Werror -O2 -isysroot "$SDK" -mmacosx-version-min=14.0 -arch "$arch" \
    Helpers/yes_apfs_efi_embed.c -o "/tmp/yes-apfs-efi-embed_${arch}"
done
lipo -create /tmp/yes-vdm-helper_arm64 /tmp/yes-vdm-helper_x86_64 -output MyApp/Resources/yes-vdm-helper
lipo -create /tmp/yes-apfs-efi-embed_arm64 /tmp/yes-apfs-efi-embed_x86_64 -output MyApp/Resources/yes-apfs-efi-embed
chmod 755 MyApp/Resources/yes-vdm-helper MyApp/Resources/yes-apfs-efi-embed
```

### Building a Universal (`arm64` + `x86_64`) Release Package
```zsh
./scripts/build_release.sh --version 3.2.0 --build 1
```
Optionally pass `CODESIGN_IDENTITY="Developer ID Application: ..."` and `NOTARY_KEYCHAIN_PROFILE="..."` (or `NOTARY_APPLE_ID` / `NOTARY_TEAM_ID` / `NOTARY_APP_PASSWORD`) to enable Hardened Runtime inside-out Developer ID signing and Apple notarization.

Produces in `dist/`:
- `Yes Restore & Backup.app` (inside-out signed Universal binary + Universal `yes-vdm-helper` + Universal `yes-apfs-efi-embed`)
- `Yes-Restore-and-Backup-v3.2.0-macOS-Universal.zip`
- `Yes-Restore-and-Backup-v3.2.0-macOS-Universal.dmg`
- `Yes_Restore_and_Backup_User_Guide.pdf`
- `SHA256SUMS.txt` (includes `.zip`, `.dmg`, and User Guide `.pdf`) & `update.json`

---

## Author & License

Created by **Muhammad Muzammal Ashraf**.  
Copyright © 2025–2026 Muhammad Muzammal Ashraf. All rights reserved.
