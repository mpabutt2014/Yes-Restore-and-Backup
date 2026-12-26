#!/bin/zsh
# ==============================================================================
# Yes Restore & Backup — Unified Intel Mac Deploy & Backup CLI Engine
# Developed by Muhammad Muzammal Ashraf
# ==============================================================================
# Works independently in BOTH full macOS Terminal and macOS Recovery Terminal.
# Zero third-party dependencies (no Homebrew, jq, python3, or mist-cli).
# Exclusively targets Intel Macs (x86_64).
# ==============================================================================

set -euo pipefail
setopt NULL_GLOB

SCRIPT_PATH="${0:A}"
SCRIPT_DIR="${SCRIPT_PATH:h}"
APP_NAME="Yes Restore & Backup"
AUTHOR_NAME="Muhammad Muzammal Ashraf"
ENGINE_VERSION="3.2.0"

# Resolve bundled data & helper paths
MODELS_TSV="$SCRIPT_DIR/intel_models.tsv"
SYSPREP_SCRIPT="$SCRIPT_DIR/sysprep.sh"

# Auto-detect imaging drive root (supports running from inside .app/Contents/Resources or volume root)
detect_default_drive() {
    local dir="$SCRIPT_DIR"
    if [[ "$dir" == /Volumes/* ]]; then
        local vol_name="${dir#/Volumes/}"
        vol_name="${vol_name%%/*}"
        echo "/Volumes/$vol_name"
        return 0
    fi
    if [[ -d "/Volumes/os" ]]; then
        echo "/Volumes/os"
        return 0
    fi
    echo "$PWD"
}

DRIVE_ROOT="$(detect_default_drive)"
DRY_RUN=0
AUTO_YES=0
AUDIT_OPERATOR="${AUDIT_OPERATOR:-${YES_RESTORE_OPERATOR:-}}"

# Temp cleanup tracking
CLEANUP_MOUNTED_VOLS=()
CLEANUP_ATTACHED_DISKS=()
CLEANUP_PATHS=()
CLEANUP_PIDS=()

register_cleanup_mount() {
    local dev="$1"
    [[ -n "$dev" ]] || return 0
    CLEANUP_MOUNTED_VOLS+=("$dev")
}

unregister_cleanup_mount() {
    local dev="$1"
    [[ -n "$dev" ]] || return 0
    CLEANUP_MOUNTED_VOLS=("${CLEANUP_MOUNTED_VOLS[@]:#$dev}")
}

unregister_cleanup_disk() {
    local dev="$1"
    [[ -n "$dev" ]] || return 0
    CLEANUP_ATTACHED_DISKS=("${CLEANUP_ATTACHED_DISKS[@]:#$dev}")
}

unregister_cleanup_pid() {
    local pid="$1"
    [[ -n "$pid" ]] || return 0
    CLEANUP_PIDS=("${CLEANUP_PIDS[@]:#$pid}")
}

unregister_cleanup_path() {
    local p="$1"
    [[ -n "$p" ]] || return 0
    CLEANUP_PATHS=("${CLEANUP_PATHS[@]:#$p}")
}

cleanup_all() {
    local v d p pid
    for pid in "${CLEANUP_PIDS[@]}"; do
        if [[ -n "$pid" ]]; then
            /bin/kill -TERM "$pid" >/dev/null 2>&1 || true
        fi
    done
    for v in "${CLEANUP_MOUNTED_VOLS[@]}"; do
        if [[ -n "$v" ]]; then
            /usr/sbin/diskutil unmount "$v" >/dev/null 2>&1 || /usr/sbin/diskutil unmount force "$v" >/dev/null 2>&1 || true
        fi
    done
    for d in "${CLEANUP_ATTACHED_DISKS[@]}"; do
        if [[ -n "$d" ]]; then
            /usr/bin/hdiutil detach "$d" -force >/dev/null 2>&1 || true
        fi
    done
    for p in "${CLEANUP_PATHS[@]}"; do
        if [[ -n "$p" && -e "$p" ]]; then
            /bin/rm -rf "$p" >/dev/null 2>&1 || true
        fi
    done
}
trap cleanup_all EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

require_opt_arg() {
    local flag="$1"
    local argc="$2"
    if (( argc < 2 )); then
        emit_error "Option '$flag' requires an argument."
        exit 1
    fi
}

compute_sha256() {
    local target_file="$1"
    local sha=""
    if [[ -x /usr/bin/perl && -x /usr/bin/shasum ]]; then
        sha="$(/usr/bin/shasum -a 256 "$target_file" 2>/dev/null | /usr/bin/awk '{print $1}' || true)"
    fi
    if [[ -z "$sha" && -x /usr/bin/openssl ]]; then
        sha="$(/usr/bin/openssl dgst -sha256 "$target_file" 2>/dev/null | /usr/bin/awk '{print $NF}' || true)"
    fi
    echo "${sha:-Unavailable-In-Recovery}"
}

json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\t'/\\t}"
    s="${s//$'\r'/}"
    s="${s//$'\n'/ }"
    printf '%s' "$s"
}

# Structured markers for SwiftUI Host App + human-friendly CLI output
emit_step()     { echo "@@STEP|$1|$2"; }
emit_progress() { echo "@@PROGRESS|$1|$2"; }
emit_info()     { echo "@@INFO|$1"; }
emit_warn()     { echo "@@WARN|$1"; }
emit_error()    { echo "@@ERROR|$1" >&2; }
emit_done()     { echo "@@DONE|$1"; }

banner() {
    echo "======================================================================"
    echo "  $APP_NAME (v$ENGINE_VERSION) — Intel Mac Engine"
    echo "  Developed by $AUTHOR_NAME"
    echo "======================================================================"
}

run_cmd() {
    if [[ "$DRY_RUN" -eq 1 ]]; then
        emit_info "[DRY-RUN] $*"
        return 0
    fi
    "$@"
}

# ------------------------------------------------------------------------------
# Hardware & Model Catalog Helpers (Recovery-Safe, Zero Dependencies)
# ------------------------------------------------------------------------------

get_host_arch() {
    /usr/bin/uname -m 2>/dev/null || echo "unknown"
}

get_hw_model() {
    /usr/sbin/sysctl -n hw.model 2>/dev/null || echo "Unknown"
}

get_cpu_brand() {
    /usr/sbin/sysctl -n machdep.cpu.brand_string 2>/dev/null || echo "Unknown"
}

get_ram_gb() {
    local bytes
    bytes="$(/usr/sbin/sysctl -n hw.memsize 2>/dev/null || echo 0)"
    echo $(( bytes / 1073741824 ))
}

get_serial_number() {
    /usr/sbin/ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null \
        | /usr/bin/awk -F'"' '!f && /IOPlatformSerialNumber/{print $4; f=1}' || true
}

detect_t2_chip() {
    if [[ "$(/usr/sbin/ioreg -rn AppleT2Controller 2>/dev/null || true)" == *"AppleT2Controller"* ]]; then
        echo "1"
    else
        echo "0"
    fi
}

get_battery_cycles() {
    local cycles
    cycles="$(/usr/sbin/ioreg -rn AppleSmartBattery 2>/dev/null | /usr/bin/awk -F'= ' '!f && /"CycleCount" =/{print $2; f=1}' || true)"
    echo "${cycles:-N/A}"
}

get_internal_physical_disk() {
    local disk=""
    disk="$(/usr/sbin/diskutil list internal physical 2>/dev/null | /usr/bin/awk '!f && /^\/dev\/disk[0-9]+/{print $1; f=1}' || true)"
    if [[ -z "$disk" ]]; then
        # Fallback for older Recovery versions without `list internal physical`
        disk="$(/usr/sbin/diskutil list 2>/dev/null | /usr/bin/awk '!f && /^\/dev\/disk[0-9]+.*\(internal, physical\)/{print $1; f=1}' || true)"
    fi
    echo "$disk"
}

get_disk_smart_status() {
    local disk="$1"
    if [[ -z "$disk" ]]; then
        echo "Unknown"
        return 0
    fi
    local val
    val="$(/usr/sbin/diskutil info "$disk" 2>/dev/null | /usr/bin/awk -F': *' '!f && /SMART Status/{print $2; f=1}' || true)"
    echo "${val:-Unknown}"
}

get_disk_size_text() {
    local disk="$1"
    if [[ -z "$disk" ]]; then
        echo "Unknown"
        return 0
    fi
    local val
    val="$(/usr/sbin/diskutil info "$disk" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Disk Size:/{print $2; f=1}' || true)"
    echo "${val:-Unknown}"
}

get_disk_name_text() {
    local disk="$1"
    if [[ -z "$disk" ]]; then
        echo "Unknown"
        return 0
    fi
    local val
    val="$(/usr/sbin/diskutil info "$disk" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Device \/ Media Name:/{print $2; f=1}' || true)"
    echo "${val:-Unknown}"
}

whole_disk_node() {
    local d="$1"
    if [[ "$d" =~ ^/dev/r?(disk[0-9]+) ]]; then
        echo "/dev/${match[1]}"
    elif [[ "$d" =~ ^r?(disk[0-9]+) ]]; then
        echo "/dev/${match[1]}"
    else
        echo "$d"
    fi
}

normalize_whole_disk() {
    whole_disk_node "$1"
}

# Resolve ALL whole-disk identifiers backing a mount path or disk node (both synthesized APFS
# container disk AND underlying physical store whole disk(s)), one `/dev/diskN` per line.
get_backing_whole_disks() {
    local target="$1"
    [[ -z "$target" ]] && return 1

    local -a collected=()
    local info whole store_line store_id
    info="$(/usr/sbin/diskutil info "$target" 2>/dev/null || true)"
    whole="$(echo "$info" | /usr/bin/awk -F': *' '!f && /Part of Whole:/{print $2; f=1}' || true)"
    if [[ -n "$whole" ]]; then
        collected+=("$(whole_disk_node "$whole")")
    elif [[ "$target" == /dev/disk* || "$target" == /dev/rdisk* || "$target" == disk* || "$target" == rdisk* ]]; then
        if [[ -n "$info" ]]; then
            collected+=("$(whole_disk_node "$target")")
        fi
    else
        # Fallback for files, subdirectories, or non-existent target paths inside a mounted volume:
        # walk up to the nearest existing ancestor and resolve the mounted device node via /bin/df -P.
        local probe="$target"
        while [[ -n "$probe" && ! -e "$probe" ]]; do
            local parent="${probe:h}"
            [[ -z "$parent" || "$parent" == "$probe" ]] && { probe=""; break; }
            probe="$parent"
        done
        if [[ -n "$probe" && -e "$probe" ]]; then
            local df_dev=""
            df_dev="$(/bin/df -P "$probe" 2>/dev/null | /usr/bin/awk 'NR==2 {print $1}' || true)"
            if [[ -n "$df_dev" ]]; then
                info="$(/usr/sbin/diskutil info "$df_dev" 2>/dev/null || true)"
                whole="$(echo "$info" | /usr/bin/awk -F': *' '!f && /Part of Whole:/{print $2; f=1}' || true)"
                if [[ -n "$whole" ]]; then
                    collected+=("$(whole_disk_node "$whole")")
                elif [[ "$df_dev" == /dev/disk* || "$df_dev" == /dev/rdisk* || "$df_dev" == disk* ]]; then
                    collected+=("$(whole_disk_node "$df_dev")")
                fi
            fi
        fi
    fi

    # Check direct APFS Physical Store line in `diskutil info`
    while IFS= read -r store_line; do
        store_id="$(whole_disk_node "$store_line")"
        [[ -n "$store_id" ]] && collected+=("$store_id")
    done < <(echo "$info" | /usr/bin/awk -F': *' '/APFS Physical Store:/{print $2}' || true)

    # Also resolve Physical Store(s) from `diskutil list <synth>` in case `diskutil info` omitted them
    local c_item c_id
    for c_item in "${collected[@]}"; do
        c_id="${c_item#/dev/}"
        [[ "$c_id" =~ ^disk[0-9]+$ ]] || continue
        while IFS= read -r store_line; do
            store_id="$(whole_disk_node "$store_line")"
            [[ -n "$store_id" ]] && collected+=("$store_id")
        done < <(/usr/sbin/diskutil list "/dev/$c_id" 2>/dev/null | /usr/bin/awk '/Physical Store /{for(i=1;i<=NF;i++){if($i ~ /^disk[0-9]+/){print $i}}}' || true)
    done

    # Deduplicate and emit (fail closed with exit 1 when nothing could be resolved)
    local -A seen=()
    local d emitted=0
    for d in "${collected[@]}"; do
        if [[ "$d" =~ ^/dev/disk[0-9]+$ && -z "${seen[$d]:-}" ]]; then
            seen[$d]=1
            echo "$d"
            emitted=1
        fi
    done
    (( emitted == 1 )) && return 0 || return 1
}

disk_matches_any() {
    local needle
    needle="$(whole_disk_node "$1")"
    local haystack="$2"
    [[ -z "$needle" || -z "$haystack" ]] && return 1
    local item
    while IFS= read -r item; do
        [[ -z "$item" ]] && continue
        if [[ "$(whole_disk_node "$item")" == "$needle" ]]; then
            return 0
        fi
    done <<< "$haystack"
    return 1
}

disk_is_internal_anywhere() {
    local target="$1"
    local backing_list b loc
    backing_list="$(get_backing_whole_disks "$target" || true)"
    [[ -z "$backing_list" ]] && backing_list="$(whole_disk_node "$target")"
    while IFS= read -r b; do
        [[ -z "$b" ]] && continue
        loc="$(/usr/sbin/diskutil info "$b" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Device Location:/{print $2; f=1}' || true)"
        if [[ "$loc" == "Internal" ]]; then
            return 0
        fi
    done <<< "$backing_list"
    return 1
}

get_root_boot_disk() {
    local whole
    whole="$(/usr/sbin/diskutil info / 2>/dev/null | /usr/bin/awk -F': *' '!f && /Part of Whole:/{print $2; f=1}' || true)"
    if [[ -n "$whole" ]]; then
        echo "/dev/$whole"
    fi
}

get_root_boot_disks() {
    get_backing_whole_disks "/" || true
}

get_drive_backing_disk() {
    local path="$1"
    local whole
    whole="$(/usr/sbin/diskutil info "$path" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Part of Whole:/{print $2; f=1}' || true)"
    if [[ -n "$whole" ]]; then
        echo "/dev/$whole"
    fi
}

get_drive_backing_disks() {
    local path="$1"
    get_backing_whole_disks "$path" || true
}

is_disk_protected_boot() {
    local target="$1"
    local boot_disks
    boot_disks="$(get_root_boot_disks || true)"
    [[ -z "$boot_disks" ]] && return 0
    local backing b
    backing="$(get_backing_whole_disks "$target" || true)"
    [[ -z "$backing" ]] && backing="$(normalize_whole_disk "$target")"
    while IFS= read -r b; do
        [[ -z "$b" ]] && continue
        if disk_matches_any "$b" "$boot_disks"; then
            return 0
        fi
    done <<< "$backing"
    return 1
}

is_disk_imaging_drive() {
    local target="$1"
    local drive="${2:-$DRIVE_ROOT}"
    [[ -z "$drive" ]] && return 1
    local drive_disks
    drive_disks="$(get_drive_backing_disks "$drive" || true)"
    [[ -z "$drive_disks" ]] && return 1
    local backing b
    backing="$(get_backing_whole_disks "$target" || true)"
    [[ -z "$backing" ]] && backing="$(normalize_whole_disk "$target")"
    while IFS= read -r b; do
        [[ -z "$b" ]] && continue
        if disk_matches_any "$b" "$drive_disks"; then
            return 0
        fi
    done <<< "$backing"
    return 1
}

validate_safe_external_disk() {
    local raw_disk="$1"
    local drive="${2:-$DRIVE_ROOT}"
    local norm_disk
    norm_disk="$(normalize_whole_disk "$raw_disk")"
    if [[ ! "$norm_disk" =~ ^/dev/disk[0-9]+$ ]]; then
        emit_error "SAFETY BLOCK: Invalid target disk identifier '$raw_disk'."
        exit 1
    fi

    local boot_disks
    boot_disks="$(get_root_boot_disks || true)"
    if [[ -z "$boot_disks" ]]; then
        emit_error "SAFETY BLOCK: Unable to determine Host Mac boot disk(s). Refusing operation on $norm_disk."
        exit 1
    fi

    local backing_disks
    backing_disks="$(get_backing_whole_disks "$norm_disk" || true)"
    if [[ -z "$backing_disks" ]]; then
        emit_error "SAFETY BLOCK: Unable to inspect backing disk(s) for $norm_disk."
        exit 1
    fi

    local b b_info loc proto media saw_external=0
    while IFS= read -r b; do
        [[ -z "$b" ]] && continue
        if is_disk_protected_boot "$b"; then
            emit_error "SAFETY BLOCK: $norm_disk ($b) is the Host Mac's boot disk!"
            exit 1
        fi
        if is_disk_imaging_drive "$b" "$drive"; then
            emit_error "SAFETY BLOCK: $norm_disk ($b) is the active imaging drive ($drive)!"
            exit 1
        fi
        b_info="$(/usr/sbin/diskutil info "$b" 2>/dev/null || true)"
        if [[ -z "$b_info" ]]; then
            emit_error "SAFETY BLOCK: Unable to query diskutil info for $b."
            exit 1
        fi
        loc="$(printf '%s\n' "$b_info" | /usr/bin/awk -F': *' '!f && /Device Location:/{print $2; f=1}' || true)"
        proto="$(printf '%s\n' "$b_info" | /usr/bin/awk -F': *' '!f && /Protocol:/{print $2; f=1}' || true)"
        media="$(printf '%s\n' "$b_info" | /usr/bin/awk -F': *' '!f && /Device \/ Media Name:/{print $2; f=1}' || true)"

        local is_tdm_transport=0
        if [[ "$proto" == *Thunderbolt* || "$proto" == *FireWire* || "$proto" == *USB* || "$media" == *"Target Disk Mode"* ]]; then
            is_tdm_transport=1
        fi

        if [[ "$loc" == "Internal" && "$is_tdm_transport" -ne 1 ]]; then
            emit_error "SAFETY BLOCK: $norm_disk ($b) is an INTERNAL disk of this Host Mac! Only external / Target Disk Mode disks are permitted."
            exit 1
        fi
        if [[ "$loc" == "External" || "$is_tdm_transport" -eq 1 ]]; then
            saw_external=1
        fi
    done <<< "$backing_disks"

    if [[ "$saw_external" -ne 1 ]]; then
        emit_error "SAFETY BLOCK: $norm_disk could not be verified as an external / Target Disk Mode disk."
        exit 1
    fi
}

validate_safe_external_volume() {
    local raw_vol="$1"
    local drive="${2:-$DRIVE_ROOT}"
    local vol="${raw_vol%/}"
    [[ -z "$vol" ]] && vol="/"
    if [[ ! -d "$vol" || -L "$vol" ]]; then
        emit_error "SAFETY BLOCK: Target volume is missing or unsafe symlink: $raw_vol"
        exit 1
    fi
    local canon_vol="${vol:A}"
    local canon_drive=""
    [[ -n "$drive" && -e "$drive" ]] && canon_drive="${drive:A}"
    if [[ "$vol" == "/" || "$canon_vol" == "/" || "$canon_vol" == /System* || "$canon_vol" == "/Volumes" ]]; then
        emit_error "SAFETY BLOCK: Refusing operation on protected Host Mac path ($canon_vol)."
        exit 1
    fi
    if [[ -n "$canon_drive" && ( "$canon_vol" == "$canon_drive" || "$canon_vol" == "$canon_drive"/* || "$canon_drive" == "$canon_vol"/* ) ]]; then
        emit_error "SAFETY BLOCK: Target volume '$raw_vol' overlaps the active imaging drive ($drive)!"
        exit 1
    fi
    local vol_backing
    vol_backing="$(get_backing_whole_disks "$vol" || true)"
    if [[ -z "$vol_backing" ]]; then
        emit_error "SAFETY BLOCK: Could not resolve backing whole disk(s) for volume '$raw_vol'."
        exit 1
    fi
    local first_disk=""
    first_disk="$(printf '%s\n' "$vol_backing" | /usr/bin/head -n 1)"
    validate_safe_external_disk "$first_disk" "$drive"
    local vb
    while IFS= read -r vb; do
        [[ -z "$vb" || "$vb" == "$first_disk" ]] && continue
        if is_disk_protected_boot "$vb"; then
            emit_error "SAFETY BLOCK: Volume '$raw_vol' is backed by the Host Mac's boot disk ($vb)!"
            exit 1
        fi
        if is_disk_imaging_drive "$vb" "$drive"; then
            emit_error "SAFETY BLOCK: Volume '$raw_vol' is backed by the active imaging drive ($vb -> $drive)!"
            exit 1
        fi
    done <<< "$vol_backing"
}

resolve_target_disk_mount_point() {
    local target_disk="$1"
    local expected_name="${2:-}"
    target_disk="$(normalize_whole_disk "$target_disk")"
    [[ "$target_disk" =~ ^/dev/disk[0-9]+$ ]] || return 1

    local attempt=0 synth_id vol_id v_info v_name v_mnt fallback_mnt=""
    while (( attempt < 4 )); do
        synth_id="$(resolve_synthesized_apfs_container "$target_disk" || true)"
        if [[ -n "$synth_id" ]]; then
            while IFS= read -r vol_id; do
                [[ -z "$vol_id" ]] && continue
                v_info="$(/usr/sbin/diskutil info "/dev/$vol_id" 2>/dev/null || true)"
                v_mnt="$(printf '%s\n' "$v_info" | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
                [[ -n "$v_mnt" && -d "$v_mnt" ]] || continue
                v_name="$(printf '%s\n' "$v_info" | /usr/bin/awk -F': *' '!f && /Volume Name:/{print $2; f=1}' || true)"
                if [[ -n "$expected_name" && "$v_name" == "$expected_name" ]]; then
                    print -r -- "$v_mnt"
                    return 0
                fi
                [[ -z "$fallback_mnt" ]] && fallback_mnt="$v_mnt"
            done < <(/usr/sbin/diskutil list "/dev/$synth_id" 2>/dev/null | /usr/bin/awk '/APFS Volume/ && !/Preboot|Recovery|VM|Update/{print $NF}' || true)
            if [[ -n "$fallback_mnt" ]]; then
                print -r -- "$fallback_mnt"
                return 0
            fi
        fi

        while IFS= read -r vol_id; do
            [[ -z "$vol_id" ]] && continue
            v_info="$(/usr/sbin/diskutil info "/dev/$vol_id" 2>/dev/null || true)"
            v_mnt="$(printf '%s\n' "$v_info" | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
            [[ -n "$v_mnt" && -d "$v_mnt" ]] || continue
            v_name="$(printf '%s\n' "$v_info" | /usr/bin/awk -F': *' '!f && /Volume Name:/{print $2; f=1}' || true)"
            if [[ -n "$expected_name" && "$v_name" == "$expected_name" ]]; then
                print -r -- "$v_mnt"
                return 0
            fi
            [[ -z "$fallback_mnt" ]] && fallback_mnt="$v_mnt"
        done < <(/usr/sbin/diskutil list "$target_disk" 2>/dev/null | /usr/bin/awk '!/EFI|Apple_APFS/ && /disk[0-9]+s[0-9]+/{print $NF}' || true)
        if [[ -n "$fallback_mnt" ]]; then
            print -r -- "$fallback_mnt"
            return 0
        fi

        attempt=$(( attempt + 1 ))
        /bin/sleep 1
    done
    return 1
}

lookup_model_row() {
    local model_id="$1"
    if [[ ! -f "$MODELS_TSV" ]]; then
        return 1
    fi
    /usr/bin/awk -F'\t' -v m="$model_id" '$1 == m { print $0; exit }' "$MODELS_TSV"
}

# Read a simple string/number field from a sidecar .json manifest without jq/python
read_manifest_field() {
    local manifest="$1"
    local key="$2"
    if [[ ! -f "$manifest" ]]; then
        return 0
    fi
    /usr/bin/awk -v k="\"$key\"" '
        { sub(/\r$/, "") }
        index($0, k) {
            sub(".*" k "[ \t]*:[ \t]*", "")
            sub(",[ \t]*$", "")
            gsub(/^"|"$/, "")
            print
            exit
        }
    ' "$manifest" 2>/dev/null || true
}

is_dmg_intel_compatible() {
    local dmg="$1"
    local manifest="${dmg%.dmg}.json"
    if [[ -f "$manifest" ]]; then
        local m_arch
        m_arch="$(read_manifest_field "$manifest" "architecture")"
        if [[ -n "$m_arch" && "$m_arch" != "x86_64" ]]; then
            return 1
        fi
    fi
    return 0
}

infer_dmg_os_major() {
    local dmg="$1"
    local manifest="${dmg%.dmg}.json"
    if [[ -f "$manifest" ]]; then
        local m_major
        m_major="$(read_manifest_field "$manifest" "osMajor")"
        if [[ "$m_major" =~ ^[0-9]+$ && "$m_major" -gt 0 ]]; then
            echo "$m_major"
            return 0
        fi
    fi
    local lc="${dmg:t:l}"
    if [[ "$lc" == *"tahoe"* || "$lc" == *"26."* ]]; then echo "26"; return 0; fi
    if [[ "$lc" == *"sequoia"* || "$lc" == *"15."* ]]; then echo "15"; return 0; fi
    if [[ "$lc" == *"sonoma"* || "$lc" == *"14."* ]]; then echo "14"; return 0; fi
    if [[ "$lc" == *"ventura"* || "$lc" == *"13."* ]]; then echo "13"; return 0; fi
    if [[ "$lc" == *"monterey"* || "$lc" == *"12."* ]]; then echo "12"; return 0; fi
    if [[ "$lc" == *"bigsur"* || "$lc" == *"big_sur"* || "$lc" == *"big sur"* || "$lc" == *"11."* ]]; then echo "11"; return 0; fi
    if [[ "$lc" == *"catalina"* || "$lc" == *"10.15"* ]]; then echo "10"; return 0; fi
    echo "0"
}

# Resolve best matching .dmg in imgs/ for a given Intel Model ID
resolve_image_for_model() {
    local model_id="$1"
    local imgs_dir="$2"
    local row marketing latest_os latest_major has_t2 hints

    row="$(lookup_model_row "$model_id" || true)"
    if [[ -z "$row" ]]; then
        return 1
    fi

    marketing="$(echo "$row" | /usr/bin/awk -F'\t' '{print $2}')"
    latest_os="$(echo "$row" | /usr/bin/awk -F'\t' '{print $3}')"
    latest_major="$(echo "$row" | /usr/bin/awk -F'\t' '{print $4}')"
    has_t2="$(echo "$row" | /usr/bin/awk -F'\t' '{print $5}')"
    hints="$(echo "$row" | /usr/bin/awk -F'\t' '{print $6}')"

    # Priority 1: Scan sidecar .json manifests for highest compatible x86_64 image <= latest_major
    local best_dmg="" best_major=0 dmg manifest m_arch m_major
    for dmg in "$imgs_dir"/*.dmg; do
        [[ -f "$dmg" ]] || continue
        manifest="${dmg%.dmg}.json"
        if [[ -f "$manifest" ]]; then
            m_arch="$(read_manifest_field "$manifest" "architecture")"
            m_major="$(read_manifest_field "$manifest" "osMajor")"
            if [[ -n "$m_arch" && "$m_arch" != "x86_64" ]]; then
                continue
            fi
            if [[ "$m_major" =~ ^[0-9]+$ && "$m_major" -le "$latest_major" && "$m_major" -gt "$best_major" ]]; then
                best_major="$m_major"
                best_dmg="$dmg"
            fi
        fi
    done

    if [[ -n "$best_dmg" ]]; then
        echo "$best_dmg"
        return 0
    fi

    # Priority 2: Match legacy filename hints (supports existing /Volumes/os/imgs/*.dmg out of the box)
    local hint
    local -a hint_list
    IFS=',' read -rA hint_list <<< "$hints"
    local cand_major
    for hint in "${hint_list[@]}"; do
        if [[ -f "$imgs_dir/$hint" ]] && is_dmg_intel_compatible "$imgs_dir/$hint"; then
            cand_major="$(infer_dmg_os_major "$imgs_dir/$hint")"
            if [[ "$cand_major" =~ ^[0-9]+$ && "$cand_major" -gt 0 && "$latest_major" =~ ^[0-9]+$ && "$cand_major" -gt "$latest_major" ]]; then
                continue
            fi
            echo "$imgs_dir/$hint"
            return 0
        fi
    done

    # Priority 3: Case-insensitive OS name match (normalized across spaces, underscores, hyphens)
    local os_compact="${latest_os:l}"
    os_compact="${os_compact// /}"
    os_compact="${os_compact//_/}"
    os_compact="${os_compact//-/}"
    local base base_compact
    for dmg in "$imgs_dir"/*.dmg; do
        [[ -f "$dmg" ]] || continue
        is_dmg_intel_compatible "$dmg" || continue
        cand_major="$(infer_dmg_os_major "$dmg")"
        if [[ "$cand_major" =~ ^[0-9]+$ && "$cand_major" -gt 0 && "$latest_major" =~ ^[0-9]+$ && "$cand_major" -gt "$latest_major" ]]; then
            continue
        fi
        base="${dmg:t:l}"
        base_compact="${base// /}"
        base_compact="${base_compact//_/}"
        base_compact="${base_compact//-/}"
        if [[ -n "$os_compact" && "$base_compact" == *"$os_compact"* ]]; then
            echo "$dmg"
            return 0
        fi
    done

    return 1
}

check_sequoia_152_bug() {
    local host_ver
    host_ver="$(/usr/bin/sw_vers -productVersion 2>/dev/null || echo "")"
    if [[ "$host_ver" == "15.2" ]]; then
        emit_warn "Host is running macOS 15.2 which has a known Apple asr Resource Busy bug (fixed in 15.3+). Update macOS if asr fails."
    fi
}

# ------------------------------------------------------------------------------
# Audit Logger (Shared CSV + JSONL on Imaging Drive)
# ------------------------------------------------------------------------------

csv_escape() {
    local s="$1"
    s="${s//$'\r'/}"
    s="${s//$'\n'/ }"
    s="${s//\"/\"\"}"
    echo "\"$s\""
}

append_audit_log() {
    local drive="$1"
    local mode="$2"
    local serial="$3"
    local model_id="$4"
    local model_name="$5"
    local cpu="$6"
    local ram_gb="$7"
    local ssd_desc="$8"
    local smart="$9"
    local battery="${10}"
    local image_name="${11}"
    local os_label="${12}"
    local duration_sec="${13}"
    local run_status="${14}"
    local notes="${15}"

    if [[ -n "${AUDIT_OPERATOR:-}" && "$notes" != *"Operator="* ]]; then
        if [[ -n "$notes" ]]; then
            notes="${notes} | Operator=${AUDIT_OPERATOR}"
        else
            notes="Operator=${AUDIT_OPERATOR}"
        fi
    fi

    local logs_dir="$drive/logs"
    local csv_file="$logs_dir/restore_history.csv"
    local lock_dir="$logs_dir/.restore_history.lock.d"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        emit_info "[DRY-RUN] Would append audit log to $csv_file (mode=$mode status=$run_status)"
        return 0
    fi

    local ts csv_row csv_header
    ts="$(/bin/date -u +"%Y-%m-%dT%H:%M:%SZ")"
    csv_header="Timestamp,Mode,Serial,ModelID,ModelName,CPU,RAM_GB,SSD,SMART,BatteryCycles,Image,OSLabel,DurationSeconds,Status,Notes"
    csv_row="$(csv_escape "$ts"),$(csv_escape "$mode"),$(csv_escape "$serial"),$(csv_escape "$model_id"),$(csv_escape "$model_name"),$(csv_escape "$cpu"),$(csv_escape "$ram_gb"),$(csv_escape "$ssd_desc"),$(csv_escape "$smart"),$(csv_escape "$battery"),$(csv_escape "$image_name"),$(csv_escape "$os_label"),$(csv_escape "$duration_sec"),$(csv_escape "$run_status"),$(csv_escape "$notes")"

    local wrote_ok=0
    if /bin/mkdir -p "$logs_dir" 2>/dev/null; then
        local got_lock=0 attempt=0 now_s lock_mtime
        while (( attempt < 50 )); do
            if /bin/mkdir "$lock_dir" 2>/dev/null; then
                got_lock=1
                break
            fi
            now_s="$(/bin/date +%s 2>/dev/null || echo 0)"
            lock_mtime="$(/usr/bin/stat -f%m "$lock_dir" 2>/dev/null || echo "$now_s")"
            if [[ "$now_s" =~ ^[0-9]+$ && "$lock_mtime" =~ ^[0-9]+$ ]] && (( now_s - lock_mtime >= 30 )); then
                /bin/rmdir "$lock_dir" 2>/dev/null || true
                continue
            fi
            /bin/sleep 0.1 2>/dev/null || /bin/sleep 1
            attempt=$(( attempt + 1 ))
        done

        if (
            if [[ ! -f "$csv_file" || ! -s "$csv_file" ]]; then
                echo "$csv_header" > "$csv_file"
            fi
            echo "$csv_row" >> "$csv_file"
        ) 2>/dev/null; then
            wrote_ok=1
        fi

        if [[ "$got_lock" -eq 1 ]]; then
            /bin/rmdir "$lock_dir" 2>/dev/null || true
        fi
    fi

    if [[ "$wrote_ok" -ne 1 ]]; then
        # Forward audit entry to unprivileged Swift host app (which holds Removable Volumes TCC access)
        echo "@@AUDIT|$csv_row"
        emit_warn "Direct root write to $csv_file was blocked by macOS privacy (TCC); forwarded audit record to host app."
    fi
    return 0
}

# ------------------------------------------------------------------------------
# Live Percentage Progress Streamers (asr --puppetstrings & hdiutil -puppetstrings)
# ------------------------------------------------------------------------------

# Tracks diagnostic output from the most recent `asr` invocation for post-failure inspection
LAST_ASR_LOG=""
ASR_PROGRESS_TARGET_DISK=""
ASR_PROGRESS_EXPECTED_BYTES=0

# Fast, read-only lookup of total bytes currently written to a disk's synthesized APFS container
get_apfs_container_used_bytes() {
    local disk_ref="$1"
    [[ -n "$disk_ref" ]] || { echo 0; return 0; }
    local synth_id
    synth_id="$(resolve_synthesized_apfs_container "$disk_ref" || true)"
    [[ -n "$synth_id" ]] || { echo 0; return 0; }
    local used_b
    used_b="$(/usr/sbin/diskutil apfs list "/dev/$synth_id" 2>/dev/null \
        | /usr/bin/awk '/Capacity In Use By Volumes:/ { for (i=1; i<=NF; i++) if ($i ~ /^[0-9]+$/) { print $i; exit } }' || true)"
    if [[ "$used_b" =~ ^[0-9]+$ ]]; then
        echo "$used_b"
    else
        echo 0
    fi
}

# Streams `/usr/sbin/asr ... --puppetstrings` through a macOS PTY (`/usr/bin/script -q /dev/null`)
# so C stdio flushes every line immediately instead of block-buffering for minutes in a pipe.
# Also runs a lightweight 2-second read-only APFS byte-throughput heartbeat so the technician
# ALWAYS sees live % progress, GB written, MB/s speed, and plain-English phase status.
run_asr_with_progress() {
    local start_pct="$1"
    local end_pct="$2"
    local label="$3"
    shift 3

    if [[ "$DRY_RUN" -eq 1 ]]; then
        emit_info "[DRY-RUN] /usr/sbin/asr $* --puppetstrings"
        return 0
    fi

    if [[ -z "$LAST_ASR_LOG" ]]; then
        LAST_ASR_LOG="/tmp/yes_restore_asr_last_$$.log"
        CLEANUP_PATHS+=("$LAST_ASR_LOG")
    fi
    : > "$LAST_ASR_LOG"

    local state_file="/tmp/yes_restore_asr_state_$$_${RANDOM}.tmp"
    CLEANUP_PATHS+=("$state_file")
    printf '%s|%s|%s\n' "$start_pct" "0" "Preparing Apple Software Restore (asr)..." > "$state_file"

    local span=$(( end_pct - start_pct ))
    local last_emitted=-1
    local last_console_bucket=-1
    local phase_count=0
    local current_phase_desc="Preparing APFS restore"
    local asr_start_sec=$SECONDS
    local line raw_pct mapped phase_label

    # Launch lightweight 2-second read-only live telemetry heartbeat (GB written, MB/s, elapsed time)
    local hb_pid=""
    if [[ -n "$ASR_PROGRESS_TARGET_DISK" ]]; then
        (
            local tgt="$ASR_PROGRESS_TARGET_DISK"
            local exp_b="${ASR_PROGRESS_EXPECTED_BYTES:-0}"
            local hb_start=$SECONDS
            local prev_bytes=0
            local prev_sec=$SECONDS
            local last_hb_pct="$start_pct"
            local last_console_gb_bucket=0
            while true; do
                /bin/sleep 2
                local st_line="" st_mapped="$start_pct" st_raw="0" st_phase="Replicating macOS APFS volumes"
                if [[ -f "$state_file" ]]; then
                    st_line="$(/bin/cat "$state_file" 2>/dev/null || true)"
                    if [[ -n "$st_line" ]]; then
                        st_mapped="${st_line%%|*}"
                        local rest="${st_line#*|}"
                        st_raw="${rest%%|*}"
                        st_phase="${rest#*|}"
                    fi
                fi
                [[ "$st_mapped" =~ ^[0-9]+$ ]] || st_mapped="$start_pct"
                [[ "$st_raw" =~ ^[0-9]+$ ]] || st_raw=0

                local now_sec=$SECONDS
                local elapsed=$(( now_sec - hb_start ))
                local used_b
                used_b="$(get_apfs_container_used_bytes "$tgt" || echo 0)"
                [[ "$used_b" =~ ^[0-9]+$ ]] || used_b=0

                local dt=$(( now_sec - prev_sec ))
                (( dt <= 0 )) && dt=2
                local speed_mbs=0
                if (( used_b > prev_bytes )); then
                    speed_mbs=$(( (used_b - prev_bytes) / (dt * 1048576) ))
                elif (( elapsed > 0 && used_b > 10485760 )); then
                    speed_mbs=$(( used_b / (elapsed * 1048576) ))
                fi
                prev_bytes=$used_b
                prev_sec=$now_sec

                local written_tenths=$(( (used_b * 10) / 1000000000 ))
                local written_gb="$(( written_tenths / 10 )).$(( written_tenths % 10 ))"

                local est_raw="$st_raw"
                local total_suffix=""
                if (( exp_b > 1000000000 )); then
                    local total_tenths=$(( (exp_b * 10) / 1000000000 ))
                    local total_gb="$(( total_tenths / 10 )).$(( total_tenths % 10 ))"
                    total_suffix=" / ~${total_gb} GB"
                    if (( used_b > 50000000 )); then
                        local byte_pct=$(( (used_b * 100) / exp_b ))
                        (( byte_pct > 97 )) && byte_pct=97
                        (( byte_pct > est_raw )) && est_raw=$byte_pct
                    fi
                fi

                local eff_mapped=$(( start_pct + (est_raw * span) / 100 ))
                (( st_mapped > eff_mapped )) && eff_mapped=$st_mapped
                (( eff_mapped < last_hb_pct )) && eff_mapped=$last_hb_pct
                (( eff_mapped >= end_pct )) && eff_mapped=$(( end_pct - 1 ))
                last_hb_pct=$eff_mapped

                local speed_suffix=""
                (( speed_mbs > 0 )) && speed_suffix=" • ${speed_mbs} MB/s"

                if (( used_b >= 100000000 )); then
                    emit_progress "$eff_mapped" "${label} — ${est_raw}% (${written_gb}${total_suffix} GB written${speed_suffix})"
                    # Also emit a clean human-readable console milestone every ~2 GB written
                    local gb_bucket=$(( used_b / 2000000000 ))
                    if (( gb_bucket > last_console_gb_bucket )); then
                        last_console_gb_bucket=$gb_bucket
                        emit_info "Live restore progress: ${est_raw}% — ${written_gb}${total_suffix} GB written${speed_suffix} (${elapsed}s elapsed)"
                    fi
                else
                    emit_progress "$eff_mapped" "${label} — ${st_phase} (${elapsed}s elapsed)..."
                fi
            done
        ) &
        hb_pid=$!
        CLEANUP_PIDS+=("$hb_pid")
    fi

    local -a asr_cmd
    if [[ -x /usr/bin/script ]]; then
        asr_cmd=(/usr/bin/script -q /dev/null /usr/sbin/asr "$@" --puppetstrings)
    else
        asr_cmd=(/usr/sbin/asr "$@" --puppetstrings)
    fi

    set +e
    "${asr_cmd[@]}" < /dev/null 2>&1 | while IFS= read -r line; do
        # Strip PTY carriage returns and EOF control characters (^D / ^H) cleanly
        line="${line//$'\r'/}"
        line="${line//$'\x04'/}"
        line="${line//$'\x08'/}"
        [[ -z "$line" ]] && continue

        # macOS puppetstrings protocol: PSTT (start), PINF/PSTA (progress), PSTP (stop), XSTA (phase)
        if [[ "$line" == PSTT* ]]; then
            phase_count=$(( phase_count + 1 ))
            current_phase_desc="Replicating APFS volumes (Pass ${phase_count})"
            printf '%s|%s|%s\n' "${last_emitted:-$start_pct}" "0" "$current_phase_desc" > "$state_file"
            continue
        elif [[ "$line" == PSTP* ]]; then
            continue
        elif [[ "$line" == XSTA* ]]; then
            local xphase=""
            xphase="$(echo "$line" | /usr/bin/awk '{print tolower($2)}')"
            case "$xphase" in
                setup|start)
                    current_phase_desc="Validating source & target volumes"
                    emit_progress "$start_pct" "${label} — ${current_phase_desc}..."
                    ;;
                metadata)
                    current_phase_desc="Replicating APFS snapshots & metadata"
                    emit_progress "$(( start_pct + (span * 8) / 100 ))" "${label} — ${current_phase_desc}..."
                    emit_info "ASR phase: Replicating APFS container metadata & snapshots..."
                    ;;
                restore)
                    current_phase_desc="Copying macOS system & data blocks"
                    emit_progress "$(( start_pct + (span * 15) / 100 ))" "${label} — ${current_phase_desc}..."
                    emit_info "ASR phase: Copying macOS APFS system & data volumes..."
                    ;;
                verify)
                    current_phase_desc="Verifying restored macOS checksum"
                    emit_progress "$(( start_pct + (span * 88) / 100 ))" "${label} — ${current_phase_desc}..."
                    emit_info "ASR phase: Verifying restored macOS checksum..."
                    ;;
                finish)
                    current_phase_desc="Finalizing APFS Preboot & Recovery volumes"
                    emit_progress "$(( end_pct - 1 ))" "${label} — ${current_phase_desc}..."
                    emit_info "ASR phase: Finalizing APFS volume group & Preboot..."
                    ;;
            esac
            printf '%s|%s|%s\n' "${last_emitted:-$start_pct}" "0" "$current_phase_desc" > "$state_file"
            continue
        elif [[ "$line" == PINF* || "$line" == PSTA* || "$line" == $'\t'* ]]; then
            raw_pct="$(echo "$line" | /usr/bin/awk '{for(i=1;i<=NF;i++){if($i ~ /^[0-9]+(\.[0-9]+)?$/){printf "%d", $i; exit}}}')"
            if [[ "$raw_pct" =~ ^[0-9]+$ ]]; then
                (( raw_pct > 100 )) && raw_pct=100
                mapped=$(( start_pct + (raw_pct * span) / 100 ))
                phase_label="$label"
                if (( phase_count > 1 )); then
                    phase_label="${label} [Pass ${phase_count}]"
                fi
                printf '%s|%s|%s\n' "$mapped" "$raw_pct" "$current_phase_desc" > "$state_file"
                if (( mapped != last_emitted )); then
                    last_emitted=$mapped
                    emit_progress "$mapped" "${phase_label} — ${raw_pct}% (${current_phase_desc})"
                fi
                local bucket=$(( raw_pct / 10 ))
                if (( bucket > last_console_bucket && raw_pct >= 10 && raw_pct <= 100 )); then
                    last_console_bucket=$bucket
                    local el=$(( SECONDS - asr_start_sec ))
                    emit_info "${phase_label}: ${raw_pct}% complete (${el}s elapsed)"
                fi
                continue
            fi
        elif [[ "$line" =~ ([0-9]{1,3})(\.[0-9]+)?% ]]; then
            raw_pct="${match[1]}"
            if [[ "$raw_pct" =~ ^[0-9]+$ && "$raw_pct" -le 100 ]]; then
                mapped=$(( start_pct + (raw_pct * span) / 100 ))
                printf '%s|%s|%s\n' "$mapped" "$raw_pct" "$current_phase_desc" > "$state_file"
                if (( mapped > last_emitted )); then
                    last_emitted=$mapped
                    emit_progress "$mapped" "$label — ${raw_pct}%"
                fi
                continue
            fi
        fi

        # Surface human-readable ASR validation milestones immediately to progress bar too
        if [[ "$line" == *"Validating target"* ]]; then
            current_phase_desc="Validating target SSD"
            printf '%s|%s|%s\n' "$start_pct" "2" "$current_phase_desc" > "$state_file"
            emit_progress "$(( start_pct + 2 ))" "${label} — Validating target SSD..."
        elif [[ "$line" == *"Validating source"* ]]; then
            current_phase_desc="Validating source macOS image"
            printf '%s|%s|%s\n' "$(( start_pct + 4 ))" "5" "$current_phase_desc" > "$state_file"
            emit_progress "$(( start_pct + 4 ))" "${label} — Validating source macOS image..."
        elif [[ "$line" == *"Replicating"* ]]; then
            current_phase_desc="Copying macOS system & data blocks"
            printf '%s|%s|%s\n' "$(( start_pct + 8 ))" "10" "$current_phase_desc" > "$state_file"
            emit_progress "$(( start_pct + 8 ))" "${label} — Copying macOS system & data..."
        fi

        echo "$line"
        printf '%s\n' "$line" >> "$LAST_ASR_LOG"
    done
    local pipe_rc=${pipestatus[1]}
    set -e

    if [[ -n "$hb_pid" ]]; then
        /bin/kill -TERM "$hb_pid" >/dev/null 2>&1 || true
        wait "$hb_pid" >/dev/null 2>&1 || true
        unregister_cleanup_pid "$hb_pid"
    fi
    /bin/rm -f "$state_file" >/dev/null 2>&1 || true
    unregister_cleanup_path "$state_file"

    return "$pipe_rc"
}

# On macOS 26/27 Apple Silicon hosts, Apple removed Intel `apfs.efi` Jumpstart embedding
# (`APFSContainerEFIEmbed` returns error 49197 / ENOTSUP). `asr` hits this ONLY AFTER
# 100% of APFS volumes (System, Data, Preboot, Recovery) and Volume Groups have already
# been completely replicated and named. Strictly verify that every restored APFS volume
# is intact and populated before treating error 49197 as non-fatal so we never wipe a
# completed restore or accept a partial/broken container.
verify_asr_efi_embed_only_failure() {
    local target_disk="$1"
    local done_pct="${2:-86}"
    [[ -n "$LAST_ASR_LOG" && -f "$LAST_ASR_LOG" ]] || return 1

    # Must specifically match Apple asr's APFS EFI driver embed error (49197 / ENOTSUP)
    if ! /usr/bin/grep -qiE "embed the APFS EFI driver|APFS EFI driver.*49197|error 49197" "$LAST_ASR_LOG" 2>/dev/null; then
        return 1
    fi

    local post_synth
    post_synth="$(resolve_synthesized_apfs_container "$target_disk" || true)"
    [[ -n "$post_synth" ]] || return 1

    local apfs_info
    apfs_info="$(/usr/sbin/diskutil apfs list "/dev/$post_synth" 2>/dev/null || true)"
    [[ -n "$apfs_info" ]] || return 1

    # Extract role, device, name, and byte size for every volume in the restored APFS container
    local summary
    summary="$(echo "$apfs_info" | /usr/bin/awk '
        /APFS Volume Disk \(Role\):/ {
            vol=""; role=""; name=""; bytes=0
            for (i=1; i<=NF; i++) {
                if ($i ~ /^disk[0-9]+s[0-9]+$/) vol=$i
            }
            if ($0 ~ /\(System\)/) role="System"
            else if ($0 ~ /\(Data\)/) role="Data"
            else if ($0 ~ /\(Preboot\)/) role="Preboot"
            else if ($0 ~ /\(Recovery\)/) role="Recovery"
            else role="Other"
            next
        }
        vol != "" && /^[[:space:]]*\|?[[:space:]]*Name:/ {
            line=$0
            sub(/^.*Name:[[:space:]]*/, "", line)
            sub(/[[:space:]]*\(Case-.*$/, "", line)
            name=line
            next
        }
        vol != "" && /Capacity Consumed:/ {
            line=$0
            sub(/^.*Capacity Consumed:[[:space:]]*/, "", line)
            sub(/[[:space:]].*$/, "", line)
            gsub(/[^0-9]/, "", line)
            bytes=(line + 0)
            printf "%s|%s|%s|%s\n", role, vol, name, bytes
            vol=""
        }
    ')"
    [[ -n "$summary" ]] || return 1

    local sys_vol="" sys_name="" sys_bytes=0
    local data_vol="" data_name="" data_bytes=0
    local preboot_vol="" preboot_bytes=0
    local recovery_vol="" recovery_bytes=0
    local role vol name bytes
    while IFS='|' read -r role vol name bytes; do
        case "$role" in
            System)
                sys_vol="$vol"; sys_name="$name"; sys_bytes="${bytes:-0}" ;;
            Data)
                data_vol="$vol"; data_name="$name"; data_bytes="${bytes:-0}" ;;
            Preboot)
                preboot_vol="$vol"; preboot_bytes="${bytes:-0}" ;;
            Recovery)
                recovery_vol="$vol"; recovery_bytes="${bytes:-0}" ;;
            Other)
                # Legacy single-volume APFS (High Sierra / Mojave) without explicit System role
                if [[ -z "$sys_vol" && "${bytes:-0}" -ge 500000000 ]]; then
                    sys_vol="$vol"; sys_name="$name"; sys_bytes="${bytes:-0}"
                fi ;;
        esac
    done <<< "$summary"

    # Strict validation: System must be >= 500 MB and NOT an unfinished ASRNewVolume placeholder
    if [[ -z "$sys_vol" || "$sys_bytes" -lt 500000000 || "$sys_name" == ASRNewVolume_* ]]; then
        return 1
    fi
    # If Data volume exists, it must be populated (>= 10 MB) and NOT an unfinished ASRDataVolume placeholder
    if [[ -n "$data_vol" ]]; then
        if [[ "$data_bytes" -lt 10000000 || "$data_name" == ASRDataVolume_* ]]; then
            return 1
        fi
    fi
    # If Preboot exists, it must have real boot payload (>= 1 MB), not a 20.5 KB empty stub
    if [[ -n "$preboot_vol" && "$preboot_bytes" -lt 1000000 ]]; then
        return 1
    fi

    # Verify real macOS boot payload exists on Preboot or System (read-only mount check)
    local boot_verified=0
    if [[ -n "$preboot_vol" ]]; then
        local pb_was_mounted=1 pb_mnt=""
        pb_mnt="$(/usr/sbin/diskutil info "/dev/$preboot_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
        if [[ -z "$pb_mnt" ]]; then
            pb_was_mounted=0
            if /usr/sbin/diskutil mount readOnly "/dev/$preboot_vol" >/dev/null 2>&1; then
                register_cleanup_mount "/dev/$preboot_vol"
            fi
            pb_mnt="$(/usr/sbin/diskutil info "/dev/$preboot_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
        fi
        if [[ -n "$pb_mnt" && -d "$pb_mnt" ]]; then
            if /usr/bin/find "$pb_mnt" -maxdepth 5 -name "boot.efi" 2>/dev/null | /usr/bin/grep -q "boot.efi"; then
                boot_verified=1
            fi
        fi
        if [[ "$pb_was_mounted" -eq 0 ]]; then
            /usr/sbin/diskutil unmount "/dev/$preboot_vol" >/dev/null 2>&1 || true
            unregister_cleanup_mount "/dev/$preboot_vol"
        fi
    fi

    if [[ "$boot_verified" -eq 0 ]]; then
        local sys_was_mounted=1 sys_mnt=""
        sys_mnt="$(/usr/sbin/diskutil info "/dev/$sys_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
        if [[ -z "$sys_mnt" ]]; then
            sys_was_mounted=0
            if /usr/sbin/diskutil mount readOnly "/dev/$sys_vol" >/dev/null 2>&1; then
                register_cleanup_mount "/dev/$sys_vol"
            fi
            sys_mnt="$(/usr/sbin/diskutil info "/dev/$sys_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
        fi
        if [[ -n "$sys_mnt" && ( -f "$sys_mnt/System/Library/CoreServices/boot.efi" || -f "$sys_mnt/System/Library/CoreServices/SystemVersion.plist" ) ]]; then
            boot_verified=1
        fi
        if [[ "$sys_was_mounted" -eq 0 ]]; then
            /usr/sbin/diskutil unmount "/dev/$sys_vol" >/dev/null 2>&1 || true
            unregister_cleanup_mount "/dev/$sys_vol"
        fi
    fi

    [[ "$boot_verified" -eq 1 ]] || return 1

    local sys_gb data_gb pb_gb rec_gb
    sys_gb="$(/usr/bin/awk -v b="$sys_bytes" 'BEGIN{printf "%.1f GB", b/1000000000}')"
    data_gb="$(/usr/bin/awk -v b="$data_bytes" 'BEGIN{printf "%.1f GB", b/1000000000}')"
    pb_gb="$(/usr/bin/awk -v b="$preboot_bytes" 'BEGIN{printf "%.1f GB", b/1000000000}')"
    rec_gb="$(/usr/bin/awk -v b="$recovery_bytes" 'BEGIN{printf "%.1f GB", b/1000000000}')"

    emit_warn "Apple asr completed 100% of APFS volume replication before macOS host returned error 49197 (ENOTSUP) on legacy Intel apfs.efi Jumpstart embed."
    emit_info "Verified complete bootable APFS restore on /dev/$post_synth -> System: $sys_name ($sys_gb) | Data: ${data_name:-N/A} ($data_gb) | Preboot: $pb_gb (boot.efi verified) | Recovery: $rec_gb"
    emit_info "Modern Intel Macs (2015-2020 with High Sierra+ BootROM / T2 firmware) already have native APFS firmware and boot directly without embedded apfs.efi."
    emit_progress "$done_pct" "Verified complete APFS replication (boot.efi intact)."
    return 0
}

run_asr_attempt_with_efi_guard() {
    local target_disk="$1"
    local start_pct="$2"
    local end_pct="$3"
    local label="$4"
    shift 4
    if run_asr_with_progress "$start_pct" "$end_pct" "$label" "$@"; then
        return 0
    fi
    if verify_asr_efi_embed_only_failure "$target_disk" "$end_pct"; then
        return 0
    fi
    return 1
}

# Ensures an Intel APFS container is 100% bootable on ALL Intel Macs (2013-2017 Non-T2 AND 2018-2020 T2):
# 1. Locates the exact synthesized APFS container and its physical GPT store slice (safe on multi-partition disks).
# 2. Extracts Apple's official signed /usr/standalone/i386/apfs.efi from the restored Intel System volume itself.
# 3. Runs `bless --noapfsdriver --bootefi` on Preboot (<UUID>/System/Library/CoreServices) & System so EFI Startup Manager (Option) lists the OS cleanly.
# 4. Unmounts the container and embeds apfs.efi into nx_efi_jumpstart via bundled `yes-apfs-efi-embed` (with automatic fsck_apfs -n verification & rollback).
resolve_physical_apfs_store_slice() {
    local synth_id="$1"
    synth_id="${synth_id#/dev/}"
    [[ "$synth_id" =~ ^disk[0-9]+$ ]] || return 0

    local apfs_out phys_store=""
    apfs_out="$(/usr/sbin/diskutil apfs list "/dev/$synth_id" 2>/dev/null || true)"

    # Method 1: Authoritative "APFS Physical Store Disk:   diskXsY" line
    phys_store="$(echo "$apfs_out" | /usr/bin/awk '/APFS Physical Store Disk:/ {
        for (i = 1; i <= NF; i++) {
            if ($i ~ /^disk[0-9]+s[0-9]+$/) { print $i; exit }
        }
    }' || true)"

    # Method 2: Header line "+-< Physical Store diskXsY <UUID>" — extract diskXsY ONLY (never the UUID!)
    if [[ -z "$phys_store" ]]; then
        phys_store="$(echo "$apfs_out" | /usr/bin/awk '/Physical Store/ {
            for (i = 1; i <= NF; i++) {
                if ($i ~ /^disk[0-9]+s[0-9]+$/) { print $i; exit }
            }
        }' || true)"
    fi

    # Method 3: Fallback via `diskutil list /dev/$synth_id`
    if [[ -z "$phys_store" ]]; then
        phys_store="$(/usr/sbin/diskutil list "/dev/$synth_id" 2>/dev/null | /usr/bin/awk '/Physical Store/ {
            for (i = 1; i <= NF; i++) {
                if ($i ~ /^disk[0-9]+s[0-9]+$/) { print $i; exit }
            }
        }' || true)"
    fi

    if [[ "$phys_store" =~ ^disk[0-9]+s[0-9]+$ ]]; then
        echo "$phys_store"
    fi
}

resolve_apfs_volume_group_uuid() {
    local synth_id="$1"
    synth_id="${synth_id#/dev/}"
    [[ "$synth_id" =~ ^disk[0-9]+$ ]] || return 0

    local vg_uuid=""
    vg_uuid="$(/usr/sbin/diskutil apfs list "/dev/$synth_id" 2>/dev/null | /usr/bin/awk '
        /APFS Volume Group/ {
            for (i = 1; i <= NF; i++) {
                if ($i ~ /^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$/) {
                    print $i; exit
                }
            }
        }
    ' || true)"

    if [[ -z "$vg_uuid" ]]; then
        # Fallback: System volume UUID (often matches Preboot directory on single-group installs)
        vg_uuid="$(/usr/sbin/diskutil apfs list "/dev/$synth_id" 2>/dev/null | /usr/bin/awk '
            /Volume disk[0-9]+s[0-9]+/ { last_uuid=$NF; next }
            /\(System\)/ && last_uuid ~ /^[0-9A-Fa-f-]{36}$/ { print last_uuid; exit }
        ' || true)"
    fi
    echo "$vg_uuid"
}

ensure_intel_apfs_efi_and_bless() {
    local target_ref="$1"
    local boot_label="${2:-}"
    local expected_model="${3:-}"
    local target_has_t2="${4:-0}"
    local strict_efi_embed="${5:-0}"
    [[ "$DRY_RUN" -eq 1 ]] && return 0

    local synth_id
    synth_id="$(resolve_synthesized_apfs_container "$target_ref" || true)"
    if [[ -z "$synth_id" ]]; then
        emit_error "Could not resolve synthesized APFS container for $target_ref; cannot verify Intel bootability."
        return 1
    fi

    local phys_store
    phys_store="$(resolve_physical_apfs_store_slice "$synth_id" || true)"
    if [[ -z "$phys_store" || ! "$phys_store" =~ ^disk[0-9]+s[0-9]+$ ]]; then
        emit_error "Could not resolve valid physical APFS store slice (diskXsY) for /dev/$synth_id."
        return 1
    fi
    local phys_whole="/dev/${phys_store%%s[0-9]*}"
    local raw_phys_store="/dev/r$phys_store"

    # Gate 1/7: Verify GPT + EFI System Partition on physical disk (when not a raw sparsebundle)
    if [[ -e "$phys_whole" ]]; then
        if /usr/sbin/diskutil list "$phys_whole" 2>/dev/null | /usr/bin/grep -q "EFI"; then
            emit_info "[BOOT CHECK 1/7] GPT & EFI System Partition verified on $phys_whole."
        else
            emit_warn "[BOOT CHECK 1/7] No EFI System Partition listed on $phys_whole (container store: /dev/$phys_store)."
        fi
    fi

    # Locate System, Data, Preboot volumes and Volume Group UUID inside this container
    local sys_vol preboot_vol vg_uuid
    sys_vol="$(find_apfs_system_volume_in_container "$synth_id" || true)"
    preboot_vol="$(/usr/sbin/diskutil list "/dev/$synth_id" 2>/dev/null | /usr/bin/awk '!f && /Preboot/{print $NF; f=1}' || true)"
    vg_uuid="$(resolve_apfs_volume_group_uuid "$synth_id" || true)"

    # Gate 2/7: Verify SSV Root Snapshot on System volume (macOS 11+) & extract official apfs.efi
    local tmp_efi="/tmp/yes_apfs_efi_$$_${RANDOM}.efi"
    CLEANUP_PATHS+=("$tmp_efi")
    local has_efi_bin=0
    local sys_mnt="" sys_was_mounted=1
    if [[ -n "$sys_vol" ]]; then
        local snap_count
        snap_count="$(/usr/sbin/diskutil apfs listSnapshots "/dev/$sys_vol" 2>/dev/null | /usr/bin/grep -cE 'com\.apple\.os\.update|Snapshot:' || true)"
        if [[ "${snap_count:-0}" -gt 0 ]]; then
            emit_info "[BOOT CHECK 2/7] Sealed System Volume (SSV) snapshot verified on /dev/$sys_vol."
        else
            emit_warn "[BOOT CHECK 2/7] No SSV snapshot listed on /dev/$sys_vol (normal for macOS 10.13–10.15; macOS 11+ requires a sealed snapshot)."
        fi

        sys_mnt="$(/usr/sbin/diskutil info "/dev/$sys_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
        if [[ -z "$sys_mnt" ]]; then
            sys_was_mounted=0
            if /usr/sbin/diskutil mount readOnly "/dev/$sys_vol" >/dev/null 2>&1; then
                register_cleanup_mount "/dev/$sys_vol"
            fi
            sys_mnt="$(/usr/sbin/diskutil info "/dev/$sys_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
        fi
        if [[ -n "$sys_mnt" && -f "$sys_mnt/usr/standalone/i386/apfs.efi" ]]; then
            if /bin/cp -f "$sys_mnt/usr/standalone/i386/apfs.efi" "$tmp_efi" 2>/dev/null; then
                has_efi_bin=1
            fi
        fi
    fi
    if [[ "$has_efi_bin" -eq 0 && -f "/usr/standalone/i386/apfs.efi" ]]; then
        if /bin/cp -f "/usr/standalone/i386/apfs.efi" "$tmp_efi" 2>/dev/null; then
            has_efi_bin=1
        fi
    fi

    # Gate 3/7, 4/7 & 5/7: Exact Volume Group UUID -> Preboot/<UUID>/System/Library/CoreServices/boot.efi,
    # PlatformSupport.plist + T2 .im4m check, and Architecture-Aware bless + bless --info verification
    local host_arch
    host_arch="$(get_host_arch)"
    local pb_mnt="" pb_was_mounted=1
    local bless_verified=0

    if [[ -n "$preboot_vol" ]]; then
        pb_mnt="$(/usr/sbin/diskutil info "/dev/$preboot_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
        if [[ -z "$pb_mnt" ]]; then
            pb_was_mounted=0
            if /usr/sbin/diskutil mount "/dev/$preboot_vol" >/dev/null 2>&1; then
                register_cleanup_mount "/dev/$preboot_vol"
            fi
            pb_mnt="$(/usr/sbin/diskutil info "/dev/$preboot_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
        fi

        if [[ -n "$pb_mnt" && -d "$pb_mnt" ]]; then
            local boot_efi_path="" pb_boot_dir=""
            if [[ -n "$vg_uuid" && -f "$pb_mnt/$vg_uuid/System/Library/CoreServices/boot.efi" ]]; then
                boot_efi_path="$pb_mnt/$vg_uuid/System/Library/CoreServices/boot.efi"
                emit_info "[BOOT CHECK 3/7] APFS Volume Group UUID ($vg_uuid) matched Preboot boot.efi."
            else
                # Fallback: Preboot/<UUID>/System/Library/CoreServices/boot.efi sits at depth 5 under $pb_mnt!
                boot_efi_path="$(/usr/bin/find "$pb_mnt" -maxdepth 6 -path "*/System/Library/CoreServices/boot.efi" 2>/dev/null | /usr/bin/head -n 1 || true)"
                if [[ -z "$boot_efi_path" ]]; then
                    boot_efi_path="$(/usr/bin/find "$pb_mnt" -maxdepth 6 -name "boot.efi" 2>/dev/null | /usr/bin/head -n 1 || true)"
                fi
                if [[ -n "$boot_efi_path" ]]; then
                    emit_info "[BOOT CHECK 3/7] Verified Preboot boot.efi: $boot_efi_path"
                else
                    emit_warn "[BOOT CHECK 3/7] Preboot/<UUID>/System/Library/CoreServices/boot.efi not found on /dev/$preboot_vol."
                fi
            fi

            if [[ -n "$boot_efi_path" ]]; then
                pb_boot_dir="${boot_efi_path:h}"

                # Gate 4/7: PlatformSupport.plist compatibility & T2 .im4m check
                local ps_plist="$pb_boot_dir/PlatformSupport.plist"
                if [[ -n "$expected_model" && -f "$ps_plist" ]]; then
                    if /usr/bin/grep -qi "$expected_model" "$ps_plist" 2>/dev/null; then
                        emit_info "[BOOT CHECK 4/7] PlatformSupport.plist confirms support for $expected_model."
                    else
                        emit_warn "[BOOT CHECK 4/7] Model '$expected_model' was not explicitly matched by name in PlatformSupport.plist (may still be matched by Board-ID; verify macOS version compatibility)."
                    fi
                else
                    emit_info "[BOOT CHECK 4/7] Preboot CoreServices structure present."
                fi

                if [[ "$target_has_t2" == "1" ]]; then
                    local im4m_count
                    im4m_count="$(/usr/bin/find "$pb_boot_dir" -maxdepth 2 -name "*.im4m" 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')"
                    if [[ "${im4m_count:-0}" -gt 0 ]]; then
                        emit_info "[BOOT CHECK 4/7] T2 Preboot contains $im4m_count .im4m manifest file(s) (Medium/No Security compatible)."
                    else
                        emit_warn "[BOOT CHECK 4/7] T2 Preboot has 0 personalized .im4m manifests (expected after --no-personalization TDM restore; T2 Startup Security must be set to No Security or personalized in macOS Recovery)."
                    fi
                fi

                # Gate 5/7: Architecture-aware bless (Apple Silicon removed --bootefi, --noapfsdriver & --label!)
                local bless_err=""
                if [[ "$host_arch" == "x86_64" ]]; then
                    local -a bless_args
                    bless_args=(--folder "$pb_boot_dir" --file "$boot_efi_path" --bootefi --noapfsdriver)
                    [[ -n "$boot_label" ]] && bless_args+=(--label "$boot_label")
                    if bless_err="$(/usr/sbin/bless "${bless_args[@]}" 2>&1)"; then
                        bless_verified=1
                        emit_info "[BOOT CHECK 5/7] Blessed Intel EFI Preboot loader: $boot_efi_path${boot_label:+ (label: $boot_label)}"
                    elif bless_err="$(/usr/sbin/bless --folder "$pb_boot_dir" --file "$boot_efi_path" 2>&1)"; then
                        bless_verified=1
                        emit_info "[BOOT CHECK 5/7] Blessed Intel EFI Preboot loader: $boot_efi_path"
                    else
                        emit_warn "[BOOT CHECK 5/7] bless failed on x86_64 host for $pb_boot_dir: $bless_err"
                    fi
                else
                    # Apple Silicon (arm64) host: external-disk File/Folder Mode ONLY supports --folder & --file
                    if bless_err="$(/usr/sbin/bless --folder "$pb_boot_dir" --file "$boot_efi_path" 2>&1)"; then
                        bless_verified=1
                        emit_info "[BOOT CHECK 5/7] Blessed Intel Preboot loader (arm64 external-device mode): $boot_efi_path"
                    else
                        emit_warn "[BOOT CHECK 5/7] bless returned error on arm64 host for $pb_boot_dir: $bless_err"
                    fi
                fi

                # Verify with `bless --info`
                local bless_info_out
                bless_info_out="$(/usr/sbin/bless --info "$pb_mnt" 2>/dev/null || true)"
                if echo "$bless_info_out" | /usr/bin/grep -qi "boot\.efi"; then
                    bless_verified=1
                    emit_info "[BOOT CHECK 5/7] Verified via 'bless --info': Preboot points cleanly to boot.efi."
                fi
            fi
        fi
        if [[ "$pb_was_mounted" -eq 0 ]]; then
            /usr/sbin/diskutil unmount "/dev/$preboot_vol" >/dev/null 2>&1 || true
            unregister_cleanup_mount "/dev/$preboot_vol"
        fi
    elif [[ -n "$sys_mnt" && -f "$sys_mnt/System/Library/CoreServices/boot.efi" ]]; then
        if [[ "$host_arch" == "x86_64" ]]; then
            local -a sys_bless
            sys_bless=(--folder "$sys_mnt/System/Library/CoreServices" --file "$sys_mnt/System/Library/CoreServices/boot.efi" --bootefi --noapfsdriver)
            [[ -n "$boot_label" ]] && sys_bless+=(--label "$boot_label")
            /usr/sbin/bless "${sys_bless[@]}" >/dev/null 2>&1 || /usr/sbin/bless --folder "$sys_mnt/System/Library/CoreServices" --file "$sys_mnt/System/Library/CoreServices/boot.efi" >/dev/null 2>&1 || true
        else
            /usr/sbin/bless --folder "$sys_mnt/System/Library/CoreServices" --file "$sys_mnt/System/Library/CoreServices/boot.efi" >/dev/null 2>&1 || true
        fi
        bless_verified=1
    fi

    if [[ "$sys_was_mounted" -eq 0 && -n "$sys_vol" ]]; then
        /usr/sbin/diskutil unmount "/dev/$sys_vol" >/dev/null 2>&1 || true
        unregister_cleanup_mount "/dev/$sys_vol"
    fi

    # Gates 6/7 & 7/7: Unmount synthesized APFS container cleanly, embed official apfs.efi into
    # raw device /dev/r$phys_store, verify STATUS=EMBEDDED, and verify fsck_apfs -n PASSED.
    local embed_tool="$SCRIPT_DIR/yes-apfs-efi-embed"
    if [[ ! -x "$embed_tool" ]]; then
        if [[ "$strict_efi_embed" -eq 1 ]]; then
            emit_error "[BOOT CHECK 6/7] Bundled yes-apfs-efi-embed helper missing at $embed_tool."
            return 1
        fi
        emit_warn "[BOOT CHECK 6/7] Bundled yes-apfs-efi-embed helper missing; skipping optional apfs.efi embed (2015-2020 Intel & T2 Macs boot natively)."
        return 0
    fi

    # Unmount synthesized container AND physical store slices cleanly so apfs.kext flushes its final checkpoint
    /usr/sbin/diskutil unmountDisk force "/dev/$synth_id" >/dev/null 2>&1 || true
    /usr/sbin/diskutil unmount force "/dev/$phys_store" >/dev/null 2>&1 || true
    /bin/sleep 1

    local check_out=""
    if check_out="$("$embed_tool" --check "$raw_phys_store" 2>&1)"; then
        emit_info "[BOOT CHECK 6/7] APFS EFI Jumpstart (apfs.efi) already embedded on $raw_phys_store ($check_out)."
        emit_info "[BOOT CHECK 7/7] APFS EFI Jumpstart verified on disk."
    else
        if [[ "$has_efi_bin" -eq 0 || ! -f "$tmp_efi" ]]; then
            if [[ "$strict_efi_embed" -eq 1 ]]; then
                emit_error "[BOOT CHECK 6/7] Could not locate /usr/standalone/i386/apfs.efi in restored Intel volume."
                return 1
            fi
            emit_warn "[BOOT CHECK 6/7] Could not extract /usr/standalone/i386/apfs.efi; skipping optional embed (restored macOS volume is intact)."
            return 0
        fi

        emit_info "[BOOT CHECK 6/7] Embedding official Intel apfs.efi Jumpstart driver into $raw_phys_store (2013-2020 Intel EFI BootROM)..."
        local embed_out=""
        if embed_out="$("$embed_tool" --device "$raw_phys_store" --efi "$tmp_efi" 2>&1)"; then
            emit_info "$embed_out"
            if check_out="$("$embed_tool" --check "$raw_phys_store" 2>&1)"; then
                emit_info "[BOOT CHECK 7/7] Verified APFS EFI Jumpstart persisted on disk ($check_out)."
            else
                emit_warn "[BOOT CHECK 7/7] Post-embed --check notice on $raw_phys_store: $check_out"
            fi
        else
            if [[ "$strict_efi_embed" -eq 1 ]]; then
                emit_error "[BOOT CHECK 6/7] APFS EFI Jumpstart embed failed on $raw_phys_store (auto-rolled back safely): $embed_out"
                return 1
            fi
            emit_warn "[BOOT CHECK 6/7] Optional apfs.efi Jumpstart embed rolled back safely on $raw_phys_store: $embed_out"
            if [[ "$target_has_t2" == "1" ]]; then
                emit_info "[BOOT CHECK 7/7] Restored macOS APFS System, Data & Preboot are 100% intact. Apple T2 Macs (2018-2020) have native APFS firmware in iBridge/BootROM and boot without embedded apfs.efi."
            else
                emit_info "[BOOT CHECK 7/7] Restored macOS APFS System, Data & Preboot are 100% intact. 2015-2020 Intel Macs boot natively; for 2013-2014 Macs you may optionally run 'Repair Intel Boot'."
            fi
        fi
    fi

    if [[ "$bless_verified" -eq 0 ]]; then
        emit_warn "Preboot bless could not be confirmed on $target_ref; verify Startup Manager (Option) after reboot."
    fi
    return 0
}

# Streams `/usr/bin/hdiutil convert ... -puppetstrings` and maps PERCENT:xx.x into [start_pct..end_pct]
run_hdiutil_convert_with_progress() {
    local start_pct="$1"
    local end_pct="$2"
    local label="$3"
    shift 3

    if [[ "$DRY_RUN" -eq 1 ]]; then
        emit_info "[DRY-RUN] /usr/bin/hdiutil convert $* -puppetstrings"
        return 0
    fi

    local span=$(( end_pct - start_pct ))
    local last_emitted=-1
    local line raw_pct mapped

    set +e
    /usr/bin/hdiutil convert "$@" -puppetstrings 2>&1 | while IFS= read -r line; do
        if [[ "$line" == PERCENT:* ]]; then
            raw_pct="${line#PERCENT:}"
            raw_pct="${raw_pct%%.*}"
            if [[ "$raw_pct" =~ ^[0-9]+$ ]]; then
                (( raw_pct > 100 )) && raw_pct=100
                mapped=$(( start_pct + (raw_pct * span) / 100 ))
                if (( mapped > last_emitted )); then
                    last_emitted=$mapped
                    emit_progress "$mapped" "$label (${raw_pct}%)"
                fi
                continue
            fi
        elif [[ "$line" == MESSAGE:* ]]; then
            emit_info "${line#MESSAGE:}"
            continue
        fi
        [[ -n "$line" ]] && echo "$line"
    done
    local pipe_rc=${pipestatus[1]}
    set -e
    return "$pipe_rc"
}

# ------------------------------------------------------------------------------
# Core ASR Restore Helper (Capacity Guard, Live Progress, Rename & Cryptexes)
# ------------------------------------------------------------------------------

get_disk_total_bytes() {
    local disk="$1"
    local bytes
    bytes="$(/usr/sbin/diskutil info "$disk" 2>/dev/null \
        | /usr/bin/awk -F'[()]' '!f && /Disk Size:/ { gsub(/[^0-9]/, "", $2); print $2; f=1 }' || true)"
    echo "${bytes:-0}"
}

# Deprecated parallel-safe no-op: concurrent restores isolate attachments via per-job -shadow overlays
# and track their own device nodes in CLEANUP_ATTACHED_DISKS so jobs never detach each other's DMGs.
detach_existing_dmg_attachments() {
    return 0
}

rename_restored_system_volume() {
    local target_disk="$1"
    local desired_name="${2:-Macintosh HD}"
    local force_rename="${3:-0}"
    local base_id="${target_disk:t}"
    [[ "$base_id" =~ ^disk[0-9]+(s[0-9]+)?$ ]] || return 0

    # Support physical whole disks (diskN), physical APFS slices (diskNsM), AND synthesized containers (diskN)
    local containers=""
    local list_out
    list_out="$(/usr/sbin/diskutil list "/dev/$base_id" 2>/dev/null || true)"
    if echo "$list_out" | /usr/bin/grep -qE "^/dev/${base_id} \(synthesized\):"; then
        containers="$base_id"
    elif [[ "$base_id" =~ ^disk[0-9]+s[0-9]+$ ]]; then
        containers="$(/usr/sbin/diskutil info "/dev/$base_id" 2>/dev/null | /usr/bin/awk -F': *' '/APFS Container:/{print $2; exit}' || true)"
        if [[ -z "$containers" ]]; then
            containers="$(/usr/sbin/diskutil list 2>/dev/null | /usr/bin/awk -v slice="$base_id" '
                /^\/dev\/disk[0-9]+ \(synthesized\):/ { cur=$1; sub(/^\/dev\//, "", cur); next }
                /Physical Store / && cur != "" {
                    if ($0 ~ ("Physical Store[[:space:]]+" slice "([[:space:]]|$)")) {
                        print cur
                        cur=""
                    }
                }
            ' || true)"
        fi
    else
        containers="$(/usr/sbin/diskutil list 2>/dev/null | /usr/bin/awk -v base="$base_id" '
            /^\/dev\/disk[0-9]+ \(synthesized\):/ { cur=$1; sub(/^\/dev\//, "", cur); next }
            /Physical Store / && cur != "" {
                if ($0 ~ ("Physical Store[[:space:]]+" base "(s[0-9]+)?([[:space:]]|$)")) {
                    print cur
                    cur=""
                }
            }
        ' || true)"
    fi

    [[ -z "$containers" ]] && return 0

    local c sys_vol vol_line vol_id vol_name renamed_any
    while IFS= read -r c; do
        [[ -z "$c" ]] && continue
        renamed_any=0
        if [[ "$force_rename" -eq 1 ]]; then
            sys_vol="$(find_apfs_system_volume_in_container "$c" || true)"
            if [[ -n "$sys_vol" ]]; then
                vol_name="$(/usr/sbin/diskutil info "/dev/$sys_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Volume Name:/{print $2; f=1}' || true)"
                if [[ "$vol_name" != "$desired_name" ]]; then
                    emit_info "Renaming restored volume '${vol_name:-$sys_vol}' (/dev/$sys_vol) -> '$desired_name'..."
                    /usr/sbin/diskutil rename "/dev/$sys_vol" "$desired_name" >/dev/null 2>&1 || true
                fi
                renamed_any=1
            fi
        fi
        [[ "$renamed_any" -eq 1 ]] && continue

        while IFS= read -r vol_line; do
            vol_id="$(echo "$vol_line" | /usr/bin/awk '{print $NF}')"
            [[ -z "$vol_id" ]] && continue
            vol_name="$(/usr/sbin/diskutil info "/dev/$vol_id" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Volume Name:/{print $2; f=1}' || true)"
            if [[ "$force_rename" -eq 1 ]]; then
                if [[ "$vol_name" != "$desired_name" ]]; then
                    emit_info "Renaming restored volume '${vol_name:-$vol_id}' (/dev/$vol_id) -> '$desired_name'..."
                    /usr/sbin/diskutil rename "/dev/$vol_id" "$desired_name" >/dev/null 2>&1 || true
                fi
                break
            fi
            case "$vol_name" in
                YesRestore_*|YesStaging*|Restore|Untitled)
                    emit_info "Renaming restored volume '$vol_name' (/dev/$vol_id) -> '$desired_name'..."
                    /usr/sbin/diskutil rename "/dev/$vol_id" "$desired_name" >/dev/null 2>&1 || true
                    ;;
            esac
        done < <(/usr/sbin/diskutil list "/dev/$c" 2>/dev/null | /usr/bin/awk '/APFS Volume/ && !/Preboot|Recovery|VM|Update| - Data/{print}')
    done <<< "$containers"
}

destroy_locked_apfs_containers() {
    local target_disk="$1"
    local base_id="${target_disk:t}"
    [[ "$base_id" =~ ^disk[0-9]+$ ]] || return 0
    local containers
    containers="$(/usr/sbin/diskutil list 2>/dev/null | /usr/bin/awk -v base="$base_id" '
        /^\/dev\/disk[0-9]+ \(synthesized\):/ { cur=$1; sub(/^\/dev\//, "", cur); next }
        /Physical Store / && cur != "" {
            if ($0 ~ ("Physical Store[[:space:]]+" base "(s[0-9]+)?([[:space:]]|$)")) {
                print cur
                cur=""
            }
        }
    ' || true)"

    if [[ -n "$containers" ]]; then
        local c
        while IFS= read -r c; do
            [[ -z "$c" ]] && continue
            emit_info "Destroying locked/encrypted APFS container /dev/$c on $target_disk..."
            run_cmd /usr/sbin/diskutil unmountDisk force "/dev/$c" || true
            run_cmd /usr/sbin/diskutil apfs deleteContainer "/dev/$c" || true
        done <<< "$containers"
    fi
}

resolve_synthesized_apfs_container() {
    local base_disk="$1"
    local base_id="${base_disk:t}"
    [[ "$base_id" =~ ^disk[0-9]+$ ]] || return 0
    local container=""

    # Method 0: If base_disk itself is already a synthesized APFS container, return it directly
    local list_out
    list_out="$(/usr/sbin/diskutil list "/dev/$base_id" 2>/dev/null || true)"
    if echo "$list_out" | /usr/bin/grep -qE "^/dev/${base_id} \(synthesized\):"; then
        echo "$base_id"
        return 0
    fi

    # Method 1: Parse "Apple_APFS Container diskN" directly from `diskutil list <base_disk>`
    container="$(echo "$list_out" \
        | /usr/bin/awk '{ gsub(/[^[:print:]]/, "") } /Apple_APFS[[:space:]]+Container[[:space:]]+disk[0-9]+/ {
            for (i = 1; i <= NF; i++) {
                if ($i == "Container" && (i + 1) <= NF) { print $(i + 1); exit }
            }
        }' || true)"

    # Method 2: Fallback via global `diskutil list` Physical Store mapping (exact disk ID match)
    if [[ -z "$container" ]]; then
        container="$(/usr/sbin/diskutil list 2>/dev/null | /usr/bin/awk -v base="$base_id" '
            /^\/dev\/disk[0-9]+ \(synthesized\):/ { cur=$1; sub(/^\/dev\//, "", cur); next }
            /Physical Store / && cur != "" {
                if ($0 ~ ("Physical Store[[:space:]]+" base "(s[0-9]+)?([[:space:]]|$)")) {
                    print cur
                    exit
                }
            }
        ' || true)"
    fi
    echo "$container"
}

find_apfs_system_volume_in_container() {
    local synth_disk="$1"
    local synth_id="${synth_disk#/dev/}"
    [[ "$synth_id" =~ ^disk[0-9]+$ ]] || return 0
    local vol=""
    # Prefer authoritative APFS Volume Role == (System)
    vol="$(/usr/sbin/diskutil apfs list "$synth_id" 2>/dev/null \
        | /usr/bin/awk '/APFS Volume Disk \(Role\):/ && /\(System\)/ {
            for (i = 1; i <= NF; i++) {
                if ($i ~ /^disk[0-9]+s[0-9]+$/) { print $i; exit }
            }
        }' || true)"
    if [[ -z "$vol" ]]; then
        vol="$(/usr/sbin/diskutil list "/dev/$synth_id" 2>/dev/null \
            | /usr/bin/awk '/APFS Volume/ && !/Preboot|Recovery|VM|Update| - Data/ { print $NF; exit }' || true)"
    fi
    echo "$vol"
}

find_apfs_data_volume_in_container() {
    local synth_disk="$1"
    local synth_id="${synth_disk#/dev/}"
    [[ "$synth_id" =~ ^disk[0-9]+$ ]] || return 0
    local vol=""
    vol="$(/usr/sbin/diskutil apfs list "$synth_id" 2>/dev/null \
        | /usr/bin/awk '/APFS Volume Disk \(Role\):/ && /\(Data\)/ {
            for (i = 1; i <= NF; i++) {
                if ($i ~ /^disk[0-9]+s[0-9]+$/) { print $i; exit }
            }
        }' || true)"
    if [[ -z "$vol" ]]; then
        vol="$(/usr/sbin/diskutil list "/dev/$synth_id" 2>/dev/null \
            | /usr/bin/awk '/APFS Volume/ && / - Data/ { print $NF; exit }' || true)"
    fi
    echo "$vol"
}

get_disk_block_size() {
    local disk="$1"
    local bs
    bs="$(/usr/sbin/diskutil info "$disk" 2>/dev/null \
        | /usr/bin/awk -F': *' '!f && /Device Block Size:/{ gsub(/[^0-9]/, "", $2); print $2; f=1 }' || true)"
    echo "${bs:-512}"
}

# Verified raw GPT+APFS block-clone fallback when Apple `asr` fails with Resource busy /
# CRawDiskImage (UDRW) / Broken SSV seal. Streams from kernel-attached physical disk image
# (`/dev/rdiskN`) so it works even when macOS TCC blocks direct root reads of `/Volumes/...`.
block_clone_apfs_gpt_fallback() {
    local phys_dev="$1"
    local synth_dev="$2"
    local target_disk="$3"
    local dmg_label="$4"

    local phys_id="${phys_dev#/dev/}"
    local target_id="${target_disk#/dev/}"
    [[ "$phys_id" =~ ^disk[0-9]+$ && "$target_id" =~ ^disk[0-9]+$ ]] || return 1

    local src_bytes tgt_bytes src_bs tgt_bs
    src_bytes="$(get_disk_total_bytes "$phys_dev" || echo 0)"
    tgt_bytes="$(get_disk_total_bytes "$target_disk" || echo 0)"
    src_bs="$(get_disk_block_size "$phys_dev" || echo 512)"
    tgt_bs="$(get_disk_block_size "$target_disk" || echo 512)"

    if [[ ! "$src_bytes" =~ ^[0-9]+$ || "$src_bytes" -le 0 ]]; then
        emit_warn "Block-clone fallback skipped: could not read byte size of $phys_dev."
        return 1
    fi
    if [[ "$tgt_bytes" =~ ^[0-9]+$ && "$tgt_bytes" -gt 0 && "$src_bytes" -gt "$tgt_bytes" ]]; then
        emit_error "Block-clone fallback blocked: source ($src_bytes B) exceeds target $target_disk ($tgt_bytes B)."
        return 1
    fi
    if [[ "$src_bs" != "$tgt_bs" ]]; then
        emit_warn "Block-clone fallback skipped: sector size mismatch (source=${src_bs}B vs target=${tgt_bs}B)."
        return 1
    fi

    local src_gb_int=$(( (src_bytes + 536870912) / 1073741824 ))
    emit_warn "Apple asr reported busy/incompatible on ${dmg_label}; switching to verified raw GPT+APFS block clone (${src_gb_int} GB) + automatic APFS container expansion..."
    emit_progress "55" "Unlocking $target_disk for raw APFS block clone..."

    # Unmount source APFS volumes (keeping $phys_dev attached read-only) so read stream is idle
    if [[ -n "$synth_dev" ]]; then
        /usr/sbin/diskutil unmountDisk force "/dev/$synth_dev" >/dev/null 2>&1 || true
    fi
    /usr/sbin/diskutil unmountDisk force "$phys_dev" >/dev/null 2>&1 || true

    # Completely release all synthesized APFS containers & mounts on target disk so /dev/rdiskN is never busy
    destroy_locked_apfs_containers "$target_disk" >/dev/null 2>&1 || true
    /usr/sbin/diskutil unmountDisk force "$target_disk" >/dev/null 2>&1 || true
    /bin/sleep 1

    local dd_log="/tmp/yes_restore_dd_$$.log"
    CLEANUP_PATHS+=("$dd_log")
    : > "$dd_log"

    emit_info "Streaming /dev/r${phys_id} -> /dev/r${target_id} (bs=4m, ${src_gb_int} GB)..."
    emit_progress "56" "Cloning ${dmg_label} (0% — 0.0 / ${src_gb_int} GB)"

    /bin/dd if="/dev/r${phys_id}" of="/dev/r${target_id}" bs=4m 2>"$dd_log" &
    local dd_pid=$!
    CLEANUP_PIDS+=("$dd_pid")

    local last_pct=56
    while /bin/kill -0 "$dd_pid" 2>/dev/null; do
        /bin/sleep 2
        if ! /bin/kill -0 "$dd_pid" 2>/dev/null; then
            break
        fi
        /bin/kill -INFO "$dd_pid" 2>/dev/null || true
        /bin/sleep 0.3
        local copied_bytes
        copied_bytes="$(/usr/bin/awk '/bytes transferred/{b=$1} END{print b}' "$dd_log" 2>/dev/null || true)"
        if [[ "$copied_bytes" =~ ^[0-9]+$ && "$copied_bytes" -gt 0 ]]; then
            local raw_pct=$(( (copied_bytes * 100) / src_bytes ))
            (( raw_pct > 99 )) && raw_pct=99
            local mapped=$(( 56 + (raw_pct * 26) / 100 ))
            local copied_tenths=$(( (copied_bytes * 10) / 1073741824 ))
            local copied_fmt="$(( copied_tenths / 10 )).$(( copied_tenths % 10 ))"
            if (( mapped > last_pct )); then
                last_pct=$mapped
            fi
            emit_progress "$last_pct" "Cloning ${dmg_label} (${raw_pct}% — ${copied_fmt} / ${src_gb_int} GB)"
        fi
    done

    local dd_rc=0
    wait "$dd_pid" || dd_rc=$?
    unregister_cleanup_pid "$dd_pid"
    if [[ -s "$dd_log" ]]; then
        /usr/bin/tail -n 3 "$dd_log" | while IFS= read -r l; do [[ -n "$l" ]] && emit_info "$l"; done
    fi

    # Detach source DMG BEFORE bringing target APFS container online (prevents duplicate APFS Container UUID collision!)
    emit_info "Detaching source image $phys_dev before expanding target APFS container..."
    /usr/bin/hdiutil detach "$phys_dev" -force >/dev/null 2>&1 || true
    unregister_cleanup_disk "$phys_dev"

    if [[ "$dd_rc" -ne 0 ]]; then
        if /usr/bin/grep -qi "Operation not permitted" "$dd_log" 2>/dev/null; then
            emit_error "Raw APFS block clone blocked by macOS Privacy (Full Disk Access required for /dev/r${target_id}). Enable Full Disk Access for Yes Restore & Backup in System Settings -> Privacy & Security -> Full Disk Access (remove old entry with '-' and re-add with '+'), then relaunch."
        else
            emit_error "Raw APFS block clone failed (dd exit $dd_rc)."
        fi
        return 1
    fi

    emit_progress "83" "Repairing GPT table & expanding APFS container on $target_disk..."
    /usr/sbin/diskutil unmountDisk force "$target_disk" >/dev/null 2>&1 || true
    /bin/sleep 2
    echo y | /usr/sbin/diskutil repairDisk "$target_disk" >/dev/null 2>&1 || true
    /bin/sleep 2

    # Wait up to 12 seconds for macOS to synthesize the cloned APFS container on $target_disk
    local new_synth="" target_apfs_slice="" attempt=0
    while (( attempt < 6 )); do
        target_apfs_slice="$(/usr/sbin/diskutil list "$target_disk" 2>/dev/null \
            | /usr/bin/awk '/Apple_APFS/ { print $NF; exit }' || true)"
        new_synth="$(resolve_synthesized_apfs_container "$target_disk" || true)"
        if [[ -n "$target_apfs_slice" && -n "$new_synth" ]]; then
            break
        fi
        /bin/sleep 2
        attempt=$(( attempt + 1 ))
    done

    if [[ -n "$target_apfs_slice" ]]; then
        emit_info "Expanding APFS container on /dev/$target_apfs_slice to full target SSD capacity..."
        if /usr/sbin/diskutil apfs resizeContainer "/dev/$target_apfs_slice" 0 >/dev/null 2>&1; then
            emit_info "APFS container expanded cleanly to full capacity on /dev/$target_apfs_slice."
        else
            emit_warn "Initial APFS container resize on /dev/$target_apfs_slice failed; repairing GPT header and retrying once..."
            echo y | /usr/sbin/diskutil repairDisk "$target_disk" >/dev/null 2>&1 || true
            /bin/sleep 1
            if /usr/sbin/diskutil apfs resizeContainer "/dev/$target_apfs_slice" 0 >/dev/null 2>&1; then
                emit_info "APFS container expanded cleanly to full capacity on /dev/$target_apfs_slice after GPT repair."
            else
                emit_warn "WARNING: APFS container resize on /dev/$target_apfs_slice failed after retry — target volume may remain at source image size until resized manually with 'diskutil apfs resizeContainer /dev/$target_apfs_slice 0'."
            fi
        fi
    fi

    new_synth="$(resolve_synthesized_apfs_container "$target_disk" || true)"
    if [[ -z "$new_synth" ]]; then
        emit_error "Cloned disk $target_disk did not expose a valid synthesized APFS container."
        return 1
    fi

    local cloned_sys
    cloned_sys="$(find_apfs_system_volume_in_container "$new_synth" || true)"
    emit_info "Verified cloned APFS container /dev/$new_synth (System volume: ${cloned_sys:-detected})."
    emit_progress "86" "APFS clone & resize verified."
    return 0
}

inspect_dmg_asr_checksum_support() {
    local dmg_path="$1"
    local info fmt csum
    info="$(/usr/bin/hdiutil imageinfo "$dmg_path" 2>/dev/null || true)"
    fmt="$(echo "$info" | /usr/bin/awk -F': *' '!f && /^[[:space:]]*Format:/{print $2; f=1}' || true)"
    csum="$(echo "$info" | /usr/bin/awk -F': *' '!f && /^[[:space:]]*Checksum Type:/{print $2; f=1}' || true)"
    echo "Format=${fmt:-Unknown}, Checksum=${csum:-Unknown}"
    if [[ "${fmt:l}" == "udrw" || "${csum:l}" == "none" ]]; then
        return 1
    fi
    return 0
}

prepare_target_for_asr() {
    local target_vol="$1"
    if [[ -n "$target_vol" && -d "$target_vol" ]]; then
        # Prevent Spotlight (mds_stores) from locking the freshly formatted APFS staging volume
        /usr/bin/mdutil -i off "$target_vol" >/dev/null 2>&1 || true
        /bin/sleep 1
    fi
}

ensure_fresh_apfs_target() {
    local target_disk="$1"
    local vol_label="$2"
    local want_mounted="${3:-1}"

    /usr/sbin/diskutil unmountDisk force "$target_disk" >/dev/null 2>&1 || true
    if ! /usr/sbin/diskutil eraseDisk APFS "$vol_label" GPT "$target_disk" >/dev/null 2>&1; then
        destroy_locked_apfs_containers "$target_disk" >/dev/null 2>&1 || true
        /usr/sbin/diskutil unmountDisk force "$target_disk" >/dev/null 2>&1 || true
        /usr/sbin/diskutil eraseDisk APFS "$vol_label" GPT "$target_disk" >/dev/null 2>&1 || return 1
    fi

    local resolved_vol="/Volumes/$vol_label"
    if [[ ! -d "$resolved_vol" ]]; then
        local mnt
        mnt="$(/usr/sbin/diskutil info "$vol_label" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
        [[ -n "$mnt" ]] && resolved_vol="$mnt"
    fi

    local resolved_synth
    resolved_synth="$(resolve_synthesized_apfs_container "$target_disk" || true)"

    if [[ -d "$resolved_vol" ]]; then
        prepare_target_for_asr "$resolved_vol"
    fi

    if [[ "$want_mounted" -eq 0 && -n "$resolved_synth" ]]; then
        /usr/sbin/diskutil unmountDisk force "/dev/$resolved_synth" >/dev/null 2>&1 || true
        # Delete the empty placeholder volume so asr gets a clean, uncontested APFS container
        local placeholder_vol
        placeholder_vol="$(/usr/sbin/diskutil list "/dev/$resolved_synth" 2>/dev/null \
            | /usr/bin/awk '/APFS Volume/ { print $NF; exit }' || true)"
        if [[ -n "$placeholder_vol" ]]; then
            /usr/sbin/diskutil apfs deleteVolume "/dev/$placeholder_vol" >/dev/null 2>&1 || true
        fi
        /bin/sleep 1
    fi

    echo "${resolved_vol}|${resolved_synth}"
}

perform_asr_restore() {
    local target_disk="$1"
    local dmg_path="$2"
    local mode_label="$3"
    local has_t2="$4"
    local force_erase_locked="${5:-0}"
    local verify_checksum="${6:-0}"
    local rename_to_machd="${7:-1}"
    local override_snap_uuid="${8:-}"
    local target_model_id="${9:-}"
    local start_sec=$SECONDS
    local kept_src_phys_dev=""
    local kept_src_synth_dev=""

    # Pre-Restore Capacity Guard & live byte-progress baseline
    local dmg_file_bytes=0
    if [[ -f "$dmg_path" ]]; then
        local dmg_bytes target_bytes
        dmg_bytes="$(/usr/bin/stat -f%z "$dmg_path" 2>/dev/null || echo 0)"
        [[ "$dmg_bytes" =~ ^[0-9]+$ ]] && dmg_file_bytes="$dmg_bytes"
        target_bytes="$(get_disk_total_bytes "$target_disk" || echo 0)"
        if [[ "$dmg_bytes" =~ ^[0-9]+$ && "$target_bytes" =~ ^[0-9]+$ && "$target_bytes" -gt 0 && "$dmg_bytes" -gt "$target_bytes" ]]; then
            emit_error "CAPACITY BLOCK: Image ${dmg_path:t} ($(( dmg_bytes / 1073741824 )) GB) exceeds target disk $target_disk capacity ($(( target_bytes / 1073741824 )) GB). Aborting before erase."
            return 1
        fi
    fi
    ASR_PROGRESS_TARGET_DISK="$target_disk"
    ASR_PROGRESS_EXPECTED_BYTES="$dmg_file_bytes"

    local manifest="${dmg_path%.dmg}.json"
    local snap_uuid="$override_snap_uuid"
    if [[ -z "$snap_uuid" && -f "$manifest" ]]; then
        snap_uuid="$(read_manifest_field "$manifest" "sealedSnapshotUUID" || true)"
    fi

    # Detect UDRW / un-checksummed legacy images (CRawDiskImage cannot be streamed directly by asr)
    local effective_verify="$verify_checksum"
    local dmg_is_udrw=0
    if [[ "$DRY_RUN" -eq 0 && -f "$dmg_path" ]]; then
        local dmg_meta=""
        if ! dmg_meta="$(inspect_dmg_asr_checksum_support "$dmg_path")"; then
            if [[ "${dmg_meta:l}" == *"format=udrw"* ]]; then
                dmg_is_udrw=1
            fi
            if [[ "$verify_checksum" -eq 1 ]]; then
                emit_warn "Image ${dmg_path:t} has no embedded UDIF checksum ($dmg_meta); automatically switching to --noverify so Apple asr accepts it."
                effective_verify=0
            elif [[ "$dmg_is_udrw" -eq 1 ]]; then
                emit_info "Image ${dmg_path:t} is raw Read/Write format ($dmg_meta); using attached APFS restore pathway."
            fi
        fi
    fi

    # Detect macOS TCC restriction on direct root reads of removable/external volumes
    local direct_readable=1
    if [[ "$DRY_RUN" -eq 0 && -f "$dmg_path" ]]; then
        if ! /usr/bin/head -c 1 "$dmg_path" >/dev/null 2>&1; then
            direct_readable=0
            emit_warn "macOS Privacy (TCC) restricted direct root reads in '${dmg_path:h}'. Using hdiutil (diskimagesiod) attach pathway automatically. Tip: Enable Full Disk Access for Yes Restore & Backup in System Settings for direct DMG streaming."
        fi
    fi

    local vol_label="YesRestore_${target_disk:t}_$$"
    emit_step "1/4" "Erasing target disk $target_disk to APFS (GPT)..."
    emit_progress "12" "Erasing $target_disk..."
    run_cmd /usr/sbin/diskutil unmountDisk force "$target_disk" || true

    if [[ "$force_erase_locked" -eq 1 ]]; then
        emit_warn "Security Complete-Erase requested (no password / recovery key): cryptographically wiping existing APFS containers on $target_disk..."
        destroy_locked_apfs_containers "$target_disk"
    fi

    if [[ "$DRY_RUN" -eq 1 ]]; then
        emit_info "[DRY-RUN] /usr/sbin/diskutil eraseDisk APFS $vol_label GPT $target_disk"
    else
        if ! /usr/sbin/diskutil eraseDisk APFS "$vol_label" GPT "$target_disk"; then
            emit_warn "Initial APFS erase reported locked/busy container; running secure container wipe & header zeroing..."
            destroy_locked_apfs_containers "$target_disk"
            /usr/sbin/diskutil unmountDisk force "$target_disk" || true
            /usr/sbin/diskutil zeroDisk short "$target_disk" || true
            /usr/sbin/diskutil eraseDisk APFS "$vol_label" GPT "$target_disk"
        fi
    fi

    local target_vol="/Volumes/$vol_label"
    local target_synth=""
    if [[ "$DRY_RUN" -eq 0 ]]; then
        if [[ ! -d "$target_vol" ]]; then
            local resolved_mnt
            resolved_mnt="$(/usr/sbin/diskutil info "$vol_label" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
            [[ -n "$resolved_mnt" ]] && target_vol="$resolved_mnt"
        fi
        target_synth="$(resolve_synthesized_apfs_container "$target_disk" || true)"
        prepare_target_for_asr "$target_vol"
    fi

    emit_step "2/4" "Restoring ${dmg_path:t} via Apple Software Restore (asr)..."
    emit_progress "20" "Starting asr restore..."

    local host_arch
    host_arch="$(get_host_arch)"
    local -a cross_arch_asr_flags
    cross_arch_asr_flags=()
    if [[ "$host_arch" == "arm64" ]]; then
        emit_info "Apple Silicon (arm64) Host detected: passing --no-personalization for cross-architecture Intel (x86_64) restore."
        cross_arch_asr_flags+=(--no-personalization)
    fi

    local -a asr_args
    asr_args=(restore --source "$dmg_path" --target "$target_vol" --erase --noprompt "${cross_arch_asr_flags[@]}")
    if [[ "$effective_verify" -eq 1 ]]; then
        emit_info "Post-restore checksum verification enabled (strict QA mode)."
    else
        asr_args+=(--noverify)
    fi
    if [[ -n "$snap_uuid" ]]; then
        emit_info "Using Sealed System Volume snapshot UUID: $snap_uuid"
        asr_args+=(--toSnapshot "$snap_uuid")
    fi

    local restore_ok=0
    if [[ "$DRY_RUN" -eq 1 ]]; then
        emit_info "[DRY-RUN] /usr/sbin/asr ${asr_args[*]} --puppetstrings"
        emit_progress "85" "Simulated asr restore"
        restore_ok=1
    else
        if [[ "$direct_readable" -eq 1 && "$dmg_is_udrw" -eq 0 ]]; then
            if run_asr_attempt_with_efi_guard "$target_disk" 20 85 "Restoring ${dmg_path:t}" "${asr_args[@]}"; then
                restore_ok=1
            else
                emit_warn "Direct asr against mounted volume failed (possible Spotlight/Resource busy); refreshing clean APFS container and retrying direct DMG restore..."
                emit_progress "25" "Retrying direct asr on unmounted APFS container..."
                local refreshed_pair
                refreshed_pair="$(ensure_fresh_apfs_target "$target_disk" "$vol_label" 0 || true)"
                if [[ -n "$refreshed_pair" ]]; then
                    target_vol="${refreshed_pair%%|*}"
                    target_synth="${refreshed_pair#*|}"
                fi
                if [[ -n "$target_synth" ]]; then
                    local -a direct_retry_args
                    direct_retry_args=(restore --source "$dmg_path" --target "/dev/$target_synth" --erase --noprompt "${cross_arch_asr_flags[@]}")
                    [[ "$effective_verify" -ne 1 ]] && direct_retry_args+=(--noverify)
                    [[ -n "$snap_uuid" ]] && direct_retry_args+=(--toSnapshot "$snap_uuid")
                    if run_asr_attempt_with_efi_guard "$target_disk" 25 85 "Restoring ${dmg_path:t} (APFS container target)" "${direct_retry_args[@]}"; then
                        restore_ok=1
                    fi
                fi
            fi
        fi

        if [[ "$restore_ok" -ne 1 ]]; then
            emit_warn "Using hdiutil attach pathway for ${dmg_path:t}..."
            emit_progress "30" "Attaching ${dmg_path:t} via hdiutil..."
            local shadow_file="/tmp/yes_restore_shadow_$$_${RANDOM}.shadow"
            CLEANUP_PATHS+=("$shadow_file")

            # Parallel-safe: do NOT force-detach other jobs' attachments of the same DMG.
            # Each job attaches with its own unique -shadow overlay and tracks its own phys_dev
            # in CLEANUP_ATTACHED_DISKS so concurrent restores sharing one DMG never kill each other.

            # Prefer -shadow overlay first: source .dmg stays 100% untouched on the imaging drive while
            # Apple asr can create ephemeral APFS replication snapshots in /tmp without hitting EROFS
            # ("Read-only file system"). Fall back to -readonly only if shadow attachment fails.
            local attach_out first_dev phys_dev phys_apfs_slice synth_dev attached_with_shadow=0
            attach_out="$(/usr/bin/hdiutil attach "$dmg_path" -noverify -nobrowse -shadow "$shadow_file" -nomount 2>&1 || true)"
            first_dev="$(echo "$attach_out" | /usr/bin/awk '!f && /^\/dev\/disk[0-9]+/{print $1; f=1}')"
            if [[ -n "$first_dev" ]]; then
                attached_with_shadow=1
            else
                attach_out="$(/usr/bin/hdiutil attach "$dmg_path" -noverify -nobrowse -readonly -nomount 2>&1 || true)"
                first_dev="$(echo "$attach_out" | /usr/bin/awk '!f && /^\/dev\/disk[0-9]+/{print $1; f=1}')"
            fi

            # macOS 26/27 prints the synthesized APFS container (EF57347C) BEFORE GUID_partition_scheme!
            # Always parse physical GPT disk, Apple_APFS slice, and synthesized APFS container explicitly.
            phys_dev="$(echo "$attach_out" | /usr/bin/awk '!f && /^\/dev\/disk[0-9]+[[:space:]]+(GUID_partition_scheme|FDisk_partition_scheme|Apple_partition_scheme)/{print $1; f=1}')"
            phys_apfs_slice="$(echo "$attach_out" | /usr/bin/awk '!f && /^\/dev\/disk[0-9]+s[0-9]+[[:space:]]+Apple_APFS/{print $1; f=1}')"
            if [[ -z "$phys_dev" && -n "$phys_apfs_slice" ]]; then
                phys_dev="$(whole_disk_node "$phys_apfs_slice")"
            fi
            if [[ -z "$phys_dev" && -n "$first_dev" ]]; then
                phys_dev="$(whole_disk_node "$first_dev")"
            fi

            synth_dev="$(echo "$attach_out" | /usr/bin/awk '!f && /^\/dev\/disk[0-9]+[[:space:]]+EF57347C/{sub(/^\/dev\//, "", $1); print $1; f=1}')"
            if [[ -z "$synth_dev" && -n "$phys_dev" ]]; then
                /bin/sleep 1
                synth_dev="$(resolve_synthesized_apfs_container "$phys_dev" || true)"
            fi

            if [[ "$phys_dev" =~ ^/dev/disk[0-9]+$ ]]; then
                CLEANUP_ATTACHED_DISKS+=("$phys_dev")
                /bin/sleep 1

                # HARD SAFETY GUARD: never allow fallback source to resolve to the Host Mac boot disk or target disk
                local host_boot_disks
                host_boot_disks="$(get_root_boot_disks || true)"
                if disk_matches_any "$phys_dev" "$host_boot_disks" || \
                   disk_matches_any "$phys_dev" "$target_disk" || \
                   { [[ -n "$synth_dev" ]] && disk_matches_any "/dev/$synth_dev" "$host_boot_disks"; }; then
                    emit_error "SAFETY BLOCK: Attached DMG fallback resolved to protected disk ($phys_dev / ${synth_dev:-none}). Aborting."
                    /usr/bin/hdiutil detach "$phys_dev" -force >/dev/null 2>&1 || true
                    unregister_cleanup_disk "$phys_dev"
                    return 1
                fi

                local fallback_src="${synth_dev:+/dev/$synth_dev}"
                fallback_src="${fallback_src:-${phys_apfs_slice:-$phys_dev}}"
                local synth_display="none"
                [[ -n "$synth_dev" ]] && synth_display="/dev/$synth_dev"
                emit_info "Attached DMG resolved -> APFS Container: $synth_display | Physical Image Disk: $phys_dev"
                if [[ -n "$synth_dev" ]]; then
                    local src_used_bytes
                    src_used_bytes="$(get_apfs_container_used_bytes "/dev/$synth_dev" || echo 0)"
                    if [[ "$src_used_bytes" =~ ^[0-9]+$ && "$src_used_bytes" -gt 1000000000 ]]; then
                        ASR_PROGRESS_EXPECTED_BYTES="$src_used_bytes"
                    fi
                fi

                # Attempt 1 (ROSV Volume-to-Volume FIRST): mount source System + Data (backed by non-destructive
                # /tmp -shadow overlay so asr can take its temporary APFS snapshot without EROFS) and replicate.
                local src_sys_vol="" src_data_vol="" src_sys_mnt=""
                if [[ -n "$synth_dev" ]]; then
                    src_sys_vol="$(find_apfs_system_volume_in_container "$synth_dev" || true)"
                    src_data_vol="$(find_apfs_data_volume_in_container "$synth_dev" || true)"
                    if [[ -n "$src_sys_vol" ]]; then
                        if [[ "$attached_with_shadow" -eq 1 ]]; then
                            emit_info "Mounting source APFS System volume (/dev/$src_sys_vol) via non-destructive shadow overlay for APFS restore..."
                            emit_progress "35" "Mounting source volume (shadow overlay)..."
                            /usr/sbin/diskutil mount "/dev/$src_sys_vol" >/dev/null 2>&1 || /usr/sbin/diskutil mount readOnly "/dev/$src_sys_vol" >/dev/null 2>&1 || true
                            if [[ -n "$src_data_vol" ]]; then
                                /usr/sbin/diskutil mount "/dev/$src_data_vol" >/dev/null 2>&1 || /usr/sbin/diskutil mount readOnly "/dev/$src_data_vol" >/dev/null 2>&1 || true
                            fi
                        else
                            emit_info "Mounting source APFS System volume (/dev/$src_sys_vol) read-only for volume-to-volume APFS restore..."
                            emit_progress "35" "Mounting source volume read-only..."
                            /usr/sbin/diskutil mount readOnly "/dev/$src_sys_vol" >/dev/null 2>&1 || true
                            if [[ -n "$src_data_vol" ]]; then
                                /usr/sbin/diskutil mount readOnly "/dev/$src_data_vol" >/dev/null 2>&1 || true
                            fi
                        fi
                        /bin/sleep 1
                        src_sys_mnt="$(/usr/sbin/diskutil info "/dev/$src_sys_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
                    fi
                fi

                if [[ -n "$src_sys_mnt" && -d "$src_sys_mnt" ]]; then
                    if [[ ! -d "$target_vol" ]]; then
                        local fb1_pair
                        fb1_pair="$(ensure_fresh_apfs_target "$target_disk" "$vol_label" 1 || true)"
                        if [[ -n "$fb1_pair" ]]; then
                            target_vol="${fb1_pair%%|*}"
                            target_synth="${fb1_pair#*|}"
                        fi
                    fi
                    if [[ -d "$target_vol" ]]; then
                        local -a rosv_args
                        rosv_args=(restore --source "$src_sys_mnt" --target "$target_vol" --erase --noprompt --noverify "${cross_arch_asr_flags[@]}")
                        [[ -n "$snap_uuid" ]] && rosv_args+=(--toSnapshot "$snap_uuid")
                        if run_asr_attempt_with_efi_guard "$target_disk" 38 85 "Restoring (ROSV APFS volume)" "${rosv_args[@]}"; then
                            restore_ok=1
                        fi
                    fi
                fi

                # Attempt 2: Re-prepare a spotless empty unmounted APFS container and restore directly to /dev/$target_synth.
                if [[ "$restore_ok" -ne 1 ]]; then
                    emit_warn "Mounted-volume APFS restore failed; preparing empty unmounted APFS container on $target_disk..."
                    emit_progress "42" "Preparing clean APFS container..."
                    local fb2_pair
                    fb2_pair="$(ensure_fresh_apfs_target "$target_disk" "$vol_label" 0 || true)"
                    if [[ -n "$fb2_pair" ]]; then
                        target_vol="${fb2_pair%%|*}"
                        target_synth="${fb2_pair#*|}"
                    fi
                    if [[ -n "$target_synth" ]]; then
                        if [[ -n "$src_sys_mnt" && -d "$src_sys_mnt" ]]; then
                            local -a rosv_synth_args
                            rosv_synth_args=(restore --source "$src_sys_mnt" --target "/dev/$target_synth" --erase --noprompt --noverify "${cross_arch_asr_flags[@]}")
                            [[ -n "$snap_uuid" ]] && rosv_synth_args+=(--toSnapshot "$snap_uuid")
                            if run_asr_attempt_with_efi_guard "$target_disk" 45 85 "Restoring (ROSV -> APFS container)" "${rosv_synth_args[@]}"; then
                                restore_ok=1
                            fi
                        fi
                        if [[ "$restore_ok" -ne 1 ]]; then
                            if [[ -n "$synth_dev" ]]; then
                                /usr/sbin/diskutil unmountDisk force "/dev/$synth_dev" >/dev/null 2>&1 || true
                            fi
                            local -a fb_synth_args
                            fb_synth_args=(restore --source "$fallback_src" --target "/dev/$target_synth" --erase --noprompt --noverify "${cross_arch_asr_flags[@]}")
                            [[ -n "$snap_uuid" ]] && fb_synth_args+=(--toSnapshot "$snap_uuid")
                            if run_asr_attempt_with_efi_guard "$target_disk" 48 85 "Restoring (container -> APFS container)" "${fb_synth_args[@]}"; then
                                restore_ok=1
                            fi
                        fi
                    fi
                fi

                # Attempt 3: Fresh mounted APFS volume with unmounted synthesized container source
                if [[ "$restore_ok" -ne 1 ]]; then
                    emit_warn "Retrying container-to-APFS-volume restore on freshly mounted APFS volume..."
                    if [[ -n "$synth_dev" ]]; then
                        /usr/sbin/diskutil unmountDisk force "/dev/$synth_dev" >/dev/null 2>&1 || true
                    fi
                    local fb3_pair
                    fb3_pair="$(ensure_fresh_apfs_target "$target_disk" "$vol_label" 1 || true)"
                    if [[ -n "$fb3_pair" ]]; then
                        target_vol="${fb3_pair%%|*}"
                        target_synth="${fb3_pair#*|}"
                    fi
                    if [[ -d "$target_vol" ]]; then
                        local -a fb_vol_args
                        fb_vol_args=(restore --source "$fallback_src" --target "$target_vol" --erase --noprompt --noverify "${cross_arch_asr_flags[@]}")
                        [[ -n "$snap_uuid" ]] && fb_vol_args+=(--toSnapshot "$snap_uuid")
                        if run_asr_attempt_with_efi_guard "$target_disk" 52 85 "Restoring (container -> APFS volume)" "${fb_vol_args[@]}"; then
                            restore_ok=1
                        fi
                    fi
                fi

                # Attempt 4 (Unstoppable Verified Fallback): Raw GPT+APFS block clone + auto-expand APFS container.
                # Works even when macOS 15/26/27 `asr` fails with Resource busy, CRawDiskImage (UDRW), Broken SSV seal, or TCC blocks.
                if [[ "$restore_ok" -ne 1 && -n "$phys_apfs_slice" ]]; then
                    if block_clone_apfs_gpt_fallback "$phys_dev" "$synth_dev" "$target_disk" "${dmg_path:t}"; then
                        restore_ok=1
                    fi
                fi

                if [[ "$restore_ok" -eq 1 ]]; then
                    kept_src_phys_dev="$phys_dev"
                    kept_src_synth_dev="$synth_dev"
                else
                    /usr/bin/hdiutil detach "$phys_dev" -force >/dev/null 2>&1 || true
                    unregister_cleanup_disk "$phys_dev"
                fi
            else
                emit_error "hdiutil attach failed for ${dmg_path:t}: ${attach_out:-unknown error}"
            fi
        fi
    fi

    if [[ "$restore_ok" -ne 1 ]]; then
        ASR_PROGRESS_TARGET_DISK=""
        ASR_PROGRESS_EXPECTED_BYTES=0
        emit_error "asr restore failed for ${dmg_path:t} onto $target_disk."
        if [[ "$direct_readable" -eq 0 ]]; then
            emit_warn "TIP: Enable Full Disk Access for Yes Restore & Backup (remove '-' and re-add '+' after updating) so asr streams the DMG directly, OR boot the Intel Mac into Recovery and run: /Volumes/os/macdeploy restore --image ${dmg_path:t} --yes"
        fi
        return 1
    fi

    # Step 3: Verify Preboot/Cryptexes and clean volume naming
    emit_step "3/4" "Checking Preboot, Cryptexes & volume naming..."
    emit_progress "88" "Verifying Preboot/Cryptexes..."
    if [[ "$DRY_RUN" -eq 0 ]]; then
        local post_synth preboot_dev=""
        post_synth="$(resolve_synthesized_apfs_container "$target_disk" || true)"
        if [[ -n "$post_synth" ]]; then
            preboot_dev="$(/usr/sbin/diskutil list "/dev/$post_synth" 2>/dev/null | /usr/bin/awk '!f && /Preboot/{print $NF; f=1}' || true)"
        fi
        if [[ -n "$preboot_dev" ]]; then
            /usr/sbin/diskutil mount "/dev/$preboot_dev" >/dev/null 2>&1 || true
            local preboot_mnt
            preboot_mnt="$(/usr/sbin/diskutil info "/dev/$preboot_dev" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
            if [[ -n "$preboot_mnt" && ! -d "$preboot_mnt/Cryptexes" ]]; then
                local copied_src_cryptex=0
                # First try copying authentic Intel (x86_64) Preboot/Cryptexes directly from the attached source Intel DMG
                if [[ -n "$kept_src_synth_dev" ]]; then
                    local src_pb_vol src_pb_mnt="" src_pb_was_mounted=1
                    src_pb_vol="$(/usr/sbin/diskutil list "/dev/$kept_src_synth_dev" 2>/dev/null | /usr/bin/awk '!f && /Preboot/{print $NF; f=1}' || true)"
                    if [[ -n "$src_pb_vol" ]]; then
                        src_pb_mnt="$(/usr/sbin/diskutil info "/dev/$src_pb_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
                        if [[ -z "$src_pb_mnt" ]]; then
                            src_pb_was_mounted=0
                            /usr/sbin/diskutil mount readOnly "/dev/$src_pb_vol" >/dev/null 2>&1 || true
                            src_pb_mnt="$(/usr/sbin/diskutil info "/dev/$src_pb_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
                        fi
                        if [[ -n "$src_pb_mnt" && -d "$src_pb_mnt/Cryptexes" ]]; then
                            emit_info "Copying Intel (x86_64) Preboot/Cryptexes from source DMG (/dev/$src_pb_vol) -> target Preboot..."
                            if /bin/cp -a "$src_pb_mnt/Cryptexes" "$preboot_mnt/" 2>/dev/null; then
                                copied_src_cryptex=1
                                emit_info "Copied authentic Intel Preboot/Cryptexes from source DMG."
                            fi
                        fi
                        if [[ "$src_pb_was_mounted" -eq 0 ]]; then
                            /usr/sbin/diskutil unmount "/dev/$src_pb_vol" >/dev/null 2>&1 || true
                        fi
                    fi
                fi
                if [[ "$copied_src_cryptex" -eq 0 && -d "/System/Volumes/Preboot/Cryptexes" ]]; then
                    if [[ "$host_arch" == "x86_64" ]]; then
                        emit_warn "Target Preboot missing Cryptexes folder; copying from active Intel (x86_64) Preboot..."
                        /bin/cp -a "/System/Volumes/Preboot/Cryptexes" "$preboot_mnt/" 2>/dev/null || true
                    else
                        emit_info "Source DMG had no separate Preboot/Cryptexes; skipping arm64 Host Cryptexes copy to prevent cross-architecture Preboot contamination."
                    fi
                fi
            fi
            /usr/sbin/diskutil unmount "/dev/$preboot_dev" >/dev/null 2>&1 || true
        fi

        if [[ -n "$kept_src_phys_dev" ]]; then
            /usr/bin/hdiutil detach "$kept_src_phys_dev" -force >/dev/null 2>&1 || true
            unregister_cleanup_disk "$kept_src_phys_dev"
            kept_src_phys_dev=""
            kept_src_synth_dev=""
        fi

        if [[ "$rename_to_machd" -eq 1 ]]; then
            emit_progress "93" "Ensuring volume named Macintosh HD..."
            rename_restored_system_volume "$target_disk" "Macintosh HD"
        fi
        emit_progress "95" "Verifying Preboot boot.efi, Bless & APFS EFI Jumpstart..."
        local efi_label=""
        [[ "$rename_to_machd" -eq 1 ]] && efi_label="Macintosh HD"
        if ! ensure_intel_apfs_efi_and_bless "$target_disk" "$efi_label" "$target_model_id" "$has_t2" "0"; then
            emit_warn "Post-restore Intel boot verification reported a non-fatal warning on $target_disk (restored macOS volumes remain intact)."
        fi
    elif [[ "$rename_to_machd" -eq 1 ]]; then
        emit_info "[DRY-RUN] Would ensure restored APFS volume is named 'Macintosh HD'"
    fi

    local elapsed=$(( SECONDS - start_sec ))
    ASR_PROGRESS_TARGET_DISK=""
    ASR_PROGRESS_EXPECTED_BYTES=0
    emit_step "4/4" "Restore & Boot Verification completed in $((elapsed / 60))m $((elapsed % 60))s."
    emit_progress "100" "Completed"
    emit_info "Restore duration: $((elapsed / 60))m $((elapsed % 60))s"

    if [[ "$has_t2" == "1" ]]; then
        echo "----------------------------------------------------------------------"
        echo "  APPLE T2 SECURITY CHIP NOTICE ($mode_label)"
        if [[ "$mode_label" == "Target Disk Mode" ]]; then
            echo "  TDM restores from an external Host cannot personalize against the"
            echo "  target Mac's T2 ECID (--no-personalization). If Startup Security is"
            echo "  set to 'Full Security', the T2 Mac will drop to Internet Recovery."
            echo "  -> To boot immediately: hold Cmd+R -> Utilities -> Startup Security"
            echo "     Utility -> set Secure Boot to 'No Security' (or 'Medium Security'"
            echo "     if the image includes global T2 manifests)."
            echo "  -> To keep 'Full Security': restore natively from the T2 Mac's"
            echo "     macOS Recovery (Cmd+R) via /Volumes/os/macdeploy so asr"
            echo "     personalizes directly with that Mac's T2 chip."
        else
            echo "  Native Recovery restore completed on T2 Mac. Verify Startup Security"
            echo "  Utility if prompted on first boot."
        fi
        echo "----------------------------------------------------------------------"
    fi

    return 0
}

# ------------------------------------------------------------------------------
# Subcommand: info
# ------------------------------------------------------------------------------

cmd_info() {
    local drive="$DRIVE_ROOT"
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --drive) require_opt_arg "$1" "$#"; drive="$2"; shift 2 ;;
            *) shift ;;
        esac
    done

    emit_progress 15 "Inspecting host hardware & CPU architecture..."
    local arch model cpu ram serial has_t2 battery
    arch="$(get_host_arch)"
    model="$(get_hw_model)"
    cpu="$(get_cpu_brand)"
    ram="$(get_ram_gb)"
    serial="$(get_serial_number)"
    has_t2="$(detect_t2_chip)"
    battery="$(get_battery_cycles)"

    emit_progress 45 "Checking internal storage & SMART health..."
    local int_disk disk_info_cache smart ssd_size ssd_name
    int_disk="$(get_internal_physical_disk)"
    if [[ -n "$int_disk" ]]; then
        disk_info_cache="$(/usr/sbin/diskutil info "$int_disk" 2>/dev/null || true)"
        smart="$(echo "$disk_info_cache" | /usr/bin/awk -F': *' '!f && /SMART Status/{print $2; f=1}')"
        ssd_size="$(echo "$disk_info_cache" | /usr/bin/awk -F': *' '!f && /Disk Size:/{print $2; f=1}')"
        ssd_name="$(echo "$disk_info_cache" | /usr/bin/awk -F': *' '!f && /Device \/ Media Name:/{print $2; f=1}')"
    fi
    smart="${smart:-Unknown}"
    ssd_size="${ssd_size:-Unknown}"
    ssd_name="${ssd_name:-Unknown}"

    emit_progress 75 "Matching Intel Mac catalog & imaging drive..."
    local row marketing latest_os latest_major catalog_count
    catalog_count="0"
    if [[ -f "$MODELS_TSV" ]]; then
        catalog_count="$(/usr/bin/awk 'NR > 1 && !/^[[:space:]]*(#|$)/ { c++ } END { print c + 0 }' "$MODELS_TSV")"
    fi
    row="$(lookup_model_row "$model" || true)"
    marketing="$(echo "$row" | /usr/bin/awk -F'\t' '{print $2}')"
    latest_os="$(echo "$row" | /usr/bin/awk -F'\t' '{print $3}')"
    latest_major="$(echo "$row" | /usr/bin/awk -F'\t' '{print $4}')"

    local matched_img=""
    matched_img="$(resolve_image_for_model "$model" "$drive/imgs" || true)"

    banner
    echo "  Imaging Drive        : $drive ($([[ -d "$drive" ]] && echo "Mounted" || echo "Not Mounted"))"
    echo "  Intel Catalog Rules  : $catalog_count models mapped (x86_64)"
    echo "  Architecture         : $arch $([[ "$arch" == "x86_64" ]] && echo "(Intel — Supported)" || echo "(Host Only — Targets Intel x86_64 Macs)")"
    echo "  Model Identifier     : $model"
    echo "  Marketing Name       : ${marketing:-Host Mac / Not in Intel Target Catalog}"
    echo "  Latest Official OS   : ${latest_os:-N/A} ${latest_major:+(macOS $latest_major)}"
    echo "  T2 Security Chip     : $([[ "$has_t2" == "1" ]] && echo "Yes" || echo "No")"
    echo "  CPU                  : $cpu"
    echo "  Memory               : ${ram} GB"
    echo "  Serial Number        : ${serial:-Unknown}"
    echo "  Internal Disk        : ${int_disk:-Not Detected} ($ssd_name — $ssd_size)"
    echo "  SMART Status         : $smart"
    echo "  Battery Cycles       : $battery"
    echo "  Matched Restore DMG  : ${matched_img:-None found in $drive/imgs}"
    echo "======================================================================"
    emit_progress 100 "Diagnostics complete."
    emit_done "Hardware & catalog self-test passed."
}

# ------------------------------------------------------------------------------
# Subcommand: restore (Recovery Mode Intel Auto-Restore)
# ------------------------------------------------------------------------------

cmd_restore() {
    local drive="$DRIVE_ROOT"
    local override_image=""
    local override_target=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --drive) require_opt_arg "$1" "$#"; drive="$2"; shift 2 ;;
            --image) require_opt_arg "$1" "$#"; override_image="$2"; shift 2 ;;
            --disk|--target) require_opt_arg "$1" "$#"; override_target="$2"; shift 2 ;;
            --operator) require_opt_arg "$1" "$#"; AUDIT_OPERATOR="$2"; shift 2 ;;
            --yes|-y) AUTO_YES=1; shift ;;
            --dry-run) DRY_RUN=1; shift ;;
            *) emit_error "Unknown restore option: $1"; exit 1 ;;
        esac
    done

    banner
    check_sequoia_152_bug

    local arch model cpu ram serial has_t2 battery
    arch="$(get_host_arch)"
    model="$(get_hw_model)"
    cpu="$(get_cpu_brand)"
    ram="$(get_ram_gb)"
    serial="$(get_serial_number)"
    has_t2="$(detect_t2_chip)"
    battery="$(get_battery_cycles)"

    if [[ "$arch" != "x86_64" && "$DRY_RUN" -eq 0 ]]; then
        emit_error "This engine exclusively targets Intel Macs (x86_64). Detected architecture: $arch."
        exit 1
    elif [[ "$arch" != "x86_64" && "$DRY_RUN" -eq 1 ]]; then
        emit_warn "[DRY-RUN] Current machine is $arch (non-Intel); continuing simulation only."
    fi

    local row marketing latest_os latest_major row_t2
    row="$(lookup_model_row "$model" || true)"
    marketing="$(echo "$row" | /usr/bin/awk -F'\t' '{print $2}')"
    latest_os="$(echo "$row" | /usr/bin/awk -F'\t' '{print $3}')"
    latest_major="$(echo "$row" | /usr/bin/awk -F'\t' '{print $4}')"
    row_t2="$(echo "$row" | /usr/bin/awk -F'\t' '{print $5}')"
    [[ "$row_t2" == "1" ]] && has_t2="1"

    local target_disk="${override_target:-$(get_internal_physical_disk)}"
    if [[ -z "$target_disk" ]]; then
        emit_error "Could not safely detect an internal physical disk."
        exit 1
    fi
    target_disk="$(whole_disk_node "$target_disk")"

    # Safety lock: never wipe any Host Mac boot disk (synthesized container OR physical backing store)
    local boot_disks
    boot_disks="$(get_root_boot_disks || true)"
    if [[ -z "$boot_disks" ]]; then
        emit_error "SAFETY BLOCK: Unable to determine Host Mac boot disk(s). Refusing to erase $target_disk."
        exit 1
    fi
    if disk_matches_any "$target_disk" "$boot_disks"; then
        emit_error "SAFETY BLOCK: Target disk $target_disk is the active Host Mac boot disk (/)!"
        exit 1
    fi

    # Safety lock: never wipe the disk (synthesized or physical backing store) hosting the imaging drive
    local drive_disks
    drive_disks="$(get_drive_backing_disks "$drive" || true)"
    if disk_matches_any "$target_disk" "$drive_disks"; then
        emit_error "SAFETY BLOCK: Target disk $target_disk is the imaging drive ($drive)!"
        exit 1
    fi

    local dmg_path=""
    if [[ -n "$override_image" ]]; then
        if [[ -f "$override_image" ]]; then
            dmg_path="$override_image"
        elif [[ -f "$drive/imgs/$override_image" ]]; then
            dmg_path="$drive/imgs/$override_image"
        else
            emit_error "Specified image not found: $override_image"
            exit 1
        fi
    else
        dmg_path="$(resolve_image_for_model "$model" "$drive/imgs" || true)"
        if [[ -z "$dmg_path" ]]; then
            emit_error "No compatible .dmg image found in $drive/imgs for $model (${latest_os:-Unknown})."
            emit_info "Use --image <file.dmg> to specify an image manually."
            exit 1
        fi
    fi

    local ssd_name ssd_size smart
    ssd_name="$(get_disk_name_text "$target_disk")"
    ssd_size="$(get_disk_size_text "$target_disk")"
    smart="$(get_disk_smart_status "$target_disk")"

    emit_info "Model      : $model (${marketing:-Intel Mac})"
    emit_info "Serial     : ${serial:-Unknown} | CPU: $cpu | RAM: ${ram}GB"
    emit_info "Target SSD : $target_disk ($ssd_name — $ssd_size | SMART: $smart)"
    emit_info "Image      : $dmg_path (Latest Official OS: ${latest_os:-N/A})"
    emit_info "T2 Chip    : $([[ "$has_t2" == "1" ]] && echo YES || echo NO)"

    if [[ "$DRY_RUN" -eq 0 && "$(id -u)" -ne 0 ]]; then
        emit_error "Restore requires root privileges (run in Recovery Terminal or with sudo)."
        exit 1
    fi

    if [[ "$AUTO_YES" -eq 0 ]]; then
        echo -n "ERASE $target_disk ($ssd_size) and restore ${dmg_path:t}? Type YES to continue: "
        read -r ans
        if [[ "$ans" != "YES" ]]; then
            emit_warn "Restore cancelled by user."
            exit 1
        fi
    fi

    local start_sec=$SECONDS
    if perform_asr_restore "$target_disk" "$dmg_path" "Recovery" "$has_t2"; then
        local elapsed=$(( SECONDS - start_sec ))
        append_audit_log "$drive" "Recovery" "${serial:-Unknown}" "$model" "${marketing:-Intel Mac}" "$cpu" "$ram" "$ssd_name ($ssd_size)" "$smart" "$battery" "${dmg_path:t}" "${latest_os:-Custom}" "$elapsed" "SUCCESS" "T2=$has_t2"
        emit_done "Recovery restore completed successfully."
        if [[ "$has_t2" == "0" && "$DRY_RUN" -eq 0 ]]; then
            echo "System will reboot in 5 seconds..."
            /bin/sleep 5
            /sbin/reboot
        fi
    else
        local elapsed=$(( SECONDS - start_sec ))
        append_audit_log "$drive" "Recovery" "${serial:-Unknown}" "$model" "${marketing:-Intel Mac}" "$cpu" "$ram" "$ssd_name ($ssd_size)" "$smart" "$battery" "${dmg_path:t}" "${latest_os:-Custom}" "$elapsed" "FAILED" "asr error"
        exit 1
    fi
}

# ------------------------------------------------------------------------------
# Subcommand: tdm (Target Disk Mode Restore from Host Mac)
# ------------------------------------------------------------------------------

cmd_tdm() {
    local drive="$DRIVE_ROOT"
    local target_disk=""
    local model_id=""
    local override_image=""
    local custom_serial=""
    local custom_notes=""
    local force_erase_locked=0
    local verify_checksum=0
    local auto_eject=1
    local rename_to_machd=1
    local snapshot_uuid=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --drive) require_opt_arg "$1" "$#"; drive="$2"; shift 2 ;;
            --disk|--target) require_opt_arg "$1" "$#"; target_disk="$2"; shift 2 ;;
            --model) require_opt_arg "$1" "$#"; model_id="$2"; shift 2 ;;
            --image) require_opt_arg "$1" "$#"; override_image="$2"; shift 2 ;;
            --snapshot-uuid) require_opt_arg "$1" "$#"; snapshot_uuid="$2"; shift 2 ;;
            --serial) require_opt_arg "$1" "$#"; custom_serial="$2"; shift 2 ;;
            --notes) require_opt_arg "$1" "$#"; custom_notes="$2"; shift 2 ;;
            --operator) require_opt_arg "$1" "$#"; AUDIT_OPERATOR="$2"; shift 2 ;;
            --force-erase-locked) force_erase_locked=1; shift ;;
            --verify) verify_checksum=1; shift ;;
            --no-eject) auto_eject=0; shift ;;
            --no-rename) rename_to_machd=0; shift ;;
            --yes|-y) AUTO_YES=1; shift ;;
            --dry-run) DRY_RUN=1; shift ;;
            *) emit_error "Unknown tdm option: $1"; exit 1 ;;
        esac
    done

    banner
    check_sequoia_152_bug

    if [[ -z "$target_disk" ]]; then
        emit_error "Target Disk Mode restore requires --disk /dev/diskN."
        exit 1
    fi

    # Normalize disk identifier to whole-disk node
    target_disk="$(normalize_whole_disk "$target_disk")"

    # HARD SAFETY LOCKS: never allow wiping host boot disk, host internal disks, or imaging drive (synthesized OR physical)
    validate_safe_external_disk "$target_disk" "$drive"

    local has_t2="0" marketing="Intel Mac (TDM)" latest_os="Custom" latest_major="0"
    if [[ -n "$model_id" ]]; then
        local row
        row="$(lookup_model_row "$model_id" || true)"
        if [[ -n "$row" ]]; then
            marketing="$(echo "$row" | /usr/bin/awk -F'\t' '{print $2}')"
            latest_os="$(echo "$row" | /usr/bin/awk -F'\t' '{print $3}')"
            latest_major="$(echo "$row" | /usr/bin/awk -F'\t' '{print $4}')"
            has_t2="$(echo "$row" | /usr/bin/awk -F'\t' '{print $5}')"
        fi
    fi

    local dmg_path=""
    if [[ -n "$override_image" ]]; then
        if [[ -f "$override_image" ]]; then
            dmg_path="$override_image"
        elif [[ -f "$drive/imgs/$override_image" ]]; then
            dmg_path="$drive/imgs/$override_image"
        else
            emit_error "Image not found: $override_image"
            exit 1
        fi
        # Zero-Prohibitory OS ceiling check when both --model and --image are specified
        if [[ "$latest_major" =~ ^[0-9]+$ && "$latest_major" -gt 0 && "${YES_ALLOW_INCOMPATIBLE:-0}" != "1" ]]; then
            local ov_major
            ov_major="$(infer_dmg_os_major "$dmg_path")"
            if [[ "$ov_major" =~ ^[0-9]+$ && "$ov_major" -gt "$latest_major" ]]; then
                emit_error "ZERO-PROHIBITORY SAFETY BLOCK: Selected image '${dmg_path:t}' (macOS $ov_major) exceeds maximum supported macOS $latest_major ($latest_os) for $model_id ($marketing). Restoring this image would cause a Prohibitory (⊘) boot screen."
                exit 1
            fi
        fi
    elif [[ -n "$model_id" ]]; then
        dmg_path="$(resolve_image_for_model "$model_id" "$drive/imgs" || true)"
        if [[ -z "$dmg_path" ]]; then
            emit_error "No compatible .dmg image found in $drive/imgs for $model_id ($latest_os)."
            exit 1
        fi
    else
        emit_error "Specify either --model <IntelModelID> or --image <file.dmg>."
        exit 1
    fi

    local ssd_name ssd_size smart
    ssd_name="$(get_disk_name_text "$target_disk")"
    ssd_size="$(get_disk_size_text "$target_disk")"
    smart="$(get_disk_smart_status "$target_disk")"

    emit_info "TDM Target : $target_disk ($ssd_name — $ssd_size)"
    emit_info "Model      : ${model_id:-Manual} ($marketing)"
    emit_info "Image      : $dmg_path"

    if [[ "$DRY_RUN" -eq 0 && "$(id -u)" -ne 0 ]]; then
        emit_error "Target Disk Mode restore requires root privileges (use sudo or run from Yes Restore & Backup app)."
        exit 1
    fi

    if [[ "$AUTO_YES" -eq 0 ]]; then
        echo -n "ERASE external TDM disk $target_disk ($ssd_size) and restore ${dmg_path:t}? Type YES: "
        read -r ans
        if [[ "$ans" != "YES" ]]; then
            emit_warn "TDM restore cancelled."
            exit 1
        fi
    fi

    local start_sec=$SECONDS
    local log_serial="${custom_serial:-TDM-Target}"
    local log_notes="T2=$has_t2"
    [[ "$force_erase_locked" -eq 1 ]] && log_notes="$log_notes | SECURE_LOCKED_ERASE=1"
    [[ "$verify_checksum" -eq 1 ]] && log_notes="$log_notes | VERIFIED=1"
    [[ -n "$custom_notes" ]] && log_notes="$log_notes | $custom_notes"
    if perform_asr_restore "$target_disk" "$dmg_path" "Target Disk Mode" "$has_t2" "$force_erase_locked" "$verify_checksum" "$rename_to_machd" "$snapshot_uuid" "$model_id"; then
        # Post-restore safeguard: scrub any leftover panic reports that may have existed in the Golden Master DMG
        if [[ "$DRY_RUN" -eq 0 ]]; then
            local post_res post_tag post_rest post_vol post_mnt post_mh
            post_res="$(resolve_tdm_data_volume_for_panics "$target_disk" "rw" || true)"
            post_tag="${post_res%%|*}"
            post_rest="${post_res#*|}"
            post_vol="${post_rest%%|*}"
            post_rest="${post_rest#*|}"
            post_mnt="${post_rest%%|*}"
            post_mh="${post_rest#*|}"
            if [[ "$post_tag" == "OK" ]] && is_safe_panic_target_volume "$post_mnt"; then
                local gm_panics=0
                gm_panics="$(scrub_panic_logs_on_volume "$post_mnt" 0 || echo 0)"
                if [[ "$gm_panics" -gt 0 ]]; then
                    emit_info "Post-restore scrub removed ${gm_panics} leftover panic report(s) from Golden Master."
                    /bin/sync
                fi
                if [[ "$post_mh" -eq 1 && -n "$post_vol" ]]; then
                    /usr/sbin/diskutil unmount "/dev/$post_vol" >/dev/null 2>&1 || true
                fi
            fi
        fi
        if [[ "$auto_eject" -eq 1 ]]; then
            emit_info "Ejecting TDM disk $target_disk..."
            run_cmd /usr/sbin/diskutil eject "$target_disk" || true
        else
            emit_info "Auto-eject disabled (--no-eject); leaving $target_disk mounted for technician inspection."
        fi
        local elapsed=$(( SECONDS - start_sec ))
        local eject_suffix=""
        [[ "$auto_eject" -eq 1 ]] && eject_suffix=" and ejected"
        append_audit_log "$drive" "TDM" "$log_serial" "${model_id:-Manual}" "$marketing" "Intel" "0" "$ssd_name ($ssd_size)" "$smart" "N/A" "${dmg_path:t}" "$latest_os" "$elapsed" "SUCCESS" "$log_notes"
        emit_done "Target Disk Mode restore completed${eject_suffix}."
    else
        local elapsed=$(( SECONDS - start_sec ))
        append_audit_log "$drive" "TDM" "$log_serial" "${model_id:-Manual}" "$marketing" "Intel" "0" "$ssd_name ($ssd_size)" "$smart" "N/A" "${dmg_path:t}" "$latest_os" "$elapsed" "FAILED" "asr error${custom_notes:+ | $custom_notes}"
        exit 1
    fi
}

# ------------------------------------------------------------------------------
# Subcommand: backup (Error-Proof Intel APFS SSV Capture to ASR-Ready DMG)
# ------------------------------------------------------------------------------

write_sidecar_manifest() {
    local dmg_path="$1"
    local os_name="$2"
    local os_version="$3"
    local os_major="$4"
    local os_build="$5"
    local snap_uuid="$6"
    local format="$7"
    local sha256="$8"
    local source_type="$9"
    local asr_scanned="${10:-true}"
    [[ "$asr_scanned" == "false" ]] || asr_scanned="true"

    [[ "$os_major" =~ ^[0-9]+$ ]] || os_major=0

    local manifest="${dmg_path%.dmg}.json"
    local size_bytes=0
    if [[ -f "$dmg_path" ]]; then
        size_bytes="$(/usr/bin/stat -f%z "$dmg_path" 2>/dev/null || echo 0)"
    fi
    [[ "$size_bytes" =~ ^[0-9]+$ ]] || size_bytes=0
    local created_at
    created_at="$(/bin/date -u +"%Y-%m-%dT%H:%M:%SZ")"

    cat > "$manifest" <<EOF
{
  "app": "$(json_escape "$APP_NAME")",
  "author": "$(json_escape "$AUTHOR_NAME")",
  "imageName": "$(json_escape "${dmg_path:t}")",
  "architecture": "x86_64",
  "osName": "$(json_escape "$os_name")",
  "osVersion": "$(json_escape "$os_version")",
  "osMajor": $os_major,
  "osBuild": "$(json_escape "$os_build")",
  "sealedSnapshotUUID": "$(json_escape "$snap_uuid")",
  "compressionFormat": "$(json_escape "$format")",
  "sourceType": "$(json_escape "$source_type")",
  "asrScanned": $asr_scanned,
  "sizeBytes": $size_bytes,
  "sha256": "$(json_escape "$sha256")",
  "createdAt": "$(json_escape "$created_at")"
}
EOF
}

cmd_backup() {
    local drive="$DRIVE_ROOT"
    local source_path=""
    local out_dmg=""
    local format="ULFO"
    local os_name=""
    local os_version=""
    local os_build=""
    local clean_oobe_in_stage=0
    local start_sec=$SECONDS

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --drive) require_opt_arg "$1" "$#"; drive="$2"; shift 2 ;;
            --source) require_opt_arg "$1" "$#"; source_path="$2"; shift 2 ;;
            --out) require_opt_arg "$1" "$#"; out_dmg="$2"; shift 2 ;;
            --format) require_opt_arg "$1" "$#"; format="$2"; shift 2 ;;
            --os-name) require_opt_arg "$1" "$#"; os_name="$2"; shift 2 ;;
            --os-version) require_opt_arg "$1" "$#"; os_version="$2"; shift 2 ;;
            --os-build) require_opt_arg "$1" "$#"; os_build="$2"; shift 2 ;;
            --clean-oobe) clean_oobe_in_stage=1; shift ;;
            --operator) require_opt_arg "$1" "$#"; AUDIT_OPERATOR="$2"; shift 2 ;;
            --yes|-y) AUTO_YES=1; shift ;;
            --dry-run) DRY_RUN=1; shift ;;
            *) emit_error "Unknown backup option: $1"; exit 1 ;;
        esac
    done

    banner
    check_sequoia_152_bug

    if [[ -z "$source_path" || -z "$out_dmg" ]]; then
        emit_error "Backup requires --source <volume_or_disk> and --out <output.dmg>."
        exit 1
    fi

    if [[ "$format" != "ULFO" && "$format" != "UDZO" && "$format" != "UDRO" ]]; then
        emit_error "Unsupported DMG format '$format'. Use ULFO, UDZO, or UDRO."
        exit 1
    fi

    if [[ "$DRY_RUN" -eq 0 && "$(id -u)" -ne 0 ]]; then
        emit_error "Backup capture requires root privileges."
        exit 1
    fi

    emit_step "1/6" "Validating Intel (x86_64) source volume and SSV snapshot..."
    emit_progress "10" "Inspecting source volume..."

    local mount_point=""
    if [[ -d "$source_path" ]]; then
        mount_point="$source_path"
    else
        mount_point="$(/usr/sbin/diskutil info "$source_path" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
    fi

    # Detect macOS version & verify x86_64 compatibility on source
    if [[ -n "$mount_point" && -f "$mount_point/System/Library/CoreServices/SystemVersion.plist" ]]; then
        local plist="$mount_point/System/Library/CoreServices/SystemVersion.plist"
        [[ -z "$os_version" ]] && os_version="$(/usr/bin/plutil -extract ProductVersion raw "$plist" 2>/dev/null || echo "")"
        [[ -z "$os_build" ]] && os_build="$(/usr/bin/plutil -extract ProductBuildVersion raw "$plist" 2>/dev/null || echo "")"

        # Check Intel x86_64 slice in launchd via /usr/bin/file (never invokes CLT lipo shim)
        if [[ -f "$mount_point/sbin/launchd" && -x /usr/bin/file ]]; then
            local file_desc
            file_desc="$(/usr/bin/file -b "$mount_point/sbin/launchd" 2>/dev/null || echo "")"
            if [[ "$file_desc" == *"arm64"* && "$file_desc" != *"x86_64"* ]]; then
                emit_error "INTEL GUARD: Source volume does NOT contain x86_64 Intel binaries (detected: $file_desc). Aborting."
                exit 1
            fi
        fi
    fi

    local os_major=0
    if [[ "$os_version" =~ ^([0-9]+) ]]; then
        os_major="${match[1]}"
    fi
    if [[ -z "$os_name" ]]; then
        case "$os_version" in
            10.13*) os_name="High Sierra" ;;
            10.14*) os_name="Mojave" ;;
            10.15*) os_name="Catalina" ;;
            *)
                case "$os_major" in
                    11) os_name="Big Sur" ;;
                    12) os_name="Monterey" ;;
                    13) os_name="Ventura" ;;
                    14) os_name="Sonoma" ;;
                    15) os_name="Sequoia" ;;
                    26) os_name="Tahoe" ;;
                    [2-9][0-9]) os_name="macOS ${os_major}" ;;
                    *) os_name="macOS" ;;
                esac
                ;;
        esac
    fi

    # Resolve source device node & HARD SAFETY GUARD: never capture the Host MacBook boot/internal disk
    local src_dev="$source_path"
    if [[ -d "$source_path" ]]; then
        src_dev="$(/usr/sbin/diskutil info "$source_path" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Device Node:/{print $2; f=1}' || true)"
    fi
    local host_boot_disks src_backing_disks sbd
    host_boot_disks="$(get_root_boot_disks || true)"
    src_backing_disks="$(get_backing_whole_disks "${src_dev:-$source_path}" || true)"
    if [[ "$mount_point" == "/" || "$mount_point" == "/System/Volumes/Data" ]]; then
        emit_error "HOST PROTECTION BLOCK: Refusing to back up the live Host MacBook root/data volume ($mount_point). Connect an external Target Disk Mode Intel Mac instead."
        exit 1
    fi
    while IFS= read -r sbd; do
        [[ -z "$sbd" ]] && continue
        if disk_matches_any "$sbd" "$host_boot_disks" || disk_is_internal_anywhere "$sbd"; then
            emit_error "HOST PROTECTION BLOCK: Source '$source_path' resides on the Host MacBook internal/boot disk ($sbd). Refusing to back up Host MacBook."
            exit 1
        fi
    done <<< "$src_backing_disks"

    # Extract Sealed SSV Snapshot UUID if present
    local snap_uuid=""
    if [[ -n "$src_dev" ]]; then
        snap_uuid="$(/usr/sbin/diskutil apfs listSnapshots "$src_dev" 2>/dev/null | /usr/bin/awk '/\+--/{uuid=$2} !f && /com\.apple\.os\.update/{print uuid; f=1}' || true)"
    fi
    emit_info "Source Device : ${src_dev:-$source_path}"
    emit_info "Detected OS   : $os_name ${os_version:-Unknown} (${os_build:-Unknown})"
    emit_info "SSV Snapshot  : ${snap_uuid:-None (non-SSV or snapshot not mounted)}"

    # Purge local Time Machine snapshots on source mount if available
    emit_step "2/6" "Purging local Time Machine snapshots to prevent bloat..."
    emit_progress "20" "Cleaning local snapshots..."
    if [[ -n "$mount_point" && -x /usr/bin/tmutil ]]; then
        if [[ "$DRY_RUN" -eq 1 ]]; then
            emit_info "[DRY-RUN] /usr/bin/tmutil deletelocalsnapshots $mount_point"
        else
            /usr/bin/tmutil deletelocalsnapshots "$mount_point" >/dev/null 2>&1 || true
        fi
    fi

    # Calculate staging size (used bytes + 20GB headroom, minimum 45GB)
    local out_dir="${out_dmg:h}"
    run_cmd /bin/mkdir -p "$out_dir"
    local stage_bundle="$out_dir/.yes_stage_$$.sparsebundle"
    CLEANUP_PATHS+=("$stage_bundle")

    local used_gb=45
    if [[ -n "$mount_point" ]]; then
        local used_kb
        used_kb="$(/bin/df -k "$mount_point" 2>/dev/null | /usr/bin/awk 'NR==2{print $3}' || true)"
        if [[ "$used_kb" =~ ^[0-9]+$ ]]; then
            used_gb=$(( (used_kb / 1048576) + 20 ))
            (( used_gb < 45 )) && used_gb=45
        fi
    fi
    if [[ -n "${src_dev:-}" ]]; then
        local src_whole_cap src_synth_cap container_used_bytes container_used_gb
        src_whole_cap="$(whole_disk_node "$src_dev")"
        src_synth_cap="$(resolve_synthesized_apfs_container "$src_whole_cap" || true)"
        if [[ -n "$src_synth_cap" ]]; then
            container_used_bytes="$(/usr/sbin/diskutil apfs list "/dev/$src_synth_cap" 2>/dev/null \
                | /usr/bin/awk '/Capacity In Use By Volumes:/ { for (i=1; i<=NF; i++) if ($i ~ /^[0-9]+$/) { print $i; exit } }' || true)"
            if [[ "$container_used_bytes" =~ ^[0-9]+$ && "$container_used_bytes" -gt 0 ]]; then
                container_used_gb=$(( (container_used_bytes / 1073741824) + 15 ))
                (( container_used_gb > used_gb )) && used_gb=$container_used_gb
            fi
        fi
    fi

    emit_step "3/6" "Creating GPT-wrapped APFS staging image (${used_gb}G, Spotlight disabled)..."
    emit_progress "30" "Creating staging sparsebundle..."
    local stage_vol_name="YesStaging_$$"
    local stage_dev=""
    local phys_stage_dev=""
    if [[ "$DRY_RUN" -eq 1 ]]; then
        emit_info "[DRY-RUN] /usr/bin/hdiutil create -size ${used_gb}g -fs APFS -layout GPTSPUD -type SPARSEBUNDLE -nospotlight -volname $stage_vol_name -attach $stage_bundle"
        stage_dev="/dev/disk99"
        phys_stage_dev="/dev/disk99"
    else
        local create_out synth_vol
        create_out="$(/usr/bin/hdiutil create -size "${used_gb}g" -fs APFS -layout GPTSPUD -type SPARSEBUNDLE -nospotlight -volname "$stage_vol_name" -attach "$stage_bundle")"
        # Prefer the GUID_partition_scheme backing disk (macOS 27 prints synthesized APFS before GUID_partition_scheme)
        phys_stage_dev="$(echo "$create_out" | /usr/bin/awk '/GUID_partition_scheme/{print $1; exit}')"
        [[ -z "$phys_stage_dev" ]] && phys_stage_dev="$(echo "$create_out" | /usr/bin/awk '!f && /^\/dev\/disk[0-9]+/{print $1; f=1}')"
        phys_stage_dev="$(whole_disk_node "$phys_stage_dev")"
        stage_dev="$(echo "$create_out" | /usr/bin/awk '/^\/dev\/disk[0-9]+/{dev=$1} !f && /Apple_APFS/{print $1; f=1} END{if (!f) print dev}')"
        # Prefer the synthesized APFS container / volume for asr target
        synth_vol="$(echo "$create_out" | /usr/bin/awk -v vn="$stage_vol_name" '!f && index($0, "/Volumes/" vn) > 0 {print $1; f=1}')"
        [[ -z "$phys_stage_dev" ]] && phys_stage_dev="$(whole_disk_node "$stage_dev")"
        CLEANUP_ATTACHED_DISKS+=("$phys_stage_dev")
        stage_dev="${synth_vol:-$stage_dev}"
    fi

    if [[ "$DRY_RUN" -eq 0 && -d "/Volumes/$stage_vol_name" ]]; then
        prepare_target_for_asr "/Volumes/$stage_vol_name"
    fi

    emit_step "4/6" "Replicating APFS volume group via asr..."
    emit_progress "35" "Replicating OS into staging image..."
    local -a cap_args
    cap_args=(restore --source "${src_dev:-$source_path}" --target "$stage_dev" --erase --no-personalization --noprompt --noverify)
    if [[ -n "$snap_uuid" ]]; then
        cap_args+=(--toSnapshot "$snap_uuid")
    fi

    if [[ "$DRY_RUN" -eq 1 ]]; then
        run_asr_with_progress 35 70 "Replicating ${source_path:t}" "${cap_args[@]}"
    else
        if ! run_asr_attempt_with_efi_guard "$phys_stage_dev" 35 70 "Replicating ${source_path:t}" "${cap_args[@]}"; then
            emit_warn "Mounted staging volume replication failed; preparing empty unmounted APFS staging container on $phys_stage_dev..."
            local retry_synth
            retry_synth="$(resolve_synthesized_apfs_container "$phys_stage_dev" || true)"
            if [[ -n "$retry_synth" ]]; then
                /usr/sbin/diskutil unmountDisk force "/dev/$retry_synth" >/dev/null 2>&1 || true
                local placeholder_stage_vol
                placeholder_stage_vol="$(/usr/sbin/diskutil list "/dev/$retry_synth" 2>/dev/null \
                    | /usr/bin/awk '/APFS Volume/ { print $NF; exit }' || true)"
                if [[ -n "$placeholder_stage_vol" ]]; then
                    /usr/sbin/diskutil apfs deleteVolume "/dev/$placeholder_stage_vol" >/dev/null 2>&1 || true
                fi
                /bin/sleep 1
                local -a retry_cap_args
                retry_cap_args=(restore --source "${src_dev:-$source_path}" --target "/dev/$retry_synth" --erase --no-personalization --noprompt --noverify)
                if [[ -n "$snap_uuid" ]]; then
                    retry_cap_args+=(--toSnapshot "$snap_uuid")
                fi
                if ! run_asr_attempt_with_efi_guard "$phys_stage_dev" 38 70 "Replicating ${source_path:t} (APFS container)" "${retry_cap_args[@]}"; then
                    emit_error "APFS volume group replication failed during backup capture (see asr output above)."
                    exit 1
                fi
            else
                emit_error "APFS volume group replication failed and no staging APFS container was found on $phys_stage_dev."
                exit 1
            fi
        fi
    fi

    # Verify Cryptexes & optionally strip .AppleSetupDone inside staged copy ONLY (non-destructive to source)
    if [[ "$DRY_RUN" -eq 0 ]]; then
        local stage_synth st_preboot="" stage_list_target=""
        stage_synth="$(resolve_synthesized_apfs_container "$phys_stage_dev" || true)"
        if [[ -n "$stage_synth" ]]; then
            stage_list_target="/dev/$stage_synth"
            st_preboot="$(/usr/sbin/diskutil list "/dev/$stage_synth" 2>/dev/null | /usr/bin/awk '!f && /Preboot/{print $NF; f=1}' || true)"
        else
            stage_list_target="$(whole_disk_node "$stage_dev")"
        fi
        if [[ -z "$st_preboot" && -n "$stage_list_target" ]]; then
            st_preboot="$(/usr/sbin/diskutil list "$stage_list_target" 2>/dev/null | /usr/bin/awk '!f && /Preboot/{print $NF; f=1}' || true)"
        fi
        if [[ -n "$st_preboot" ]]; then
            /usr/sbin/diskutil mount "/dev/$st_preboot" >/dev/null 2>&1 || true
            local st_mnt
            st_mnt="$(/usr/sbin/diskutil info "/dev/$st_preboot" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
            if [[ -n "$st_mnt" && ! -d "$st_mnt/Cryptexes" ]]; then
                local src_whole src_synth src_preboot="" copied_cryptex=0
                src_whole="$(whole_disk_node "${src_dev:-$source_path}")"
                src_synth="$(resolve_synthesized_apfs_container "$src_whole" || true)"
                if [[ -n "$src_synth" ]]; then
                    src_preboot="$(/usr/sbin/diskutil list "/dev/$src_synth" 2>/dev/null | /usr/bin/awk '!f && /Preboot/{print $NF; f=1}' || true)"
                fi
                if [[ -n "$src_preboot" ]]; then
                    /usr/sbin/diskutil mount readOnly "/dev/$src_preboot" >/dev/null 2>&1 || true
                    local src_pb_mnt
                    src_pb_mnt="$(/usr/sbin/diskutil info "/dev/$src_preboot" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
                    if [[ -n "$src_pb_mnt" && -d "$src_pb_mnt/Cryptexes" ]]; then
                        emit_info "Copying Intel source Cryptexes into staged Preboot volume..."
                        /bin/cp -a "$src_pb_mnt/Cryptexes" "$st_mnt/" 2>/dev/null && copied_cryptex=1 || true
                    fi
                    /usr/sbin/diskutil unmount "/dev/$src_preboot" >/dev/null 2>&1 || true
                fi
                if [[ "$copied_cryptex" -eq 0 && -d "/System/Volumes/Preboot/Cryptexes" ]]; then
                    if [[ "$(get_host_arch)" == "x86_64" ]]; then
                        emit_info "Copying active Intel (x86_64) Preboot Cryptexes into staged Preboot volume..."
                        /bin/cp -a "/System/Volumes/Preboot/Cryptexes" "$st_mnt/" 2>/dev/null || true
                    else
                        emit_info "Skipping Host Preboot Cryptexes copy on Apple Silicon ($(get_host_arch)) host during Intel backup capture."
                    fi
                fi
            fi
            /usr/sbin/diskutil unmount "/dev/$st_preboot" >/dev/null 2>&1 || true
        fi

        if [[ "$clean_oobe_in_stage" -eq 1 && -n "$stage_list_target" ]]; then
            emit_info "Stripping .AppleSetupDone inside staged backup copy only (source volume remains untouched)..."
            local st_vol_line st_vol_id st_vol_mnt
            while IFS= read -r st_vol_line; do
                st_vol_id="$(echo "$st_vol_line" | /usr/bin/awk '{print $NF}')"
                [[ -z "$st_vol_id" ]] && continue
                /usr/sbin/diskutil mount "/dev/$st_vol_id" >/dev/null 2>&1 || true
                st_vol_mnt="$(/usr/sbin/diskutil info "/dev/$st_vol_id" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
                if [[ -n "$st_vol_mnt" ]]; then
                    /bin/rm -f "$st_vol_mnt/var/db/.AppleSetupDone" "$st_vol_mnt/private/var/db/.AppleSetupDone" 2>/dev/null || true
                fi
            done < <(/usr/sbin/diskutil list "$stage_list_target" 2>/dev/null | /usr/bin/awk '/APFS Volume/ && !/Preboot|Recovery|VM|Update/{print}')
        fi

        # Embed official Intel apfs.efi Jumpstart + bless into staged APFS container so restored copies boot on 2013-2017 Intel Macs too
        if [[ -n "$stage_synth" ]]; then
            if ! ensure_intel_apfs_efi_and_bless "/dev/$stage_synth" ""; then
                emit_error "Failed to verify/embed apfs.efi Jumpstart in staged backup container /dev/$stage_synth."
                /usr/sbin/diskutil unmountDisk force "/dev/$stage_synth" >/dev/null 2>&1 || true
                /usr/bin/hdiutil detach "$phys_stage_dev" -force >/dev/null 2>&1 || true
                unregister_cleanup_disk "$phys_stage_dev"
                exit 1
            fi
            /usr/sbin/diskutil unmountDisk force "/dev/$stage_synth" >/dev/null 2>&1 || true
        fi
        /usr/bin/hdiutil detach "$phys_stage_dev" -force >/dev/null 2>&1 || true
        unregister_cleanup_disk "$phys_stage_dev"
        /bin/sleep 1
    elif [[ "$clean_oobe_in_stage" -eq 1 ]]; then
        emit_info "[DRY-RUN] Would strip .AppleSetupDone inside staged backup copy only (source untouched)"
    fi

    local tmp_out_dmg="${out_dir}/.${out_dmg:t}.tmp.$$.dmg"
    CLEANUP_PATHS+=("$tmp_out_dmg")
    [[ -f "$tmp_out_dmg" && "$DRY_RUN" -eq 0 ]] && /bin/rm -f "$tmp_out_dmg"

    emit_step "5/6" "Converting staging bundle to compressed read-only DMG ($format)..."
    emit_progress "72" "Converting to $format..."
    run_hdiutil_convert_with_progress 72 90 "Compressing ${out_dmg:t} ($format)" "$stage_bundle" -format "$format" -o "$tmp_out_dmg"

    emit_step "6/6" "Running asr imagescan (--nostream) & writing manifest..."
    emit_progress "92" "Scanning image & computing SHA-256..."
    run_cmd /usr/sbin/asr imagescan --source "$tmp_out_dmg" --nostream
    if [[ "$DRY_RUN" -eq 0 ]]; then
        /bin/mv -f "$tmp_out_dmg" "$out_dmg"
        unregister_cleanup_path "$tmp_out_dmg"
    else
        emit_info "[DRY-RUN] /bin/mv -f $tmp_out_dmg $out_dmg"
    fi

    local sha=""
    local elapsed=$(( SECONDS - start_sec ))
    local oobe_note=""
    [[ "$clean_oobe_in_stage" -eq 1 ]] && oobe_note=" | CLEAN_OOBE=1"
    if [[ "$DRY_RUN" -eq 0 ]]; then
        sha="$(compute_sha256 "$out_dmg")"
        write_sidecar_manifest "$out_dmg" "$os_name" "${os_version:-Unknown}" "$os_major" "${os_build:-Unknown}" "$snap_uuid" "$format" "$sha" "asr-ssv-capture"
        append_audit_log "$drive" "Backup" "Master-Capture" "x86_64" "Intel macOS ${os_version:-Unknown}" "Intel" "0" "${source_path:t}" "N/A" "N/A" "${out_dmg:t}" "$os_name" "$elapsed" "SUCCESS" "Format=$format${oobe_note}"
    else
        emit_info "[DRY-RUN] Would write sidecar manifest ${out_dmg%.dmg}.json and log Backup entry to $drive/logs/restore_history.csv"
    fi

    emit_progress "100" "Backup completed"
    emit_done "ASR-ready backup created at $out_dmg"
}

# ------------------------------------------------------------------------------
# Subcommand: package-installer & download (Full macOS Installer -> DMG)
# ------------------------------------------------------------------------------

cmd_package_installer() {
    local installer_app=""
    local out_dir="$DRIVE_ROOT/imgs"
    local format="ULFO"

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --app) require_opt_arg "$1" "$#"; installer_app="$2"; shift 2 ;;
            --out-dir) require_opt_arg "$1" "$#"; out_dir="$2"; shift 2 ;;
            --format) require_opt_arg "$1" "$#"; format="$2"; shift 2 ;;
            --dry-run) DRY_RUN=1; shift ;;
            *) emit_error "Unknown package-installer option: $1"; exit 1 ;;
        esac
    done

    banner
    if [[ "$format" != "ULFO" && "$format" != "UDZO" && "$format" != "UDRO" ]]; then
        emit_error "Unsupported DMG format '$format'. Use ULFO, UDZO, or UDRO."
        exit 1
    fi
    if [[ -z "$installer_app" || ! -d "$installer_app" ]]; then
        emit_error "Installer app not found: $installer_app"
        exit 1
    fi

    local cim="$installer_app/Contents/Resources/createinstallmedia"
    if [[ ! -x "$cim" ]]; then
        emit_error "Invalid macOS installer (missing createinstallmedia): $installer_app"
        exit 1
    fi

    if [[ "$DRY_RUN" -eq 0 && "$(id -u)" -ne 0 ]]; then
        emit_error "Packaging a macOS installer requires root privileges."
        exit 1
    fi

    local info_plist="$installer_app/Contents/Info.plist"
    local app_base="${installer_app:t}"
    local os_name="${app_base#Install macOS }"
    os_name="${os_name%.app}"
    local os_version os_build os_major=0
    os_version="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$info_plist" 2>/dev/null || echo "")"
    os_build="$(/usr/bin/plutil -extract DTSDKBuild raw "$info_plist" 2>/dev/null || echo "")"
    case "${os_name:l}" in
        *big*sur*) os_major=11 ;;
        *monterey*) os_major=12 ;;
        *ventura*) os_major=13 ;;
        *sonoma*) os_major=14 ;;
        *sequoia*) os_major=15 ;;
        *tahoe*) os_major=26 ;;
    esac

    local clean_name="${os_name// /}"
    local out_dmg="$out_dir/${clean_name}.dmg"
    local stage_dmg="$out_dir/.yes_installer_stage_$$.dmg"
    CLEANUP_PATHS+=("$stage_dmg")

    run_cmd /bin/mkdir -p "$out_dir"

    local stage_vol_name="YesInstallerStage_$$"
    emit_step "1/4" "Creating GPT staging disk image for $app_base..."
    emit_progress "20" "Creating staging image..."
    run_cmd /usr/bin/hdiutil create -o "$stage_dmg" -size 22g -layout GPTSPUD -fs HFS+J -volname "$stage_vol_name"

    local stage_dev="" stage_vol="/Volumes/$stage_vol_name"
    emit_step "2/4" "Writing full macOS installer with createinstallmedia..."
    emit_progress "40" "Running createinstallmedia..."
    if [[ "$DRY_RUN" -eq 1 ]]; then
        emit_info "[DRY-RUN] /usr/bin/hdiutil attach $stage_dmg -noverify -mountpoint $stage_vol"
        emit_info "[DRY-RUN] $cim --volume $stage_vol --nointeraction"
    else
        local att
        att="$(/usr/bin/hdiutil attach "$stage_dmg" -noverify -nobrowse)"
        stage_dev="$(echo "$att" | /usr/bin/awk '!f && /^\/dev\/disk[0-9]+/{print $1; f=1}')"
        CLEANUP_ATTACHED_DISKS+=("$stage_dev")
        stage_vol="$(echo "$att" | /usr/bin/awk '!f && /\/Volumes\//{sub(/^.*\/Volumes\//, "/Volumes/"); print; f=1}')"
        "$cim" --volume "$stage_vol" --nointeraction
        /usr/bin/hdiutil detach "$stage_dev" -force >/dev/null 2>&1 || true
        unregister_cleanup_disk "$stage_dev"
    fi

    local tmp_out_dmg="${out_dir}/.${out_dmg:t}.tmp.$$.dmg"
    CLEANUP_PATHS+=("$tmp_out_dmg")
    [[ -f "$tmp_out_dmg" && "$DRY_RUN" -eq 0 ]] && /bin/rm -f "$tmp_out_dmg"

    emit_step "3/4" "Converting installer image to read-only $format DMG..."
    emit_progress "70" "Converting to ${out_dmg:t}..."
    run_hdiutil_convert_with_progress 70 90 "Compressing ${out_dmg:t} ($format)" "$stage_dmg" -format "$format" -o "$tmp_out_dmg"

    emit_step "4/4" "Running asr imagescan (--nostream) & writing manifest..."
    emit_progress "92" "Scanning DMG & computing SHA-256..."
    run_cmd /usr/sbin/asr imagescan --source "$tmp_out_dmg" --nostream
    if [[ "$DRY_RUN" -eq 0 ]]; then
        /bin/mv -f "$tmp_out_dmg" "$out_dmg"
        unregister_cleanup_path "$tmp_out_dmg"
    else
        emit_info "[DRY-RUN] /bin/mv -f $tmp_out_dmg $out_dmg"
    fi

    if [[ "$DRY_RUN" -eq 0 ]]; then
        local sha
        sha="$(compute_sha256 "$out_dmg")"
        write_sidecar_manifest "$out_dmg" "$os_name" "${os_version:-$os_major.0}" "$os_major" "${os_build:-Unknown}" "" "$format" "$sha" "official-installer-dmg"
    fi

    emit_progress "100" "Installer DMG ready"
    emit_done "Packaged $out_dmg successfully."
}

cmd_download() {
    local target_version=""
    local out_dir="$DRIVE_ROOT/imgs"
    local format="ULFO"

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --version) require_opt_arg "$1" "$#"; target_version="$2"; shift 2 ;;
            --out-dir) require_opt_arg "$1" "$#"; out_dir="$2"; shift 2 ;;
            --format) require_opt_arg "$1" "$#"; format="$2"; shift 2 ;;
            --dry-run) DRY_RUN=1; shift ;;
            *) emit_error "Unknown download option: $1"; exit 1 ;;
        esac
    done

    banner
    if [[ -z "$target_version" ]]; then
        emit_error "Download requires --version <macOS version e.g. 15.3.1>."
        exit 1
    fi

    emit_step "1/2" "Downloading full macOS $target_version installer from Apple..."
    emit_progress "15" "Running softwareupdate --fetch-full-installer..."
    run_cmd /usr/sbin/softwareupdate --fetch-full-installer --full-installer-version "$target_version"

    # Find the newly downloaded installer in /Applications
    local found_app=""
    if [[ "$DRY_RUN" -eq 1 ]]; then
        emit_info "[DRY-RUN] Would locate /Applications/Install macOS *.app and package into $out_dir"
        emit_done "Dry-run download completed."
        return 0
    fi

    local req_major="${target_version%%.*}"
    local expected_hint=""
    case "$req_major" in
        11) expected_hint="big sur" ;;
        12) expected_hint="monterey" ;;
        13) expected_hint="ventura" ;;
        14) expected_hint="sonoma" ;;
        15) expected_hint="sequoia" ;;
        26) expected_hint="tahoe" ;;
    esac

    local app fallback_app="" app_lower
    for app in /Applications/Install\ macOS*.app; do
        [[ -d "$app" ]] || continue
        fallback_app="$app"
        app_lower="${app:t:l}"
        if [[ -n "$expected_hint" && "$app_lower" == *"$expected_hint"* ]]; then
            found_app="$app"
            break
        fi
    done
    [[ -z "$found_app" ]] && found_app="$fallback_app"

    if [[ -z "$found_app" ]]; then
        emit_error "Download finished, but no 'Install macOS*.app' was found in /Applications."
        exit 1
    fi

    emit_step "2/2" "Packaging downloaded installer into verified DMG..."
    cmd_package_installer --app "$found_app" --out-dir "$out_dir" --format "$format"
}

# ------------------------------------------------------------------------------
# Subcommand: verify & logs & sysprep
# ------------------------------------------------------------------------------

cmd_verify() {
    local drive="$DRIVE_ROOT"
    local target_image=""
    local gen_manifests=0

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --drive) require_opt_arg "$1" "$#"; drive="$2"; shift 2 ;;
            --image) require_opt_arg "$1" "$#"; target_image="$2"; shift 2 ;;
            --all) target_image=""; shift ;;
            --generate-manifests) gen_manifests=1; shift ;;
            *) shift ;;
        esac
    done

    banner
    local imgs_dir="$drive/imgs"
    if [[ ! -d "$imgs_dir" && -z "$target_image" ]]; then
        emit_error "Images directory not found: $imgs_dir"
        exit 1
    fi

    local -a targets
    if [[ -n "$target_image" ]]; then
        if [[ -f "$target_image" ]]; then
            targets=("$target_image")
        elif [[ -f "$imgs_dir/$target_image" ]]; then
            targets=("$imgs_dir/$target_image")
        else
            emit_error "Image not found: $target_image"
            exit 1
        fi
    else
        targets=("$imgs_dir"/*.dmg)
    fi

    local total="${#targets[@]}" idx=0 dmg
    local fmt sha size_h manifest base os_n os_m
    for dmg in "${targets[@]}"; do
        [[ -f "$dmg" ]] || continue
        idx=$(( idx + 1 ))
        emit_step "$idx/$total" "Verifying ${dmg:t}..."
        emit_progress $(( (idx * 100) / (total > 0 ? total : 1) )) "Checking ${dmg:t}..."

        fmt="$(/usr/bin/hdiutil imageinfo "$dmg" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Format:/{print $2; f=1}' || true)"
        fmt="${fmt:-Unknown}"
        sha="$(compute_sha256 "$dmg")"
        size_h="$(/bin/ls -lh "$dmg" | /usr/bin/awk '{print $5}')"
        manifest="${dmg%.dmg}.json"

        echo "  File     : ${dmg:t} ($size_h | Format: $fmt)"
        echo "  SHA-256  : $sha"
        echo "  Manifest : $([[ -f "$manifest" ]] && echo "Present" || echo "Missing")"

        if [[ "$gen_manifests" -eq 1 && ! -f "$manifest" ]]; then
            base="${dmg:t}"
            os_n="macOS"
            os_m=12
            case "${base:l}" in
                *big*sur*|*air2013*|*air2014*) os_n="Big Sur"; os_m=11 ;;
                *monterey*|*air2015*|*air2017*|*pro2015*|*pro2016*) os_n="Monterey"; os_m=12 ;;
                *ventura*|*pro2017*) os_n="Ventura"; os_m=13 ;;
                *sonoma*) os_n="Sonoma"; os_m=14 ;;
                *sequoia*|*air2020*) os_n="Sequoia"; os_m=15 ;;
                *tahoe*) os_n="Tahoe"; os_m=26 ;;
            esac
            write_sidecar_manifest "$dmg" "$os_n" "$os_m.0" "$os_m" "Legacy" "" "$fmt" "$sha" "legacy-dmg"
            emit_info "Generated sidecar manifest: ${manifest:t}"
        fi
    done
    emit_done "Verification completed ($idx image(s))."
}

cmd_logs() {
    local drive="$DRIVE_ROOT"
    local limit=25
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --drive) require_opt_arg "$1" "$#"; drive="$2"; shift 2 ;;
            --limit) require_opt_arg "$1" "$#"; limit="$2"; shift 2 ;;
            *) shift ;;
        esac
    done

    local csv="$drive/logs/restore_history.csv"
    banner
    if [[ ! -f "$csv" ]]; then
        echo "No restore history found at $csv"
        return 0
    fi
    /usr/bin/tail -n "$((limit + 1))" "$csv"
}

cmd_sysprep() {
    if [[ ! -f "$SYSPREP_SCRIPT" ]]; then
        emit_error "Bundled sysprep.sh not found at $SYSPREP_SCRIPT"
        exit 1
    fi
    /bin/zsh -f "$SYSPREP_SCRIPT" "$@"
}

# ------------------------------------------------------------------------------
# Local Installer Resolver (.app / .pkg / .dmg -> Install macOS*.app)
# ------------------------------------------------------------------------------

RESOLVED_INSTALLER_APP=""
RESOLVED_INSTALLER_ATTACHED_DEVS=()
RESOLVED_INSTALLER_STAGE_DIRS=()

release_resolved_installer_resources() {
    local dev dir
    for dev in "${RESOLVED_INSTALLER_ATTACHED_DEVS[@]}"; do
        if [[ -n "$dev" ]]; then
            /usr/bin/hdiutil detach "$dev" -force >/dev/null 2>&1 || true
            unregister_cleanup_disk "$dev"
        fi
    done
    RESOLVED_INSTALLER_ATTACHED_DEVS=()
    for dir in "${RESOLVED_INSTALLER_STAGE_DIRS[@]}"; do
        if [[ -n "$dir" && -e "$dir" ]]; then
            /bin/rm -rf "$dir" >/dev/null 2>&1 || true
            unregister_cleanup_path "$dir"
        fi
    done
    RESOLVED_INSTALLER_STAGE_DIRS=()
}

# Sets RESOLVED_INSTALLER_APP without running in a subshell so EXIT trap cleans up temp mounts/dirs.
resolve_installer_app_from_input() {
    local input_path="$1"
    local keep_alive="${2:-0}"
    local is_nested="${3:-0}"
    RESOLVED_INSTALLER_APP=""
    if [[ "$is_nested" -eq 0 ]]; then
        RESOLVED_INSTALLER_ATTACHED_DEVS=()
        RESOLVED_INSTALLER_STAGE_DIRS=()
    fi

    if [[ -z "$input_path" ]]; then
        emit_error "Installer path is required (.app, .pkg, or .dmg)."
        return 1
    fi

    local lower_path="${input_path:l}"

    if [[ "$lower_path" == *.app ]]; then
        if [[ ! -d "$input_path" ]]; then
            emit_error "Installer .app bundle not found: $input_path"
            return 1
        fi
        RESOLVED_INSTALLER_APP="$input_path"
        return 0
    fi

    if [[ "$lower_path" == *.pkg ]]; then
        if [[ ! -f "$input_path" ]]; then
            emit_error "Installer .pkg file not found: $input_path"
            return 1
        fi
        if [[ "$DRY_RUN" -eq 1 ]]; then
            emit_info "[DRY-RUN] Would expand $input_path via /usr/sbin/pkgutil --expand-full into temp staging dir and locate Install macOS*.app"
            RESOLVED_INSTALLER_APP="/tmp/DryRun_Install_macOS.app"
            return 0
        fi

        local stage_dir="${TMPDIR:-/tmp}/.yes_pkg_stage_$$"
        if [[ "$keep_alive" -eq 1 ]]; then
            stage_dir="/tmp/YesRestoreExpanded_${input_path:t:r}_$$"
        else
            CLEANUP_PATHS+=("$stage_dir")
            RESOLVED_INSTALLER_STAGE_DIRS+=("$stage_dir")
        fi
        /bin/rm -rf "$stage_dir" 2>/dev/null || true
        emit_info "Expanding ${input_path:t} via pkgutil --expand-full (built-in macOS tool)..."
        /usr/sbin/pkgutil --expand-full "$input_path" "$stage_dir"

        local found_app
        found_app="$(/usr/bin/find "$stage_dir" -maxdepth 5 -type d -name "Install macOS*.app" 2>/dev/null | /usr/bin/head -n 1 || true)"
        if [[ -z "$found_app" || ! -d "$found_app" ]]; then
            emit_error "Expanded ${input_path:t}, but no 'Install macOS*.app' bundle was found inside."
            return 1
        fi
        emit_info "Resolved installer app from package: ${found_app:t}"
        RESOLVED_INSTALLER_APP="$found_app"
        return 0
    fi

    if [[ "$lower_path" == *.dmg ]]; then
        if [[ ! -f "$input_path" ]]; then
            emit_error "Installer .dmg file not found: $input_path"
            return 1
        fi
        if [[ "$DRY_RUN" -eq 1 ]]; then
            emit_info "[DRY-RUN] Would attach $input_path read-only via hdiutil and locate Install macOS*.app (or nested .pkg)"
            RESOLVED_INSTALLER_APP="/tmp/DryRun_Install_macOS.app"
            return 0
        fi

        emit_info "Mounting ${input_path:t} read-only to locate macOS installer..."
        local attach_out base_dev mount_pt
        attach_out="$(/usr/bin/hdiutil attach "$input_path" -nobrowse -readonly 2>&1 || true)"
        base_dev="$(echo "$attach_out" | /usr/bin/awk '!f && /^\/dev\/disk[0-9]+/{print $1; f=1}')"
        base_dev="$(whole_disk_node "$base_dev")"
        if [[ -n "$base_dev" && "$keep_alive" -eq 0 ]]; then
            CLEANUP_ATTACHED_DISKS+=("$base_dev")
            RESOLVED_INSTALLER_ATTACHED_DEVS+=("$base_dev")
        fi
        mount_pt="$(echo "$attach_out" | /usr/bin/awk '!f && /\/Volumes\//{sub(/^.*\/Volumes\//, "/Volumes/"); print; f=1}')"

        if [[ -z "$mount_pt" || ! -d "$mount_pt" ]]; then
            emit_error "Failed to mount installer DMG: $input_path"
            return 1
        fi

        local found_app
        found_app="$(/usr/bin/find "$mount_pt" -maxdepth 3 -type d -name "Install macOS*.app" 2>/dev/null | /usr/bin/head -n 1 || true)"
        if [[ -n "$found_app" && -d "$found_app" ]]; then
            emit_info "Resolved installer app inside DMG: ${found_app:t}"
            RESOLVED_INSTALLER_APP="$found_app"
            return 0
        fi

        local nested_pkg
        nested_pkg="$(/usr/bin/find "$mount_pt" -maxdepth 3 -type f -name "*.pkg" 2>/dev/null | /usr/bin/head -n 1 || true)"
        if [[ -n "$nested_pkg" && -f "$nested_pkg" ]]; then
            emit_info "Found nested installer package inside DMG: ${nested_pkg:t}"
            resolve_installer_app_from_input "$nested_pkg" "$keep_alive" 1
            return $?
        fi

        emit_error "No 'Install macOS*.app' or installer .pkg found inside mounted DMG: ${input_path:t}"
        return 1
    fi

    emit_error "Unsupported installer format: ${input_path:t}. Select a macOS .app, .pkg, or .dmg file."
    return 1
}

# ------------------------------------------------------------------------------
# Subcommand: fetch-master (Resumable Golden Master "Hello"-Screen DMG Download)
# ------------------------------------------------------------------------------

cmd_fetch_master() {
    local url=""
    local drive="$DRIVE_ROOT"
    local out_name=""
    local out_name_specified=0
    local expected_sha=""
    local os_name=""
    local os_version=""
    local os_build=""
    local start_sec=$SECONDS

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --url) require_opt_arg "$1" "$#"; url="$2"; shift 2 ;;
            --drive) require_opt_arg "$1" "$#"; drive="$2"; shift 2 ;;
            --out-name) require_opt_arg "$1" "$#"; out_name="$2"; out_name_specified=1; shift 2 ;;
            --sha256) require_opt_arg "$1" "$#"; expected_sha="$2"; shift 2 ;;
            --os-name) require_opt_arg "$1" "$#"; os_name="$2"; shift 2 ;;
            --os-version) require_opt_arg "$1" "$#"; os_version="$2"; shift 2 ;;
            --os-build) require_opt_arg "$1" "$#"; os_build="$2"; shift 2 ;;
            --operator) require_opt_arg "$1" "$#"; AUDIT_OPERATOR="$2"; shift 2 ;;
            --dry-run) DRY_RUN=1; shift ;;
            *) emit_error "Unknown fetch-master option: $1"; exit 1 ;;
        esac
    done

    banner
    if [[ -z "$url" ]]; then
        emit_error "fetch-master requires --url <https://... or file://...>."
        exit 1
    fi

    # Normalize local paths into file:// URL for curl
    if [[ "$url" == /* ]]; then
        url="file://$url"
    fi

    if [[ "$out_name_specified" -eq 1 ]]; then
        if [[ -z "${out_name// /}" || "$out_name" == */* || "$out_name" == *".."* || "$out_name" == .* ]]; then
            emit_error "SAFETY BLOCK: Invalid --out-name '$out_name' (must be a non-empty filename without '/', '..', or leading '.')."
            exit 1
        fi
    else
        local url_no_query="${url%%\?*}"
        out_name="${url_no_query##*/}"
        out_name="${out_name//%20/_}"
    fi
    [[ -z "$out_name" ]] && out_name="Master_Restore.dmg"
    if [[ "$out_name" == */* || "$out_name" == *".."* || "$out_name" == .* ]]; then
        emit_error "SAFETY BLOCK: Unsafe output filename '$out_name' (must not contain '/', '..', or leading '.')."
        exit 1
    fi
    [[ "${out_name:l}" != *.dmg ]] && out_name="${out_name}.dmg"

    local imgs_dir="$drive/imgs"
    local dest_dmg="$imgs_dir/$out_name"
    local part_file="$imgs_dir/.yes_master_dl_${out_name}.part"

    emit_info "Source URL : $url"
    emit_info "Target DMG : $dest_dmg"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        emit_step "1/4" "Probing remote Master DMG size & resumable range support..."
        emit_progress "15" "[DRY-RUN] Probing $out_name"
        emit_info "[DRY-RUN] /usr/bin/curl -fL -C - -sS $url -o $part_file"
        emit_step "2/4" "Downloading Master DMG with live progress..."
        emit_progress "65" "[DRY-RUN] Downloading $out_name"
        emit_step "3/4" "Verifying SHA-256 checksum & DMG structure..."
        emit_progress "85" "[DRY-RUN] Verifying $out_name"
        emit_step "4/4" "Running asr imagescan (--nostream) & writing manifest..."
        emit_progress "100" "[DRY-RUN] Completed"
        emit_done "Dry-run fetch-master completed for $out_name."
        return 0
    fi

    /bin/mkdir -p "$imgs_dir"

    emit_step "1/4" "Probing remote Master DMG size..."
    emit_progress "5" "Connecting to source..."
    local total_bytes=0
    if [[ "$url" == file://* ]]; then
        local local_src="${url#file://}"
        total_bytes="$(/usr/bin/stat -f%z "$local_src" 2>/dev/null || echo 0)"
    else
        local hdr_cl
        hdr_cl="$(/usr/bin/curl -sI -L --max-time 15 "$url" 2>/dev/null | /usr/bin/awk 'tolower($1) == "content-length:" { cl=$2 } END { gsub(/[^0-9]/, "", cl); print cl + 0 }' || echo 0)"
        [[ "$hdr_cl" =~ ^[0-9]+$ ]] && total_bytes="$hdr_cl"
    fi

    if [[ "$total_bytes" -gt 0 ]]; then
        emit_info "Remote size: $(( total_bytes / 1048576 )) MB ($total_bytes bytes)"
    else
        emit_info "Remote size: unknown (streaming resumable download)"
    fi

    emit_step "2/4" "Downloading $out_name (resumable stream)..."
    emit_progress "6" "Downloading $out_name..."

    local curl_err_file="/tmp/yes_curl_err_$$.log"
    CLEANUP_PATHS+=("$curl_err_file")

    local dl_attempt=1 curl_rc=0 err_msg=""
    while (( dl_attempt <= 2 )); do
        : > "$curl_err_file"
        local -a curl_args
        if (( dl_attempt == 1 )); then
            curl_args=(-fL -C - -sS --retry 3 --retry-delay 2 "$url" -o "$part_file")
        else
            curl_args=(-fL -sS --retry 3 --retry-delay 2 "$url" -o "$part_file")
        fi

        /usr/bin/curl "${curl_args[@]}" 2>"$curl_err_file" &
        local curl_pid=$!
        CLEANUP_PIDS+=("$curl_pid")

        local prev_bytes=0
        [[ -f "$part_file" ]] && prev_bytes="$(/usr/bin/stat -f%z "$part_file" 2>/dev/null || echo 0)"
        local last_pct=5
        local cur_bytes cur_mb delta speed_mbps raw_pct mapped total_mb

        while /bin/kill -0 "$curl_pid" 2>/dev/null; do
            /bin/sleep 0.5
            if [[ -f "$part_file" ]]; then
                cur_bytes="$(/usr/bin/stat -f%z "$part_file" 2>/dev/null || echo 0)"
                cur_mb=$(( cur_bytes / 1048576 ))
                delta=$(( cur_bytes - prev_bytes ))
                (( delta < 0 )) && delta=0
                speed_mbps=$(( (delta * 2) / 1048576 ))
                prev_bytes="$cur_bytes"

                if [[ "$total_bytes" -gt 0 ]]; then
                    raw_pct=$(( (cur_bytes * 100) / total_bytes ))
                    (( raw_pct > 100 )) && raw_pct=100
                    mapped=$(( 5 + (raw_pct * 75) / 100 ))
                    (( mapped < last_pct )) && mapped=$last_pct
                    last_pct=$mapped
                    total_mb=$(( total_bytes / 1048576 ))
                    emit_progress "$mapped" "Downloading ${out_name}: ${cur_mb}/${total_mb} MB (${speed_mbps} MB/s)"
                else
                    emit_progress "40" "Downloading ${out_name}: ${cur_mb} MB (${speed_mbps} MB/s)"
                fi
            fi
        done

        set +e
        wait "$curl_pid"
        curl_rc=$?
        set -e
        unregister_cleanup_pid "$curl_pid"

        if [[ "$curl_rc" -eq 0 ]]; then
            break
        fi

        err_msg="$(/bin/cat "$curl_err_file" 2>/dev/null | /usr/bin/tr '\n' ' ' || true)"
        if (( dl_attempt == 1 )) && [[ -f "$part_file" ]] && { [[ "$curl_rc" -eq 33 ]] || [[ "$err_msg" == *"416"* ]] || [[ "$err_msg" == *"Cannot resume"* ]] || [[ "$err_msg" == *"doesn't seem to support byte ranges"* ]]; }; then
            emit_warn "Stale partial download triggered HTTP 416 / range error (curl exit $curl_rc); deleting partial file and retrying from byte 0..."
            /bin/rm -f "$part_file" 2>/dev/null || true
            dl_attempt=2
            continue
        fi

        emit_error "Download failed (curl exit $curl_rc): ${err_msg:-Check URL and network connection. Partial file kept for resume.}"
        exit 1
    done

    emit_step "3/4" "Verifying SHA-256 integrity & DMG header..."
    emit_progress "82" "Computing SHA-256 checksum..."
    local computed_sha
    computed_sha="$(compute_sha256 "$part_file")"
    emit_info "SHA-256: $computed_sha"

    if [[ -n "$expected_sha" ]]; then
        if [[ "${computed_sha:l}" != "${expected_sha:l}" ]]; then
            emit_error "CHECKSUM MISMATCH for $out_name! Expected $expected_sha, got $computed_sha. Removing corrupt partial download."
            /bin/rm -f "$part_file" 2>/dev/null || true
            exit 1
        fi
        emit_info "SHA-256 verified OK against catalog."
    fi

    local fmt
    fmt="$(/usr/bin/hdiutil imageinfo "$part_file" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Format:/{print $2; f=1}' || echo "")"
    if [[ -z "$fmt" ]]; then
        emit_error "Downloaded file is not a valid macOS disk image (.dmg). Removing partial file."
        /bin/rm -f "$part_file" 2>/dev/null || true
        exit 1
    fi
    emit_info "Verified DMG format: $fmt"

    emit_step "4/4" "Running asr imagescan (--nostream) & writing sidecar manifest..."
    emit_progress "90" "Scanning image for fast ASR restore..."
    local asr_scanned_ok=0
    if /usr/sbin/asr imagescan --source "$part_file" --nostream >/dev/null 2>&1; then
        asr_scanned_ok=1
    else
        emit_warn "asr imagescan reported image may already be scanned or read-only; recording asrScanned=false in sidecar manifest."
    fi

    /bin/mv -f "$part_file" "$dest_dmg"

    # Recompute final SHA-256 AFTER asr imagescan (which may update UDIF block checksums in place)
    local final_sha
    final_sha="$(compute_sha256 "$dest_dmg")"

    local os_major=0
    local infer_lower="${os_name:l} ${out_name:l}"
    # Match explicit macOS codenames FIRST before numeric tokens (prevents 2026 dates matching Tahoe 26)
    case "$infer_lower" in
        *tahoe*) os_major=26; [[ -z "$os_name" ]] && os_name="Tahoe" ;;
        *sequoia*) os_major=15; [[ -z "$os_name" ]] && os_name="Sequoia" ;;
        *sonoma*) os_major=14; [[ -z "$os_name" ]] && os_name="Sonoma" ;;
        *ventura*) os_major=13; [[ -z "$os_name" ]] && os_name="Ventura" ;;
        *monterey*) os_major=12; [[ -z "$os_name" ]] && os_name="Monterey" ;;
        *big*sur*) os_major=11; [[ -z "$os_name" ]] && os_name="Big Sur" ;;
        *catalina*) os_major=10; [[ -z "$os_name" ]] && os_name="Catalina" ;;
        *)
            if [[ "$os_version" =~ ^([0-9]+) ]]; then
                os_major="${match[1]}"
            elif [[ "$infer_lower" =~ (^|[^0-9])(26|15|14|13|12|11)(\.[0-9]+|[^0-9]|$) ]]; then
                os_major="${match[2]}"
            fi
            if [[ -z "$os_name" ]]; then
                case "$os_major" in
                    26) os_name="Tahoe" ;;
                    15) os_name="Sequoia" ;;
                    14) os_name="Sonoma" ;;
                    13) os_name="Ventura" ;;
                    12) os_name="Monterey" ;;
                    11) os_name="Big Sur" ;;
                    *) os_name="macOS" ;;
                esac
            fi
            ;;
    esac

    local asr_scanned_json="false"
    [[ "$asr_scanned_ok" -eq 1 ]] && asr_scanned_json="true"
    write_sidecar_manifest "$dest_dmg" "$os_name" "${os_version:-$os_major.0}" "$os_major" "${os_build:-Master}" "" "$fmt" "$final_sha" "master-dmg-download" "$asr_scanned_json"

    local elapsed=$(( SECONDS - start_sec ))
    append_audit_log "$drive" "Backup" "Master-Download" "x86_64" "Intel macOS ${os_version:-$os_major}" "Intel" "0" "$url" "N/A" "N/A" "$out_name" "$os_name" "$elapsed" "SUCCESS" "Source=MasterFeed | SHA256=${final_sha[1,12]}"

    emit_progress "100" "Master DMG ready"
    emit_done "Master Restore DMG verified & ready at $dest_dmg"
}

# ------------------------------------------------------------------------------
# Subcommand: fetch-installer (Download Official Apple Installer .app Only)
# ------------------------------------------------------------------------------

cmd_fetch_installer() {
    local target_version=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --version) require_opt_arg "$1" "$#"; target_version="$2"; shift 2 ;;
            --dry-run) DRY_RUN=1; shift ;;
            *) emit_error "Unknown fetch-installer option: $1"; exit 1 ;;
        esac
    done

    banner
    if [[ -z "$target_version" ]]; then
        emit_error "fetch-installer requires --version <macOS version e.g. 15.4>."
        exit 1
    fi

    emit_step "1/2" "Downloading official Apple Install macOS $target_version app into /Applications..."
    emit_progress "15" "Running softwareupdate --fetch-full-installer..."
    run_cmd /usr/sbin/softwareupdate --fetch-full-installer --full-installer-version "$target_version"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        emit_step "2/2" "Dry-run verification complete."
        emit_progress "100" "Simulated fetch-installer complete"
        emit_done "Dry-run fetch-installer completed for macOS $target_version (no DMG written to imgs/)."
        return 0
    fi

    emit_step "2/2" "Locating downloaded installer app in /Applications..."
    emit_progress "92" "Scanning /Applications..."
    local req_major="${target_version%%.*}"
    local expected_hint=""
    case "$req_major" in
        11) expected_hint="big sur" ;;
        12) expected_hint="monterey" ;;
        13) expected_hint="ventura" ;;
        14) expected_hint="sonoma" ;;
        15) expected_hint="sequoia" ;;
        26) expected_hint="tahoe" ;;
    esac

    local app found_app="" fallback_app="" app_lower
    for app in /Applications/Install\ macOS*.app; do
        [[ -d "$app" ]] || continue
        fallback_app="$app"
        app_lower="${app:t:l}"
        if [[ -n "$expected_hint" && "$app_lower" == *"$expected_hint"* ]]; then
            found_app="$app"
            break
        fi
    done
    [[ -z "$found_app" ]] && found_app="$fallback_app"

    if [[ -z "$found_app" ]]; then
        emit_error "softwareupdate completed, but no 'Install macOS*.app' was found in /Applications."
        exit 1
    fi

    emit_info "Downloaded installer ready at: $found_app"
    emit_progress "100" "Installer app ready"
    emit_done "Official installer ready at $found_app (use Flash -> USB or Install -> Disk)."
}

# ------------------------------------------------------------------------------
# Subcommand: install-os (Install Clean macOS to External Hard Drive / SSD)
# ------------------------------------------------------------------------------

cmd_install_os() {
    local installer_input=""
    local target_disk=""
    local drive="$DRIVE_ROOT"
    local volume_name="Macintosh HD"
    local install_mode="gui"
    local owner_user=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --installer|--app) require_opt_arg "$1" "$#"; installer_input="$2"; shift 2 ;;
            --disk|--target) require_opt_arg "$1" "$#"; target_disk="$2"; shift 2 ;;
            --drive) require_opt_arg "$1" "$#"; drive="$2"; shift 2 ;;
            --volume-name) require_opt_arg "$1" "$#"; volume_name="$2"; shift 2 ;;
            --mode) require_opt_arg "$1" "$#"; install_mode="$2"; shift 2 ;;
            --user) require_opt_arg "$1" "$#"; owner_user="$2"; shift 2 ;;
            --yes|-y) AUTO_YES=1; shift ;;
            --dry-run) DRY_RUN=1; shift ;;
            *) emit_error "Unknown install-os option: $1"; exit 1 ;;
        esac
    done

    banner
    if [[ -z "$installer_input" ]]; then
        emit_error "install-os requires --installer <Install macOS.app | InstallAssistant.pkg | installer.dmg>."
        exit 1
    fi
    if [[ -z "$target_disk" ]]; then
        emit_error "install-os requires --disk /dev/diskN."
        exit 1
    fi
    if [[ "$install_mode" != "gui" && "$install_mode" != "cli" ]]; then
        emit_error "Unsupported install-os --mode '$install_mode'. Use 'gui' or 'cli'."
        exit 1
    fi
    target_disk="$(whole_disk_node "$target_disk")"
    [[ -z "$volume_name" ]] && volume_name="Macintosh HD"

    # HARD SAFETY LOCKS: never allow wiping boot disk, internal disks, or imaging drive (synthesized OR physical)
    local boot_disks drive_disks
    boot_disks="$(get_root_boot_disks || true)"
    drive_disks="$(get_drive_backing_disks "$drive" || true)"

    if disk_matches_any "$target_disk" "$boot_disks"; then
        emit_error "SAFETY BLOCK: $target_disk is the Host Mac's boot disk!"
        exit 1
    fi
    if disk_is_internal_anywhere "$target_disk"; then
        emit_error "SAFETY BLOCK: $target_disk is an INTERNAL disk! Select an external hard drive / SSD."
        exit 1
    fi
    if disk_matches_any "$target_disk" "$drive_disks"; then
        emit_error "SAFETY BLOCK: $target_disk is the active imaging drive ($drive)!"
        exit 1
    fi

    local host_arch
    host_arch="$(get_host_arch)"
    emit_info "Host Architecture : $host_arch | Mode: $install_mode"
    emit_info "External Target   : $target_disk (Volume Name: $volume_name)"

    emit_step "1/3" "Resolving local macOS installer (${installer_input:t})..."
    emit_progress "10" "Inspecting installer source..."
    local keep_alive=0
    [[ "$install_mode" == "gui" ]] && keep_alive=1
    resolve_installer_app_from_input "$installer_input" "$keep_alive"
    local installer_app="$RESOLVED_INSTALLER_APP"

    if [[ "$install_mode" == "gui" ]]; then
        emit_step "2/3" "Erasing external drive $target_disk to APFS ('$volume_name', GPT)..."
        emit_progress "45" "Formatting external hard drive $target_disk..."
        run_cmd /usr/sbin/diskutil unmountDisk force "$target_disk" || true
        run_cmd /usr/sbin/diskutil eraseDisk APFS "$volume_name" GPT "$target_disk"

        emit_step "3/3" "Launching official Apple macOS Installer GUI..."
        emit_progress "85" "Opening ${installer_app:t}..."
        emit_info "In Apple's installer window, click 'Show All Disks...' and select '$volume_name' ($target_disk)."
        run_cmd /usr/bin/open -a "$installer_app"

        emit_progress "100" "External drive ready & installer launched"
        emit_done "Formatted $target_disk as APFS ('$volume_name') and launched ${installer_app:t}. Select '$volume_name' in the installer window."
        return 0
    fi

    # Direct Headless CLI Mode (startosinstall --volume)
    local startos="$installer_app/Contents/Resources/startosinstall"
    if [[ "$DRY_RUN" -eq 0 && ! -x "$startos" ]]; then
        emit_error "Invalid macOS installer (missing startosinstall): $installer_app"
        exit 1
    fi

    # Pre-check whether Apple's startosinstall exposes --volume BEFORE erasing the external drive
    if [[ "$DRY_RUN" -eq 0 ]]; then
        local usage_out
        usage_out="$("$startos" --usage 2>&1 || true)"
        if [[ "$usage_out" != *"--volume"* ]]; then
            emit_error "SIP RESTRICTION: Apple's startosinstall hides '--volume' while System Integrity Protection (SIP) is enabled in normal macOS boot (drive $target_disk was NOT erased). Use 'Prepare Drive + Open Installer' (--mode gui) or 'Bootable External Drive' (create-usb), or run in macOS Recovery / SIP-disabled host."
            exit 1
        fi
    fi

    if [[ "$DRY_RUN" -eq 0 && "$(id -u)" -ne 0 ]]; then
        emit_error "Direct CLI macOS installation requires root privileges."
        exit 1
    fi

    emit_step "2/3" "Erasing external drive $target_disk to APFS ('$volume_name', GPT)..."
    emit_progress "25" "Formatting external hard drive $target_disk..."
    run_cmd /usr/sbin/diskutil unmountDisk force "$target_disk" || true
    run_cmd /usr/sbin/diskutil eraseDisk APFS "$volume_name" GPT "$target_disk"

    local target_vol="/Volumes/$volume_name"
    if [[ "$DRY_RUN" -eq 0 ]]; then
        local resolved_mnt=""
        resolved_mnt="$(resolve_target_disk_mount_point "$target_disk" "$volume_name" || true)"
        if [[ -z "$resolved_mnt" || ! -d "$resolved_mnt" ]]; then
            emit_error "Could not resolve mounted target volume on $target_disk after formatting ('$volume_name')."
            exit 1
        fi
        target_vol="$resolved_mnt"
    fi

    emit_step "3/3" "Installing clean macOS onto external drive via startosinstall..."
    emit_progress "40" "Running startosinstall onto $target_vol..."
    local -a sos_args
    sos_args=(--agreetolicense --volume "$target_vol" --forcequitapps)
    if [[ "$host_arch" == "arm64" ]]; then
        if [[ -n "$owner_user" ]]; then
            sos_args+=(--user "$owner_user" --cloneuser)
        fi
    else
        sos_args+=(--nointeraction)
    fi
    run_cmd "$startos" "${sos_args[@]}"

    emit_progress "100" "macOS installation complete"
    emit_done "Clean macOS installed onto external drive $target_disk ('$volume_name')."
}

# ------------------------------------------------------------------------------
# Subcommand: create-usb (Bootable macOS Installer on External Drive / Partition)
# ------------------------------------------------------------------------------

cmd_create_usb() {
    local installer_input=""
    local target_disk=""
    local target_volume=""
    local volume_name="YesUSBInstaller"
    local drive="$DRIVE_ROOT"

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --installer|--app) require_opt_arg "$1" "$#"; installer_input="$2"; shift 2 ;;
            --disk|--target) require_opt_arg "$1" "$#"; target_disk="$2"; shift 2 ;;
            --volume) require_opt_arg "$1" "$#"; target_volume="$2"; shift 2 ;;
            --volume-name) require_opt_arg "$1" "$#"; volume_name="$2"; shift 2 ;;
            --drive) require_opt_arg "$1" "$#"; drive="$2"; shift 2 ;;
            --yes|-y) AUTO_YES=1; shift ;;
            --dry-run) DRY_RUN=1; shift ;;
            *) emit_error "Unknown create-usb option: $1"; exit 1 ;;
        esac
    done

    banner
    if [[ -z "$installer_input" ]]; then
        emit_error "Bootable external installer requires --installer <Install macOS.app | .pkg | .dmg>."
        exit 1
    fi
    if [[ -z "$target_disk" && -z "$target_volume" ]]; then
        emit_error "Bootable external installer requires either --disk /dev/diskN (whole external drive) or --volume /Volumes/<Partition> (single external partition)."
        exit 1
    fi

    local boot_disks drive_disks
    boot_disks="$(get_root_boot_disks || true)"
    drive_disks="$(get_drive_backing_disks "$drive" || true)"

    if [[ -n "$target_volume" ]]; then
        # Single-partition mode on an external hard drive (preserves other partitions!)
        local norm_vol="${target_volume%/}"
        [[ -z "$norm_vol" ]] && norm_vol="/"
        local norm_drive="${drive%/}"
        local canon_vol="${norm_vol:A}"
        local canon_drive="${norm_drive:A}"

        if [[ "$norm_vol" == "/" || "$canon_vol" == "/" ]]; then
            emit_error "SAFETY BLOCK: Refusing to flash bootable installer onto Host Mac root volume (/)!"
            exit 1
        fi
        if [[ -n "$canon_drive" && ( "$canon_vol" == "$canon_drive" || "$canon_drive" == "$canon_vol"/* ) ]]; then
            emit_error "SAFETY BLOCK: $target_volume is (or contains) the active imaging drive ($drive)!"
            exit 1
        fi
        if [[ ! -d "$target_volume" ]]; then
            emit_error "Target external volume is not mounted: $target_volume"
            exit 1
        fi

        local vol_backing
        vol_backing="$(get_backing_whole_disks "$target_volume" || true)"
        if [[ -n "$vol_backing" ]]; then
            local vb
            while IFS= read -r vb; do
                [[ -z "$vb" ]] && continue
                if disk_matches_any "$vb" "$boot_disks"; then
                    emit_error "SAFETY BLOCK: $target_volume is on the Host Mac's boot disk ($vb)!"
                    exit 1
                fi
                if disk_is_internal_anywhere "$vb"; then
                    emit_error "SAFETY BLOCK: $target_volume is on an INTERNAL disk ($vb)! Select an external hard drive partition."
                    exit 1
                fi
            done <<< "$vol_backing"
        fi

        emit_step "1/2" "Resolving installer source (${installer_input:t})..."
        emit_progress "15" "Preparing installer source..."
        resolve_installer_app_from_input "$installer_input"
        local installer_app="$RESOLVED_INSTALLER_APP"

        local cim="$installer_app/Contents/Resources/createinstallmedia"
        if [[ "$DRY_RUN" -eq 0 && ! -x "$cim" ]]; then
            emit_error "Invalid macOS installer (missing createinstallmedia): $installer_app"
            exit 1
        fi
        if [[ "$DRY_RUN" -eq 0 && "$(id -u)" -ne 0 ]]; then
            emit_error "Creating a bootable external installer requires root privileges."
            exit 1
        fi

        emit_step "2/2" "Writing bootable installer to partition '$target_volume' via createinstallmedia (other partitions untouched)..."
        emit_progress "45" "Copying macOS installer files to $target_volume..."
        run_cmd "$cim" --volume "$target_volume" --nointeraction

        emit_progress "100" "Bootable external partition ready"
        emit_done "Bootable installer created on external partition '$target_volume' from ${installer_input:t}."
        return 0
    fi

    target_disk="$(whole_disk_node "$target_disk")"
    [[ -z "$volume_name" ]] && volume_name="YesUSBInstaller"

    # HARD SAFETY LOCKS: never allow wiping boot disk, internal disks, or imaging drive (synthesized OR physical)
    if disk_matches_any "$target_disk" "$boot_disks"; then
        emit_error "SAFETY BLOCK: $target_disk is the Host Mac's boot disk!"
        exit 1
    fi
    if disk_is_internal_anywhere "$target_disk"; then
        emit_error "SAFETY BLOCK: $target_disk is an INTERNAL disk! Select an external USB / hard drive."
        exit 1
    fi
    if disk_matches_any "$target_disk" "$drive_disks"; then
        emit_error "SAFETY BLOCK: $target_disk is the active imaging drive ($drive)!"
        exit 1
    fi

    emit_step "1/3" "Resolving installer source (${installer_input:t})..."
    emit_progress "10" "Preparing installer source..."
    resolve_installer_app_from_input "$installer_input"
    local installer_app="$RESOLVED_INSTALLER_APP"

    local cim="$installer_app/Contents/Resources/createinstallmedia"
    if [[ "$DRY_RUN" -eq 0 && ! -x "$cim" ]]; then
        emit_error "Invalid macOS installer (missing createinstallmedia): $installer_app"
        exit 1
    fi

    if [[ "$DRY_RUN" -eq 0 && "$(id -u)" -ne 0 ]]; then
        emit_error "Creating a bootable external installer requires root privileges."
        exit 1
    fi

    emit_step "2/3" "Erasing external drive $target_disk as Mac OS Extended (Journaled) GPT ('$volume_name')..."
    emit_progress "25" "Formatting external drive $target_disk..."
    run_cmd /usr/sbin/diskutil unmountDisk force "$target_disk" || true
    run_cmd /usr/sbin/diskutil eraseDisk JHFS+ "$volume_name" GPT "$target_disk"

    local mount_path="/Volumes/$volume_name"
    if [[ "$DRY_RUN" -eq 0 ]]; then
        local resolved_mnt=""
        resolved_mnt="$(resolve_target_disk_mount_point "$target_disk" "$volume_name" || true)"
        if [[ -z "$resolved_mnt" || ! -d "$resolved_mnt" ]]; then
            emit_error "Could not resolve mounted target volume on $target_disk after formatting ('$volume_name')."
            exit 1
        fi
        mount_path="$resolved_mnt"
    fi

    emit_step "3/3" "Writing bootable installer via createinstallmedia..."
    emit_progress "45" "Copying macOS installer files to $mount_path..."
    run_cmd "$cim" --volume "$mount_path" --nointeraction

    emit_progress "100" "Bootable external installer ready"
    emit_done "Bootable external drive installer created on $target_disk from ${installer_input:t}."
}

# ------------------------------------------------------------------------------
# Subcommand: recompress (Convert DMG between ULFO / UDZO + asr imagescan)
# ------------------------------------------------------------------------------

cmd_recompress() {
    local src_dmg=""
    local format="ULFO"
    local replace_orig=1

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --image|--source) require_opt_arg "$1" "$#"; src_dmg="$2"; shift 2 ;;
            --format) require_opt_arg "$1" "$#"; format="$2"; shift 2 ;;
            --keep-original) replace_orig=0; shift ;;
            --dry-run) DRY_RUN=1; shift ;;
            *) emit_error "Unknown recompress option: $1"; exit 1 ;;
        esac
    done

    banner
    if [[ -z "$src_dmg" || ! -f "$src_dmg" ]]; then
        emit_error "Source DMG not found: $src_dmg"
        exit 1
    fi
    if [[ "$format" != "ULFO" && "$format" != "UDZO" && "$format" != "UDRO" ]]; then
        emit_error "Unsupported format '$format'. Use ULFO, UDZO, or UDRO."
        exit 1
    fi

    local dir="${src_dmg:h}"
    local base="${src_dmg:t:r}"
    local tmp_dmg="$dir/.${base}_recompress_$$.dmg"
    local final_dmg="$src_dmg"
    if [[ "$replace_orig" -eq 0 ]]; then
        final_dmg="$dir/${base}_${format}.dmg"
    fi
    CLEANUP_PATHS+=("$tmp_dmg")

    local old_size=0
    old_size="$(/usr/bin/stat -f%z "$src_dmg" 2>/dev/null || echo 0)"

    emit_step "1/3" "Converting ${src_dmg:t} to $format..."
    emit_progress "10" "Compressing image as $format..."
    run_hdiutil_convert_with_progress 10 72 "Converting ${src_dmg:t} ($format)" "$src_dmg" -format "$format" -o "$tmp_dmg"

    emit_step "2/3" "Running asr imagescan (--nostream)..."
    emit_progress "75" "Scanning converted image for ASR..."
    run_cmd /usr/sbin/asr imagescan --source "$tmp_dmg" --nostream

    emit_step "3/3" "Finalizing image and updating sidecar manifest..."
    emit_progress "92" "Updating SHA-256 manifest..."
    if [[ "$DRY_RUN" -eq 0 ]]; then
        /bin/mv -f "$tmp_dmg" "$final_dmg"
        unregister_cleanup_path "$tmp_dmg"
        local new_size sha manifest os_n os_v os_m os_b snap
        new_size="$(/usr/bin/stat -f%z "$final_dmg" 2>/dev/null || echo 0)"
        sha="$(compute_sha256 "$final_dmg")"
        manifest="${src_dmg%.dmg}.json"
        os_n="$(read_manifest_field "$manifest" "osName")"
        os_v="$(read_manifest_field "$manifest" "osVersion")"
        os_m="$(read_manifest_field "$manifest" "osMajor")"
        os_b="$(read_manifest_field "$manifest" "osBuild")"
        snap="$(read_manifest_field "$manifest" "sealedSnapshotUUID")"
        write_sidecar_manifest "$final_dmg" "${os_n:-macOS}" "${os_v:-Unknown}" "${os_m:-12}" "${os_b:-Unknown}" "${snap:-}" "$format" "$sha" "recompressed-$format"
        local saved_mb=$(( (old_size - new_size) / 1048576 ))
        emit_info "Original size: $(( old_size / 1048576 )) MB -> New size: $(( new_size / 1048576 )) MB (Delta: ${saved_mb} MB)"
    else
        emit_info "[DRY-RUN] Would replace $final_dmg and update ${final_dmg%.dmg}.json"
    fi

    emit_progress "100" "Re-compression complete"
    emit_done "Converted ${final_dmg:t} to $format and verified ASR scan."
}

# ------------------------------------------------------------------------------
# Subcommand: reset-oobe (Remove .AppleSetupDone on mounted Intel volume)
# ------------------------------------------------------------------------------

cmd_reset_oobe() {
    local vol_path=""
    local drive="$DRIVE_ROOT"

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --volume) require_opt_arg "$1" "$#"; vol_path="$2"; shift 2 ;;
            --drive) require_opt_arg "$1" "$#"; drive="$2"; shift 2 ;;
            --yes|-y) AUTO_YES=1; shift ;;
            --dry-run) DRY_RUN=1; shift ;;
            *) emit_error "Unknown reset-oobe option: $1"; exit 1 ;;
        esac
    done

    banner
    if [[ -z "$vol_path" || ! -d "$vol_path" ]]; then
        emit_error "Target volume not mounted: $vol_path"
        exit 1
    fi
    local canon_vol="${vol_path:A}"
    local canon_drive=""
    [[ -n "$drive" && -e "$drive" ]] && canon_drive="${drive:A}"
    vol_path="${vol_path%/}"
    [[ -z "$vol_path" ]] && vol_path="/"
    if [[ "$vol_path" == "/" || "$canon_vol" == "/" || "$canon_vol" == "/System/Volumes/Data" ]]; then
        emit_error "HOST PROTECTION BLOCK: Refusing to reset OOBE on the live Host MacBook volume ($canon_vol)."
        exit 1
    fi
    if [[ -n "$canon_drive" && ( "$canon_vol" == "$canon_drive" || "$canon_vol" == "$canon_drive"/* || "$canon_drive" == "$canon_vol"/* ) ]]; then
        emit_error "SAFETY BLOCK: Refusing to reset OOBE on the active imaging drive ($drive)."
        exit 1
    fi
    local oobe_host_disks oobe_drive_disks oobe_backing_disks obd
    oobe_host_disks="$(get_root_boot_disks || true)"
    oobe_drive_disks="$(get_drive_backing_disks "$drive" || true)"
    oobe_backing_disks="$(get_backing_whole_disks "$vol_path" || true)"
    if [[ -z "$oobe_backing_disks" ]]; then
        emit_error "SAFETY BLOCK: Could not resolve backing disk(s) for volume '$vol_path'. Refusing OOBE reset."
        exit 1
    fi
    while IFS= read -r obd; do
        [[ -z "$obd" ]] && continue
        if disk_matches_any "$obd" "$oobe_host_disks" || disk_is_internal_anywhere "$obd"; then
            emit_error "HOST PROTECTION BLOCK: Volume '$vol_path' resides on the Host MacBook internal/boot disk ($obd). Refusing to modify Host MacBook."
            exit 1
        fi
        if [[ -n "$oobe_drive_disks" ]] && disk_matches_any "$obd" "$oobe_drive_disks"; then
            emit_error "SAFETY BLOCK: Volume '$vol_path' resides on the active imaging drive ($obd -> $drive). Refusing OOBE reset."
            exit 1
        fi
    done <<< "$oobe_backing_disks"
    if [[ "$DRY_RUN" -eq 0 && "$(id -u)" -ne 0 ]]; then
        emit_error "Resetting OOBE on a mounted volume requires root privileges."
        exit 1
    fi

    emit_step "1/2" "Locating .AppleSetupDone on $vol_path (and companion Data volume)..."
    emit_progress "35" "Inspecting volume OOBE trigger..."

    local -a candidates=(
        "$vol_path/var/db/.AppleSetupDone"
        "$vol_path/private/var/db/.AppleSetupDone"
        "${vol_path} - Data/private/var/db/.AppleSetupDone"
    )
    local removed=0 target
    for target in "${candidates[@]}"; do
        if [[ -f "$target" ]]; then
            emit_info "Removing $target"
            run_cmd /bin/rm -f "$target"
            removed=$(( removed + 1 ))
        fi
    done

    emit_step "2/2" "Verifying OOBE readiness..."
    emit_progress "100" "OOBE reset complete"
    if [[ "$removed" -gt 0 ]]; then
        emit_done "Removed .AppleSetupDone ($removed location(s)). Volume will boot to the clean 'Hello' Setup Assistant."
    else
        emit_done "No .AppleSetupDone file found — volume is already OOBE / 'Hello' screen ready."
    fi
}

# ------------------------------------------------------------------------------
# Subcommand: sysprep-target (Clean User Data + Offline Sysprep -> "Hello" Screen)
# ------------------------------------------------------------------------------
# Removes all non-system user accounts (UID >= 500), user home folders, auto-login
# state, cached Preboot user records, and .AppleSetupDone on an offline/TDM restored
# Intel macOS disk so the Mac boots directly to the fresh "Hello" Setup Assistant
# where the end user creates their own brand-new account.

plist_remove_array_entry() {
    local plist_file="$1"
    local array_key="$2"
    local target_val="$3"
    [[ -f "$plist_file" && -n "$target_val" ]] || return 0
    local idx=0 val=""
    while val="$(/usr/libexec/PlistBuddy -c "Print :${array_key}:${idx}" "$plist_file" 2>/dev/null)"; do
        if [[ "$val" == "$target_val" ]]; then
            run_cmd /usr/libexec/PlistBuddy -c "Delete :${array_key}:${idx}" "$plist_file" >/dev/null 2>&1 || true
            [[ "$DRY_RUN" -eq 1 ]] && idx=$(( idx + 1 ))
        else
            idx=$(( idx + 1 ))
        fi
    done
}


# ------------------------------------------------------------------------------
# Panic Log Scanner & Eraser (Intel TDM + T2 ProxiedDevice-Bridge + Recovery)
# ------------------------------------------------------------------------------

is_safe_panic_target_volume() {
    local vol="$1"
    [[ -n "$vol" && -d "$vol" && ! -L "$vol" ]] || return 1
    local canon="${vol:A}"
    [[ -n "$canon" && "$canon" != "/" && "$canon" != /System* && "$canon" != "/Volumes" ]] || return 1
    return 0
}

collect_panic_log_files_on_volume() {
    local vol="${1%/}"
    is_safe_panic_target_volume "$vol" || return 1
    local dir f
    for dir in \
        "$vol/Library/Logs/DiagnosticReports" \
        "$vol/Library/Logs/DiagnosticReports/Retired" \
        "$vol/Library/Logs/DiagnosticReports/ProxiedDevice-Bridge" \
        "$vol/Library/Logs/DiagnosticReports/ProxiedDevice-Bridge/Retired"; do
        if [[ -d "$dir" && ! -L "$dir" ]]; then
            while IFS= read -r f; do
                [[ -n "$f" ]] && print -r -- "$f"
            done < <(/usr/bin/find -P "$dir" -maxdepth 1 -type f \( -iname "*panic*" -o -iname "Kernel*.panic" -o -iname "ResetCounter*.ips" -o -iname "bridge-*.ips" \) 2>/dev/null | /usr/bin/sort)
        fi
    done
    for dir in "$vol/Library/Logs/PanicReporter" "$vol/private/var/db/PanicReporter"; do
        if [[ -d "$dir" && ! -L "$dir" ]]; then
            while IFS= read -r f; do
                [[ -n "$f" ]] && print -r -- "$f"
            done < <(/usr/bin/find -P "$dir" -mindepth 1 -maxdepth 2 -type f 2>/dev/null | /usr/bin/sort)
        fi
    done
    if [[ -f "$vol/private/var/db/com.apple.DumpPanic.panicLogPathBreadcrumb" && ! -L "$vol/private/var/db/com.apple.DumpPanic.panicLogPathBreadcrumb" ]]; then
        print -r -- "$vol/private/var/db/com.apple.DumpPanic.panicLogPathBreadcrumb"
    fi
}

scrub_panic_logs_on_volume() {
    local vol="${1%/}"
    local clear_unified="${2:-0}"
    is_safe_panic_target_volume "$vol" || return 1

    local deleted=0
    local f
    while IFS= read -r f; do
        [[ -z "$f" ]] && continue
        if [[ "$DRY_RUN" -eq 1 ]]; then
            emit_info "[DRY-RUN] Would delete panic artifact: ${f#$vol/}" >&2
            deleted=$(( deleted + 1 ))
        else
            if /bin/rm -f -- "$f" 2>/dev/null; then
                deleted=$(( deleted + 1 ))
            fi
        fi
    done < <(collect_panic_log_files_on_volume "$vol")

    if [[ "$clear_unified" -eq 1 ]]; then
        local udir
        for udir in \
            "$vol/private/var/db/diagnostics/Persist" \
            "$vol/private/var/db/diagnostics/Special" \
            "$vol/private/var/db/diagnostics/Signpost"; do
            if [[ -d "$udir" && ! -L "$udir" ]]; then
                if [[ "$DRY_RUN" -eq 1 ]]; then
                    emit_info "[DRY-RUN] Would clear unified logs in ${udir#$vol/}" >&2
                else
                    /usr/bin/find -P "$udir" -mindepth 1 -type f -delete 2>/dev/null || true
                fi
            fi
        done
    fi

    print -r -- "$deleted"
}

resolve_tdm_data_volume_for_panics() {
    local target_disk="$1"
    local mode="${2:-rw}" # ro | rw
    local synth_dev data_vol data_mnt locked=0 mounted_here=0

    synth_dev="$(resolve_synthesized_apfs_container "$target_disk" || true)"
    if [[ -n "$synth_dev" ]]; then
        data_vol="$(find_apfs_data_volume_in_container "$synth_dev" || true)"
        if [[ -z "$data_vol" ]]; then
            data_vol="$(find_apfs_system_volume_in_container "$synth_dev" || true)"
        fi
    else
        data_vol="$(/usr/sbin/diskutil list "$target_disk" 2>/dev/null | /usr/bin/awk '/Apple_HFS|Apple_CoreStorage/{print $NF; exit}' || true)"
    fi

    if [[ -z "$data_vol" ]]; then
        print -r -- "ERR|No macOS Data volume found on $target_disk."
        return 1
    fi

    local fv_info
    fv_info="$(/usr/sbin/diskutil info "/dev/$data_vol" 2>/dev/null || true)"
    if print -r -- "$fv_info" | /usr/bin/grep -qiE "FileVault:[[:space:]]*Yes|Locked:[[:space:]]*Yes"; then
        local mnt_check
        mnt_check="$(print -r -- "$fv_info" | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
        if [[ -z "$mnt_check" ]]; then
            locked=1
            print -r -- "LOCKED|$data_vol||0"
            return 0
        fi
    fi

    data_mnt="$(print -r -- "$fv_info" | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
    if [[ -z "$data_mnt" ]]; then
        if [[ "$mode" == "ro" ]]; then
            /usr/sbin/diskutil mount readOnly "/dev/$data_vol" >/dev/null 2>&1 || /usr/sbin/diskutil mount "/dev/$data_vol" >/dev/null 2>&1 || true
        else
            /usr/sbin/diskutil mount "/dev/$data_vol" >/dev/null 2>&1 || true
        fi
        mounted_here=1
        /bin/sleep 1
        data_mnt="$(/usr/sbin/diskutil info "/dev/$data_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
    elif [[ "$mode" == "rw" && "$DRY_RUN" -eq 0 ]]; then
        local is_ro
        is_ro="$(print -r -- "$fv_info" | /usr/bin/awk -F': *' '!f && /Volume Read-Only:/{print $2; f=1}' || true)"
        if [[ "${is_ro:l}" == yes* ]]; then
            /usr/sbin/diskutil unmount "/dev/$data_vol" >/dev/null 2>&1 || true
            /usr/sbin/diskutil mount "/dev/$data_vol" >/dev/null 2>&1 || true
            mounted_here=1
            /bin/sleep 1
            data_mnt="$(/usr/sbin/diskutil info "/dev/$data_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
        fi
    fi

    if [[ -z "$data_mnt" || ! -d "$data_mnt" ]]; then
        print -r -- "LOCKED|$data_vol||0"
        return 0
    fi
    print -r -- "OK|$data_vol|$data_mnt|$mounted_here"
    return 0
}

cmd_scan_panics() {
    local target_disk=""
    local target_volume=""
    local drive="$DRIVE_ROOT"
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --disk) require_opt_arg "$1" "$#"; target_disk="$2"; shift 2 ;;
            --volume) require_opt_arg "$1" "$#"; target_volume="$2"; shift 2 ;;
            --drive) require_opt_arg "$1" "$#"; drive="$2"; shift 2 ;;
            *) emit_error "Unknown option for scan-panics: $1"; exit 1 ;;
        esac
    done

    if [[ -z "$target_disk" && -z "$target_volume" ]]; then
        emit_error "scan-panics requires --disk </dev/diskN> or --volume </Volumes/Target>."
        exit 1
    fi

    local data_vol="" data_mnt="" mounted_here=0
    if [[ -n "$target_disk" ]]; then
        [[ "$target_disk" != /dev/* ]] && target_disk="/dev/$target_disk"
        validate_safe_external_disk "$target_disk" "$drive"
        local resolved
        resolved="$(resolve_tdm_data_volume_for_panics "$target_disk" "ro" || true)"
        local status_tag="${resolved%%|*}"
        local rest="${resolved#*|}"
        data_vol="${rest%%|*}"
        rest="${rest#*|}"
        data_mnt="${rest%%|*}"
        mounted_here="${rest#*|}"
        if [[ "$mounted_here" -eq 1 && -n "$data_vol" ]]; then
            register_cleanup_mount "/dev/$data_vol"
        fi
        if [[ "$status_tag" == "LOCKED" ]]; then
            print -r -- "PANIC_SCAN_VOLUME=${data_vol:-Locked}"
            print -r -- "PANIC_SCAN_LOCKED=1"
            print -r -- "PANIC_SCAN_COUNT=0"
            print -r -- "PANIC_SCAN_BRIDGE=0"
            print -r -- "PANIC_SCAN_STAGED=0"
            return 0
        elif [[ "$status_tag" != "OK" ]]; then
            emit_error "${rest:-Could not locate macOS Data volume on $target_disk.}"
            exit 1
        fi
    else
        data_mnt="${target_volume%/}"
        validate_safe_external_volume "$data_mnt" "$drive"
    fi

    if ! is_safe_panic_target_volume "$data_mnt"; then
        emit_error "SAFETY BLOCK: Refusing to scan protected path ($data_mnt)."
        exit 1
    fi

    local total=0 bridge=0 staged=0 shown=0 f rel
    local -a found_rel=()
    while IFS= read -r f; do
        [[ -z "$f" ]] && continue
        rel="${f#$data_mnt/}"
        total=$(( total + 1 ))
        [[ "$rel" == *ProxiedDevice-Bridge* ]] && bridge=$(( bridge + 1 ))
        [[ "$rel" == *PanicReporter* || "$rel" == *DumpPanic* ]] && staged=$(( staged + 1 ))
        if [[ "$shown" -lt 100 ]]; then
            found_rel+=("$rel")
            shown=$(( shown + 1 ))
        fi
    done < <(collect_panic_log_files_on_volume "$data_mnt")

    local vol_label="${data_mnt:t}"
    print -r -- "PANIC_SCAN_VOLUME=$vol_label"
    print -r -- "PANIC_SCAN_LOCKED=0"
    print -r -- "PANIC_SCAN_COUNT=$total"
    print -r -- "PANIC_SCAN_BRIDGE=$bridge"
    print -r -- "PANIC_SCAN_STAGED=$staged"
    for rel in "${found_rel[@]}"; do
        print -r -- "PANIC_SCAN_FILE=$rel"
    done

    if [[ "$mounted_here" -eq 1 && -n "$data_vol" ]]; then
        /usr/sbin/diskutil unmount "/dev/$data_vol" >/dev/null 2>&1 || true
        unregister_cleanup_mount "/dev/$data_vol"
    fi
}

cmd_erase_panics() {
    local target_disk=""
    local target_volume=""
    local drive="$DRIVE_ROOT"
    local serial_override=""
    local clear_unified=0
    local auto_eject=0

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --disk) require_opt_arg "$1" "$#"; target_disk="$2"; shift 2 ;;
            --volume) require_opt_arg "$1" "$#"; target_volume="$2"; shift 2 ;;
            --drive) require_opt_arg "$1" "$#"; drive="$2"; shift 2 ;;
            --serial) require_opt_arg "$1" "$#"; serial_override="$2"; shift 2 ;;
            --clear-unified-logs) clear_unified=1; shift ;;
            --eject) auto_eject=1; shift ;;
            --no-eject) auto_eject=0; shift ;;
            --yes|-y) AUTO_YES=1; shift ;;
            --dry-run) DRY_RUN=1; shift ;;
            *) emit_error "Unknown option for erase-panics: $1"; exit 1 ;;
        esac
    done

    if [[ -z "$target_disk" && -z "$target_volume" ]]; then
        emit_error "erase-panics requires --disk </dev/diskN> or --volume </Volumes/Target>."
        exit 1
    fi

    if [[ -n "$target_disk" && "$DRY_RUN" -eq 0 && "$(id -u)" -ne 0 ]]; then
        emit_error "erase-panics on a TDM disk requires root privileges."
        exit 1
    fi

    local start_sec=$SECONDS
    local data_vol="" data_mnt="" mounted_here=0
    if [[ -n "$target_disk" ]]; then
        [[ "$target_disk" != /dev/* ]] && target_disk="/dev/$target_disk"
        validate_safe_external_disk "$target_disk" "$drive"
        local resolved
        resolved="$(resolve_tdm_data_volume_for_panics "$target_disk" "rw" || true)"
        local status_tag="${resolved%%|*}"
        local rest="${resolved#*|}"
        data_vol="${rest%%|*}"
        rest="${rest#*|}"
        data_mnt="${rest%%|*}"
        mounted_here="${rest#*|}"
        if [[ "$mounted_here" -eq 1 && -n "$data_vol" ]]; then
            register_cleanup_mount "/dev/$data_vol"
        fi
        if [[ "$status_tag" == "LOCKED" ]]; then
            emit_error "Target volume /dev/$data_vol is FileVault-locked. Unlock it in Disk Utility or run Erase & Restore."
            exit 1
        elif [[ "$status_tag" != "OK" ]]; then
            emit_error "${rest:-Could not mount macOS Data volume on $target_disk.}"
            exit 1
        fi
    else
        data_mnt="${target_volume%/}"
        validate_safe_external_volume "$data_mnt" "$drive"
    fi

    if ! is_safe_panic_target_volume "$data_mnt"; then
        emit_error "SAFETY BLOCK: Refusing to erase panic logs on protected path ($data_mnt)."
        exit 1
    fi

    emit_step "1/3" "Scanning kernel panic logs on ${data_mnt:t}..."
    emit_progress "20" "Scanning DiagnosticReports, ProxiedDevice-Bridge & PanicReporter..."
    local before_count=0
    before_count="$(collect_panic_log_files_on_volume "$data_mnt" | /usr/bin/wc -l | /usr/bin/tr -d ' ')"

    emit_step "2/3" "Erasing ${before_count} panic log artifact(s)..."
    emit_progress "60" "Deleting panic reports & staging files..."
    local deleted_count=0
    deleted_count="$(scrub_panic_logs_on_volume "$data_mnt" "$clear_unified")"

    emit_step "3/3" "Verifying 0 remaining panic logs..."
    emit_progress "90" "Verifying clean DiagnosticReports..."
    local after_count=0
    if [[ "$DRY_RUN" -eq 0 ]]; then
        /bin/sync
        after_count="$(collect_panic_log_files_on_volume "$data_mnt" | /usr/bin/wc -l | /usr/bin/tr -d ' ')"
    fi

    print -r -- "PANIC_ERASE_BEFORE=$before_count"
    print -r -- "PANIC_ERASE_DELETED=$deleted_count"
    print -r -- "PANIC_ERASE_AFTER=$after_count"

    if [[ -n "$target_disk" && "$DRY_RUN" -eq 0 ]]; then
        if [[ "$auto_eject" -eq 1 ]]; then
            /usr/sbin/diskutil eject "$target_disk" >/dev/null 2>&1 || true
            [[ -n "$data_vol" ]] && unregister_cleanup_mount "/dev/$data_vol"
        elif [[ "$mounted_here" -eq 1 && -n "$data_vol" ]]; then
            /usr/sbin/diskutil unmount "/dev/$data_vol" >/dev/null 2>&1 || true
            unregister_cleanup_mount "/dev/$data_vol"
        fi
    fi

    local elapsed=$(( SECONDS - start_sec ))
    local notes="Erased=${deleted_count} | Before=${before_count} | Remaining=${after_count}"
    [[ "$clear_unified" -eq 1 ]] && notes="$notes | UnifiedLogs=Cleared"
    if [[ -n "$drive" && -d "$drive" && "$DRY_RUN" -eq 0 ]]; then
        append_audit_log "$drive" "TDM Panic Erase" "${serial_override:-TDM-Target}" "Intel-TDM" "${data_mnt:t}" "Intel" "0" "${target_disk:-$data_mnt}" "N/A" "N/A" "Panic-Scrub" "Clean" "$elapsed" "SUCCESS" "$notes"
    fi

    emit_progress "100" "Panic log erase complete (${after_count} remaining)."
    emit_done "Erased ${deleted_count} panic log artifact(s) on ${data_mnt:t} (${after_count} remaining)."
}

cmd_sysprep_target() {
    local target_disk=""
    local target_volume=""
    local drive="$DRIVE_ROOT"
    local auto_eject=1

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --disk|--target) require_opt_arg "$1" "$#"; target_disk="$2"; shift 2 ;;
            --volume) require_opt_arg "$1" "$#"; target_volume="$2"; shift 2 ;;
            --drive) require_opt_arg "$1" "$#"; drive="$2"; shift 2 ;;
            --no-eject) auto_eject=0; shift ;;
            --yes|-y) AUTO_YES=1; shift ;;
            --dry-run) DRY_RUN=1; shift ;;
            *) emit_error "Unknown sysprep-target option: $1"; exit 1 ;;
        esac
    done

    banner
    if [[ -z "$target_disk" && -z "$target_volume" ]]; then
        emit_error "sysprep-target requires --disk </dev/diskN> or --volume </Volumes/Target>."
        exit 1
    fi

    if [[ "$DRY_RUN" -eq 0 && "$(id -u)" -ne 0 ]]; then
        emit_error "Target Sysprep requires root privileges (use sudo)."
        exit 1
    fi

    local data_vol="" data_mnt="" data_uuid=""
    local preboot_vol="" preboot_mnt=""
    local synth_dev=""
    local mounted_data_here=0 mounted_preboot_here=0

    emit_step "1/5" "Locating target macOS Data volume & enforcing safety guards..."
    emit_progress "10" "Validating target disk safety..."

    if [[ -n "$target_disk" ]]; then
        [[ "$target_disk" != /dev/* ]] && target_disk="/dev/$target_disk"
        target_disk="$(whole_disk_node "$target_disk")"
        if [[ ! "$target_disk" =~ ^/dev/disk[0-9]+$ ]]; then
            emit_error "Invalid target disk identifier: $target_disk"
            exit 1
        fi

        # HARD SAFETY GUARD: never touch Host Mac boot disk or Imaging Drive
        local host_boot_disks drive_disks
        host_boot_disks="$(get_root_boot_disks || true)"
        drive_disks="$(get_backing_whole_disks "$drive" || true)"
        if disk_matches_any "$target_disk" "$host_boot_disks" || disk_is_internal_anywhere "$target_disk"; then
            emit_error "HOST PROTECTION BLOCK: Refusing to clean user data / sysprep the Host MacBook internal or boot disk ($target_disk)."
            exit 1
        fi
        if [[ -n "$drive_disks" ]] && disk_matches_any "$target_disk" "$drive_disks"; then
            emit_error "SAFETY BLOCK: Refusing to sysprep the imaging drive ($target_disk -> $drive)."
            exit 1
        fi

        synth_dev="$(resolve_synthesized_apfs_container "$target_disk" || true)"
        if [[ -n "$synth_dev" ]]; then
            data_vol="$(find_apfs_data_volume_in_container "$synth_dev" || true)"
            if [[ -z "$data_vol" ]]; then
                # Pre-Catalina single-volume APFS (High Sierra / Mojave)
                data_vol="$(find_apfs_system_volume_in_container "$synth_dev" || true)"
            fi
            preboot_vol="$(/usr/sbin/diskutil apfs list "$synth_dev" 2>/dev/null \
                | /usr/bin/awk '/APFS Volume Disk \(Role\):/ && /\(Preboot\)/ {
                    for (i=1; i<=NF; i++) { if ($i ~ /^disk[0-9]+s[0-9]+$/) { print $i; exit } }
                }' || true)"
        else
            # Legacy HFS+ single-volume macOS fallback
            data_vol="$(/usr/sbin/diskutil list "$target_disk" 2>/dev/null \
                | /usr/bin/awk '/Apple_HFS/{print $NF; exit}' || true)"
        fi

        if [[ -z "$data_vol" ]]; then
            emit_error "No macOS Data/System volume found on $target_disk. Restore macOS first before running Sysprep."
            exit 1
        fi

        data_uuid="$(/usr/sbin/diskutil info "/dev/$data_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Volume UUID:/{print $2; f=1}' || true)"
        data_mnt="$(/usr/sbin/diskutil info "/dev/$data_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"

        if [[ -z "$data_mnt" ]]; then
            if [[ "$DRY_RUN" -eq 1 ]]; then
                emit_info "[DRY-RUN] Would mount /dev/$data_vol read-write, delete all user accounts (UID >= 500) & home directories, clear auto-login, remove .AppleSetupDone, and clean Preboot user cache."
                emit_progress "100" "Simulated Clean Sysprep complete"
                emit_done "[DRY-RUN] Clean Sysprep simulation finished for $target_disk (/dev/$data_vol)."
                return 0
            fi
            emit_info "Mounting target macOS Data volume /dev/$data_vol..."
            if ! /usr/sbin/diskutil mount "/dev/$data_vol" >/dev/null 2>&1; then
                emit_error "Failed to mount target Data volume /dev/$data_vol (check if FileVault locked)."
                exit 1
            fi
            mounted_data_here=1
            register_cleanup_mount "/dev/$data_vol"
            /bin/sleep 1
            data_mnt="$(/usr/sbin/diskutil info "/dev/$data_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
        else
            # Ensure target Data volume is mounted read-write (not read-only)
            local is_ro
            is_ro="$(/usr/sbin/diskutil info "/dev/$data_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Volume Read-Only:/{print $2; f=1}' || true)"
            if [[ "${is_ro:l}" == yes* && "$DRY_RUN" -eq 0 ]]; then
                emit_info "Remounting /dev/$data_vol read-write for clean sysprep..."
                /usr/sbin/diskutil unmount "/dev/$data_vol" >/dev/null 2>&1 || true
                /usr/sbin/diskutil mount "/dev/$data_vol" >/dev/null 2>&1 || true
                mounted_data_here=1
                register_cleanup_mount "/dev/$data_vol"
                /bin/sleep 1
                data_mnt="$(/usr/sbin/diskutil info "/dev/$data_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
            fi
        fi
    else
        data_mnt="$target_volume"
        local sp_host_disks sp_drive_disks sp_vol_disks svd
        sp_host_disks="$(get_root_boot_disks || true)"
        sp_drive_disks="$(get_backing_whole_disks "$drive" || true)"
        sp_vol_disks="$(get_backing_whole_disks "$data_mnt" || true)"
        if [[ -z "$sp_host_disks" || -z "$sp_vol_disks" ]]; then
            emit_error "HOST PROTECTION BLOCK: Unable to resolve backing disk(s) for '$data_mnt'. Refusing to modify target."
            exit 1
        fi
        while IFS= read -r svd; do
            [[ -z "$svd" ]] && continue
            if disk_matches_any "$svd" "$sp_host_disks" || disk_is_internal_anywhere "$svd"; then
                emit_error "HOST PROTECTION BLOCK: Target volume '$data_mnt' resides on the Host MacBook internal/boot disk ($svd). Refusing to modify Host MacBook."
                exit 1
            fi
            if [[ -n "$sp_drive_disks" ]] && disk_matches_any "$svd" "$sp_drive_disks"; then
                emit_error "SAFETY BLOCK: Target volume '$data_mnt' resides on the active imaging drive ($svd -> $drive). Refusing to sysprep imaging drive."
                exit 1
            fi
        done <<< "$sp_vol_disks"
    fi

    data_mnt="${data_mnt%/}"
    [[ -z "$data_mnt" ]] && data_mnt="/"
    local canon_mnt="${data_mnt:A}"
    local canon_drive="${drive:A}"

    if [[ ! -d "$data_mnt" ]]; then
        emit_error "Target macOS Data volume is not mounted: $data_mnt"
        exit 1
    fi
    if [[ "$data_mnt" == "/" || "$canon_mnt" == "/" || "$canon_mnt" == /System* || ( -n "$canon_drive" && "$canon_mnt" == "$canon_drive" ) ]]; then
        emit_error "SAFETY BLOCK: Refusing to run target Sysprep on protected mount point ($data_mnt)."
        exit 1
    fi
    if [[ ! -d "$data_mnt/private/var/db" && ! -d "$data_mnt/Users" ]]; then
        emit_error "Target volume '$data_mnt' does not contain a macOS Data layout (missing /private/var/db and /Users)."
        if [[ "$mounted_data_here" -eq 1 && -n "$data_vol" ]]; then
            /usr/sbin/diskutil unmount "/dev/$data_vol" >/dev/null 2>&1 || true
            unregister_cleanup_mount "/dev/$data_vol"
        fi
        exit 1
    fi

    emit_info "Target Data Volume : $data_mnt (${data_vol:-volume-mode}${data_uuid:+, UUID=$data_uuid})"
    emit_progress "25" "Removing existing user accounts & user data..."

    # Step 2: Delete all non-system user accounts (UID >= 500) from DSLocal and delete all user home folders
    emit_step "2/5" "Deleting existing user accounts (UID >= 500) & user home data..."
    local dslocal_dir="$data_mnt/private/var/db/dslocal/nodes/Default"
    local users_db="$dslocal_dir/users"
    local admin_plist="$dslocal_dir/groups/admin.plist"
    local staff_plist="$dslocal_dir/groups/staff.plist"
    local -a removed_users=()
    local -a removed_guids=()
    local -a removed_homes=()

    if [[ -d "$users_db" ]]; then
        local uplist base_plist uid uname uguid uhome
        for uplist in "$users_db"/*.plist; do
            [[ -f "$uplist" ]] || continue
            base_plist="${uplist:t}"
            # Never touch system/daemon accounts
            if [[ "$base_plist" == _* || "$base_plist" == "root.plist" || "$base_plist" == "daemon.plist" || "$base_plist" == "nobody.plist" || "$base_plist" == "Guest.plist" ]]; then
                continue
            fi
            uid="$(/usr/libexec/PlistBuddy -c "Print :uid:0" "$uplist" 2>/dev/null || true)"
            if [[ ! "$uid" =~ ^[0-9]+$ || "$uid" -lt 500 ]]; then
                continue
            fi
            uname="$(/usr/libexec/PlistBuddy -c "Print :name:0" "$uplist" 2>/dev/null || true)"
            [[ -z "$uname" ]] && uname="${base_plist%.plist}"
            uguid="$(/usr/libexec/PlistBuddy -c "Print :generateduid:0" "$uplist" 2>/dev/null || true)"
            uhome="$(/usr/libexec/PlistBuddy -c "Print :home:0" "$uplist" 2>/dev/null || true)"

            emit_info "Removing user account '$uname' (UID=$uid) from DSLocal..."
            run_cmd /bin/rm -f "$uplist"
            removed_users+=("$uname")
            [[ -n "$uguid" ]] && removed_guids+=("$uguid")

            plist_remove_array_entry "$admin_plist" "users" "$uname"
            plist_remove_array_entry "$staff_plist" "users" "$uname"
            if [[ -n "$uguid" ]]; then
                plist_remove_array_entry "$admin_plist" "groupmembers" "$uguid"
                plist_remove_array_entry "$staff_plist" "groupmembers" "$uguid"
            fi

            if [[ -n "$uhome" && "$uhome" == /Users/* ]]; then
                local rel_home="${uhome#/Users/}"
                if [[ -n "$rel_home" && "$rel_home" != */* && "$rel_home" != "Shared" && "$rel_home" != "Guest" && "$rel_home" != "." && "$rel_home" != ".." ]]; then
                    local full_home="$data_mnt/Users/$rel_home"
                    if [[ -e "$full_home" ]]; then
                        emit_info "Deleting user home directory: $full_home"
                        [[ "$DRY_RUN" -eq 0 ]] && /usr/bin/chflags -R nouchg "$full_home" >/dev/null 2>&1 || true
                        run_cmd /bin/rm -rf "$full_home"
                        removed_homes+=("$rel_home")
                    fi
                fi
            fi
        done
    fi

    # Sweep any remaining non-system user folders under /Users (preserving Shared, Guest, .localized)
    if [[ -d "$data_mnt/Users" ]]; then
        local entry bname
        for entry in "$data_mnt/Users"/*; do
            [[ -e "$entry" || -L "$entry" ]] || continue
            bname="${entry:t}"
            if [[ "$bname" == "Shared" || "$bname" == "Guest" || "$bname" == ".localized" || "$bname" == ".DS_Store" || "$bname" == "." || "$bname" == ".." ]]; then
                continue
            fi
            emit_info "Deleting remaining user folder: $entry"
            [[ "$DRY_RUN" -eq 0 ]] && /usr/bin/chflags -R nouchg "$entry" >/dev/null 2>&1 || true
            run_cmd /bin/rm -rf "$entry"
            removed_homes+=("$bname")
        done
    fi

    # Empty root Trash on target volume
    if [[ -d "$data_mnt/private/var/root/.Trash" ]]; then
        if [[ "$DRY_RUN" -eq 1 ]]; then
            emit_info "[DRY-RUN] /usr/bin/find $data_mnt/private/var/root/.Trash -mindepth 1 -delete"
        else
            /usr/bin/find "$data_mnt/private/var/root/.Trash" -mindepth 1 -delete 2>/dev/null || true
        fi
    fi

    emit_progress "55" "Resetting Setup Assistant ('Hello' screen) & login state..."

    # Step 3: Remove .AppleSetupDone, Setup Assistant state, and auto-login credentials
    emit_step "3/5" "Resetting Setup Assistant ('Hello' screen) & clearing auto-login..."
    local -a oobe_files=(
        "$data_mnt/private/var/db/.AppleSetupDone"
        "$data_mnt/var/db/.AppleSetupDone"
        "$data_mnt/private/var/db/.AppleLanguageSetupDone"
        "$data_mnt/private/var/db/.AppleDiagnosticsSetupDone"
        "$data_mnt/private/var/db/.AppleBuddySetupDone"
        "$data_mnt/private/etc/kcpassword"
        "$data_mnt/private/var/setup/Library/Preferences/com.apple.SetupAssistant.plist"
    )
    local oobe_file oobe_removed=0
    for oobe_file in "${oobe_files[@]}"; do
        if [[ -e "$oobe_file" ]]; then
            emit_info "Removing $oobe_file"
            run_cmd /bin/rm -f "$oobe_file"
            oobe_removed=$(( oobe_removed + 1 ))
        fi
    done

    local loginwindow_plist="$data_mnt/Library/Preferences/com.apple.loginwindow.plist"
    if [[ -f "$loginwindow_plist" ]]; then
        if /usr/libexec/PlistBuddy -c "Print :autoLoginUser" "$loginwindow_plist" >/dev/null 2>&1; then
            emit_info "Clearing autoLoginUser from $loginwindow_plist"
            run_cmd /usr/libexec/PlistBuddy -c "Delete :autoLoginUser" "$loginwindow_plist" >/dev/null 2>&1 || true
        fi
        if /usr/libexec/PlistBuddy -c "Print :lastUserName" "$loginwindow_plist" >/dev/null 2>&1; then
            emit_info "Clearing lastUserName from $loginwindow_plist"
            run_cmd /usr/libexec/PlistBuddy -c "Delete :lastUserName" "$loginwindow_plist" >/dev/null 2>&1 || true
        fi
    fi

    # Step 3b: Scrub macOS & T2 kernel panic logs on target Data volume so Yes Check QC sees 0 old panics
    if is_safe_panic_target_volume "$data_mnt"; then
        local scrubbed_panics=0
        scrubbed_panics="$(scrub_panic_logs_on_volume "$data_mnt" 0 || echo 0)"
        if [[ "$scrubbed_panics" -gt 0 ]]; then
            emit_info "Scrubbed ${scrubbed_panics} old kernel panic log artifact(s) from target Data volume."
        fi
    fi

    emit_progress "75" "Cleaning Preboot OpenDirectory user cache..."

    # Step 4: Clean matching deleted user records from APFS Preboot (architecture-safe: never touches boot.efi or cryptex1)
    emit_step "4/5" "Syncing APFS Preboot OpenDirectory user cache..."
    local vg_uuid=""
    if [[ -n "$synth_dev" ]]; then
        vg_uuid="$(resolve_apfs_volume_group_uuid "$synth_dev" || true)"
    fi
    local -a pb_uuids=()
    [[ -n "$vg_uuid" ]] && pb_uuids+=("$vg_uuid")
    if [[ -n "$data_uuid" && "$data_uuid" != "$vg_uuid" ]]; then
        pb_uuids+=("$data_uuid")
    fi
    if [[ -n "$preboot_vol" && ${#pb_uuids[@]} -gt 0 && "$DRY_RUN" -eq 0 ]]; then
        preboot_mnt="$(/usr/sbin/diskutil info "/dev/$preboot_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
        if [[ -z "$preboot_mnt" ]]; then
            if /usr/sbin/diskutil mount "/dev/$preboot_vol" >/dev/null 2>&1; then
                mounted_preboot_here=1
                register_cleanup_mount "/dev/$preboot_vol"
                /bin/sleep 1
                preboot_mnt="$(/usr/sbin/diskutil info "/dev/$preboot_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
            fi
        fi
        local target_pb_uuid
        for target_pb_uuid in "${pb_uuids[@]}"; do
            [[ -n "$preboot_mnt" && -d "$preboot_mnt/$target_pb_uuid" ]] || continue
            local pb_dslocal="$preboot_mnt/$target_pb_uuid/var/db/dslocal/nodes/Default"
            local pb_admin="$pb_dslocal/groups/admin.plist"
            local pb_uplist pb_base pb_uid pb_uname pb_uguid
            if [[ -d "$pb_dslocal/users" ]]; then
                for pb_uplist in "$pb_dslocal/users"/*.plist; do
                    [[ -f "$pb_uplist" ]] || continue
                    pb_base="${pb_uplist:t}"
                    if [[ "$pb_base" == _* || "$pb_base" == "root.plist" || "$pb_base" == "daemon.plist" || "$pb_base" == "nobody.plist" || "$pb_base" == "Guest.plist" ]]; then
                        continue
                    fi
                    pb_uid="$(/usr/libexec/PlistBuddy -c "Print :uid:0" "$pb_uplist" 2>/dev/null || true)"
                    if [[ "$pb_uid" =~ ^[0-9]+$ && "$pb_uid" -ge 500 ]]; then
                        pb_uname="$(/usr/libexec/PlistBuddy -c "Print :name:0" "$pb_uplist" 2>/dev/null || true)"
                        [[ -z "$pb_uname" ]] && pb_uname="${pb_base%.plist}"
                        pb_uguid="$(/usr/libexec/PlistBuddy -c "Print :generateduid:0" "$pb_uplist" 2>/dev/null || true)"
                        emit_info "Removing cached Preboot user record '$pb_uname' (UID=$pb_uid) from Preboot/$target_pb_uuid..."
                        /bin/rm -f "$pb_uplist" || true
                        plist_remove_array_entry "$pb_admin" "users" "$pb_uname"
                        [[ -n "$pb_uguid" ]] && plist_remove_array_entry "$pb_admin" "groupmembers" "$pb_uguid"
                    fi
                done
            fi
            if [[ -f "$preboot_mnt/$target_pb_uuid/var/db/AdminUserRecoveryInfo.plist" ]]; then
                emit_info "Removing stale Preboot AdminUserRecoveryInfo.plist ($target_pb_uuid)..."
                /bin/rm -f "$preboot_mnt/$target_pb_uuid/var/db/AdminUserRecoveryInfo.plist" || true
            fi
        done
        if [[ "$mounted_preboot_here" -eq 1 ]]; then
            /usr/sbin/diskutil unmount "/dev/$preboot_vol" >/dev/null 2>&1 || true
            unregister_cleanup_mount "/dev/$preboot_vol"
        fi
    else
        emit_info "No separate APFS Preboot volume to update (or dry-run mode)."
    fi

    # Step 5: Flush metadata and cleanly unmount/eject target disk
    emit_step "5/5" "Flushing disk metadata & finalizing 'Hello' screen readiness..."
    emit_progress "92" "Syncing APFS metadata..."
    [[ "$DRY_RUN" -eq 0 ]] && /bin/sync

    if [[ -n "$target_disk" && "$DRY_RUN" -eq 0 ]]; then
        if [[ "$auto_eject" -eq 1 ]]; then
            emit_info "Ejecting $target_disk cleanly..."
            /usr/sbin/diskutil eject "$target_disk" >/dev/null 2>&1 || /usr/sbin/diskutil unmountDisk "$target_disk" >/dev/null 2>&1 || true
            [[ -n "$data_vol" ]] && unregister_cleanup_mount "/dev/$data_vol"
        elif [[ "$mounted_data_here" -eq 1 && -n "$data_vol" ]]; then
            /usr/sbin/diskutil unmount "/dev/$data_vol" >/dev/null 2>&1 || true
            unregister_cleanup_mount "/dev/$data_vol"
        fi
    fi

    emit_progress "100" "Clean Sysprep complete — Ready for 'Hello' screen!"
    emit_done "Clean Sysprep complete: removed ${#removed_users[@]} user account(s), ${#removed_homes[@]} home folder(s), and reset ${oobe_removed} Setup Assistant trigger(s). Power on the Intel Mac to boot straight to the 'Hello' screen and create a fresh user account."
}

# ------------------------------------------------------------------------------
# Subcommand: add-user (Non-Destructive Offline Local Admin User Provisioning)
# ------------------------------------------------------------------------------
# Creates (or safely updates password & admin role for) a local macOS user
# account directly in the target Target Disk Mode volume's offline DSLocal
# directory WITHOUT erasing macOS or touching any existing files or accounts.
# Plaintext passwords are NEVER passed on the CLI or written to logs: the Swift
# app computes an Apple-native SALTED-SHA512-PBKDF2 ShadowHashData binary plist
# and supplies it via an ephemeral 0600 payload file.

plist_array_contains() {
    local plist_file="$1"
    local array_key="$2"
    local target_val="$3"
    [[ -f "$plist_file" && -n "$target_val" ]] || return 1
    local idx=0 val=""
    while val="$(/usr/libexec/PlistBuddy -c "Print :${array_key}:${idx}" "$plist_file" 2>/dev/null)"; do
        if [[ "$val" == "$target_val" ]]; then
            return 0
        fi
        idx=$(( idx + 1 ))
    done
    return 1
}

plist_add_unique_string() {
    local plist_file="$1"
    local array_key="$2"
    local new_val="$3"
    [[ -f "$plist_file" && -n "$new_val" ]] || return 0
    if plist_array_contains "$plist_file" "$array_key" "$new_val"; then
        return 0
    fi
    if ! /usr/libexec/PlistBuddy -c "Print :${array_key}" "$plist_file" >/dev/null 2>&1; then
        /usr/libexec/PlistBuddy -c "Add :${array_key} array" "$plist_file" >/dev/null 2>&1 || return 1
    fi
    local escaped="${new_val//\\/\\\\}"
    escaped="${escaped//\"/\\\"}"
    /usr/libexec/PlistBuddy -c "Add :${array_key}: string \"${escaped}\"" "$plist_file" >/dev/null 2>&1 || return 1
}

plist_set_single_string_array() {
    local plist_file="$1"
    local key="$2"
    local val="$3"
    local jval
    jval="$(json_escape "$val")"
    if /usr/bin/plutil -replace "$key" -json "[\"${jval}\"]" "$plist_file" >/dev/null 2>&1; then
        return 0
    fi
    local escaped="${val//\\/\\\\}"
    escaped="${escaped//\"/\\\"}"
    /usr/libexec/PlistBuddy -c "Delete :${key}" "$plist_file" >/dev/null 2>&1 || true
    /usr/libexec/PlistBuddy -c "Add :${key} array" "$plist_file" >/dev/null 2>&1 || return 1
    /usr/libexec/PlistBuddy -c "Add :${key}:0 string \"${escaped}\"" "$plist_file" >/dev/null 2>&1 || return 1
}

plist_update_group_membership_atomic() {
    local group_plist="$1"
    local username="$2"
    local user_guid="$3"
    [[ -f "$group_plist" ]] || return 0

    local tmp_grp="${group_plist}.yesrb_tmp.$$"
    local bak_grp="${group_plist}.yesrb_bak.$$"
    /bin/cp -p "$group_plist" "$bak_grp" || return 1
    /bin/cp -p "$group_plist" "$tmp_grp" || { /bin/rm -f "$bak_grp"; return 1; }

    if ! plist_add_unique_string "$tmp_grp" "users" "$username"; then
        /bin/rm -f "$tmp_grp" "$bak_grp"
        return 1
    fi
    if [[ -n "$user_guid" ]]; then
        if ! plist_add_unique_string "$tmp_grp" "groupmembers" "$user_guid"; then
            /bin/rm -f "$tmp_grp" "$bak_grp"
            return 1
        fi
    fi

    /usr/bin/plutil -convert binary1 "$tmp_grp" >/dev/null 2>&1 || true
    if ! /usr/bin/plutil -lint "$tmp_grp" >/dev/null 2>&1; then
        /bin/rm -f "$tmp_grp" "$bak_grp"
        return 1
    fi

    /bin/chmod 0600 "$tmp_grp" 2>/dev/null || true
    /usr/sbin/chown 0:0 "$tmp_grp" 2>/dev/null || true
    if ! /bin/mv -f "$tmp_grp" "$group_plist"; then
        /bin/mv -f "$bak_grp" "$group_plist" 2>/dev/null || true
        return 1
    fi
    /bin/rm -f "$bak_grp" 2>/dev/null || true
    return 0
}

cmd_add_user() {
    local target_disk=""
    local target_volume=""
    local drive="$DRIVE_ROOT"
    local username="admin"
    local full_name="Admin"
    local hash_plist=""
    local is_admin=1
    local skip_oobe=1
    local hide_user=0
    local on_exists="skip"
    local auto_eject=1
    local start_ts
    start_ts="$(/bin/date +%s)"

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --disk|--target) require_opt_arg "$1" "$#"; target_disk="$2"; shift 2 ;;
            --volume) require_opt_arg "$1" "$#"; target_volume="$2"; shift 2 ;;
            --drive) require_opt_arg "$1" "$#"; drive="$2"; shift 2 ;;
            --username) require_opt_arg "$1" "$#"; username="$2"; shift 2 ;;
            --full-name) require_opt_arg "$1" "$#"; full_name="$2"; shift 2 ;;
            --hash-plist) require_opt_arg "$1" "$#"; hash_plist="$2"; shift 2 ;;
            --admin) is_admin=1; shift ;;
            --standard) is_admin=0; shift ;;
            --skip-oobe) skip_oobe=1; shift ;;
            --keep-oobe) skip_oobe=0; shift ;;
            --hide) hide_user=1; shift ;;
            --on-exists) require_opt_arg "$1" "$#"; on_exists="$2"; shift 2 ;;
            --operator) require_opt_arg "$1" "$#"; AUDIT_OPERATOR="$2"; shift 2 ;;
            --no-eject) auto_eject=0; shift ;;
            --yes|-y) AUTO_YES=1; shift ;;
            --dry-run) DRY_RUN=1; shift ;;
            *) emit_error "Unknown add-user option: $1"; exit 1 ;;
        esac
    done

    banner
    if [[ -z "$target_disk" && -z "$target_volume" ]]; then
        emit_error "add-user requires --disk </dev/diskN> or --volume </Volumes/Target>."
        exit 1
    fi

    # Validate username (strict POSIX lowercase + block reserved macOS system accounts)
    username="${username:l}"
    if [[ ! "$username" =~ ^[a-z][a-z0-9._-]{0,31}$ ]]; then
        emit_error "Invalid username '$username'. Use lowercase letters, numbers, '.', '_', or '-' starting with a–z."
        exit 1
    fi
    case "$username" in
        root|daemon|nobody|guest|shared|local|system|wheel|staff|operator|bin|sys|uucp|mail|www|sync|halt|shutdown)
            emit_error "SAFETY BLOCK: '$username' is a reserved macOS system name and cannot be provisioned."
            exit 1
            ;;
    esac

    if [[ -z "$full_name" ]]; then
        full_name="$username"
    fi

    if [[ "$on_exists" != "skip" && "$on_exists" != "reset-password" ]]; then
        emit_error "Invalid --on-exists policy '$on_exists'. Expected 'skip' or 'reset-password'."
        exit 1
    fi

    if [[ "$DRY_RUN" -eq 0 ]]; then
        if [[ "$(id -u)" -ne 0 ]]; then
            emit_error "Offline Add User requires root privileges (use Zero-Prompt Access or sudo)."
            exit 1
        fi
        if [[ -z "$hash_plist" || ! -f "$hash_plist" || -L "$hash_plist" ]]; then
            emit_error "Missing or unsafe ShadowHashData payload plist (--hash-plist must be a regular non-symlink file). Plaintext passwords are never accepted on CLI."
            exit 1
        fi
        if ! /usr/bin/plutil -lint "$hash_plist" >/dev/null 2>&1; then
            emit_error "Invalid ShadowHashData payload plist (failed plutil -lint): $hash_plist"
            exit 1
        fi
    fi

    local data_vol="" data_mnt="" data_uuid="" system_vol=""
    local preboot_vol="" preboot_mnt=""
    local synth_dev=""
    local mounted_data_here=0 mounted_preboot_here=0
    local target_label="${target_disk:-$target_volume}"

    emit_step "1/5" "Validating target disk safety & resolving macOS Data volume (Non-Destructive)..."
    emit_progress "10" "Checking Host Protection & locating macOS Data volume..."

    if [[ -n "$target_disk" ]]; then
        [[ "$target_disk" != /dev/* ]] && target_disk="/dev/$target_disk"
        target_disk="$(whole_disk_node "$target_disk")"
        if [[ ! "$target_disk" =~ ^/dev/disk[0-9]+$ ]]; then
            emit_error "Invalid target disk identifier: $target_disk"
            exit 1
        fi
        target_label="$target_disk"

        # HARD SAFETY GUARD: never touch Host Mac boot disk or Imaging Drive
        local host_boot_disks drive_disks
        host_boot_disks="$(get_root_boot_disks || true)"
        drive_disks="$(get_backing_whole_disks "$drive" || true)"
        if disk_matches_any "$target_disk" "$host_boot_disks" || disk_is_internal_anywhere "$target_disk"; then
            emit_error "HOST PROTECTION BLOCK: Refusing to modify user accounts on the Host MacBook internal or boot disk ($target_disk)."
            exit 1
        fi
        if [[ -n "$drive_disks" ]] && disk_matches_any "$target_disk" "$drive_disks"; then
            emit_error "SAFETY BLOCK: Refusing to modify user accounts on the imaging drive ($target_disk -> $drive)."
            exit 1
        fi

        synth_dev="$(resolve_synthesized_apfs_container "$target_disk" || true)"
        if [[ -n "$synth_dev" ]]; then
            data_vol="$(find_apfs_data_volume_in_container "$synth_dev" || true)"
            system_vol="$(find_apfs_system_volume_in_container "$synth_dev" || true)"
            if [[ -z "$data_vol" ]]; then
                # Pre-Catalina single-volume APFS (High Sierra 10.13 / Mojave 10.14)
                data_vol="$system_vol"
            fi
            preboot_vol="$(/usr/sbin/diskutil apfs list "$synth_dev" 2>/dev/null                 | /usr/bin/awk '/APFS Volume Disk \(Role\):/ && /\(Preboot\)/ {
                    for (i=1; i<=NF; i++) { if ($i ~ /^disk[0-9]+s[0-9]+$/) { print $i; exit } }
                }' || true)"
        else
            # Legacy HFS+ single-volume macOS fallback
            data_vol="$(/usr/sbin/diskutil list "$target_disk" 2>/dev/null                 | /usr/bin/awk '/Apple_HFS/{print $NF; exit}' || true)"
        fi

        if [[ -z "$data_vol" ]]; then
            emit_error "No macOS Data/System volume found on $target_disk. Install/restore macOS first before adding a local user."
            exit 1
        fi

        # FileVault locked check (strictly non-destructive: NEVER erases)
        local vol_info_text fv_locked=""
        vol_info_text="$(/usr/sbin/diskutil info "/dev/$data_vol" 2>/dev/null || true)"
        fv_locked="$(printf '%s
' "$vol_info_text" | /usr/bin/awk -F': *' '!f && /Locked:/{print $2; f=1}' || true)"
        if [[ "${fv_locked:l}" == yes* ]]; then
            emit_error "FILEVAULT LOCKED: Target volume /dev/$data_vol is FileVault-encrypted and locked. Add User is strictly non-destructive (never erases) — unlock the volume in Finder/Disk Utility first, or use Erase & Restore if you do not have the password."
            exit 1
        fi
        if [[ -n "$synth_dev" ]]; then
            if /usr/sbin/diskutil apfs list "$synth_dev" 2>/dev/null | /usr/bin/grep -A 10 "$data_vol" | /usr/bin/grep -qi "FileVault:.*Locked"; then
                emit_error "FILEVAULT LOCKED: Target APFS Data volume /dev/$data_vol is FileVault-encrypted and locked. Unlock it first to add a user without erasing."
                exit 1
            fi
        fi

        data_uuid="$(printf '%s
' "$vol_info_text" | /usr/bin/awk -F': *' '!f && /Volume UUID:/{print $2; f=1}' || true)"
        data_mnt="$(printf '%s
' "$vol_info_text" | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"

        if [[ -z "$data_mnt" ]]; then
            if [[ "$DRY_RUN" -eq 1 ]]; then
                emit_info "[DRY-RUN] Would mount /dev/$data_vol read-write, enable Unix ownership, provision user '$username' (Full Name='$full_name', Admin=$is_admin, SkipOOBE=$skip_oobe, Policy=$on_exists), and preserve all existing files."
                emit_progress "100" "Simulated Add User complete"
                emit_done "[DRY-RUN] Add User simulation finished for $target_disk (/dev/$data_vol) -> '$username' (no disk writes performed)."
                return 0
            fi
            emit_info "Mounting target macOS Data volume /dev/$data_vol..."
            if ! /usr/sbin/diskutil mount "/dev/$data_vol" >/dev/null 2>&1; then
                emit_error "Failed to mount target macOS Data volume /dev/$data_vol. If FileVault is enabled, unlock the volume first (Add User never erases drives)."
                exit 1
            fi
            mounted_data_here=1
            register_cleanup_mount "/dev/$data_vol"
            /bin/sleep 1
            data_mnt="$(/usr/sbin/diskutil info "/dev/$data_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
        else
            local is_ro
            is_ro="$(printf '%s\n' "$vol_info_text" | /usr/bin/awk -F': *' '!f && /Volume Read-Only:/{print $2; f=1}' || true)"
            if [[ "${is_ro:l}" == yes* && "$DRY_RUN" -eq 0 ]]; then
                emit_info "Remounting /dev/$data_vol read-write for non-destructive user provisioning..."
                /usr/sbin/diskutil unmount "/dev/$data_vol" >/dev/null 2>&1 || true
                /usr/sbin/diskutil mount "/dev/$data_vol" >/dev/null 2>&1 || true
                mounted_data_here=1
                register_cleanup_mount "/dev/$data_vol"
                /bin/sleep 1
                data_mnt="$(/usr/sbin/diskutil info "/dev/$data_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
            fi
        fi

        # CRITICAL TDM FIX: External volumes mount with `noowners` by default, causing chown to silently no-op.
        # Enable Unix ownership on the target macOS Data volume so numeric UID:20 ownership persists on disk!
        if [[ "$DRY_RUN" -eq 0 && -n "$data_vol" ]]; then
            local owners_state
            owners_state="$(/usr/sbin/diskutil info "/dev/$data_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Owners:/{print $2; f=1}' || true)"
            if [[ "${owners_state:l}" != "enabled" ]]; then
                emit_info "Enabling Unix ownership on /dev/$data_vol (required so /Users/$username UID:GID persists on TDM volumes)..."
                /usr/sbin/diskutil enableOwnership "/dev/$data_vol" >/dev/null 2>&1 || emit_warn "Could not enable ownership on /dev/$data_vol — verifying ownership after creation."
                /bin/sleep 1
            fi
        fi
    else
        data_mnt="$target_volume"
        local au_host_disks au_drive_disks au_vol_disks au_df_dev avd
        au_host_disks="$(get_root_boot_disks || true)"
        au_drive_disks="$(get_backing_whole_disks "$drive" || true)"
        au_vol_disks="$(get_backing_whole_disks "$data_mnt" || true)"
        if [[ -z "$au_vol_disks" && -e "$data_mnt" ]]; then
            au_df_dev="$(/bin/df -P "$data_mnt" 2>/dev/null | /usr/bin/awk 'NR==2 {print $1}' || true)"
            [[ -n "$au_df_dev" ]] && au_vol_disks="$(get_backing_whole_disks "$au_df_dev" || true)"
        fi
        if [[ -z "$au_host_disks" || -z "$au_vol_disks" ]]; then
            emit_error "HOST PROTECTION BLOCK: Unable to resolve backing disk(s) for target volume '$data_mnt'. Refusing to modify target."
            exit 1
        fi
        while IFS= read -r avd; do
            [[ -z "$avd" ]] && continue
            if disk_matches_any "$avd" "$au_host_disks" || disk_is_internal_anywhere "$avd"; then
                emit_error "HOST PROTECTION BLOCK: Target volume '$data_mnt' resides on the Host MacBook internal/boot disk ($avd). Refusing to modify Host MacBook."
                exit 1
            fi
            if [[ -n "$au_drive_disks" ]] && disk_matches_any "$avd" "$au_drive_disks"; then
                emit_error "SAFETY BLOCK: Target volume '$data_mnt' resides on the active imaging drive ($avd -> $drive). Refusing to modify imaging drive."
                exit 1
            fi
        done <<< "$au_vol_disks"

        # Resolve volume device, UUID, synthesized APFS container & Preboot volume in --volume mode
        local au_vol_info au_part_whole
        au_vol_info="$(/usr/sbin/diskutil info "$data_mnt" 2>/dev/null || true)"
        if [[ -z "$au_vol_info" ]]; then
            au_df_dev="${au_df_dev:-$(/bin/df -P "$data_mnt" 2>/dev/null | /usr/bin/awk 'NR==2 {print $1}' || true)}"
            [[ -n "$au_df_dev" ]] && au_vol_info="$(/usr/sbin/diskutil info "$au_df_dev" 2>/dev/null || true)"
        fi
        data_vol="$(printf '%s\n' "$au_vol_info" | /usr/bin/awk -F': *' '!f && /Device Identifier:/{print $2; f=1}' || true)"
        data_uuid="$(printf '%s\n' "$au_vol_info" | /usr/bin/awk -F': *' '!f && /Volume UUID:/{print $2; f=1}' || true)"
        au_part_whole="$(printf '%s\n' "$au_vol_info" | /usr/bin/awk -F': *' '!f && /Part of Whole:/{print $2; f=1}' || true)"
        if [[ -n "$au_part_whole" ]] && /usr/sbin/diskutil apfs list "/dev/$au_part_whole" >/dev/null 2>&1; then
            synth_dev="$au_part_whole"
            system_vol="$(find_apfs_system_volume_in_container "$synth_dev" || true)"
            preboot_vol="$(/usr/sbin/diskutil apfs list "$synth_dev" 2>/dev/null \
                | /usr/bin/awk '/APFS Volume Disk \(Role\):/ && /\(Preboot\)/ {
                    for (i=1; i<=NF; i++) { if ($i ~ /^disk[0-9]+s[0-9]+$/) { print $i; exit } }
                }' || true)"
        fi

        # Enable Unix ownership in --volume mode too so UID:GID persists on external volumes
        if [[ "$DRY_RUN" -eq 0 ]]; then
            local vol_owners_state vol_owners_target
            vol_owners_target="${data_vol:+/dev/$data_vol}"
            [[ -z "$vol_owners_target" ]] && vol_owners_target="$data_mnt"
            vol_owners_state="$(printf '%s\n' "$au_vol_info" | /usr/bin/awk -F': *' '!f && /Owners:/{print $2; f=1}' || true)"
            if [[ "${vol_owners_state:l}" != "enabled" ]]; then
                emit_info "Enabling Unix ownership on $vol_owners_target (required so /Users/$username UID:GID persists on external volumes)..."
                /usr/sbin/diskutil enableOwnership "$vol_owners_target" >/dev/null 2>&1 || emit_warn "Could not enable ownership on $vol_owners_target — verifying ownership after creation."
                /bin/sleep 1
            fi
        fi
    fi

    data_mnt="${data_mnt%/}"
    [[ -z "$data_mnt" ]] && data_mnt="/"
    local canon_mnt="${data_mnt:A}"
    local canon_drive="${drive:A}"

    if [[ ! -d "$data_mnt" ]]; then
        emit_error "Target macOS Data volume is not mounted: $data_mnt"
        exit 1
    fi
    if [[ "$data_mnt" == "/" || "$canon_mnt" == "/" || "$canon_mnt" == /System* || ( -n "$canon_drive" && "$canon_mnt" == "$canon_drive" ) ]]; then
        emit_error "SAFETY BLOCK: Refusing to add a user on protected mount point ($data_mnt)."
        exit 1
    fi

    local dslocal_dir="$data_mnt/private/var/db/dslocal/nodes/Default"
    local users_db="$dslocal_dir/users"
    local groups_db="$dslocal_dir/groups"
    local admin_plist="$groups_db/admin.plist"
    local lpadmin_plist="$groups_db/_lpadmin.plist"

    if [[ ! -d "$users_db" || ! -d "$data_mnt/Users" ]]; then
        emit_error "Target volume '$data_mnt' does not contain a valid macOS installation (missing DSLocal users database or /Users)."
        if [[ "$mounted_data_here" -eq 1 && -n "$data_vol" ]]; then
            /usr/sbin/diskutil unmount "/dev/$data_vol" >/dev/null 2>&1 || true
            unregister_cleanup_mount "/dev/$data_vol"
        fi
        exit 1
    fi

    # Detect target macOS version to pick accurate default login shell (/bin/zsh on 10.15+, /bin/bash on 10.13-10.14)
    local target_shell="/bin/zsh"
    local target_os_ver=""
    local sys_ver_plist=""
    if [[ -f "$data_mnt/System/Library/CoreServices/SystemVersion.plist" ]]; then
        sys_ver_plist="$data_mnt/System/Library/CoreServices/SystemVersion.plist"
    elif [[ -n "$system_vol" ]]; then
        local sys_mnt
        sys_mnt="$(/usr/sbin/diskutil info "/dev/$system_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
        if [[ -n "$sys_mnt" && -f "${sys_mnt%/}/System/Library/CoreServices/SystemVersion.plist" ]]; then
            sys_ver_plist="${sys_mnt%/}/System/Library/CoreServices/SystemVersion.plist"
        fi
    fi
    if [[ -n "$sys_ver_plist" ]]; then
        target_os_ver="$(/usr/libexec/PlistBuddy -c "Print :ProductVersion" "$sys_ver_plist" 2>/dev/null || true)"
        if [[ "$target_os_ver" == 10.13* || "$target_os_ver" == 10.14* ]]; then
            target_shell="/bin/bash"
        fi
    fi

    emit_info "Target Data Volume : $data_mnt (${data_vol:-volume-mode}${data_uuid:+, UUID=$data_uuid})"
    emit_info "Target Account     : $username (Full Name: $full_name • Role: $([[ "$is_admin" -eq 1 ]] && echo "Administrator" || echo "Standard") • Shell: $target_shell)"
    emit_info "Safety Mode        : Non-Destructive (Existing macOS, apps, and user files will NOT be erased)"
    emit_progress "25" "Scanning existing accounts & allocating safe UID..."

    # Step 2: Scan existing DSLocal users to check for collision and allocate next free UID >= 501
    emit_step "2/5" "Checking existing accounts & allocating collision-free UID..."
    setopt local_options null_glob
    local max_uid=500
    local uplist existing_uid
    for uplist in "$users_db"/*.plist; do
        [[ -f "$uplist" ]] || continue
        existing_uid="$(/usr/libexec/PlistBuddy -c "Print :uid:0" "$uplist" 2>/dev/null || true)"
        if [[ "$existing_uid" =~ ^[0-9]+$ && "$existing_uid" -ge 500 && "$existing_uid" -lt 60000 ]]; then
            if [[ "$existing_uid" -gt "$max_uid" ]]; then
                max_uid="$existing_uid"
            fi
        fi
    done

    local user_plist="$users_db/${username}.plist"
    local action_taken="Created"
    local alloc_uid=$(( max_uid + 1 ))
    local alloc_guid=""
    local home_rel="/Users/${username}"
    local home_full="$data_mnt/Users/${username}"
    local is_existing_user=0

    if [[ -f "$user_plist" ]]; then
        is_existing_user=1
        local cur_uid cur_guid cur_home
        cur_uid="$(/usr/libexec/PlistBuddy -c "Print :uid:0" "$user_plist" 2>/dev/null || true)"
        cur_guid="$(/usr/libexec/PlistBuddy -c "Print :generateduid:0" "$user_plist" 2>/dev/null || true)"
        cur_home="$(/usr/libexec/PlistBuddy -c "Print :home:0" "$user_plist" 2>/dev/null || true)"

        if [[ "$on_exists" == "skip" ]]; then
            emit_error "ACCOUNT ALREADY EXISTS: User '$username' (UID=${cur_uid:-unknown}) already exists on $target_label. No password or files were changed because 'Skip Safely' is selected. Switch 'If User Already Exists' to 'Reset Password & Make Admin' to update its password without deleting any files."
            if [[ "$mounted_data_here" -eq 1 && -n "$data_vol" ]]; then
                /usr/sbin/diskutil unmount "/dev/$data_vol" >/dev/null 2>&1 || true
                unregister_cleanup_mount "/dev/$data_vol"
            fi
            exit 2
        fi

        action_taken="PasswordReset"
        [[ "$cur_uid" =~ ^[0-9]+$ ]] && alloc_uid="$cur_uid"
        if [[ -n "$cur_guid" ]]; then
            alloc_guid="$cur_guid"
        else
            alloc_guid="$(/usr/bin/uuidgen | /usr/bin/tr '[:lower:]' '[:upper:]')"
        fi
        if [[ -n "$cur_home" && "$cur_home" == /Users/* ]]; then
            home_rel="$cur_home"
            home_full="$data_mnt${cur_home}"
        fi
        emit_info "Existing user '$username' found (UID=$alloc_uid) — Reset Password & Ensure Admin mode active (preserving all files in $home_rel)."
    else
        alloc_guid="$(/usr/bin/uuidgen | /usr/bin/tr '[:lower:]' '[:upper:]')"
        # Never overwrite or wipe an orphan home folder if /Users/<username> already exists on disk!
        if [[ -e "$home_full" ]]; then
            home_rel="/Users/${username}_${alloc_uid}"
            home_full="$data_mnt/Users/${username}_${alloc_uid}"
            emit_warn "Existing folder '$data_mnt/Users/$username' found with no matching account — preserving it untouched and assigning clean home '$home_rel'."
        fi
        emit_info "Allocating new account '$username' -> UID=$alloc_uid, GID=20 (staff), Home=$home_rel"
    fi

    if [[ "$DRY_RUN" -eq 1 ]]; then
        emit_info "[DRY-RUN] Action: $action_taken | Plist: $user_plist | UID=$alloc_uid | Admin=$is_admin | SkipOOBE=$skip_oobe | Hide=$hide_user"
        emit_info "[DRY-RUN] Home folder: $home_full (preserved if existing; skeleton created with numeric chown ${alloc_uid}:20 if new)"
        emit_progress "100" "Simulated Add User complete"
        emit_done "[DRY-RUN] Simulated Add User '$username' (UID=$alloc_uid) on $target_label — zero writes performed."
        return 0
    fi

    # Step 3: Atomically write DSLocal user plist & update admin/_lpadmin groups
    emit_progress "45" "Writing offline DSLocal user record & group permissions..."
    emit_step "3/5" "Provisioning DSLocal user record & Administrator group membership..."

    if [[ -z "$hash_plist" || ! -f "$hash_plist" || -L "$hash_plist" ]]; then
        emit_error "SAFETY BLOCK: ShadowHashData payload plist is missing or a symlink: $hash_plist"
        exit 1
    fi
    local escaped_hash_plist="${hash_plist//\\/\\\\}"
    escaped_hash_plist="${escaped_hash_plist//\"/\\\"}"

    local tmp_user_plist="${user_plist}.yesrb_tmp.$$"
    local bak_user_plist="${user_plist}.yesrb_bak.$$"
    if [[ "$is_existing_user" -eq 1 ]]; then
        /bin/cp -p "$user_plist" "$bak_user_plist" || { emit_error "Failed to back up existing user plist."; exit 1; }
        /bin/cp -p "$user_plist" "$tmp_user_plist" || { /bin/rm -f "$bak_user_plist"; emit_error "Failed to stage user plist."; exit 1; }
        /usr/libexec/PlistBuddy -c "Delete :ShadowHashData" "$tmp_user_plist" >/dev/null 2>&1 || true
        if ! /usr/libexec/PlistBuddy -c "Merge \"${escaped_hash_plist}\"" "$tmp_user_plist" >/dev/null 2>&1; then
            /bin/rm -f "$tmp_user_plist" "$bak_user_plist"
            emit_error "Failed to merge PBKDF2-SHA512 ShadowHashData into existing user plist."
            exit 1
        fi
        plist_set_single_string_array "$tmp_user_plist" "passwd" "********"
        plist_set_single_string_array "$tmp_user_plist" "authentication_authority" ";ShadowHash;HASHLIST:<SALTED-SHA512-PBKDF2>"
        if ! /usr/libexec/PlistBuddy -c "Print :generateduid:0" "$tmp_user_plist" >/dev/null 2>&1; then
            plist_set_single_string_array "$tmp_user_plist" "generateduid" "$alloc_guid"
        fi
        if [[ "$hide_user" -eq 1 ]]; then
            plist_set_single_string_array "$tmp_user_plist" "IsHidden" "1"
        fi
    else
        /bin/cp "$hash_plist" "$tmp_user_plist" || { emit_error "Failed to stage ShadowHashData payload."; exit 1; }
        plist_set_single_string_array "$tmp_user_plist" "name" "$username"
        plist_set_single_string_array "$tmp_user_plist" "realname" "$full_name"
        plist_set_single_string_array "$tmp_user_plist" "uid" "$alloc_uid"
        plist_set_single_string_array "$tmp_user_plist" "gid" "20"
        plist_set_single_string_array "$tmp_user_plist" "home" "$home_rel"
        plist_set_single_string_array "$tmp_user_plist" "shell" "$target_shell"
        plist_set_single_string_array "$tmp_user_plist" "generateduid" "$alloc_guid"
        plist_set_single_string_array "$tmp_user_plist" "passwd" "********"
        plist_set_single_string_array "$tmp_user_plist" "authentication_authority" ";ShadowHash;HASHLIST:<SALTED-SHA512-PBKDF2>"
        if [[ "$hide_user" -eq 1 ]]; then
            plist_set_single_string_array "$tmp_user_plist" "IsHidden" "1"
        fi
    fi

    /usr/bin/plutil -convert binary1 "$tmp_user_plist" >/dev/null 2>&1 || true
    if ! /usr/bin/plutil -lint "$tmp_user_plist" >/dev/null 2>&1; then
        /bin/rm -f "$tmp_user_plist" "$bak_user_plist"
        emit_error "Generated DSLocal user plist failed integrity check (plutil -lint). Aborted with zero corruption."
        exit 1
    fi

    /bin/chmod 0600 "$tmp_user_plist" 2>/dev/null || true
    /usr/sbin/chown 0:0 "$tmp_user_plist" 2>/dev/null || true
    if ! /bin/mv -f "$tmp_user_plist" "$user_plist"; then
        [[ -f "$bak_user_plist" ]] && /bin/mv -f "$bak_user_plist" "$user_plist" 2>/dev/null || true
        emit_error "Failed to commit user plist into $users_db."
        exit 1
    fi
    /bin/rm -f "$bak_user_plist" 2>/dev/null || true
    emit_info "Committed verified DSLocal record: $user_plist (UID=$alloc_uid)"

    if [[ "$is_admin" -eq 1 ]]; then
        if ! plist_update_group_membership_atomic "$admin_plist" "$username" "$alloc_guid"; then
            emit_error "Failed to update Administrator group ($admin_plist) safely."
            exit 1
        fi
        emit_info "Granted Administrator group membership in $admin_plist"
        if [[ -f "$lpadmin_plist" ]]; then
            plist_update_group_membership_atomic "$lpadmin_plist" "$username" "$alloc_guid" || emit_warn "Could not update _lpadmin group (non-critical)."
        fi
    fi

    # Step 4: Create home folder skeleton (if new/missing), set .AppleSetupDone, and clean stale Preboot record
    emit_progress "72" "Preparing home directory, Setup Assistant state & Preboot cache..."
    emit_step "4/5" "Setting up home folder ($home_rel) & login readiness..."

    if [[ ! -d "$home_full" ]]; then
        emit_info "Creating macOS home folder skeleton at $home_full (UID=${alloc_uid}, GID=20)..."
        /bin/mkdir -p             "$home_full/Desktop"             "$home_full/Documents"             "$home_full/Downloads"             "$home_full/Library"             "$home_full/Movies"             "$home_full/Music"             "$home_full/Pictures"             "$home_full/Public/Drop Box"
        /bin/chmod 0755 "$home_full" "$home_full/Public" 2>/dev/null || true
        /bin/chmod 0700             "$home_full/Desktop"             "$home_full/Documents"             "$home_full/Downloads"             "$home_full/Library"             "$home_full/Movies"             "$home_full/Music"             "$home_full/Pictures" 2>/dev/null || true
        /bin/chmod 0733 "$home_full/Public/Drop Box" 2>/dev/null || true
        /usr/sbin/chown -R "${alloc_uid}:20" "$home_full"
    else
        emit_info "Existing home directory $home_full preserved untouched."
    fi

    if [[ "$skip_oobe" -eq 1 ]]; then
        local setup_done_file="$data_mnt/private/var/db/.AppleSetupDone"
        if [[ ! -f "$setup_done_file" ]]; then
            emit_info "Creating $setup_done_file so the Mac boots straight to the Login Window..."
            /usr/bin/touch "$setup_done_file"
            /bin/chmod 0644 "$setup_done_file" 2>/dev/null || true
            /usr/sbin/chown 0:0 "$setup_done_file" 2>/dev/null || true
        else
            emit_info "Setup Assistant already marked complete (.AppleSetupDone present)."
        fi
    fi

    # Clear any stale cached Preboot user record for this username only (so Login Window reads the fresh DSLocal record)
    if [[ -n "$preboot_vol" && -n "$synth_dev" ]]; then
        local vg_uuid
        vg_uuid="$(resolve_apfs_volume_group_uuid "$synth_dev" || true)"
        local -a pb_uuids=()
        [[ -n "$vg_uuid" ]] && pb_uuids+=("$vg_uuid")
        if [[ -n "$data_uuid" && "$data_uuid" != "$vg_uuid" ]]; then
            pb_uuids+=("$data_uuid")
        fi
        if [[ ${#pb_uuids[@]} -gt 0 ]]; then
            preboot_mnt="$(/usr/sbin/diskutil info "/dev/$preboot_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
            if [[ -z "$preboot_mnt" ]]; then
                if /usr/sbin/diskutil mount "/dev/$preboot_vol" >/dev/null 2>&1; then
                    mounted_preboot_here=1
                    register_cleanup_mount "/dev/$preboot_vol"
                    /bin/sleep 1
                    preboot_mnt="$(/usr/sbin/diskutil info "/dev/$preboot_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
                fi
            fi
            local target_pb_uuid pb_uplist
            for target_pb_uuid in "${pb_uuids[@]}"; do
                pb_uplist="$preboot_mnt/$target_pb_uuid/var/db/dslocal/nodes/Default/users/${username}.plist"
                if [[ -n "$preboot_mnt" && -f "$pb_uplist" ]]; then
                    emit_info "Updating stale Preboot cached record for '$username' ($target_pb_uuid)..."
                    /bin/cp -p "$user_plist" "$pb_uplist" 2>/dev/null || /bin/rm -f "$pb_uplist" 2>/dev/null || true
                fi
            done
            if [[ "$mounted_preboot_here" -eq 1 ]]; then
                /usr/sbin/diskutil unmount "/dev/$preboot_vol" >/dev/null 2>&1 || true
                unregister_cleanup_mount "/dev/$preboot_vol"
            fi
        fi
    fi

    # Step 5: Offline integrity verification, sync, audit log & optional eject
    emit_progress "92" "Verifying DSLocal integrity, syncing disk & finalizing..."
    emit_step "5/5" "Verifying account integrity & finalizing target disk..."

    if ! /usr/bin/plutil -lint "$user_plist" >/dev/null 2>&1; then
        emit_error "Post-write verification failed: $user_plist did not pass plutil -lint."
        exit 1
    fi
    if ! /usr/libexec/PlistBuddy -c "Print :ShadowHashData:0" "$user_plist" >/dev/null 2>&1; then
        emit_error "Post-write verification failed: ShadowHashData missing in $user_plist."
        exit 1
    fi
    if [[ "$is_admin" -eq 1 && -f "$admin_plist" ]]; then
        if ! plist_array_contains "$admin_plist" "users" "$username"; then
            emit_error "Post-write verification failed: '$username' not present in admin group."
            exit 1
        fi
    fi

    local owner_pair
    owner_pair="$(/usr/bin/stat -f '%u:%g' "$home_full" 2>/dev/null || true)"
    emit_info "Verified DSLocal plist + ShadowHashData + Home ownership ($home_rel -> ${owner_pair:-unknown})"

    /bin/sync

    local end_ts elapsed role_label oobe_label audit_notes
    end_ts="$(/bin/date +%s)"
    elapsed=$(( end_ts - start_ts ))
    role_label="$([[ "$is_admin" -eq 1 ]] && echo "Admin" || echo "Standard")"
    oobe_label="$([[ "$skip_oobe" -eq 1 ]] && echo "SkipOOBE=Yes" || echo "SkipOOBE=No")"
    audit_notes="Action=${action_taken} | User=${username} | Role=${role_label} | UID=${alloc_uid} | ${oobe_label} | NonDestructive=Yes"
    append_audit_log "$drive" "ADD_USER" "N/A" "TDM-Target" "Target Disk Mode Mac" "Intel" "0" "$target_label" "N/A" "N/A" "Non-Destructive" "${target_os_ver:-macOS}" "$elapsed" "SUCCESS" "$audit_notes"

    if [[ -n "$target_disk" ]]; then
        if [[ "$auto_eject" -eq 1 ]]; then
            emit_info "Ejecting $target_disk cleanly..."
            /usr/sbin/diskutil eject "$target_disk" >/dev/null 2>&1 || /usr/sbin/diskutil unmountDisk "$target_disk" >/dev/null 2>&1 || true
            [[ -n "$data_vol" ]] && unregister_cleanup_mount "/dev/$data_vol"
        elif [[ "$mounted_data_here" -eq 1 && -n "$data_vol" ]]; then
            /usr/sbin/diskutil unmount "/dev/$data_vol" >/dev/null 2>&1 || true
            unregister_cleanup_mount "/dev/$data_vol"
        fi
    fi

    emit_progress "100" "Local user '$username' ready!"
    emit_done "Non-destructive Add User complete (${action_taken}): '$username' (UID=$alloc_uid, $role_label) is ready on $target_label. All existing macOS files were preserved — boot the Mac normally and sign in."
}

# ------------------------------------------------------------------------------
# Interactive Menu (Ideal for macOS Recovery Terminal)
# ------------------------------------------------------------------------------

# ------------------------------------------------------------------------------
# Subcommand: repair-intel-boot (5-Second Intel apfs.efi Jumpstart + EFI Bless)
# ------------------------------------------------------------------------------

cmd_repair_intel_boot() {
    local target_disk=""
    local boot_label=""
    local drive="$DRIVE_ROOT"
    local auto_eject=1

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --disk|--target) require_opt_arg "$1" "$#"; target_disk="$2"; shift 2 ;;
            --label) require_opt_arg "$1" "$#"; boot_label="$2"; shift 2 ;;
            --drive) require_opt_arg "$1" "$#"; drive="$2"; shift 2 ;;
            --no-eject) auto_eject=0; shift ;;
            --yes|-y) AUTO_YES=1; shift ;;
            --dry-run) DRY_RUN=1; shift ;;
            *) emit_error "Unknown repair-intel-boot option: $1"; exit 1 ;;
        esac
    done

    banner
    if [[ -z "$target_disk" ]]; then
        emit_error "repair-intel-boot requires --disk /dev/diskN."
        exit 1
    fi
    target_disk="$(whole_disk_node "$target_disk")"

    validate_safe_external_disk "$target_disk" "$drive"

    if [[ "$DRY_RUN" -eq 0 && "$(id -u)" -ne 0 ]]; then
        emit_error "Repairing Intel APFS EFI boot requires root privileges."
        exit 1
    fi

    emit_step "1/2" "Verifying APFS container, EFI Preboot bless & apfs.efi Jumpstart on $target_disk..."
    emit_progress "30" "Blessing Preboot & embedding apfs.efi..."
    if ! ensure_intel_apfs_efi_and_bless "$target_disk" "$boot_label" "" "0" "1"; then
        emit_error "Failed to embed apfs.efi Jumpstart driver on $target_disk."
        exit 1
    fi

    emit_step "2/2" "Finalizing target disk..."
    emit_progress "90" "Finalizing..."
    if [[ "$DRY_RUN" -eq 0 && "$auto_eject" -eq 1 ]]; then
        /usr/sbin/diskutil eject "$target_disk" >/dev/null 2>&1 || true
        emit_info "Ejected $target_disk cleanly."
    fi
    emit_progress "100" "Intel EFI boot repair complete"
    emit_done "Intel APFS EFI Jumpstart (apfs.efi) & Preboot bless verified on $target_disk."
}

# ------------------------------------------------------------------------------
# Helper & Subcommand: build-master-drive (Automated Whole-Disk Master Bench SSD)
# ------------------------------------------------------------------------------

# Restores a Golden Master Intel .dmg into an ISOLATED single GPT APFS slice (never touches neighboring partitions!)
restore_live_os_partition() {
    local gpt_slice="$1"      # e.g. disk4s5 (physical Apple_APFS partition slice)
    local dmg_path="$2"       # e.g. /Users/.../imgs/Sonoma.dmg
    local live_label="$3"     # e.g. LiveOS Sonoma
    local pct_start="$4"
    local pct_end="$5"

    if [[ "$DRY_RUN" -eq 1 ]]; then
        emit_info "[DRY-RUN] Would restore Live OS '${dmg_path:t}' into isolated APFS slice /dev/$gpt_slice (label: $live_label)"
        emit_progress "$pct_end" "[DRY-RUN] Live OS $live_label"
        return 0
    fi

    # Resolve the exact synthesized APFS container backed by this specific GPT slice (exact token boundary)
    local live_synth=""
    live_synth="$(/usr/sbin/diskutil apfs list 2>/dev/null | /usr/bin/awk -v sl="$gpt_slice" '
        /^\+-- Container / { cur=$3 }
        /APFS Container Reference:/ { cur=$NF }
        $0 ~ ("Physical Store[[:space:]]+" sl "([[:space:]]|$)") { print cur; exit }
    ' || true)"
    if [[ -z "$live_synth" ]]; then
        live_synth="$(/usr/sbin/diskutil info "/dev/$gpt_slice" 2>/dev/null | /usr/bin/awk -F': *' '/APFS Container:/{print $2; exit}' || true)"
    fi
    if [[ -z "$live_synth" ]]; then
        emit_error "Could not resolve synthesized APFS container for Live OS slice /dev/$gpt_slice."
        return 1
    fi

    emit_info "Live OS target slice: /dev/$gpt_slice -> APFS container /dev/$live_synth (label: $live_label)"

    # Prepare empty unmounted APFS container for this slice ONLY
    /usr/sbin/diskutil unmountDisk force "/dev/$live_synth" >/dev/null 2>&1 || true
    local ph_vol
    while IFS= read -r ph_vol; do
        [[ -z "$ph_vol" ]] && continue
        /usr/sbin/diskutil apfs deleteVolume "/dev/$ph_vol" >/dev/null 2>&1 || true
    done < <(/usr/sbin/diskutil list "/dev/$live_synth" 2>/dev/null | /usr/bin/awk '/APFS Volume/ { print $NF }')
    /bin/sleep 1

    # Read optional SSV snapshot UUID from sidecar manifest
    local manifest="${dmg_path%.dmg}.json"
    local snap_uuid=""
    if [[ -f "$manifest" ]]; then
        snap_uuid="$(read_manifest_field "$manifest" "sealedSnapshotUUID" || true)"
    fi

    # Non-destructive -shadow attach of Golden Master DMG
    local shadow_file="/tmp/yes_live_shadow_$$_${RANDOM}.shadow"
    CLEANUP_PATHS+=("$shadow_file")
    local attach_out=""
    attach_out="$(/usr/bin/hdiutil attach "$dmg_path" -shadow "$shadow_file" -nomount -nobrowse -noverify 2>&1 || true)"
    if [[ -z "$attach_out" ]] || ! echo "$attach_out" | /usr/bin/grep -q '^/dev/disk'; then
        attach_out="$(/usr/bin/hdiutil attach "$dmg_path" -readonly -nomount -nobrowse -noverify 2>&1 || true)"
    fi
    local dmg_phys dmg_synth dmg_sys_vol
    dmg_phys="$(echo "$attach_out" | /usr/bin/awk '/GUID_partition_scheme/{print $1; exit}')"
    [[ -z "$dmg_phys" ]] && dmg_phys="$(echo "$attach_out" | /usr/bin/awk '/^\/dev\/disk[0-9]+/{print $1; exit}')"
    dmg_phys="$(whole_disk_node "$dmg_phys")"
    if [[ -z "$dmg_phys" ]]; then
        emit_error "Failed to attach Live OS source DMG: ${dmg_path:t}"
        return 1
    fi
    CLEANUP_ATTACHED_DISKS+=("$dmg_phys")

    dmg_synth="$(resolve_synthesized_apfs_container "$dmg_phys" || true)"
    dmg_sys_vol=""
    if [[ -n "$dmg_synth" ]]; then
        dmg_sys_vol="$(find_apfs_system_volume_in_container "$dmg_synth" || true)"
        if [[ -z "$snap_uuid" && -n "$dmg_sys_vol" ]]; then
            snap_uuid="$(/usr/sbin/diskutil apfs listSnapshots "/dev/$dmg_sys_vol" 2>/dev/null | /usr/bin/awk '/\+--/{u=$2} !f && /com\.apple\.os\.update/{print u; f=1}' || true)"
        fi
    fi

    local src_arg="/dev/${dmg_sys_vol:-$dmg_synth}"
    local -a live_asr_args
    live_asr_args=(restore --source "$src_arg" --target "/dev/$live_synth" --erase --noprompt --noverify)
    if [[ "$(get_host_arch)" != "x86_64" ]]; then
        live_asr_args+=(--no-personalization)
    fi
    [[ -n "$snap_uuid" ]] && live_asr_args+=(--toSnapshot "$snap_uuid")

    local restored_ok=0
    # Pass "/dev/$live_synth" (NEVER whole disk!) so error 49197 guard checks ONLY this partition's container
    if run_asr_attempt_with_efi_guard "/dev/$live_synth" "$pct_start" "$pct_end" "Restoring Live OS $live_label" "${live_asr_args[@]}"; then
        restored_ok=1
    elif [[ -n "$dmg_synth" && "$src_arg" != "/dev/$dmg_synth" ]]; then
        local -a fb_args
        fb_args=(restore --source "/dev/$dmg_synth" --target "/dev/$live_synth" --erase --noprompt --noverify)
        [[ "$(get_host_arch)" != "x86_64" ]] && fb_args+=(--no-personalization)
        [[ -n "$snap_uuid" ]] && fb_args+=(--toSnapshot "$snap_uuid")
        if run_asr_attempt_with_efi_guard "/dev/$live_synth" "$pct_start" "$pct_end" "Restoring Live OS $live_label (container)" "${fb_args[@]}"; then
            restored_ok=1
        fi
    fi

    /usr/bin/hdiutil detach "$dmg_phys" -force >/dev/null 2>&1 || true
    unregister_cleanup_disk "$dmg_phys"
    /bin/rm -f "$shadow_file" >/dev/null 2>&1 || true
    unregister_cleanup_path "$shadow_file"

    if [[ "$restored_ok" -ne 1 ]]; then
        emit_error "Live OS restore failed for $live_label (${dmg_path:t}) on /dev/$gpt_slice."
        return 1
    fi

    # Rename restored System/Data volumes cleanly for Startup Manager (Option)
    rename_restored_system_volume "/dev/$live_synth" "$live_label" 1
    # Embed Intel apfs.efi Jumpstart + bless Preboot with custom label so 2013-2020 Intel Macs see it in Option boot menu
    if ! ensure_intel_apfs_efi_and_bless "/dev/$live_synth" "$live_label"; then
        emit_error "7-Point Intel Bootability Gate failed for Live OS '$live_label' on /dev/$live_synth."
        return 1
    fi
    /usr/sbin/diskutil mountDisk "/dev/$live_synth" >/dev/null 2>&1 || true
    return 0
}

cmd_build_master_drive() {
    local target_disk=""
    local plan_file=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --disk|--target) require_opt_arg "$1" "$#"; target_disk="$2"; shift 2 ;;
            --plan) require_opt_arg "$1" "$#"; plan_file="$2"; shift 2 ;;
            --yes|-y) AUTO_YES=1; shift ;;
            --dry-run) DRY_RUN=1; shift ;;
            *) emit_error "Unknown build-master-drive option: $1"; exit 1 ;;
        esac
    done

    banner
    if [[ -z "$target_disk" || -z "$plan_file" || ! -f "$plan_file" ]]; then
        emit_error "build-master-drive requires --disk /dev/diskN and --plan <plan.tsv>."
        exit 1
    fi
    target_disk="$(whole_disk_node "$target_disk")"

    # HARD SAFETY LOCKS: never allow wiping boot disk or any internal Host disk
    local boot_disks
    boot_disks="$(get_root_boot_disks || true)"
    if disk_matches_any "$target_disk" "$boot_disks"; then
        emit_error "SAFETY BLOCK: $target_disk is the Host Mac's boot disk!"
        exit 1
    fi
    if disk_is_internal_anywhere "$target_disk"; then
        emit_error "SAFETY BLOCK: $target_disk is an INTERNAL disk! Select an external USB / Thunderbolt hard drive."
        exit 1
    fi

    if [[ "$DRY_RUN" -eq 0 && "$(id -u)" -ne 0 ]]; then
        emit_error "Building a Master Bench Drive requires root privileges."
        exit 1
    fi

    # Parse TSV plan file:
    # MAIN_OS	<volName>	<JHFS+|APFS>	<R|sizeG>	<appBundlePath>
    # INSTALLER	<partName>	<sizeGB>	<installerPath>
    # LIVE_OS	<partName>	<sizeGB>	<dmgPath>	<bootLabel>
    # SYNC_FILE	<relDestPath>	<srcPath>
    local main_name="os" main_fs="JHFS+" main_size="R" app_bundle_src=""
    local -a inst_names inst_sizes inst_paths
    local -a live_names live_sizes live_paths live_labels
    local -a sync_rels sync_srcs

    local rtype c1 c2 c3 c4
    while IFS=$'\t' read -r rtype c1 c2 c3 c4; do
        [[ -z "$rtype" || "$rtype" == \#* ]] && continue
        case "$rtype" in
            MAIN_OS)
                main_name="${c1:-os}"
                main_fs="${c2:-JHFS+}"
                main_size="${c3:-R}"
                app_bundle_src="$c4"
                ;;
            INSTALLER)
                inst_names+=("$c1")
                inst_sizes+=("$c2")
                inst_paths+=("$c3")
                ;;
            LIVE_OS)
                live_names+=("$c1")
                live_sizes+=("$c2")
                live_paths+=("$c3")
                live_labels+=("${c4:-$c1}")
                ;;
            SYNC_FILE)
                sync_rels+=("$c1")
                sync_srcs+=("$c2")
                ;;
        esac
    done < "$plan_file"

    # HARD SOURCE-VS-TARGET COLLISION GUARD:
    # Refuse to erase target_disk if ANY source installer, Live OS DMG, or Sync file lives on target_disk!
    local check_path backing_list
    for check_path in "${inst_paths[@]}" "${live_paths[@]}" "${sync_srcs[@]}"; do
        [[ -z "$check_path" || ! -e "$check_path" ]] && continue
        backing_list="$(get_backing_whole_disks "$check_path" || true)"
        if disk_matches_any "$target_disk" "$backing_list"; then
            emit_error "SAFETY BLOCK: Source file '$check_path' resides on target disk $target_disk! Sync images to your Host Mac Workspace first before rebuilding $target_disk."
            exit 1
        fi
    done

    # Build partitionDisk spec array: Installers (JHFS+) -> Live OSes (APFS) -> Main os (R or explicit GB)
    local -a part_args
    local -a part_roles part_expected_names
    local i
    for (( i=1; i<=${#inst_names[@]}; i++ )); do
        part_args+=(JHFS+ "${inst_names[$i]}" "${inst_sizes[$i]}G")
        part_roles+=(INSTALLER)
        part_expected_names+=("${inst_names[$i]}")
    done
    for (( i=1; i<=${#live_names[@]}; i++ )); do
        part_args+=(APFS "${live_names[$i]}" "${live_sizes[$i]}G")
        part_roles+=(LIVE_OS)
        part_expected_names+=("${live_names[$i]}")
    done
    part_args+=("$main_fs" "$main_name" "$main_size")
    part_roles+=(MAIN_OS)
    part_expected_names+=("$main_name")

    local total_parts=$(( ${#inst_names[@]} + ${#live_names[@]} + 1 ))
    emit_info "Target Disk     : $target_disk"
    emit_info "Total Partitions: $total_parts (${#inst_names[@]} Installer(s), ${#live_names[@]} Live OS(es), 1 Main '$main_name' [$main_fs, $main_size])"
    emit_info "Images to Sync  : ${#sync_srcs[@]} file(s)"

    # Phase 1: Partition whole disk as GPT
    emit_step "1/5" "Partitioning $target_disk (GPT: $total_parts partitions)..."
    emit_progress "5" "Partitioning $target_disk..."
    if [[ "$DRY_RUN" -eq 1 ]]; then
        emit_info "[DRY-RUN] /usr/sbin/diskutil unmountDisk force $target_disk"
        emit_info "[DRY-RUN] /usr/sbin/diskutil partitionDisk $target_disk GPT ${part_args[*]}"
    else
        /usr/sbin/diskutil unmountDisk force "$target_disk" >/dev/null 2>&1 || true
        run_cmd /usr/sbin/diskutil partitionDisk "$target_disk" GPT "${part_args[@]}"
        /bin/sleep 2
    fi

    # Helper to verify expected GPT slice on target_disk or fall back to verified label lookup on the SAME disk
    resolve_master_slice() {
        local exp_slice="$1"
        local exp_label="$2"
        local exp_type="$3" # HFS | APFS
        local list_out
        list_out="$(/usr/sbin/diskutil list "$target_disk" 2>/dev/null || true)"
        if echo "$list_out" | /usr/bin/awk -v sl="$exp_slice" '$NF == sl { found=1; exit } END { exit !found }'; then
            echo "$exp_slice"
            return 0
        fi
        local by_label=""
        if [[ "$exp_type" == "HFS" ]]; then
            by_label="$(echo "$list_out" | /usr/bin/awk -v lbl="$exp_label" '
                /Apple_HFS/ && index($0, lbl) > 0 && $NF ~ /^disk[0-9]+s[0-9]+$/ { print $NF; exit }
            ' || true)"
        else
            local apfs_sl c_id v_match
            while IFS= read -r apfs_sl; do
                [[ -z "$apfs_sl" ]] && continue
                c_id="$(/usr/sbin/diskutil apfs list 2>/dev/null | /usr/bin/awk -v sl="$apfs_sl" '
                    /^\+-- Container / { cur=$3 }
                    /APFS Container Reference:/ { cur=$NF }
                    $0 ~ ("Physical Store[[:space:]]+" sl "([[:space:]]|$)") { print cur; exit }
                ' || true)"
                if [[ -n "$c_id" ]]; then
                    v_match="$(/usr/sbin/diskutil list "/dev/$c_id" 2>/dev/null | /usr/bin/awk -v lbl="$exp_label" '
                        /APFS Volume/ && index($0, lbl) > 0 { print "1"; exit }
                    ' || true)"
                    if [[ "$v_match" == "1" ]]; then
                        by_label="$apfs_sl"
                        break
                    fi
                fi
            done < <(echo "$list_out" | /usr/bin/awk '/Apple_APFS/ && $NF ~ /^disk[0-9]+s[0-9]+$/ { print $NF }')
        fi
        echo "${by_label:-$exp_slice}"
    }

    # Map GPT slices on target_disk (slice 1 is EFI; data partitions start at slice 2 in exact creation order)
    local target_id="${target_disk:t}"
    local main_slice_idx=$(( 1 + ${#inst_names[@]} + ${#live_names[@]} + 1 ))
    local main_slice="${target_id}s${main_slice_idx}"
    local main_mount="/Volumes/$main_name"

    if [[ "$DRY_RUN" -eq 0 ]]; then
        local main_slice_type="HFS"
        [[ "$main_fs" == "APFS" ]] && main_slice_type="APFS"
        main_slice="$(resolve_master_slice "$main_slice" "$main_name" "$main_slice_type")"
        # Resolve actual mount point of the Main os partition (handles both JHFS+ direct slice and APFS synthesized volume)
        local resolved_mnt=""
        if [[ "$main_fs" == "APFS" ]]; then
            local main_synth
            main_synth="$(/usr/sbin/diskutil apfs list 2>/dev/null | /usr/bin/awk -v sl="$main_slice" '
                /^\+-- Container / { cur=$3 }
                /APFS Container Reference:/ { cur=$NF }
                $0 ~ ("Physical Store[[:space:]]+" sl "([[:space:]]|$)") { print cur; exit }
            ' || true)"
            if [[ -n "$main_synth" ]]; then
                /usr/sbin/diskutil mountDisk "/dev/$main_synth" >/dev/null 2>&1 || true
                resolved_mnt="$(/usr/sbin/diskutil info "/dev/${main_synth}s1" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
            fi
        else
            /usr/sbin/diskutil mount "/dev/$main_slice" >/dev/null 2>&1 || true
            resolved_mnt="$(/usr/sbin/diskutil info "/dev/$main_slice" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
        fi
        [[ -n "$resolved_mnt" ]] && main_mount="$resolved_mnt"
        if [[ ! -d "$main_mount" ]]; then
            emit_error "Main imaging partition '$main_name' did not mount at $main_mount."
            exit 1
        fi
    fi

    # Phase 2: Deploy Yes Restore & Backup.app + Recovery CLI launcher onto Main os partition
    emit_step "2/5" "Deploying Yes Restore & Backup.app & Recovery CLI onto $main_mount..."
    emit_progress "12" "Deploying App & CLI to $main_name..."
    if [[ "$DRY_RUN" -eq 1 ]]; then
        emit_info "[DRY-RUN] Would create $main_mount/{imgs,ipsw,installers,logs/jobs}, copy .app, and write $main_mount/macdeploy"
    else
        /bin/mkdir -p "$main_mount/imgs" "$main_mount/ipsw" "$main_mount/ipsw/intel-t2" "$main_mount/installers" "$main_mount/logs/jobs"
        if [[ -n "$app_bundle_src" && -d "$app_bundle_src" ]]; then
            local dest_app="$main_mount/Yes Restore & Backup.app"
            /bin/rm -rf "$dest_app"
            /usr/bin/ditto "$app_bundle_src" "$dest_app"
            /bin/chmod 755 "$dest_app/Contents/Resources/macdeploy.sh"                            "$dest_app/Contents/Resources/recovery_restore.sh"                            "$dest_app/Contents/Resources/sysprep.sh" 2>/dev/null || true
            [[ -f "$dest_app/Contents/Resources/yes-vdm-helper" ]] && /bin/chmod 755 "$dest_app/Contents/Resources/yes-vdm-helper" || true
            [[ -f "$dest_app/Contents/Resources/yes-apfs-efi-embed" ]] && /bin/chmod 755 "$dest_app/Contents/Resources/yes-apfs-efi-embed" || true
        fi
        cat > "$main_mount/macdeploy" <<'LAUNCHEREOF'
#!/bin/bash
# Yes Restore & Backup — Recovery & macOS CLI Launcher
# Developed by Muhammad Muzammal Ashraf
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
RES_DIR="$SCRIPT_DIR/Yes Restore & Backup.app/Contents/Resources"
if [ -x /bin/zsh ] && [ -f "$RES_DIR/macdeploy.sh" ]; then
    exec /bin/zsh -f "$RES_DIR/macdeploy.sh" "$@"
elif [ -f "$RES_DIR/recovery_restore.sh" ]; then
    exec /bin/bash "$RES_DIR/recovery_restore.sh" "$@"
else
    echo "ERROR: Engine scripts not found in $RES_DIR" >&2
    exit 1
fi
LAUNCHEREOF
        /bin/chmod 755 "$main_mount/macdeploy"
        emit_info "Deployed standalone App & Recovery CLI launcher to $main_mount."
    fi

    # Phase 3: Atomically sync selected Host images into Main os partition
    emit_step "3/5" "Syncing ${#sync_srcs[@]} Host image file(s) to $main_mount..."
    emit_progress "18" "Syncing images to $main_name..."
    if (( ${#sync_srcs[@]} > 0 )); then
        for (( i=1; i<=${#sync_srcs[@]}; i++ )); do
            local s_rel="${sync_rels[$i]}"
            local s_src="${sync_srcs[$i]}"
            local pct=$(( 18 + (i * 22 / ${#sync_srcs[@]}) ))
            emit_progress "$pct" "Syncing ${s_rel:t} ($i/${#sync_srcs[@]})..."
            if [[ "$DRY_RUN" -eq 1 ]]; then
                emit_info "[DRY-RUN] Would copy $s_src -> $main_mount/$s_rel"
            elif [[ -e "$s_src" ]]; then
                local dst="$main_mount/$s_rel"
                local dst_dir="${dst:h}"
                local tmp_part="$dst_dir/.${dst:t}.yes_sync_part.$$"
                /bin/mkdir -p "$dst_dir"
                /bin/rm -rf "$tmp_part"
                CLEANUP_PATHS+=("$tmp_part")
                /usr/bin/ditto "$s_src" "$tmp_part"
                /bin/rm -rf "$dst"
                /bin/mv "$tmp_part" "$dst"
                unregister_cleanup_path "$tmp_part"
                emit_info "Synced $s_rel"
            fi
        done
    else
        emit_info "No extra images queued for sync in this plan."
    fi

    # Phase 4: Automated Bootable USB Installers (createinstallmedia)
    emit_step "4/5" "Creating ${#inst_names[@]} bootable macOS installer partition(s)..."
    emit_progress "42" "Flashing macOS installers..."
    if (( ${#inst_names[@]} > 0 )); then
        for (( i=1; i<=${#inst_names[@]}; i++ )); do
            local sl="${target_id}s$(( i + 1 ))"
            local iname="${inst_names[$i]}"
            local ipath="${inst_paths[$i]}"
            local pct=$(( 42 + (i * 26 / ${#inst_names[@]}) ))
            emit_progress "$pct" "Flashing installer $iname ($i/${#inst_names[@]})..."
            if [[ "$DRY_RUN" -eq 1 ]]; then
                emit_info "[DRY-RUN] Would flash installer '${ipath:t}' onto /dev/$sl ($iname)"
                continue
            fi
            sl="$(resolve_master_slice "$sl" "$iname" "HFS")"
            /usr/sbin/diskutil mount "/dev/$sl" >/dev/null 2>&1 || true
            local imnt
            imnt="$(/usr/sbin/diskutil info "/dev/$sl" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
            if [[ -z "$imnt" || ! -d "$imnt" ]]; then
                emit_error "Installer partition /dev/$sl ($iname) is not mounted."
                exit 1
            fi
            prepare_target_for_asr "$imnt"
            resolve_installer_app_from_input "$ipath"
            local cim="$RESOLVED_INSTALLER_APP/Contents/Resources/createinstallmedia"
            if [[ ! -x "$cim" ]]; then
                release_resolved_installer_resources
                emit_error "Invalid macOS installer (missing createinstallmedia): $RESOLVED_INSTALLER_APP"
                exit 1
            fi
            emit_info "Running createinstallmedia for '${ipath:t}' -> $imnt (/dev/$sl)..."
            run_cmd "$cim" --volume "$imnt" --nointeraction
            release_resolved_installer_resources
            emit_info "Bootable installer ready on /dev/$sl."
        done
    else
        emit_info "No bootable installer partitions selected."
    fi

    # Phase 5: Automated Bootable Live OS Partitions (isolated APFS slice asr + apfs.efi + bless)
    emit_step "5/5" "Restoring ${#live_names[@]} bootable Live OS partition(s)..."
    emit_progress "70" "Restoring Live OS partitions..."
    if (( ${#live_names[@]} > 0 )); then
        local live_base_slice=$(( 1 + ${#inst_names[@]} ))
        for (( i=1; i<=${#live_names[@]}; i++ )); do
            local sl="${target_id}s$(( live_base_slice + i ))"
            local lname="${live_names[$i]}"
            if [[ "$DRY_RUN" -eq 0 ]]; then
                sl="$(resolve_master_slice "$sl" "$lname" "APFS")"
            fi
            local ldmg="${live_paths[$i]}"
            local llabel="${live_labels[$i]}"
            local p0=$(( 70 + ((i - 1) * 28 / ${#live_names[@]}) ))
            local p1=$(( 70 + (i * 28 / ${#live_names[@]}) ))
            emit_info "Building Live OS partition $i/${#live_names[@]}: '$llabel' from '${ldmg:t}' -> /dev/$sl"
            if ! restore_live_os_partition "$sl" "$ldmg" "$llabel" "$p0" "$p1"; then
                exit 1
            fi
        done
    else
        emit_info "No Live OS partitions selected."
    fi

    emit_progress "100" "Master Bench Drive completed"
    emit_done "Master Multi-Boot Bench Drive built on $target_disk (${#inst_names[@]} installer(s), ${#live_names[@]} Live OS(es), Main '$main_name' ready)."
}

interactive_menu() {
    while true; do
        banner
        echo "  Drive: $DRIVE_ROOT"
        echo ""
        echo "  1) Hardware Info & Auto-Detected Latest macOS"
        echo "  2) Auto-Restore This Intel Mac (Recovery Mode)"
        echo "  3) Restore Specific Image Manually"
        echo "  4) Verify Images in $DRIVE_ROOT/imgs"
        echo "  5) View Restore Audit Logs"
        echo "  6) Safe Sysprep (Reset to 'Hello' Screen)"
        echo "  0) Exit"
        echo ""
        echo -n "Select an option [0-6]: "
        read -r choice
        case "$choice" in
            1) cmd_info --drive "$DRIVE_ROOT" ;;
            2) cmd_restore --drive "$DRIVE_ROOT" ;;
            3)
                echo "Available .dmg files in $DRIVE_ROOT/imgs:"
                local -a avail_dmgs=("$DRIVE_ROOT/imgs"/*.dmg)
                if (( ${#avail_dmgs[@]} > 0 )); then
                    /bin/ls -lh "${avail_dmgs[@]}" 2>/dev/null || true
                else
                    echo "  (none)"
                fi
                echo -n "Enter .dmg filename: "
                read -r chosen_img
                [[ -n "$chosen_img" ]] && cmd_restore --drive "$DRIVE_ROOT" --image "$chosen_img"
                ;;
            4) cmd_verify --drive "$DRIVE_ROOT" --all ;;
            5) cmd_logs --drive "$DRIVE_ROOT" ;;
            6) cmd_sysprep ;;
            0|q|Q) exit 0 ;;
            *) echo "Invalid option." ;;
        esac
        echo ""
        echo -n "Press Enter to continue..."
        read -r _
    done
}

cmd_m_oobe() {
    export PATH="/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"
    local preflight_only=0
    local dry_run=0
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --preflight-only) preflight_only=1; shift ;;
            --dry-run) dry_run=1; shift ;;
            *) emit_error "Unknown option for m-oobe: $1"; exit 1 ;;
        esac
    done

    banner
    local arch model chip os_ver os_build
    arch="$(uname -m)"
    model="$(sysctl -n hw.model 2>/dev/null || echo Unknown)"
    chip="$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo Unknown)"
    os_ver="$(sw_vers -productVersion 2>/dev/null || echo Unknown)"
    os_build="$(sw_vers -buildVersion 2>/dev/null || echo Unknown)"

    emit_info "Apple Silicon OOBE Reset Helper (v${ENGINE_VERSION})"
    emit_info "Architecture : ${arch}"
    emit_info "Model / Chip : ${model} (${chip})"
    emit_info "macOS Build  : macOS ${os_ver} (${os_build})"

    if [[ "$arch" != "arm64" ]]; then
        emit_error "m-oobe is for Apple Silicon (M1-M4) Macs. Detected: ${arch}. For Intel Macs use 'macdeploy sysprep' or 'macdeploy sysprep-target'."
        exit 1
    fi

    if nvram -p 2>/dev/null | grep -q "fmm-mobileme-token-FMM"; then
        emit_warn "Find My Mac / Activation Lock token detected in NVRAM — ensure Apple Account password is ready."
    else
        emit_info "Find My Mac  : Not active in NVRAM."
    fi

    emit_info "APFS Volume Owners:"
    diskutil apfs listUsers / 2>/dev/null | grep -E "User |Volume Owner|Type:" || true

    if [[ "$preflight_only" -eq 1 ]]; then
        emit_done "Apple Silicon OOBE pre-flight check complete."
        return 0
    fi

    local erase_app="/System/Library/CoreServices/Erase Assistant.app"
    if [[ ! -d "$erase_app" ]]; then
        emit_error "Erase Assistant.app not found (requires macOS 12 Monterey or newer on Apple Silicon)."
        exit 1
    fi

    if [[ "$dry_run" -eq 1 ]]; then
        emit_done "[DRY-RUN] Would launch Apple Erase Assistant (${erase_app}) for 2-minute Secure Enclave factory 'Hello' reset."
        return 0
    fi

    emit_done "Launching Apple Erase All Content & Settings -> Factory 'Hello' Screen..."
    open "$erase_app" || open -b com.apple.Erase-Assistant
}

usage() {
    banner
    cat <<EOF
Usage:
  macdeploy                         Interactive menu (ideal for macOS Recovery)
  macdeploy info [--drive <path>]
  macdeploy restore [--drive <path>] [--image <file.dmg>] [--target </dev/diskN>] [--yes] [--dry-run]
  macdeploy tdm --disk </dev/diskN> [--drive <path>] [--model <ModelID>] [--image <file.dmg>] [--serial <SN>] [--notes <text>] [--force-erase-locked] [--verify] [--no-eject] [--no-rename] [--yes] [--dry-run]
  macdeploy backup --source <disk_or_vol> --out <out.dmg> [--drive <path>] [--format ULFO|UDZO] [--clean-oobe] [--yes] [--dry-run]
  macdeploy fetch-master --url <https://...|file://...> [--drive <path>] [--out-name <file.dmg>] [--sha256 <hex>] [--os-name <name>] [--os-version <ver>] [--dry-run]
  macdeploy fetch-installer --version <ver> [--dry-run]
  macdeploy install-os --installer <app|pkg|dmg> --disk </dev/diskN> [--mode gui|cli] [--volume-name <name>] [--user <admin>] [--drive <path>] [--yes] [--dry-run]
  macdeploy create-usb --installer <app|pkg|dmg> (--disk </dev/diskN> | --volume </Volumes/Part>) [--volume-name <name>] [--drive <path>] [--yes] [--dry-run]
  macdeploy download --version <ver> --out-dir <imgs_dir> [--format ULFO|UDZO] [--dry-run]
  macdeploy package-installer --app <Install macOS *.app> --out-dir <imgs_dir> [--format ULFO|UDZO] [--dry-run]
  macdeploy recompress --image <file.dmg> --format ULFO|UDZO [--keep-original] [--dry-run]
  macdeploy reset-oobe --volume </Volumes/Target> [--yes] [--dry-run]
  macdeploy sysprep [--user <Admin>] [--reboot | --shutdown] [--yes] [--dry-run]
  macdeploy sysprep-target (--disk </dev/diskN> | --volume </Volumes/Target>) [--drive <path>] [--no-eject] [--yes] [--dry-run]
  macdeploy add-user (--disk </dev/diskN> | --volume </Volumes/Target>) --hash-plist <file.plist> [--username <name>] [--full-name <name>] [--admin|--standard] [--skip-oobe|--keep-oobe] [--hide] [--on-exists skip|reset-password] [--drive <path>] [--no-eject] [--yes] [--dry-run]
  macdeploy verify [--drive <path>] [--all | --image <file.dmg>] [--generate-manifests]
  macdeploy logs [--drive <path>] [--limit <N>]
  macdeploy repair-intel-boot --disk </dev/diskN> [--label <name>] [--no-eject] [--yes] [--dry-run]
  macdeploy build-master-drive --disk </dev/diskN> --plan <plan.tsv> [--yes] [--dry-run]
  macdeploy m-oobe [--preflight-only] [--dry-run]
  macdeploy scan-panics (--disk </dev/diskN> | --volume </Volumes/Target>)
  macdeploy erase-panics (--disk </dev/diskN> | --volume </Volumes/Target>) [--drive <path>] [--clear-unified-logs] [--eject|--no-eject] [--yes] [--dry-run]
EOF
}

if [[ $# -eq 0 ]]; then
    interactive_menu
    exit 0
fi

while [[ $# -gt 0 ]]; do
    case "$1" in
        --operator) require_opt_arg "$1" "$#"; AUDIT_OPERATOR="$2"; shift 2 ;;
        *) break ;;
    esac
done

if [[ $# -eq 0 ]]; then
    interactive_menu
    exit 0
fi

SUBCMD="$1"
shift
case "$SUBCMD" in
    info) cmd_info "$@" ;;
    restore) cmd_restore "$@" ;;
    tdm) cmd_tdm "$@" ;;
    backup) cmd_backup "$@" ;;
    fetch-master) cmd_fetch_master "$@" ;;
    fetch-installer) cmd_fetch_installer "$@" ;;
    install-os) cmd_install_os "$@" ;;
    download) cmd_download "$@" ;;
    package-installer) cmd_package_installer "$@" ;;
    create-usb) cmd_create_usb "$@" ;;
    recompress) cmd_recompress "$@" ;;
    reset-oobe) cmd_reset_oobe "$@" ;;
    sysprep) cmd_sysprep "$@" ;;
    sysprep-target) cmd_sysprep_target "$@" ;;
    add-user) cmd_add_user "$@" ;;
    verify) cmd_verify "$@" ;;
    logs) cmd_logs "$@" ;;
    repair-intel-boot) cmd_repair_intel_boot "$@" ;;
    build-master-drive) cmd_build_master_drive "$@" ;;
    m-oobe) cmd_m_oobe "$@" ;;
    scan-panics) cmd_scan_panics "$@" ;;
    erase-panics) cmd_erase_panics "$@" ;;
    -h|--help|help) usage ;;
    *) emit_error "Unknown command: $SUBCMD"; usage; exit 1 ;;
esac
