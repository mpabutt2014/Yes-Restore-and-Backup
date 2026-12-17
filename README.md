# Yes Restore & Backup

**Standalone Intel Mac (`x86_64`) macOS Restore, Mixed-Model Parallel Target Disk Mode, Target Disk Sysprep ("Hello" Screen), APFS SSV Backup, External Drive / Bootable USB Installer & Recovery CLI Workbench**

> **Version:** `2.2.10`  
> **Latest Release:** [GitHub Releases (`v2.2.10`)](https://github.com/mpabutt2014/Yes-Restore-and-Backup/releases/latest)  
> **Author:** Muhammad Muzammal Ashraf  
> **Target Hardware:** Intel Mac Series (`x86_64`) exclusively (44 Intel models, 2013–2020, macOS 11 Big Sur through macOS 26 Tahoe). Apple Silicon M-series target Macs are excluded by design; **both Apple Silicon (`arm64`) and Intel (`x86_64`) Macs can run the Host Desktop App**.  
> **Requirements:** macOS 14.0+ (SwiftUI Desktop App) · macOS Recovery (Zsh + Pure Bash 3.2 fallback) · **Zero third-party dependencies** (no Homebrew, Python, `jq`, or `mist-cli`).  
> **Printable User Guide (PDF):** [docs/Yes_Restore_and_Backup_User_Guide.pdf](docs/Yes_Restore_and_Backup_User_Guide.pdf)

---

## What's New in `v2.2.10`

- **Separate `Clean User Data & Sysprep (Hello Screen)` Button on the Restore Page (`v2.2.10`):** Select any restored Target Disk Mode Intel Mac (no OS `.dmg` needed) and wipe all existing user accounts (`UID >= 500`), `/Users/*` home folders, auto-login/keychain caches, Setup Assistant markers, and cached Preboot user records—while keeping macOS intact—so the Intel Mac boots straight to the clean macOS **"Hello"** Setup Assistant for fresh user creation. Powered by the new standalone [`macdeploy sysprep-target`](#12-sysprep-target--clean-user-data--sysprep-a-target-disk-mode-mac-to-hello-screen) CLI engine subcommand.
- **macOS 26/27 Apple Silicon Host `asr` Hardening (`v2.2.9`):** Automatically attaches raw `UDRW` and read-only `.dmg` images with a temporary `-shadow` file (eliminating `EROFS` errors), streams live `PINF`/`PSTT`/`PSTP` progress, and verifies genuine APFS Sealed System Volume restores when Apple Silicon's `APFSContainerEFIEmbed` returns benign error `49197` on Intel targets.
- **TCC-Preserving `sudo` Elevation & UDRW APFS Restore (`v2.2.8`):** Uses native `sudo -S -A` elevation (with `osascript` fallback) so `Yes Restore & Backup.app`'s Full Disk Access permission is inherited by `asr` and `hdiutil` without Apple `authtrampoline` TCC drops or `Resource busy` stalls.
- **46 Automated Swift Testing Unit & Integration Tests:** Covers all 16 CLI subcommands, Pure Bash 3.2 Recovery fallback, 44-model Intel catalog parity, TCC-preserving elevation, `-shadow` attach + `49197` verification guard, and end-to-end `sysprep-target` verification with **0 errors and 0 compiler warnings**.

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

**Yes Restore & Backup** ships as a single self-contained Universal macOS application (`Yes Restore & Backup.app`) with three bundled, zero-dependency CLI scripts inside `Contents/Resources/`:

| Component | Shell / Runtime | Where It Runs | Role |
| :--- | :--- | :--- | :--- |
| **`Yes Restore & Backup.app`** | SwiftUI (`arm64` + `x86_64`) | Full macOS 14.0+ (Apple Silicon & Intel Hosts) | Full GUI workbench: Parallel TDM Restore, 1-Click Target Disk Clean Sysprep ("Hello" Screen), 4-Tab Backup/Images/Installers Hub, Model Rules, Audit History & PDF QC Certificates, Permissions, Auto Updater |
| **`/Volumes/<drive>/macdeploy`** | `/bin/bash` smart launcher | Full macOS Terminal & **every** Intel macOS Recovery | Auto-selects `macdeploy.sh` when `/bin/zsh` exists, or transparently falls back to `recovery_restore.sh` (Pure Bash 3.2) on older Recovery images lacking `/bin/zsh` |
| **`macdeploy.sh`** | `/bin/zsh -f` | Full macOS Terminal & modern macOS Recovery (Catalina 10.15+) | Full **16-command** CLI engine (`v2.2.10`) powering both the GUI and terminal automation |
| **`recovery_restore.sh`** | `/bin/bash` (Bash 3.2) | **All** Intel macOS Recovery environments (High Sierra 10.13 – Tahoe 26+) | Lightweight Pure Bash 3.2 Recovery fallback (`v2.2.10`) for `menu`, `info`, `restore`, and `logs` |
| **`sysprep.sh`** | `/bin/zsh` | Full macOS (on a freshly prepared Intel master Mac) | Safe OOBE / *"Hello"* screen reset (removes temp user, `.AppleSetupDone`, NVRAM `boot-args`, local snapshots, Trash) without breaking SIP |

---

## Imaging Drive Folder Layout

When you click **Deploy App & CLI to Drive** in the app (e.g., to `/Volumes/os`), the following self-contained layout is created on your external USB/Thunderbolt imaging SSD:

```text
/Volumes/os/
├── Yes Restore & Backup.app/          # Standalone Universal macOS app + bundled CLI & 44-model Intel catalog
│   └── Contents/Resources/
│       ├── macdeploy.sh               # Full 16-command Zsh CLI engine (v2.2.10)
│       ├── recovery_restore.sh        # Pure Bash 3.2 Recovery fallback engine (v2.2.10)
│       ├── sysprep.sh                 # Safe OOBE "Hello"-screen sysprep script
│       ├── intel_models.json          # 44 Intel Mac models (SwiftUI app)
│       └── intel_models.tsv           # 44 Intel Mac models (zero-dependency CLI/Recovery)
├── macdeploy                          # Executable Recovery & Terminal launcher (+x)
├── imgs/                              # Golden Master .dmg restore images & sidecar .json manifests
│   ├── Sequoia.dmg
│   ├── Sequoia.json
│   └── ...
├── installers/                        # Optional local Install macOS *.app, InstallAssistant.pkg, or .dmg files
└── logs/
    ├── restore_history.csv            # Shared 15-column RFC-4180 audit log (GUI + TDM + Recovery + Backup)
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

### 3. Backup & Images Hub (4 Tabs)
- **Tab 1 — Image Library:** Drag-and-drop `.dmg` files to import, inspect sidecar `.json` manifests, batch-verify SHA-256 checksums (`CryptoKit`), rename/delete images (automatically updating manifests and model overrides), re-compress between `ULFO` (LZFSE, fastest/smallest) and `UDZO` (zlib, widest compatibility), and purge stale staging temp files.
- **Tab 2 — Backup & Capture:** Select 1 or more mounted Intel macOS volumes and capture APFS Sealed System Volume (SSV) `asr`-scanned master `.dmg` backups in parallel. Enable **Clean OOBE in Captured Image (`--clean-oobe`)** to strip `.AppleSetupDone` inside the captured image *without* touching the live source Mac.
- **Tab 3 — Master Downloader:** Stream resumable *"Hello"*-screen Golden Master `.dmg` images from a workshop `images.json` catalog feed (NAS / S3 / R2 / HTTPS) or direct URL with SHA-256 verification and automatic `asr imagescan`, or click **Export My Drive as `images.json`** to publish your drive as a team catalog.
- **Tab 4 — Installers & USB Builder:** Scan `/Applications` and `<drive>/installers/`, drop any `.app` / `InstallAssistant.pkg` / `.dmg`, or fetch official Apple installers via `softwareupdate`:
  - **`Install → External Drive`:** Choose **Prepare Drive + Open Installer (`--mode gui`)**, **Direct Headless CLI (`--mode cli`)**, or **Bootable External Drive (`create-usb`)**.
  - **`Flash → USB / Drive`:** Create a bootable macOS installer on a **Whole External Drive (Erase All)** OR a **Single External Partition (`--volume /Volumes/<Part>`)** while keeping all other partitions untouched.

### 4. Model Rules, Audit History, PDF QC Certificates & Auto Updater
- **Intel Model Rules:** Browse all 44 Intel models (Big Sur 11 through Tahoe 26), check T2 security status, and pin custom `.dmg` overrides per Model ID.
- **Audit History:** Filter all Recovery, TDM, Backup, and Installer logs by mode, pass/fail status, date range, or serial/model search; export filtered CSV; or generate **1-click Batch 1-Page PDF QC Certificates**.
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

### Summary Table of All 16 Subcommands (+ Menu & Help)

| Command | Full macOS | macOS Recovery | Needs `sudo` (Full macOS) | Purpose |
| :--- | :---: | :---: | :---: | :--- |
| `macdeploy` *(no args)* | Yes | Yes (Zsh & Bash) | Optional | Launches the interactive technician menu |
| `info` | Yes | Yes (Zsh & Bash) | No | Displays hardware diagnostics, SMART status, T2 chip, battery cycles, 44-model catalog match & matched `.dmg` |
| `restore` | Yes* | **Primary** (Zsh & Bash) | Yes | Restores an Intel Mac's internal SSD (or explicit `--target`) using auto-matched or chosen `.dmg` |
| `tdm` | **Primary** | Yes (Zsh) | Yes | Restores a Target Disk Mode Intel Mac or external SSD (`/dev/diskN`) with full safety locks & options |
| `backup` | **Primary** | Yes (Zsh) | Yes | Captures an APFS SSV `asr`-scanned master `.dmg` + sidecar `.json` manifest (with optional `--clean-oobe`) |
| `fetch-master` | **Primary** | No | No | Resumable download (`curl -C -`) of a Golden Master `.dmg` via `https://` or `file://` + SHA-256 + `asr imagescan` |
| `fetch-installer` | **Primary** | No | Optional | Downloads an official `Install macOS *.app` into `/Applications` using Apple `softwareupdate` |
| `install-os` | **Primary** | No | Yes (`--mode cli`) | Installs macOS from `.app`/`.pkg`/`.dmg` onto an external drive (`--mode gui` or `--mode cli`) |
| `create-usb` | **Primary** | No | Yes | Creates a bootable macOS installer on a whole external disk (`--disk`) OR single partition (`--volume`) |
| `download` | **Primary** | No | Yes | Downloads official macOS installer and packages it into a compressed `.dmg` in `imgs/` |
| `package-installer` | **Primary** | No | Yes | Packages an existing `Install macOS *.app` into a compressed `.dmg` + `.json` manifest |
| `recompress` | **Primary** | Yes (Zsh) | No | Converts an existing `.dmg` between `ULFO` (LZFSE) and `UDZO` (zlib), re-runs `asr imagescan` & refreshes manifest |
| `reset-oobe` | **Primary** | Yes (Zsh) | Yes | Removes `.AppleSetupDone` on a target mounted volume (`/Volumes/...`) so it boots to *"Hello"* Setup Assistant |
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

- **Host Mac & Imaging Drive Hard Lock:** Both Swift (`DiskDiscoveryService`) and Shell (`get_backing_whole_disks` + `disk_matches_any`) resolve **both** synthesized APFS container disks (`disk3`) **and** their underlying physical store whole disks (`disk0`) so neither `/` (Host OS), any internal disk (in TDM/USB/install-os/sysprep-target mode), nor the active imaging SSD (`/Volumes/os`) can ever be erased or modified.
- **Intel-Only Target Guardrail (`x86_64`):** Refuses Apple Silicon target Macs in Recovery restore and blocks non-`x86_64` `.dmg` manifests.
- **Pre-Restore Capacity Guard:** Verifies target SSD byte capacity ≥ `.dmg` byte size *before* erasing the disk.
- **TCC-Preserving Elevation:** Uses native `sudo -S -A` elevation (with `osascript` fallback) so Full Disk Access granted to `Yes Restore & Backup.app` stays active across privileged `asr` and `hdiutil` calls.
- **Cross-Architecture Host & macOS 26/27 Support:** Automatically detects Apple Silicon (`arm64`) Host Macs, passes `--no-personalization` to `asr`, attaches `UDRW`/read-only DMGs with a temporary `-shadow` file (`EROFS`-safe), and verifies APFS Sealed System Volume restores when Apple Silicon's `APFSContainerEFIEmbed` returns benign error `49197` on Intel targets.
- **Cross-Arch Preboot-Safe Target Sysprep:** `sysprep-target` cleans cached `UID >= 500` user plists on the target APFS `Preboot` volume directly without running cross-architecture `diskutil apfs updatePreboot` and without touching `boot.efi` or `cryptex1`.
- **Multi-Stage APFS Fallback:** Handles macOS TCC restrictions, Spotlight (`mds_stores`) busy locks, legacy UDRW/un-checksummed DMGs, and ROSV read-only system volumes cleanly without ever falling back to HFS+.
- **Sleep & Quit Protection:** Prevents Mac idle sleep (`IOPMAssertion` / `ProcessInfo.beginActivity`) and prompts before quitting while disk jobs are active.

---

## Troubleshooting & Bench Cheat Sheet

| Symptom | Fix |
| :--- | :--- |
| **Restored Mac boots to an old user login instead of the *"Hello"* screen** | Select the restored Intel Mac in **Target Disk Restore** and click the purple **`Clean User Data & Sysprep (Hello Screen)`** button (or run `sudo /Volumes/os/macdeploy sysprep-target --disk /dev/diskN --yes`). |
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
docs/
└── Yes_Restore_and_Backup_User_Guide.pdf
scripts/
└── build_release.sh                   # Universal arm64 + x86_64 .app, .zip, .dmg, SHA256SUMS.txt & update.json builder
MyApp/
├── MyApp.swift                        # Single-window app entry, MenuBarExtra & quit-guard delegate
├── ContentView.swift                  # NavigationSplitView shell & global status banner
├── Models/
│   └── AppModels.swift                # Core data models, Intel catalog types, jobs, audit & updates
├── Resources/
│   ├── intel_models.json              # 44 Intel Mac models (JSON)
│   ├── intel_models.tsv               # 44 Intel Mac models (Recovery-safe TSV)
│   ├── macdeploy.sh                   # Full 16-command Zsh CLI engine (v2.2.10)
│   ├── recovery_restore.sh            # Pure Bash 3.2 Recovery fallback engine (v2.2.10)
│   └── sysprep.sh                     # Safe OOBE "Hello"-screen sysprep script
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
└── YesRestoreBackupTests.swift        # 46 Swift Testing unit & integration tests
```

### Building & Testing in Xcode
1. Open **`Yes Restore & Backup.xcodeproj`** in Xcode on macOS 14.0+.
2. Select the **`Yes Restore & Backup`** scheme and press **`⌘R`** to build and run.
3. Press **`⌘U`** (or run CLI below) to execute all **46 automated unit & integration tests**:
   ```zsh
   xcodebuild test \
     -project "Yes Restore & Backup.xcodeproj" \
     -scheme "Yes Restore & Backup" \
     -destination "platform=macOS"
   ```

### Building a Universal (`arm64` + `x86_64`) Release Package
```zsh
./scripts/build_release.sh --version 2.2.10 --build 21
```
Produces in `dist/`:
- `Yes Restore & Backup.app` (ad-hoc signed Universal binary)
- `Yes-Restore-and-Backup-v2.2.10-macOS-Universal.zip`
- `Yes-Restore-and-Backup-v2.2.10-macOS-Universal.dmg`
- `SHA256SUMS.txt` & `update.json`

---

## Author & License

Created by **Muhammad Muzammal Ashraf**.  
Copyright © 2025–2026 Muhammad Muzammal Ashraf. All rights reserved.
