#!/bin/zsh
# ==============================================================================
# Yes Restore & Backup — Safe macOS OOBE / "Hello" Screen Sysprep
# Developed by Muhammad Muzammal Ashraf
# ==============================================================================
# Safely prepares an Intel macOS installation for out-of-box Setup Assistant
# ("Hello" screen) or clean master image capture without breaking SIP or
# wiping critical system daemons in /Library/Preferences.
# ==============================================================================

set -euo pipefail
setopt NULL_GLOB

TEMP_USER="Admin"
ACTION="reboot" # reboot | shutdown | none
AUTO_YES=0
DRY_RUN=0

usage() {
    cat <<EOF
Yes Restore & Backup — Safe Sysprep
Developed by Muhammad Muzammal Ashraf

Usage:
  sysprep.sh [--user <username>] [--reboot | --shutdown | --no-power] [--yes] [--dry-run]

Options:
  --user <name>   Temporary technician user account to remove (default: Admin)
  --reboot        Reboot into Setup Assistant when finished (default)
  --shutdown      Shut down when finished (ideal before Target Disk Mode capture)
  --no-power      Do not reboot or shut down automatically
  --yes           Skip interactive confirmation prompt
  --dry-run       Show all actions without modifying the system
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --user)
            if [[ $# -lt 2 || -z "${2:-}" ]]; then
                echo "ERROR: --user requires a username argument." >&2
                exit 1
            fi
            TEMP_USER="$2"
            shift 2
            ;;
        --reboot) ACTION="reboot"; shift ;;
        --shutdown) ACTION="shutdown"; shift ;;
        --no-power) ACTION="none"; shift ;;
        --yes|-y) AUTO_YES=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage; exit 1 ;;
    esac
done

# Strictly validate TEMP_USER (case-insensitive for APFS) to prevent path traversal, leading dash/dot flags, or deleting system accounts
TEMP_USER_LOWER="${TEMP_USER:l}"
if [[ ! "$TEMP_USER" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || \
   [[ "$TEMP_USER_LOWER" == "." || "$TEMP_USER_LOWER" == ".." || "$TEMP_USER_LOWER" == "root" || "$TEMP_USER_LOWER" == "shared" || "$TEMP_USER_LOWER" == "guest" || "$TEMP_USER_LOWER" == "deleted users" || "$TEMP_USER" == _* ]]; then
    echo "ERROR: Refusing unsafe or system username '$TEMP_USER'." >&2
    exit 1
fi

CURRENT_CONSOLE_USER="$(/usr/bin/stat -f '%Su' /dev/console 2>/dev/null || true)"
if [[ "$DRY_RUN" -eq 0 && -n "$CURRENT_CONSOLE_USER" && "${CURRENT_CONSOLE_USER:l}" == "$TEMP_USER_LOWER" && "$TEMP_USER_LOWER" != "root" ]]; then
    echo "ERROR: Refusing to delete currently logged-in console user '$TEMP_USER'." >&2
    exit 1
fi

if [[ "$(/usr/bin/uname -m)" != "x86_64" ]]; then
    if [[ "$DRY_RUN" -eq 0 ]]; then
        echo "ERROR: sysprep.sh is for Intel (x86_64) Macs only. On Apple Silicon, use Erase All Content & Settings or m-oobe to preserve Secure Enclave Volume Ownership." >&2
        exit 1
    else
        echo "WARN: [DRY-RUN] Detected non-x86_64 architecture ($(/usr/bin/uname -m)); real execution is blocked on Apple Silicon."
    fi
fi

if id -u "$TEMP_USER" >/dev/null 2>&1; then
    USER_UID="$(id -u "$TEMP_USER" 2>/dev/null || echo 0)"
    if [[ "$USER_UID" =~ ^[0-9]+$ && "$USER_UID" -lt 500 ]]; then
        echo "ERROR: Refusing to delete system account '$TEMP_USER' (UID=$USER_UID < 500)." >&2
        exit 1
    fi
fi

run_cmd() {
    if [[ "$DRY_RUN" -eq 1 ]]; then
        echo "[DRY-RUN] $*"
    else
        "$@"
    fi
}

echo "=================================================================="
echo "  Yes Restore & Backup — Safe OOBE Sysprep"
echo "  Developed by Muhammad Muzammal Ashraf"
echo "=================================================================="
echo "  Target user to delete : $TEMP_USER"
echo "  Post-action           : $ACTION"
echo "  Dry-run mode          : $([[ "$DRY_RUN" -eq 1 ]] && echo YES || echo NO)"
echo "=================================================================="

if [[ "$DRY_RUN" -eq 0 && "$(id -u)" -ne 0 ]]; then
    echo "ERROR: sysprep must be run as root (use sudo)." >&2
    exit 1
fi

if [[ "$AUTO_YES" -eq 0 ]]; then
    echo -n "Type YES to confirm removing user '$TEMP_USER' and resetting to Setup Assistant: "
    read -r CONFIRM
    if [[ "$CONFIRM" != "YES" ]]; then
        echo "Aborted by user."
        exit 1
    fi
fi

# 1. Remove temporary technician user account safely
echo "[1/5] Removing temporary account '$TEMP_USER' (if present)..."
if id "$TEMP_USER" >/dev/null 2>&1; then
    run_cmd /usr/sbin/dseditgroup -o edit -d "$TEMP_USER" -t user admin >/dev/null 2>&1 || true
    run_cmd /usr/bin/dscl . -delete "/Users/$TEMP_USER" || true
fi
TARGET_HOME="/Users/$TEMP_USER"
if [[ -d "$TARGET_HOME" && ! -L "$TARGET_HOME" ]]; then
    if ! run_cmd /bin/rm -rf -- "$TARGET_HOME"; then
        echo "WARN: Some TCC-protected files under $TARGET_HOME could not be deleted; continuing to OOBE reset." >&2
    fi
elif [[ -L "$TARGET_HOME" ]]; then
    echo "WARN: Refusing to follow or remove symlink at $TARGET_HOME." >&2
fi

# 2. Remove .AppleSetupDone so macOS boots to the "Hello" Setup Assistant
echo "[2/5] Resetting Setup Assistant trigger (/var/db/.AppleSetupDone)..."
run_cmd /bin/rm -f -- /var/db/.AppleSetupDone /private/var/db/.AppleSetupDone

# 3. Clear custom NVRAM boot-args (ignore errors on systems where NVRAM is locked)
echo "[3/5] Clearing NVRAM boot-args..."
if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "[DRY-RUN] /usr/sbin/nvram -d boot-args"
else
    /usr/sbin/nvram -d boot-args 2>/dev/null || true
fi

# 4. Purge local Time Machine snapshots so master images stay minimal
echo "[4/5] Purging local Time Machine snapshots..."
if [[ -x /usr/bin/tmutil ]]; then
    if [[ "$DRY_RUN" -eq 1 ]]; then
        echo "[DRY-RUN] /usr/bin/tmutil deletelocalsnapshots /"
    else
        /usr/bin/tmutil deletelocalsnapshots / >/dev/null 2>&1 || true
    fi
fi

# 5. Empty Trash folders safely (including dotfiles, zero NOMATCH noise, never follow symlinks)
echo "[5/5] Emptying Trash folders..."
for trash_dir in /Users/*/.Trash /private/var/root/.Trash; do
    if [[ -d "$trash_dir" && ! -L "$trash_dir" ]]; then
        if [[ "$DRY_RUN" -eq 1 ]]; then
            echo "[DRY-RUN] /usr/bin/find -P $trash_dir -mindepth 1 -delete"
        else
            /usr/bin/find -P "$trash_dir" -mindepth 1 -delete 2>/dev/null || true
        fi
    fi
done

echo "✅ Safe sysprep completed."

case "$ACTION" in
    reboot)
        echo "Rebooting into Setup Assistant..."
        run_cmd /sbin/reboot
        ;;
    shutdown)
        echo "Shutting down (ready for Target Disk Mode image capture)..."
        run_cmd /sbin/shutdown -h now
        ;;
    none)
        echo "Power action skipped (--no-power)."
        ;;
esac
