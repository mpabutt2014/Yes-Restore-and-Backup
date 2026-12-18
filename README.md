# Yes Restore & Backup

**Standalone Intel Mac (`x86_64`) & Apple Silicon (`M1`–`M4`) macOS Restore, 1-Click DFU / Restart VDM Control, `!` iBoot Recovery Rescue, Parallel Target Disk Mode, Target Disk Sysprep ("Hello" Screen), APFS SSV Backup & Recovery CLI Workbench**

> **Version:** `2.5.0`  
> **Latest Release:** [GitHub Releases (`v2.5.0`)](https://github.com/mpabutt2014/Yes-Restore-and-Backup/releases/latest)  
> **Intel-Only Archive Release:** [`v2.2.10 — Intel Only`](https://github.com/mpabutt2014/Yes-Restore-and-Backup/releases/tag/v2.2.10) (preserved permanently on GitHub Releases)  
> **Author:** Muhammad Muzammal Ashraf  
> **Target Hardware:** **Intel Mac Series (`x86_64`)** (44 models, 2013–2020, TDM / Recovery / APFS `.dmg`) **+ Dedicated Isolated Apple Silicon (`M1`–`M4`) Section** (47-model official Apple `120694` DFU port guide, built-in 1-Click `Put Mac into DFU` & `Restart Target Mac` USB-PD VDM engine, 4-Layer `!` iBoot Recovery Rescue, parallel ECID DFU `.ipsw` Restore/Revive, and Zero-USB / Zero-`.app` Host OS Cache Accelerator for Without-DFU restores). **Both Apple Silicon (`arm64`) and Intel (`x86_64`) Macs can run the Host Desktop App**.  
> **Requirements:** macOS 14.0+ (SwiftUI Desktop App) · macOS Recovery (Zsh + Pure Bash 3.2 fallback) · **Zero third-party dependencies** (no Homebrew, Python, `jq`, `macvdmtool`, or `mist-cli`).  
> **Printable User Guide (PDF):** [docs/Yes_Restore_and_Backup_User_Guide.pdf](docs/Yes_Restore_and_Backup_User_Guide.pdf)

---

## What's New in `v2.5.0`

- **Unified High-Readability Large-Font Live Console (`ConsoleTerminalView` — Intel + Apple Silicon):**
  - **Bench-Readable Typography:** Upgrades Intel (`LiveConsoleView`), Apple Silicon (`AppleSiliconRestoreView`), and `SavedJobLogsSheet` from tiny 10–11 pt boxes to a crisp **14 pt default monospace terminal** with `4 pt` line spacing, persistent **`A−` / `A+` zoom (`12 pt` → `22 pt`)**, high-contrast **Dark Pro Terminal / System theme toggle**, **Standard (`300 pt`) ↔ Tall (`520 pt`) ↔ Pop-Out Full-Screen Console Sheet**, **Auto-Scroll Lock + Jump to Latest**, **`All / Milestones / Errors & Warns`** filter + inline search, **Copy**, **Export `.log`**, and a large bench-readable **Active-Step Hero Banner** with live `Elapsed` & `ETA`.
  - **Clean Apple Silicon `cfgutil` Milestone Formatter & Auto-Archived Logs:** Collapses noisy multi-line OpenStep plist progress dumps (`}{ Progress = ...; Step = ...; Type = Progress; }`) into clean timestamped milestones (`[HH:mm:ss] [STEP 4/4 • 33%] Installing System`) with a **Raw Output** toggle for debugging. Wires live large-font consoles into **all** M-Series surfaces (DFU Queue, Official IPSW Downloader, Clean User Data/OOBE, and Host Content Cache) and automatically archives M-Series logs to `logs/jobs/`.
- **Intel Target Disk Mode — 4-Layer Automatic Model Detection & Latest Available Compatible OS Auto-Selection:**
  - **4-Layer `IntelTDMModelDetector`:** Automatically identifies connected Intel TDM Macs using (1) Thunderbolt/USB IORegistry hardware bus descriptors, (2) unencrypted APFS **`Preboot` Apple EFI Board-ID** lookup covering all 44 Intel Macs (works **even when FileVault is locked!**), and (3) deep mounted macOS volume probing (`DiagnosticReports/*.ips/.diag`, `/Users/*/Library/Preferences/com.apple.SystemProfiler.plist` `CPU Names`, MDM activation records, and `install.log`).
  - **Zero-Click Auto-Bind & True Latest Available OS Resolution:** Newly connected Thunderbolt TDM Macs automatically bind their detected model and resolve the **highest compatible Intel `.dmg` actually present on your drive** (across both manifest-backed and legacy `.dmg` images, breaking ties by verified manifest and numeric point version like `13.7.8 > 13.6.9`) with transparent detection-source and match-quality badges.
- **Apple Silicon (`M1`–`M4`) Clean User Data & Factory OOBE (`"Hello"` Screen) Engine (`AppleSiliconOOBEService`):**
  - **Mode 1 — Instant Hardware-Clean Factory OOBE (~2 min, Keeps OS):** Pre-flight inspector (`chip/model`, `macOS`, `FileVault`, `Find My`, `AC Power`, and APFS **Volume Owners** via `diskutil apfs listUsers /`), 1-click **Erase This Mac → `'Hello'` Screen** (`Erase Assistant.app`), bench-deployable **`/Volumes/os/m-oobe` + clickable `M-Series OOBE Reset.command`** (plus `macdeploy m-oobe` CLI), and **Safe Extra-User Cleanup** (`sysadminctl -deleteUser`) with a **hard Secure Enclave guard** that blocks deleting the sole Volume Owner.
  - **Mode 2 — Zero-Password Clean Wipe (`USB-C DFU`):** 1-click jump to DFU Restore with local cached `.ipsw` for locked/unknown-password Macs.
  - **Mode 3 — Remote Host → Target OOBE (`Thunderbolt Bridge / LAN SSH`) & Recovery Guide:** Remote inspection, remote `Erase Assistant` launch, interactive SSH Terminal handoff, and Recovery `Erase Mac` + Host Cache workflow.
- **63 Automated Swift Testing Unit & Integration Tests:** All 55 existing tests + 8 new `v2.5.0` tests passing with **0 errors and 0 compiler warnings**.

### `v2.4.0` Highlights

- **CRITICAL Intel Boot Fix (`MacBookPro14,2` & All 2013–2017 Non-T2 Intel Macs — Native `yes-apfs-efi-embed` + `bless --noapfsdriver`):**
  - **Root Cause Solved:** On macOS 26/27 Apple Silicon hosts, Apple stubbed `APFSContainerEFIEmbed` inside `APFS.framework` to unconditionally return `49197` (`ENOTSUP`), causing `asr` to leave `nx_efi_jumpstart == 0` and skip post-replication Preboot blessing—resulting in a flashing `?` folder and an empty Option (`⌥`) Boot Picker on 2013–2017 Non-T2 Intel Macs.
  - **Bundled Pure-C Universal `yes-apfs-efi-embed` (`Helpers/yes_apfs_efi_embed.c`):** Zero-dependency `arm64 + x86_64` helper that extracts Apple's own signed `/usr/standalone/i386/apfs.efi` from the restored Intel macOS volume, allocates blocks safely in APFS `spaceman` (64 MB to 16 TB+ containers, CAB+CIB aware), writes the official `nx_efi_jumpstart_t` (`JSDR` v1) record at superblock offset `0x4F8` with Fletcher-64 checksums, runs `/usr/sbin/bless --noapfsdriver --bootefi` on Preboot, and validates the container with `/sbin/fsck_apfs -n` (**zero warnings**). Wired automatically into both `tdm`/`restore` AND `backup`!
  - **1-Click 5-Second `Repair Intel Boot (apfs.efi + Bless)` Button (`macdeploy repair-intel-boot`):** Non-destructively fixes already-restored Intel Macs stuck on the flashing `?` folder without re-copying macOS.
- **Host Mac Setup & Dual Workspace (`~/YesRestoreBackup` + `Change…`):**
  - 1-click **Setup on Host Mac** card on the Dashboard installs the app into `/Applications` (if needed), initializes your local Host Mac Workspace (`~/YesRestoreBackup` by default, changeable via `Change…`), and adds an instant **Host Mac ↔ External Drive** active workspace switcher.
- **Smart External Drive Picker & Two-Way Image Sync (`Host ↔ Drive`):**
  - Clicking **Deploy & Sync (Host ↔ Drive)** checks whether your connected external device already has a workspace; if not, it automatically prompts you to select a mounted external volume, choose a folder, or launch the Master Drive Builder.
  - Pure Swift streamed 4 MB atomic `.yes_sync_part` Two-Way Sync with `< 2 ms` 3-point 64 KB fingerprint conflict detection (`Keep Newer` / `Keep Host` / `Keep Drive` / `Keep Both` / `Skip`), sidecar `.json` manifest pairing, real unallocated free-space reserve guards (`25 GB` Host / `5 GB` Drive), deduplicated append-only `restore_history.csv` merge, live MB/s progress + clean Cancel, and **zero auto-delete**.
- **Automated Whole-Disk Master Multi-Boot Bench Drive Builder (`macdeploy build-master-drive`) & Non-Destructive Batch Installers:**
  - Automatically detects your physical external SSD/HDD size (or accepts a custom total GB budget) and dynamically sizes & partitions the drive into **Bootable macOS USB Installers (`JHFS+` via `createinstallmedia`)**, **Bootable Live macOS Systems (`APFS` restored from your own Golden Master `.dmg` images via isolated slice `asr` + `yes-apfs-efi-embed` + `bless --noapfsdriver`)**, and your **Main `os` Imaging Partition (`JHFS+` default or `APFS`, `R` remainder)** with automated App/CLI deployment and image sync in a single-password pipeline.
  - Includes hard source-vs-target disk collision protection, Rosetta 2 check for older `x86_64`-only `createinstallmedia` binaries, and a non-destructive **Batch Installers** sheet for pre-existing external partitions.
- **55 Automated Swift Testing Unit & Live Integration Tests:** Including live `/tmp` APFS sparseimage `yes-apfs-efi-embed` + `fsck_apfs -n` validation, full Two-Way Sync + Conflict + Atomic Rollback + CSV Merge tests, and Master Drive Auto-Sizing + Collision Guard tests (**0 errors, 0 compiler warnings**).

### `v2.3.2` Highlights

- **Intel ASR Backup APFS EFI Embed `error 49197` Fix (`v2.3.2`):**
  - **Strict `error 49197` Verification Guard in `cmd_backup`:** Fixes Intel Golden Master `.dmg` backups failing at Step `[4/6]` with `Couldn't embed the APFS EFI driver - error 49197` on Apple Silicon macOS 26/27 Host Macs (Catalina 10.15, Monterey 12, Ventura 13, Sonoma 14, Sequoia 15). When Apple `asr` finishes 100% APFS volume group replication before returning benign `ENOTSUP` (`49197`) on legacy Intel `apfs.efi` embedding, `macdeploy.sh` strictly verifies the staged `System`, `Data`, `Preboot` (`boot.efi`), and `Recovery` volumes and proceeds seamlessly to `hdiutil convert` + `asr imagescan`.
  - **Backup Staging Resilience:** Sizes the staging `.sparsebundle` using full source APFS container usage (`Capacity In Use By Volumes + 15 GB`), suppresses Spotlight on the staging mount before `asr`, automatically retries against an empty unmounted APFS staging container if the mounted target fails pre-replication, and cleanly unmounts the synthesized staging container before `hdiutil detach` / `hdiutil convert`.
  - **52 Automated Swift Testing Tests:** Zero errors, zero compiler warnings.

### `v2.3.1` Highlights

- **Apple Silicon DFU Step 4 Progress & Post-Flash Transition Hardening (`v2.3.1`):**
  - **OpenStep Plist & 4-Step Progress Mapping:** Parses Apple's native `cfgutil --progress` OpenStep plist lines (`Progress = "0.33";`, `Step 4 of 4: Installing System`) across all 4 steps so `Step 4/4` reflects true overall progress and clearly notifies you when `cfgutil` pauses console output while flashing NAND and rebooting.
  - **Smart Post-Step-4 Transition Timeout Detection (`Error 4042` / `Code -402652943`):** Distinguishes early DFU failures from Apple `DeviceService`'s 10-minute post-flash `RestoreOS → BootedOS` USB reconnect timeout (`CHECK TARGET SCREEN` badge + 1-click **`Allow Accessories → Always`** shortcut to Privacy & Security).
  - **Accurate Host SSD Free-Space Guard & 1-Click Apple Configurator Cache Rescue:** Reads real unallocated free space on the Host boot SSD (without APFS purgeable snapshots hiding a full disk), warns before starting DFU Restore when `< 60 GB` free, and adds 1-click **`Move Mac IPSW to Drive`** (moves cached `UniversalMac_*.ipsw` straight into `/Volumes/os/ipsw/`) and **`Clear Configurator Cache`** buttons.
  - **51 Automated Swift Testing Tests:** Zero errors, zero warnings, zero Intel side code modified.

### `v2.3.0` Highlights

- **Dedicated Isolated `Apple Silicon (M-Series)` Section (`v2.3.0`):** Completely isolated from Intel Target Disk Mode (zero Intel restore/erase/backup/catalog/sysprep code modified), built with zero third-party dependencies:
  1. **Tab 1 — With DFU Mode (Clean OS + Firmware `.ipsw`):**
     - **Built-In 1-Click `Put Mac into DFU (1-Click)` & `Restart Target Mac` (`yes-vdm-helper`):** Bundled Universal (`arm64` + `x86_64`) native IOKit C helper compiled directly from [`Helpers/yes_vdm_helper.c`](Helpers/yes_vdm_helper.c) using Apple's built-in `AppleHPM` / `AppleHPMLib.plugin` USB-PD VDM stack (SIP stays ON, zero external tools). Enumerates Host USB-C ports (`RID 0/1/2…`, auto-filtering MagSafe), sends Apple's USB-PD DFU VDM or Reboot VDM with a single click, and auto-polls until the target enters true `DFU` mode.
     - **4-Layer `!` (`iBoot Recovery`) Rescue System:** Detects target Macs stuck in **`! iBoot Recovery (Not True DFU)`** (`cfgutil` `Recovery` mode / `0x1281`), highlights them with an orange warning badge and `Fix ! Recovery` button, warns before restoring a Recovery-mode Mac, opens the inline **DFU Entry & `!` iBoot Recovery Rescue Assistant** (Method A: 1-Click Force DFU VDM; Method B: Exact Apple Support Article `120694` 47-model DFU port finder + interactive 10-second visual countdown ring + 2-second auto-poll), verifies Host `>= 60 GB` free disk space before IPSW extraction, and displays a smart post-failure diagnostic card for `Error 4042`, `Error 21 (0x15)`, `Error 4013`, Host disk space, and Apple TSS issues.
     - **Parallel ECID-Targeted DFU Restore & Revive:** Powered by Apple's official `cfgutil`, with strict M-Series-only device whitelisting (hard-blocks iPhones, iPads, Watches, TVs, and Intel T2 `iBridge`), local `/Volumes/os/ipsw/` library with native `BuildManifest.plist` compatibility checking, official `mesu.apple.com` `UniversalMac` IPSW resumable downloader with streamed SHA-1 verification, Apple TSS (`gs.apple.com`) pre-flight check, Apple Configurator GUI conflict guard, sleep protection, and shared CSV audit logging (`M_SERIES_DFU_RESTORE` / `M_SERIES_DFU_REVIVE`).
  2. **Tab 2 — Without DFU Mode (No USB Installer, No `.app` Installer):**
     - **Host OS Cache Accelerator (`/usr/bin/AssetCacheManagerUtil`):** Turn your Host Mac into a native Apple Content Caching server with live JSON telemetry (`Active`, `CacheUsed`, `CacheFree`, `TotalBytesReturnedToClients`, `LocalSubnetsOnly`), **Start/Stop Cache**, **1-Click Thunderbolt Bridge NAT Fix** (`LocalSubnetsOnly = false` + `reloadSettings`), **Move Cache to Imaging Drive**, **Flush Shared Cache**, and **Open Internet Sharing Settings**.
     - Guided bench checklists for **Erase All Content & Settings** (Instant Hello Screen, no download) and **Recovery Assistant → Erase Mac → Reinstall macOS via Host Cache** (100% OS-only clean install without USB sticks or `.app` installers).
- **Combined `Model Rules` Page (Intel 44 + Apple Silicon 47):** Unified segmented view keeping all 44 Intel models & custom `.dmg` override logic untouched alongside all 47 Apple Silicon M1–M4 models with chip badges, minimum macOS, exact Apple `120694` DFU ports, and local IPSW compatibility status.
- **Preserved `v2.2.10 — Intel Only` Release:** GitHub Actions keeps `v2.2.10` permanently live on GitHub Releases titled **`Yes Restore & Backup v2.2.10 — Intel Only`** alongside **`v2.3.0`**.
- **50 Automated Swift Testing Unit & Integration Tests:** All 46 Intel/core tests + 4 comprehensive Apple Silicon tests (47-model Apple `120694` DFU ports, strict device filtering, `cfgutil` / `yes-vdm-helper` / `AssetCacheManagerUtil` JSON parsers, `!` iBoot Recovery & `Error 4042/21/4013` diagnostics, IPSW manifest/feed & SHA-1) pass with **0 errors and 0 compiler warnings**.

### Previous Highlights (`v2.2.8`–`v2.2.10`)

- **Separate `Clean User Data & Sysprep (Hello Screen)` Button on the Restore Page (`v2.2.10`):** Select any restored Target Disk Mode Intel Mac (no OS `.dmg` needed) and wipe all existing user accounts (`UID >= 500`), `/Users/*` home folders, auto-login/keychain caches, Setup Assistant markers, and cached Preboot user records—while keeping macOS intact—so the Intel Mac boots straight to the clean macOS **"Hello"** Setup Assistant for fresh user creation. Powered by the standalone [`macdeploy sysprep-target`](#12-sysprep-target--clean-user-data--sysprep-a-target-disk-mode-mac-to-hello-screen) CLI engine subcommand.
- **macOS 26/27 Apple Silicon Host `asr` Hardening (`v2.2.9`):** Automatically attaches raw `UDRW` and read-only `.dmg` images with a temporary `-shadow` file (eliminating `EROFS` errors), streams live `PINF`/`PSTT`/`PSTP` progress, and verifies genuine APFS Sealed System Volume restores when Apple Silicon's `APFSContainerEFIEmbed` returns benign error `49197` on Intel targets.
- **TCC-Preserving `sudo` Elevation & UDRW APFS Restore (`v2.2.8`):** Uses native `sudo -S -A` elevation (with `osascript` fallback) so `Yes Restore & Backup.app`'s Full Disk Access permission is inherited by `asr` and `hdiutil` without Apple `authtrampoline` TCC drops or `Resource busy` stalls.

---

## Table of Contents

1. [Architecture & Dual-Environment Design](#architecture--dual-environment-design)
2. [Imaging Drive Folder Layout](#imaging-drive-folder-layout)
3. [Method of Use — Full macOS Desktop App (GUI)](#method-of-use--full-macos-desktop-app-gui)
4. [Method of Use — CLI in Full macOS Terminal](#method-of-use--cli-in-full-macos-terminal)
5. [Method of Use — CLI in macOS Recovery (`⌘R` / `⌥⌘R`)](#method-of-use--cli-in-macos-recovery-r--r)
6. [Complete CLI Command Reference (`macdeploy` / `macdeploy.sh`)](#complete-cli-command-reference-macdeploy--macdeploysh)
7. [Pure Bash 3.2 Recovery Fallback Engine (`recovery_restore.sh`)](#pure-bash-32-recovery-fallback-engine-recovery_restoresh)
8. [Standalone Safe OOBE Sysprep (`sysprep.sh`)](#standalone-safe-oobe-sysprep-sysprepsh)
9. [Built-In Safety Locks & Protections](#built-in-safety-locks--protections)
10. [Troubleshooting & Bench Cheat Sheet](#troubleshooting--bench-cheat-sheet)
11. [Project Structure, Building & Testing](#project-structure-building--testing)

---

## Architecture & Dual-Environment Design

**Yes Restore & Backup** ships as a single self-contained Universal macOS application (`Yes Restore & Backup.app`) with bundled, zero-dependency CLI scripts and a native Universal USB-PD VDM helper inside `Contents/Resources/`:

| Component | Shell / Runtime | Where It Runs | Role |
| :--- | :--- | :--- | :--- |
| **`Yes Restore & Backup.app`** | SwiftUI (`arm64` + `x86_64`) | Full macOS 14.0+ (Apple Silicon & Intel Hosts) | Full GUI workbench: Parallel Intel TDM Restore, 1-Click Target Disk Clean Sysprep ("Hello" Screen), Isolated Apple Silicon (M-Series) DFU & No-DFU Host Cache Workbench, 4-Tab Backup/Images/Installers Hub, Combined Intel & M-Series Model Rules, Audit History & PDF QC Certificates, Permissions, Auto Updater |
| **`yes-vdm-helper`** | Pure C + `IOKit` (`arm64` + `x86_64`) | Apple Silicon Host Macs (macOS 14.0+, SIP ON) | Native zero-dependency AppleHPM USB-PD VDM controller powering 1-Click **`Put Mac into DFU (1-Click)`**, **`Restart Target Mac`**, and read-only Host USB-C port (`RID`) enumeration |
| **`yes-apfs-efi-embed`** | Pure C (`arm64` + `x86_64`) | Apple Silicon & Intel Host Macs (macOS 14.0+) | Native zero-dependency APFS EFI Jumpstart (`nx_efi_jumpstart` / `JSDR`) embedder that embeds Apple-signed `apfs.efi` + validates with `fsck_apfs` so 2013–2017 Intel Macs boot cleanly from macOS 26/27 Apple Silicon restores |
| **`/Volumes/<drive>/macdeploy`** | `/bin/bash` smart launcher | Full macOS Terminal & **every** Intel macOS Recovery | Auto-selects `macdeploy.sh` when `/bin/zsh` exists, or transparently falls back to `recovery_restore.sh` (Pure Bash 3.2) on older Recovery images lacking `/bin/zsh` |
| **`macdeploy.sh`** | `/bin/zsh -f` | Full macOS Terminal & modern macOS Recovery (Catalina 10.15+) | Full **18-command** Intel CLI engine (`v2.4.0`) powering both the GUI and terminal automation |
| **`recovery_restore.sh`** | `/bin/bash` (Bash 3.2) | **All** Intel macOS Recovery environments (High Sierra 10.13 – Tahoe 26+) | Lightweight Pure Bash 3.2 Intel Recovery fallback (`v2.4.0`) for `menu`, `info`, `restore`, and `logs` |
| **`sysprep.sh`** | `/bin/zsh` | Full macOS (on a freshly prepared Intel master Mac) | Safe OOBE / *"Hello"* screen reset (removes temp user, `.AppleSetupDone`, NVRAM `boot-args`, local snapshots, Trash) without breaking SIP |

---

## Imaging Drive Folder Layout

When you click **Deploy App & CLI to Drive** in the app (e.g., to `/Volumes/os`), the following self-contained layout is created on your external USB/Thunderbolt imaging SSD:

```text
/Volumes/os/
├── Yes Restore & Backup.app/          # Standalone Universal macOS app + bundled CLI, VDM helper & model catalogs
│   └── Contents/Resources/
│       ├── macdeploy.sh               # Full 16-command Zsh Intel CLI engine (v2.3.0)
│       ├── recovery_restore.sh        # Pure Bash 3.2 Intel Recovery fallback engine (v2.3.0)
│       ├── sysprep.sh                 # Safe OOBE "Hello"-screen sysprep script
│       ├── yes-vdm-helper             # Universal arm64+x86_64 AppleHPM USB-PD DFU/Restart helper
│       ├── intel_models.json          # 44 Intel Mac models (SwiftUI app)
│       ├── intel_models.tsv           # 44 Intel Mac models (zero-dependency CLI/Recovery)
│       └── apple_silicon_models.json  # 47 Apple Silicon M1–M4 models + Apple 120694 DFU port guide
├── macdeploy                          # Executable Recovery & Terminal launcher (+x)
├── imgs/                              # Intel Golden Master .dmg restore images & sidecar .json manifests
│   ├── Sequoia.dmg
│   ├── Sequoia.json
│   └── ...
├── ipsw/                              # Apple Silicon UniversalMac_*_Restore.ipsw images (separate from Intel DMGs)
├── installers/                        # Optional local Install macOS *.app, InstallAssistant.pkg, or .dmg files
└── logs/
    ├── restore_history.csv            # Shared 15-column RFC-4180 audit log (Intel TDM + Recovery + M-Series DFU + Backup)
    └── jobs/                          # Per-job text transcripts
```

---

## Method of Use — Full macOS Desktop App (GUI)

### 1. First Launch & Permissions Setup
1. Open **`Yes Restore & Backup.app`** on any Host Mac (Apple Silicon or Intel, macOS 14.0+ — macOS 26/27 Tahoe fully supported).
2. Open **Permissions** in the sidebar and review the 6 readiness checks:
   - **Full Disk Access:** Add `Yes Restore & Backup.app` in *System Settings → Privacy & Security → Full Disk Access* so privileged `asr` restores can stream `.dmg` files and inspect Preboot/Cryptexes directly without macOS TCC restrictions.
   - **Removable & External Volumes:** Allow access to `/Volumes` so the app can enumerate external SSDs and TDM targets.
   - **Notifications:** Click **Request** for completion alerts on long restores/backups.
   - **Administrator Privileges:** Click **Test Admin Auth** to verify TCC-preserving `sudo` / `osascript` elevation.
   - **Bundled CLI Executable Bits (`+x`):** Click **Repair** if any script lost executable bits.
   - **Imaging Drive Write Access:** Confirms your selected drive (default `/Volumes/os`) is mounted read-write.
3. Open **Dashboard**, select your external imaging SSD, and click **Deploy App & CLI to Drive**.

### 2. Restoring 1–4 Intel Macs in Target Disk Mode (or External SSDs)
1. Shut down each target Intel Mac completely, connect a **Thunderbolt 3/4/5 data cable** (or USB-C/Thunderbolt enclosure for an external SSD) to your Host Mac, press Power on the target Intel Mac, and immediately hold **`T`** until the Thunderbolt icon appears on screen.
2. Open **Target Disk Restore** in the sidebar and click **Scan Disks**.
3. Check **1 to 4 eligible target disks** (Host boot, internal disks, and the active imaging drive are automatically locked).
4. For each target disk:
   - Confirm the auto-detected Intel model or select a manual Intel model override from the 44-model catalog.
   - Confirm the auto-matched `.dmg` restore image or pick a specific image from `imgs/`.
   - Optionally enter Serial Number / Bench Notes (recorded in `restore_history.csv`).
   - Enable **Complete Security Erase** if the target Mac is FileVault-encrypted/locked (wipes APFS containers without needing a password or Recovery Key).
   - Optionally enable **Strict Checksum Verify (`--verify`)**, **Rename to `Macintosh HD`**, and **Auto-Eject When Finished**.
5. Click **Erase & Restore** (one single Administrator password prompt authorizes the entire parallel batch, with live 1%–100% `asr --puppetstrings` / `PINF` progress, ETA, and automatic sleep prevention).

### 2b. Clean User Data & Sysprep to *"Hello"* Screen (Separate Button on Restore Page)
If you restored an image that already had an existing user account/data—or want to factory-prep any Target Disk Mode Intel Mac without re-erasing macOS:
1. Keep (or reconnect) the restored Intel Mac in **Target Disk Mode** and select its disk in **Target Disk Restore** (no OS `.dmg` selection required).
2. Click the separate purple **`Clean User Data & Sysprep (Hello Screen)`** button in the action bar and confirm.
3. Under a single admin prompt (honoring **Auto-Eject** and **Dry-Run** mode), the engine cleanly:
   - Deletes all non-system user records (`UID >= 500`) from the target's `dslocal` database and removes them from `admin.plist` & `staff.plist` (preserving `root`, `_*`, `daemon`, `nobody`, `Guest`).
   - Deletes all user home directories under `/Users/*` (clearing `uchg` flags first, strictly preserving `Shared`, `Guest`, `.localized`, and `.DS_Store`) and empties target root `.Trash`.
   - Removes `.AppleSetupDone`, `.AppleLanguageSetupDone`, `.AppleDiagnosticsSetupDone`, `.AppleBuddySetupDone`, `/private/etc/kcpassword`, Setup Assistant preferences, and clears `autoLoginUser` / `lastUserName` from `com.apple.loginwindow.plist`.
   - Architecture-safely prunes cached `UID >= 500` user plists and `AdminUserRecoveryInfo.plist` on the target APFS `Preboot` volume without running cross-arch `updatePreboot` and without touching `boot.efi` or `cryptex1`.
   - Syncs and cleanly ejects the target Mac so it boots straight to the macOS **"Hello"** Setup Assistant where the user can create a brand-new account.

### 3. Apple Silicon (`M1`–`M4`) Restore, 1-Click DFU / Restart & `!` Recovery Rescue
Open **Apple Silicon (M-Series)** in the sidebar (completely isolated from Intel TDM):

- **Tab 1 — With DFU Mode (Clean OS + Firmware `.ipsw`):**
  1. **Host Readiness Check:** Verifies Apple `cfgutil`, Apple TSS (`gs.apple.com`), Host Boot Volume free space (`>= 60 GB` recommended for IPSW extraction), Apple Configurator GUI conflict lock, and the bundled `yes-vdm-helper` 1-Click VDM engine.
  2. **1-Click Target Mac DFU & Restart Control (Apple Silicon Host):** Connect a USB-C data cable directly to the target M-Series Mac's designated DFU port (per Apple `120694`), select the connected Host USB-C port (`RID 0/1/2…`), and click:
     - **`Put Mac into DFU (1-Click)`** — Sends Apple's native USB-PD DFU VDM over `AppleHPM` and auto-polls for up to 20 seconds until the target switches into true `DFU` mode (accept *"Allow accessory to connect?"* on the Host if prompted).
     - **`Restart Target Mac`** — Sends Apple's native USB-PD Reboot VDM to reboot a hung or `!` Recovery target cleanly without touching the keyboard.
  3. **4-Layer `!` (`iBoot Recovery`) Rescue:** If a target Mac enters **`! iBoot Recovery (Not True DFU)`** instead of true DFU, the device card displays an orange warning badge and **`Fix ! Recovery`** button, opening the inline Rescue Assistant with Method A (1-Click VDM) and Method B (exact 47-model Apple `120694` DFU Port Finder + 10-second interactive countdown ring + 2-second auto-poll).
  4. **IPSW Library & Official Apple Downloader:** Store `.ipsw` files in `/Volumes/os/ipsw/` or download official `UniversalMac_*_Restore.ipsw` builds directly from `mesu.apple.com` with resumable download + streamed SHA-1 verification + `BuildManifest.plist` compatibility checking.
  5. **Parallel ECID Restore or Revive:** Select 1 or more M-Series Macs in `DFU` mode and run **`DFU Restore (Clean OS + Hello Screen)`** or **`DFU Revive (Keep Data)`** with live console streaming, smart `Error 4042 / 21 / 4013` diagnostics on failure, and shared CSV audit logging.

- **Tab 2 — Without DFU Mode (No USB Installer, No `.app` Installer):**
  1. **Host OS Cache Accelerator (`AssetCacheManagerUtil`):** Click **Start Cache** to activate macOS's built-in Content Caching service, click **Fix Thunderbolt Bridge NAT** (`LocalSubnetsOnly = false` + `reloadSettings`) so target Macs connected via Thunderbolt Bridge/Internet Sharing pull macOS from your Host Mac at LAN/Thunderbolt speed, or click **Move Cache to Drive** to place the cache on your imaging SSD.
  2. **Workflow A (`Erase All Content & Settings`):** Instant clean *"Hello"* screen on booted M-Series Macs with zero OS download.
  3. **Workflow B (`Recovery Assistant → Erase Mac → Reinstall macOS via Host Cache`):** Clean OS-only reinstall pulled over your Host OS Cache without USB installers or `.app` installers.

### 4. Backup & Images Hub (4 Tabs)
- **Tab 1 — Image Library:** Drag-and-drop `.dmg` files to import, inspect sidecar `.json` manifests, batch-verify SHA-256 checksums (`CryptoKit`), rename/delete images (automatically updating manifests and model overrides), re-compress between `ULFO` (LZFSE, fastest/smallest) and `UDZO` (zlib, widest compatibility), and purge stale staging temp files.
- **Tab 2 — Backup & Capture:** Select 1 or more mounted Intel macOS volumes and capture APFS Sealed System Volume (SSV) `asr`-scanned master `.dmg` backups in parallel. Enable **Clean OOBE in Captured Image (`--clean-oobe`)** to strip `.AppleSetupDone` inside the captured image *without* touching the live source Mac.
- **Tab 3 — Master Downloader:** Stream resumable *"Hello"*-screen Golden Master `.dmg` images from a workshop `images.json` catalog feed (NAS / S3 / R2 / HTTPS) or direct URL with SHA-256 verification and automatic `asr imagescan`, or click **Export My Drive as `images.json`** to publish your drive as a team catalog.
- **Tab 4 — Installers & USB Builder:** Scan `/Applications` and `<drive>/installers/`, drop any `.app` / `InstallAssistant.pkg` / `.dmg`, or fetch official Apple installers via `softwareupdate`:
  - **`Install → External Drive`:** Choose **Prepare Drive + Open Installer (`--mode gui`)**, **Direct Headless CLI (`--mode cli`)**, or **Bootable External Drive (`create-usb`)**.
  - **`Flash → USB / Drive`:** Create a bootable macOS installer on a **Whole External Drive (Erase All)** OR a **Single External Partition (`--volume /Volumes/<Part>`)** while keeping all other partitions untouched.

### 5. Combined Model Rules, Audit History, PDF QC Certificates & Auto Updater
- **Combined `Model Rules` (Intel + Apple Silicon):** Switch cleanly between **Intel Macs (44 models)** (Big Sur 11 through Tahoe 26, T2 status, custom `.dmg` override pinning) and **Apple Silicon M-Series (47 models)** (M1–M4 chip families, Min macOS, exact Apple `120694` DFU port locations, and local `.ipsw` compatibility).
- **Audit History:** Filter all Recovery, TDM, M-Series DFU, Backup, and Installer logs by mode, pass/fail status, date range, or serial/model search; export filtered CSV; or generate **1-click Batch 1-Page PDF QC Certificates**.
- **Auto App Updater:** Check GitHub Releases (`mpabutt2014/Yes-Restore-and-Backup`), custom `update.json` feeds, or offline `.zip`/`.dmg` bundles with SHA-256 verification and atomic self-relaunch.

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
| `info` | Yes | Yes (Zsh & Bash) | No | Displays hardware diagnostics, SMART status, T2 chip, battery cycles, 44-model catalog match & matched `.dmg` |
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

# Hardware & 44-model Intel catalog diagnostics
/bin/bash "/Volumes/os/Yes Restore & Backup.app/Contents/Resources/recovery_restore.sh" info --drive /Volumes/os

# Auto-restore internal Intel SSD (or specify --image / --target)
/bin/bash "/Volumes/os/Yes Restore & Backup.app/Contents/Resources/recovery_restore.sh" restore --drive /Volumes/os --yes
/bin/bash "/Volumes/os/Yes Restore & Backup.app/Contents/Resources/recovery_restore.sh" restore --drive /Volumes/os --image Monterey.dmg --dry-run

# Inspect recent audit logs
/bin/bash "/Volumes/os/Yes Restore & Backup.app/Contents/Resources/recovery_restore.sh" logs --drive /Volumes/os --limit 20
```

- Shares the exact same 44-model `intel_models.tsv` catalog, APFS backing-disk safety guards (`get_backing_whole_disks`, `disk_matches_any`), Intel-only `.dmg` guard (`is_dmg_intel_compatible`), `Macintosh HD` auto-renaming, and 15-column `logs/restore_history.csv` schema as `macdeploy.sh`.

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

- **Strict Intel / Apple Silicon Isolation:** Intel TDM (`TargetDiskRestoreView`, `DiskDiscoveryService`, `macdeploy.sh`, `recovery_restore.sh`) and Apple Silicon (`AppleSiliconRestoreView`, `AppleSiliconController`, `AppleSiliconService`, `yes-vdm-helper`) run in completely separate pipelines; Intel tools refuse Apple Silicon targets and Apple Silicon DFU tools hard-block non-Mac devices (iPhones, iPads, Watches, TVs) and Intel T2 (`iBridge`) Macs.
- **Host Mac & Imaging Drive Hard Lock:** Both Swift (`DiskDiscoveryService`) and Shell (`get_backing_whole_disks` + `disk_matches_any`) resolve **both** synthesized APFS container disks (`disk3`) **and** their underlying physical store whole disks (`disk0`) so neither `/` (Host OS), any internal disk (in TDM/USB/install-os/sysprep-target mode), nor the active imaging SSD (`/Volumes/os`) can ever be erased or modified.
- **Pre-Restore Capacity & Host Free-Space Guards:** Intel TDM verifies target SSD byte capacity ≥ `.dmg` byte size before erasing; Apple Silicon DFU checks Host Boot Volume free space (`>= 60 GB` recommended for IPSW extraction) before running `cfgutil`.
- **TCC-Preserving Elevation:** Uses native `sudo -S -A` elevation (with `osascript` fallback) so Full Disk Access granted to `Yes Restore & Backup.app` stays active across privileged `asr` and `hdiutil` calls.
- **Cross-Architecture Host & macOS 26/27 Support:** Automatically detects Apple Silicon (`arm64`) Host Macs, passes `--no-personalization` to `asr`, attaches `UDRW`/read-only DMGs with a temporary `-shadow` file (`EROFS`-safe), and verifies APFS Sealed System Volume restores when Apple Silicon's `APFSContainerEFIEmbed` returns benign error `49197` on Intel targets.
- **Cross-Arch Preboot-Safe Target Sysprep:** `sysprep-target` cleans cached `UID >= 500` user plists on the target APFS `Preboot` volume directly without running cross-architecture `diskutil apfs updatePreboot` and without touching `boot.efi` or `cryptex1`.
- **Apple Configurator GUI Conflict Guard & Sleep/Quit Protection:** Prevents concurrent USB claim collisions with Apple Configurator GUI, blocks Mac idle sleep (`IOPMAssertion` / `ProcessInfo.beginActivity`), and prompts before quitting while disk or DFU jobs are active.

---

## Troubleshooting & Bench Cheat Sheet

| Symptom | Fix |
| :--- | :--- |
| **Apple Silicon Mac shows `!` (`support.apple.com/mac/restore`) or `Recovery` badge instead of `DFU`** | The Mac is in `iBoot Recovery`, not true `DFU`. Click **`Put Mac into DFU (1-Click)`** in the **1-Click Target Mac DFU & Restart** card (using the exact Apple `120694` DFU port + USB-C data cable), or click **`Fix ! Recovery`** to run the 10-second interactive countdown ring. |
| **Apple Silicon DFU fails with `Error 4042` / `Error 21 (0x15)` / `Error 4013`** | Check the automatic **Smart Diagnostic Card** in Tab 1: `Error 4042` = stuck in `!` Recovery (use 1-Click DFU), `Error 21` = cable/hub/Accessory dialog (plug directly Host→Target with a USB-C data cable and accept *"Allow accessory to connect?"*), `Error 4013` = Host disk space (`>= 60 GB` free) or hardware/cable drop. |
| **Apple Silicon No-DFU Recovery Reinstall isn't hitting the Host OS Cache over Thunderbolt Bridge** | In **Apple Silicon → Without DFU Mode**, click **`Fix Thunderbolt Bridge NAT`** (sets `LocalSubnetsOnly = false` and runs `AssetCacheManagerUtil reloadSettings`) and verify Internet Sharing is enabled on Thunderbolt Bridge. |
| **Restored Intel Mac boots to an old user login instead of the *"Hello"* screen** | Select the restored Intel Mac in **Target Disk Restore** and click the purple **`Clean User Data & Sysprep (Hello Screen)`** button (or run `sudo /Volumes/os/macdeploy sysprep-target --disk /dev/diskN --yes`). |
| **`Operation not permitted` reading `.dmg` or writing logs on external SSD** | Grant **Full Disk Access** to `Yes Restore & Backup.app` in *System Settings → Privacy & Security → Full Disk Access* (`v2.2.8+` preserves TCC via `sudo -S -A` and automatically falls back to `hdiutil` attach + host app audit forwarding). |
| **Raw `UDRW` `.dmg` or macOS 26/27 Apple Silicon host `EROFS` / error `49197`** | Handled automatically in `v2.2.9+` via temporary `-shadow` attach, attached APFS restore pathway, and APFS Sealed System Volume verification guard. |
| **Target Disk Mode Mac does not appear** | Use a true **Thunderbolt 3/4/5 data cable** (USB-C charging cables do not carry Thunderbolt TDM), power off the Intel Mac completely, hold **`T`** immediately after pressing Power, and check *System Settings → Privacy & Security → Allow accessories to connect*. |
| **Target Intel Mac is FileVault-encrypted / asks for password** | Dismiss the macOS password prompt and enable **Complete Security Erase** (`--force-erase-locked`) to cryptographically wipe locked APFS containers before restore. |
| **Older Intel Mac in Recovery says `zsh: not found`** | Always run `/Volumes/os/macdeploy` (not `macdeploy.sh` directly) — the launcher automatically runs Pure Bash 3.2 `recovery_restore.sh`. |
| **Host is running macOS 15.2 and `asr` fails with `Resource busy`** | Known Apple macOS 15.2 `asr` bug fixed in macOS 15.3+. Update the Host Mac to macOS 15.3 or newer. |

---

## Project Structure, Building & Testing

```text
Yes Restore & Backup.xcodeproj/        # Xcode project (MyApp + YesRestoreBackupTests + shared scheme)
Helpers/
└── yes_vdm_helper.c                   # Native C + IOKit AppleHPM USB-PD DFU/Restart helper source
docs/
└── Yes_Restore_and_Backup_User_Guide.pdf
scripts/
└── build_release.sh                   # Universal arm64 + x86_64 .app, yes-vdm-helper, .zip, .dmg, SHA256SUMS.txt & update.json builder
MyApp/
├── MyApp.swift                        # Single-window app entry, MenuBarExtra & quit-guard delegate
├── ContentView.swift                  # NavigationSplitView shell & global status banner
├── Models/
│   ├── AppModels.swift                # Core data models, Intel catalog types, jobs, audit & updates
│   └── AppleSiliconModels.swift       # Isolated Apple Silicon M-Series DFU, VDM, Recovery & Host Cache models
├── Resources/
│   ├── apple_silicon_models.json      # 47 Apple Silicon M1–M4 models + Apple 120694 DFU port guide
│   ├── intel_models.json              # 44 Intel Mac models (JSON)
│   ├── intel_models.tsv               # 44 Intel Mac models (Recovery-safe TSV)
│   ├── macdeploy.sh                   # Full 16-command Zsh Intel CLI engine (v2.3.0)
│   ├── recovery_restore.sh            # Pure Bash 3.2 Intel Recovery fallback engine (v2.3.0)
│   ├── sysprep.sh                     # Safe OOBE "Hello"-screen sysprep script
│   └── yes-vdm-helper                 # Bundled Universal arm64 + x86_64 AppleHPM VDM helper
├── Services/
│   ├── AppController.swift
│   ├── AppUpdateService.swift
│   ├── AppleSiliconController.swift   # Isolated Apple Silicon controller (DFU, VDM, Countdown, Host Cache)
│   ├── AppleSiliconService.swift      # cfgutil, yes-vdm-helper, mesu.apple.com IPSW, AssetCacheManagerUtil
│   ├── AuditAndSyncService.swift
│   ├── CommandExecutionService.swift
│   ├── DiskDiscoveryService.swift
│   ├── ImageLibraryAndDownloaderService.swift
│   ├── ModelCatalogService.swift
│   ├── PermissionManagerService.swift
│   └── SystemPowerAndReportService.swift
└── Views/
    ├── AppUpdaterView.swift
    ├── AppleSiliconRestoreView.swift  # Isolated M-Series Tab 1 (DFU + 1-Click VDM + ! Rescue) & Tab 2 (Host Cache)
    ├── AuditHistoryView.swift
    ├── BackupAndImagesView.swift
    ├── DashboardView.swift
    ├── LiveConsoleView.swift
    ├── MenuBarMonitorView.swift
    ├── ModelRulesView.swift           # Combined Intel (44) + Apple Silicon (47) Model Rules workbench
    ├── PermissionsView.swift
    ├── SettingsAndCLIView.swift
    └── TargetDiskRestoreView.swift
YesRestoreBackupTests/
└── YesRestoreBackupTests.swift        # 50 Swift Testing unit & integration tests
```

### Building & Testing in Xcode
1. Open **`Yes Restore & Backup.xcodeproj`** in Xcode on macOS 14.0+.
2. Select the **`Yes Restore & Backup`** scheme and press **`⌘R`** to build and run.
3. Press **`⌘U`** (or run CLI below) to execute all **50 automated unit & integration tests**:
   ```zsh
   xcodebuild test \
     -project "Yes Restore & Backup.xcodeproj" \
     -scheme "Yes Restore & Backup" \
     -destination "platform=macOS"
   ```

### Building a Universal (`arm64` + `x86_64`) Release Package
```zsh
./scripts/build_release.sh --version 2.3.1 --build 23
```
Produces in `dist/`:
- `Yes Restore & Backup.app` (ad-hoc signed Universal binary + Universal `yes-vdm-helper`)
- `Yes-Restore-and-Backup-v2.3.1-macOS-Universal.zip`
- `Yes-Restore-and-Backup-v2.3.1-macOS-Universal.dmg`
- `SHA256SUMS.txt` & `update.json`

---

## Author & License

Created by **Muhammad Muzammal Ashraf**.  
Copyright © 2025–2026 Muhammad Muzammal Ashraf. All rights reserved.
