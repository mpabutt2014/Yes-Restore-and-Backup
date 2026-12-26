#!/bin/bash
# ==============================================================================
# Yes Restore & Backup — Intel Mac Recovery Fallback Engine (Pure Bash 3.2)
# Developed by Muhammad Muzammal Ashraf
# ==============================================================================
# Runs in EVERY Intel macOS Recovery environment (High Sierra 10.13 through
# Tahoe 26+), including BaseSystem.dmg images where /bin/zsh is NOT installed.
# Zero third-party dependencies. Exclusively targets Intel Macs (x86_64).
# ==============================================================================

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="Yes Restore & Backup"
AUTHOR_NAME="Muhammad Muzammal Ashraf"
ENGINE_VERSION="3.2.0"
MODELS_TSV="$SCRIPT_DIR/intel_models.tsv"

detect_default_drive() {
    case "$SCRIPT_DIR" in
        /Volumes/*)
            local rest="${SCRIPT_DIR#/Volumes/}"
            local vol_name="${rest%%/*}"
            echo "/Volumes/$vol_name"
            return 0
            ;;
    esac
    if [ -d "/Volumes/os" ]; then
        echo "/Volumes/os"
        return 0
    fi
    pwd
}

DRIVE_ROOT="$(detect_default_drive)"
DRY_RUN=0
AUTO_YES=0
AUDIT_OPERATOR="${AUDIT_OPERATOR:-${YES_RESTORE_OPERATOR:-}}"

# Pure Bash 3.2 cleanup tracking (newline-delimited lists avoid set -u empty-array issues)
CLEANUP_DONE=0
CLEANUP_MOUNTED_VOLS=""
CLEANUP_ATTACHED_DISKS=""
CLEANUP_FILES=""

_cleanup_list_add() {
    local cur="$1"
    local item="$2"
    [ -n "$item" ] || { printf '%s' "$cur"; return 0; }
    if [ -z "$cur" ]; then
        printf '%s' "$item"
    else
        printf '%s
%s' "$cur" "$item"
    fi
}

_cleanup_list_remove() {
    local cur="$1"
    local target="$2"
    local out="" line=""
    [ -n "$cur" ] || return 0
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        if [ "$line" != "$target" ]; then
            if [ -z "$out" ]; then
                out="$line"
            else
                out="${out}
${line}"
            fi
        fi
    done <<EOF
$cur
EOF
    printf '%s' "$out"
}

register_cleanup_vol() { CLEANUP_MOUNTED_VOLS="$(_cleanup_list_add "$CLEANUP_MOUNTED_VOLS" "$1")"; }
unregister_cleanup_vol() { CLEANUP_MOUNTED_VOLS="$(_cleanup_list_remove "$CLEANUP_MOUNTED_VOLS" "$1")"; }
register_cleanup_disk() { CLEANUP_ATTACHED_DISKS="$(_cleanup_list_add "$CLEANUP_ATTACHED_DISKS" "$1")"; }
unregister_cleanup_disk() { CLEANUP_ATTACHED_DISKS="$(_cleanup_list_remove "$CLEANUP_ATTACHED_DISKS" "$1")"; }
register_cleanup_file() { CLEANUP_FILES="$(_cleanup_list_add "$CLEANUP_FILES" "$1")"; }
unregister_cleanup_file() { CLEANUP_FILES="$(_cleanup_list_remove "$CLEANUP_FILES" "$1")"; }

cleanup_all() {
    if [ "$CLEANUP_DONE" -eq 1 ]; then
        return 0
    fi
    CLEANUP_DONE=1
    local item=""
    if [ -n "$CLEANUP_MOUNTED_VOLS" ]; then
        while IFS= read -r item; do
            [ -n "$item" ] || continue
            /usr/sbin/diskutil unmount "$item" >/dev/null 2>&1 || /usr/sbin/diskutil unmount force "$item" >/dev/null 2>&1 || true
        done <<EOF
$CLEANUP_MOUNTED_VOLS
EOF
    fi
    if [ -n "$CLEANUP_ATTACHED_DISKS" ]; then
        while IFS= read -r item; do
            [ -n "$item" ] || continue
            /usr/bin/hdiutil detach "$item" -force >/dev/null 2>&1 || true
        done <<EOF
$CLEANUP_ATTACHED_DISKS
EOF
    fi
    if [ -n "$CLEANUP_FILES" ]; then
        while IFS= read -r item; do
            [ -n "$item" ] || continue
            [ -e "$item" ] && /bin/rm -rf -- "$item" >/dev/null 2>&1 || true
        done <<EOF
$CLEANUP_FILES
EOF
    fi
}
trap cleanup_all EXIT
trap 'cleanup_all; exit 130' INT
trap 'cleanup_all; exit 143' TERM

banner() {
    echo "======================================================================"
    echo "  $APP_NAME (v$ENGINE_VERSION) — Intel Recovery Engine (Bash)"
    echo "  Developed by $AUTHOR_NAME"
    echo "======================================================================"
}

emit_info()  { echo "[INFO] $1"; }
emit_warn()  { echo "[WARN] $1"; }
emit_error() { echo "[ERROR] $1" >&2; }

whole_disk_node() {
    local d="$1"
    local short="${d#/dev/}"
    local base
    base="$(echo "$short" | /usr/bin/sed -E 's/^(disk[0-9]+)s[0-9]+.*$/\1/')"
    if [ -n "$base" ]; then
        echo "/dev/$base"
    fi
}

get_host_arch() { /usr/bin/uname -m 2>/dev/null || echo "unknown"; }
get_hw_model()  { /usr/sbin/sysctl -n hw.model 2>/dev/null || echo "Unknown"; }
get_cpu_brand() { /usr/sbin/sysctl -n machdep.cpu.brand_string 2>/dev/null || echo "Unknown"; }
get_ram_gb() {
    local bytes
    bytes="$(/usr/sbin/sysctl -n hw.memsize 2>/dev/null || echo 0)"
    if [ -n "$bytes" ] && [ "$bytes" -gt 0 ] 2>/dev/null; then
        echo $(( bytes / 1073741824 ))
    else
        echo "0"
    fi
}

get_serial_number() {
    /usr/sbin/ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null \
        | /usr/bin/awk -F'"' '!f && /IOPlatformSerialNumber/{print $4; f=1}'
}

detect_t2_chip() {
    if /usr/sbin/ioreg -rn AppleT2Controller 2>/dev/null | /usr/bin/grep -q "AppleT2Controller"; then
        echo "1"
    else
        echo "0"
    fi
}

get_battery_cycles() {
    local cycles
    cycles="$(/usr/sbin/ioreg -rn AppleSmartBattery 2>/dev/null | /usr/bin/awk -F'= ' '!f && /"CycleCount" =/{print $2; f=1}')"
    if [ -n "$cycles" ]; then
        echo "$cycles"
    else
        echo "N/A"
    fi
}

get_internal_physical_disk() {
    local disk
    disk="$(/usr/sbin/diskutil list internal physical 2>/dev/null | /usr/bin/awk '!f && /^\/dev\/disk[0-9]+/{print $1; f=1}')"
    if [ -z "$disk" ]; then
        disk="$(/usr/sbin/diskutil list 2>/dev/null | /usr/bin/awk '!f && /^\/dev\/disk[0-9]+.*\(internal, physical\)/{print $1; f=1}')"
    fi
    echo "$disk"
}

# Returns space-separated whole-disk nodes (/dev/diskN) covering BOTH synthesized APFS container
# and underlying physical store disk(s) for a path (safe on both APFS and HFS+ drives).
get_backing_whole_disks() {
    local path="$1"
    [ -n "$path" ] || return 0
    local whole phys_store phys_base result=""
    local query_target="$path"
    whole="$(/usr/sbin/diskutil info "$query_target" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Part of Whole:/{print $2; f=1}')"
    if [ -z "$whole" ]; then
        # Fallback for files, subdirectories, or non-existent target paths: walk up to
        # nearest existing ancestor and resolve the mounted device node via /bin/df -P.
        local probe="$path"
        case "$probe" in
            /dev/disk*|disk*)
                ;;
            *)
                while [ -n "$probe" ] && [ ! -e "$probe" ]; do
                    local parent
                    parent="$(/usr/bin/dirname "$probe" 2>/dev/null || echo "")"
                    if [ -z "$parent" ] || [ "$parent" = "$probe" ]; then
                        probe=""
                        break
                    fi
                    probe="$parent"
                done
                if [ -n "$probe" ] && [ -e "$probe" ]; then
                    local df_dev
                    df_dev="$(/bin/df -P "$probe" 2>/dev/null | /usr/bin/awk 'NR==2 {print $1}')"
                    if [ -n "$df_dev" ]; then
                        query_target="$df_dev"
                        whole="$(/usr/sbin/diskutil info "$query_target" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Part of Whole:/{print $2; f=1}')"
                        if [ -z "$whole" ]; then
                            case "$df_dev" in
                                /dev/disk*|disk*)
                                    local df_base
                                    df_base="$(whole_disk_node "$df_dev")"
                                    whole="${df_base#/dev/}"
                                    ;;
                            esac
                        fi
                    fi
                fi
                ;;
        esac
    fi
    if [ -n "$whole" ]; then
        result="/dev/$whole"
        phys_store="$(/usr/sbin/diskutil info "/dev/$whole" 2>/dev/null | /usr/bin/awk -F': *' '/APFS Physical Store:/{print $2}')"
        if [ -z "$phys_store" ]; then
            phys_store="$(/usr/sbin/diskutil list "/dev/$whole" 2>/dev/null | /usr/bin/awk '/Physical Store/{for(i=1;i<=NF;i++){if($i ~ /^disk[0-9]+/){print $i}}}')"
        fi
        local ps=""
        if [ -n "$phys_store" ]; then
            while IFS= read -r ps; do
                [ -n "$ps" ] || continue
                phys_base="$(whole_disk_node "$ps")"
                if [ -n "$phys_base" ]; then
                    case " $result " in
                        *" $phys_base "*) ;;
                        *) result="$result $phys_base" ;;
                    esac
                fi
            done <<EOF
$phys_store
EOF
        fi
    fi
    echo "$result"
}

disk_matches_any() {
    local needle
    needle="$(whole_disk_node "$1")"
    shift
    [ -n "$needle" ] || return 1
    local arg item old_ifs
    for arg in "$@"; do
        old_ifs="$IFS"
        IFS=' 	
'
        set -f
        for item in $arg; do
            set +f
            IFS="$old_ifs"
            if [ -n "$item" ] && [ "$needle" = "$(whole_disk_node "$item")" ]; then
                return 0
            fi
        done
        set +f
        IFS="$old_ifs"
    done
    return 1
}

get_disk_total_bytes() {
    local disk="$1"
    local bytes
    bytes="$(/usr/sbin/diskutil info "$disk" 2>/dev/null \
        | /usr/bin/awk -F'\\(' '!f && /Disk Size:/{gsub(/[^0-9]/, "", $2); print $2; f=1}')"
    if [ -n "$bytes" ]; then
        echo "$bytes"
    else
        echo "0"
    fi
}

get_disk_field() {
    local disk="$1"
    local field="$2"
    if [ -z "$disk" ]; then
        echo "Unknown"
        return 0
    fi
    local val
    val="$(/usr/sbin/diskutil info "$disk" 2>/dev/null | /usr/bin/awk -F': *' -v pat="$field" '!f && index($0, pat) > 0 {print $2; f=1}')"
    if [ -n "$val" ]; then
        echo "$val"
    else
        echo "Unknown"
    fi
}

lookup_model_row() {
    local model_id="$1"
    if [ ! -f "$MODELS_TSV" ]; then
        return 1
    fi
    /usr/bin/awk -F'\t' -v m="$model_id" '$1 == m { print $0; exit }' "$MODELS_TSV"
}

read_manifest_field() {
    local manifest="$1"
    local key="$2"
    if [ ! -f "$manifest" ]; then
        return 0
    fi
    /usr/bin/awk -v k="\"$key\"" '
        { gsub(/\r$/, "") }
        index($0, k) {
            pos = index($0, k)
            rest = substr($0, pos + length(k))
            if (rest ~ /^[ \t]*:/) {
                sub(/^[ \t]*:[ \t]*/, "", rest)
                sub(/,[ \t]*$/, "", rest)
                sub(/[ \t]+$/, "", rest)
                gsub(/^"|"$/, "", rest)
                print rest
                exit
            }
        }
    ' "$manifest" 2>/dev/null
}

is_dmg_intel_compatible() {
    local dmg="$1"
    local manifest="${dmg%.dmg}.json"
    if [ -f "$manifest" ]; then
        local m_arch
        m_arch="$(read_manifest_field "$manifest" "architecture")"
        if [ -n "$m_arch" ] && [ "$m_arch" != "x86_64" ]; then
            return 1
        fi
    fi
    return 0
}

resolve_image_for_model() {
    local model_id="$1"
    local imgs_dir="$2"
    local row latest_os latest_major hints

    row="$(lookup_model_row "$model_id" 2>/dev/null || true)"
    if [ -z "$row" ]; then
        return 1
    fi

    latest_os="$(echo "$row" | /usr/bin/awk -F'\t' '{print $3}')"
    latest_major="$(echo "$row" | /usr/bin/awk -F'\t' '{print $4}')"
    hints="$(echo "$row" | /usr/bin/awk -F'\t' '{print $6}')"

    # Priority 1: Scan sidecar .json manifests for highest compatible x86_64 image <= latest_major
    local best_dmg="" best_major=0 dmg manifest m_arch m_major
    for dmg in "$imgs_dir"/*.dmg; do
        [ -f "$dmg" ] || continue
        manifest="${dmg%.dmg}.json"
        if [ -f "$manifest" ]; then
            m_arch="$(read_manifest_field "$manifest" "architecture")"
            m_major="$(read_manifest_field "$manifest" "osMajor")"
            if [ -n "$m_arch" ] && [ "$m_arch" != "x86_64" ]; then
                continue
            fi
            if [ -n "$m_major" ] && [ "$m_major" -eq "$m_major" ] 2>/dev/null; then
                if [ "$m_major" -le "$latest_major" ] && [ "$m_major" -gt "$best_major" ]; then
                    best_major="$m_major"
                    best_dmg="$dmg"
                fi
            fi
        fi
    done

    if [ -n "$best_dmg" ]; then
        echo "$best_dmg"
        return 0
    fi

    # Priority 2: Legacy filename hints from intel_models.tsv (enforce x86_64 + OS ceiling guard)
    local hints_rem="$hints" hint=""
    while [ -n "$hints_rem" ]; do
        case "$hints_rem" in
            *,*)
                hint="${hints_rem%%,*}"
                hints_rem="${hints_rem#*,}"
                ;;
            *)
                hint="$hints_rem"
                hints_rem=""
                ;;
        esac
        [ -n "$hint" ] || continue
        if [ -f "$imgs_dir/$hint" ] && is_dmg_intel_compatible "$imgs_dir/$hint"; then
            local h_man="${imgs_dir}/${hint%.dmg}.json"
            local h_maj=""
            if [ -f "$h_man" ]; then
                h_maj="$(read_manifest_field "$h_man" "osMajor")"
            fi
            if [ -n "$h_maj" ] && [ "$h_maj" -eq "$h_maj" ] 2>/dev/null && [ "$h_maj" -gt "$latest_major" ] 2>/dev/null; then
                continue
            fi
            echo "$imgs_dir/$hint"
            return 0
        fi
    done

    # Priority 3: Case-insensitive OS name match (normalized spaces/underscores/hyphens + OS ceiling guard)
    local os_compact
    os_compact="$(echo "$latest_os" | /usr/bin/tr -d ' _-' | /usr/bin/tr '[:upper:]' '[:lower:]')"
    for dmg in "$imgs_dir"/*.dmg; do
        [ -f "$dmg" ] || continue
        is_dmg_intel_compatible "$dmg" || continue
        local c_man="${dmg%.dmg}.json"
        local c_maj=""
        if [ -f "$c_man" ]; then
            c_maj="$(read_manifest_field "$c_man" "osMajor")"
        fi
        if [ -n "$c_maj" ] && [ "$c_maj" -eq "$c_maj" ] 2>/dev/null && [ "$c_maj" -gt "$latest_major" ] 2>/dev/null; then
            continue
        fi
        local base_lc
        base_lc="$(/usr/bin/basename "$dmg" | /usr/bin/tr -d ' _-' | /usr/bin/tr '[:upper:]' '[:lower:]')"
        case "$base_lc" in
            *"$os_compact"*)
                echo "$dmg"
                return 0
                ;;
        esac
    done

    return 1
}

resolve_all_synthesized_apfs_containers() {
    local phys_disk="$1"
    local short="${phys_disk#/dev/}"
    /usr/sbin/diskutil list 2>/dev/null | /usr/bin/awk -v p="$short" '
        /^\/dev\/disk[0-9]+ \(synthesized\)/ {
            cur = $1
            sub("^/dev/", "", cur)
            next
        }
        /^\/dev\/disk/ { cur = ""; next }
        cur != "" && /Physical Store/ {
            if ($0 ~ ("Physical Store " p "(s[0-9]+)?([^0-9]|$)")) {
                print cur
            }
        }
    '
}

resolve_synthesized_apfs_container() {
    resolve_all_synthesized_apfs_containers "$1" | /usr/bin/head -n 1
}

rename_restored_system_volume() {
    local target_disk="$1"
    local desired_name="${2:-Macintosh HD}"
    local synth_dev
    synth_dev="$(resolve_synthesized_apfs_container "$target_disk")"
    if [ -z "$synth_dev" ]; then
        return 0
    fi
    local sys_vol
    sys_vol="$(/usr/sbin/diskutil list "/dev/$synth_dev" 2>/dev/null \
        | /usr/bin/awk '/APFS Volume/ && !/Preboot|Recovery|VM|Update|- Data/{print $NF; exit}')"
    if [ -n "$sys_vol" ]; then
        /usr/sbin/diskutil rename "/dev/$sys_vol" "$desired_name" >/dev/null 2>&1 || true
    fi
}

csv_escape() {
    local s="$1"
    s="$(printf '%s' "$s" | /usr/bin/tr '\r\n' '  ')"
    s="${s//\"/\"\"}"
    printf '"%s"' "$s"
}

append_audit_log() {
    local drive="$1"
    local mode="$2"
    local serial="$3"
    local model="$4"
    local marketing="$5"
    local cpu="$6"
    local ram="$7"
    local ssd="$8"
    local smart="$9"
    shift 9
    local battery="$1"
    local image="$2"
    local os_label="$3"
    local duration="$4"
    local status="$5"
    local notes="$6"

    if [ -n "${AUDIT_OPERATOR:-}" ]; then
        case "$notes" in
            *Operator=*) ;;
            "") notes="Operator=${AUDIT_OPERATOR}" ;;
            *)  notes="${notes} | Operator=${AUDIT_OPERATOR}" ;;
        esac
    fi

    local logs_dir="$drive/logs"
    local csv="$logs_dir/restore_history.csv"
    local lock_dir="$logs_dir/.restore_history.lock.d"
    if [ "$DRY_RUN" -eq 1 ]; then
        return 0
    fi
    /bin/mkdir -p "$logs_dir" >/dev/null 2>&1 || return 0

    local ts csv_header csv_row
    ts="$(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')"
    csv_header="Timestamp,Mode,Serial,ModelID,ModelName,CPU,RAM_GB,SSD,SMART,BatteryCycles,Image,OSLabel,DurationSeconds,Status,Notes"
    csv_row="$(printf '%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s' \
        "$(csv_escape "$ts")" \
        "$(csv_escape "$mode")" \
        "$(csv_escape "$serial")" \
        "$(csv_escape "$model")" \
        "$(csv_escape "$marketing")" \
        "$(csv_escape "$cpu")" \
        "$(csv_escape "$ram")" \
        "$(csv_escape "$ssd")" \
        "$(csv_escape "$smart")" \
        "$(csv_escape "$battery")" \
        "$(csv_escape "$image")" \
        "$(csv_escape "$os_label")" \
        "$(csv_escape "$duration")" \
        "$(csv_escape "$status")" \
        "$(csv_escape "$notes")")"

    local got_lock=0 attempt=0 now_s lock_mtime
    while [ "$attempt" -lt 50 ]; do
        if /bin/mkdir "$lock_dir" 2>/dev/null; then
            got_lock=1
            break
        fi
        # Recover stale lock older than 30 seconds
        now_s="$(/bin/date +%s 2>/dev/null || echo 0)"
        lock_mtime="$(/usr/bin/stat -f%m "$lock_dir" 2>/dev/null || echo "$now_s")"
        if [ "$now_s" -gt 0 ] 2>/dev/null && [ $(( now_s - lock_mtime )) -ge 30 ] 2>/dev/null; then
            /bin/rmdir "$lock_dir" 2>/dev/null || true
            continue
        fi
        /bin/sleep 0.1 2>/dev/null || /bin/sleep 1
        attempt=$(( attempt + 1 ))
    done

    if [ ! -f "$csv" ] || [ ! -s "$csv" ]; then
        printf '%s\n' "$csv_header" > "$csv" 2>/dev/null || true
    fi
    printf '%s\n' "$csv_row" >> "$csv" 2>/dev/null || true

    if [ "$got_lock" -eq 1 ]; then
        /bin/rmdir "$lock_dir" 2>/dev/null || true
    fi
}

# Pure Bash 3.2 guard for macOS 26/27 Apple Silicon hosts where APFSContainerEFIEmbed returns
# error 49197 (ENOTSUP) AFTER 100% of APFS volumes (System, Data, Preboot, Recovery) completed.
verify_asr_efi_embed_only_failure() {
    local target_disk="$1"
    local log_file="$2"
    [ -f "$log_file" ] || return 1
    if ! /usr/bin/grep -qiE "embed the APFS EFI driver|APFS EFI driver.*49197|error 49197" "$log_file" 2>/dev/null; then
        return 1
    fi
    local post_synth
    post_synth="$(resolve_synthesized_apfs_container "$target_disk")"
    [ -n "$post_synth" ] || return 1

    local apfs_info
    apfs_info="$(/usr/sbin/diskutil apfs list "/dev/$post_synth" 2>/dev/null || true)"
    [ -n "$apfs_info" ] || return 1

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
    [ -n "$summary" ] || return 1

    local sys_vol="" sys_name="" sys_bytes=0
    local data_vol="" data_name="" data_bytes=0
    local preboot_vol="" preboot_bytes=0
    local entry role vol name bytes
    while IFS= read -r entry; do
        [ -n "$entry" ] || continue
        role="$(echo "$entry" | /usr/bin/awk -F'|' '{print $1}')"
        vol="$(echo "$entry" | /usr/bin/awk -F'|' '{print $2}')"
        name="$(echo "$entry" | /usr/bin/awk -F'|' '{print $3}')"
        bytes="$(echo "$entry" | /usr/bin/awk -F'|' '{print $4}')"
        case "$role" in
            System)   sys_vol="$vol"; sys_name="$name"; sys_bytes="${bytes:-0}" ;;
            Data)     data_vol="$vol"; data_name="$name"; data_bytes="${bytes:-0}" ;;
            Preboot)  preboot_vol="$vol"; preboot_bytes="${bytes:-0}" ;;
            Other)
                if [ -z "$sys_vol" ] && [ "${bytes:-0}" -ge 500000000 ] 2>/dev/null; then
                    sys_vol="$vol"; sys_name="$name"; sys_bytes="${bytes:-0}"
                fi ;;
        esac
    done <<EOF
$summary
EOF

    [ -n "$sys_vol" ] || return 1
    [ "$sys_bytes" -ge 500000000 ] 2>/dev/null || return 1
    case "$sys_name" in
        ASRNewVolume_*) return 1 ;;
    esac
    if [ -n "$data_vol" ]; then
        [ "$data_bytes" -ge 10000000 ] 2>/dev/null || return 1
        case "$data_name" in
            ASRDataVolume_*) return 1 ;;
        esac
    fi
    if [ -n "$preboot_vol" ]; then
        [ "$preboot_bytes" -ge 1000000 ] 2>/dev/null || return 1
    fi

    emit_warn "Apple asr completed APFS volume replication before host returned error 49197 (ENOTSUP) on legacy apfs.efi embed; verified complete APFS volumes on /dev/$post_synth."
    # If bundled yes-apfs-efi-embed is available, embed official apfs.efi for 2013-2017 non-T2 Macs
    local embed_tool="$SCRIPT_DIR/yes-apfs-efi-embed"
    if [ -x "$embed_tool" ]; then
        local phys_store
        phys_store="$(/usr/sbin/diskutil apfs list "/dev/$post_synth" 2>/dev/null | /usr/bin/awk '/APFS Physical Store Disk:/ { for (i=1;i<=NF;i++) if ($i ~ /^disk[0-9]+s[0-9]+$/) { print $i; exit } }' || true)"
        if [ -n "$phys_store" ]; then
            local tmp_efi
            tmp_efi="$(/usr/bin/mktemp /tmp/yes_rec_apfs_XXXXXX)"
            register_cleanup_file "$tmp_efi"
            local has_efi=0
            local sys_mnt="" sys_was_mounted=1
            sys_mnt="$(/usr/sbin/diskutil info "/dev/$sys_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
            if [ -z "$sys_mnt" ]; then
                sys_was_mounted=0
                if /usr/sbin/diskutil mount readOnly "/dev/$sys_vol" >/dev/null 2>&1; then
                    register_cleanup_vol "/dev/$sys_vol"
                fi
                sys_mnt="$(/usr/sbin/diskutil info "/dev/$sys_vol" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}' || true)"
            fi
            if [ -n "$sys_mnt" ] && [ -f "$sys_mnt/usr/standalone/i386/apfs.efi" ]; then
                /bin/cp -f "$sys_mnt/usr/standalone/i386/apfs.efi" "$tmp_efi" 2>/dev/null && has_efi=1
            fi
            if [ "$sys_was_mounted" -eq 0 ]; then
                /usr/sbin/diskutil unmount "/dev/$sys_vol" >/dev/null 2>&1 || true
                unregister_cleanup_vol "/dev/$sys_vol"
            fi
            if [ "$has_efi" -eq 0 ] && [ -f "/usr/standalone/i386/apfs.efi" ]; then
                /bin/cp -f "/usr/standalone/i386/apfs.efi" "$tmp_efi" 2>/dev/null && has_efi=1
            fi
            if [ "$has_efi" -eq 1 ]; then
                /usr/sbin/diskutil unmountDisk force "/dev/$post_synth" >/dev/null 2>&1 || true
                /usr/sbin/diskutil unmount force "/dev/$phys_store" >/dev/null 2>&1 || true
                /bin/sleep 1
                if "$embed_tool" --device "/dev/r$phys_store" --efi "$tmp_efi" >/dev/null 2>&1; then
                    emit_info "Embedded APFS EFI Jumpstart driver (apfs.efi) onto /dev/r$phys_store via yes-apfs-efi-embed."
                fi
            fi
            /bin/rm -f -- "$tmp_efi" 2>/dev/null || true
            unregister_cleanup_file "$tmp_efi"
        fi
    fi
    return 0
}

run_asr_with_efi_guard() {
    local target_disk="$1"
    shift
    local log_file
    log_file="$(/usr/bin/mktemp /tmp/yes_restore_rec_asr_XXXXXX)"
    register_cleanup_file "$log_file"
    : > "$log_file"
    /usr/sbin/asr "$@" 2>&1 | /usr/bin/tee "$log_file"
    local asr_rc="${PIPESTATUS[0]}"
    if [ "$asr_rc" -eq 0 ]; then
        /bin/rm -f -- "$log_file" >/dev/null 2>&1 || true
        unregister_cleanup_file "$log_file"
        return 0
    fi
    if verify_asr_efi_embed_only_failure "$target_disk" "$log_file"; then
        /bin/rm -f -- "$log_file" >/dev/null 2>&1 || true
        unregister_cleanup_file "$log_file"
        return 0
    fi
    /bin/rm -f -- "$log_file" >/dev/null 2>&1 || true
    unregister_cleanup_file "$log_file"
    return 1
}

cmd_info() {
    local drive="$DRIVE_ROOT"
    while [ $# -gt 0 ]; do
        case "$1" in
            --drive)
                if [ $# -lt 2 ]; then emit_error "Missing value for --drive"; exit 1; fi
                drive="$2"; shift 2 ;;
            *) shift ;;
        esac
    done

    local arch model cpu ram serial has_t2 battery disk ssd_name ssd_size smart
    arch="$(get_host_arch)"
    model="$(get_hw_model)"
    cpu="$(get_cpu_brand)"
    ram="$(get_ram_gb)"
    serial="$(get_serial_number)"
    has_t2="$(detect_t2_chip)"
    battery="$(get_battery_cycles)"
    disk="$(get_internal_physical_disk)"
    ssd_name="$(get_disk_field "$disk" "Device / Media Name:")"
    ssd_size="$(get_disk_field "$disk" "Disk Size:")"
    smart="$(get_disk_field "$disk" "SMART Status:")"

    local row marketing latest_os matched_dmg catalog_count
    row="$(lookup_model_row "$model" 2>/dev/null || true)"
    marketing="$(echo "$row" | /usr/bin/awk -F'\t' '{print $2}')"
    latest_os="$(echo "$row" | /usr/bin/awk -F'\t' '{print $3}')"
    matched_dmg="$(resolve_image_for_model "$model" "$drive/imgs" 2>/dev/null || true)"
    catalog_count=0
    if [ -f "$MODELS_TSV" ]; then
        catalog_count="$(/usr/bin/awk 'NR > 1 && NF > 0 && !/^[[:space:]]*#/ { c++ } END { print c+0 }' "$MODELS_TSV")"
    fi

    banner
    echo "  Imaging Drive        : $drive ($([ -d "$drive" ] && echo "Mounted" || echo "Not Mounted"))"
    echo "  Intel Catalog Rules  : $catalog_count models mapped (x86_64)"
    echo "  Architecture         : $arch"
    echo "  Model Identifier     : $model"
    echo "  Marketing Name       : ${marketing:-Host Mac / Not in Intel Target Catalog}"
    echo "  Latest Official OS   : ${latest_os:-N/A}"
    echo "  T2 Security Chip     : $([ "$has_t2" = "1" ] && echo "Yes" || echo "No")"
    echo "  CPU                  : $cpu"
    echo "  Memory               : ${ram} GB"
    echo "  Serial Number        : ${serial:-Unknown}"
    echo "  Internal Disk        : ${disk:-Not Detected} ($ssd_name — $ssd_size)"
    echo "  SMART Status         : $smart"
    echo "  Battery Cycles       : $battery"
    echo "  Matched Restore DMG  : ${matched_dmg:-None found in $drive/imgs}"
    echo "======================================================================"
}

cmd_restore() {
    local drive="$DRIVE_ROOT"
    local override_image=""
    local override_target=""

    while [ $# -gt 0 ]; do
        case "$1" in
            --drive)
                if [ $# -lt 2 ]; then emit_error "Missing value for --drive"; exit 1; fi
                drive="$2"; shift 2 ;;
            --image)
                if [ $# -lt 2 ]; then emit_error "Missing value for --image"; exit 1; fi
                override_image="$2"; shift 2 ;;
            --target|--disk)
                if [ $# -lt 2 ]; then emit_error "Missing value for $1"; exit 1; fi
                override_target="$2"; shift 2 ;;
            --operator)
                if [ $# -lt 2 ]; then emit_error "Missing value for --operator"; exit 1; fi
                AUDIT_OPERATOR="$2"; shift 2 ;;
            --yes|-y) AUTO_YES=1; shift ;;
            --dry-run) DRY_RUN=1; shift ;;
            *) emit_error "Unknown restore option: $1"; exit 1 ;;
        esac
    done

    banner

    local arch model cpu ram serial has_t2 battery
    arch="$(get_host_arch)"
    model="$(get_hw_model)"
    cpu="$(get_cpu_brand)"
    ram="$(get_ram_gb)"
    serial="$(get_serial_number)"
    has_t2="$(detect_t2_chip)"
    battery="$(get_battery_cycles)"

    if [ "$arch" != "x86_64" ] && [ "$DRY_RUN" -eq 0 ]; then
        emit_error "This Recovery engine exclusively targets Intel Macs (x86_64). Detected architecture: $arch."
        exit 1
    fi

    local row marketing latest_os row_t2
    row="$(lookup_model_row "$model" 2>/dev/null || true)"
    marketing="$(echo "$row" | /usr/bin/awk -F'\t' '{print $2}')"
    latest_os="$(echo "$row" | /usr/bin/awk -F'\t' '{print $3}')"
    row_t2="$(echo "$row" | /usr/bin/awk -F'\t' '{print $5}')"
    [ "$row_t2" = "1" ] && has_t2="1"

    local target_disk="${override_target:-$(get_internal_physical_disk)}"
    if [ -z "$target_disk" ]; then
        emit_error "Could not safely detect an internal physical disk."
        exit 1
    fi
    case "$target_disk" in
        /dev/*) ;;
        *) target_disk="/dev/$target_disk" ;;
    esac
    target_disk="$(whole_disk_node "$target_disk")"

    local root_boot_disks
    root_boot_disks="$(get_backing_whole_disks "/")"
    if [ -z "$root_boot_disks" ]; then
        emit_error "SAFETY BLOCK: Unable to determine active host macOS boot disk (/). Refusing to erase $target_disk."
        exit 1
    fi
    if disk_matches_any "$target_disk" "$root_boot_disks"; then
        emit_error "SAFETY BLOCK: Target disk $target_disk is the active host macOS boot disk (/)!"
        exit 1
    fi

    local drive_disks
    drive_disks="$(get_backing_whole_disks "$drive")"
    if [ -n "$drive_disks" ] && disk_matches_any "$target_disk" "$drive_disks"; then
        emit_error "SAFETY BLOCK: Target disk $target_disk is the imaging drive ($drive)!"
        exit 1
    fi

    local dmg_path=""
    if [ -n "$override_image" ]; then
        if [ -f "$override_image" ]; then
            dmg_path="$override_image"
        elif [ -f "$drive/imgs/$override_image" ]; then
            dmg_path="$drive/imgs/$override_image"
        else
            emit_error "Specified image not found: $override_image"
            exit 1
        fi
    else
        dmg_path="$(resolve_image_for_model "$model" "$drive/imgs" 2>/dev/null || true)"
        if [ -z "$dmg_path" ]; then
            emit_error "No compatible .dmg image found in $drive/imgs for $model (${latest_os:-Unknown})."
            emit_info "Use --image <file.dmg> to specify an image manually."
            exit 1
        fi
    fi

    # Pre-Restore Capacity Guard
    if [ -f "$dmg_path" ]; then
        local dmg_bytes target_bytes
        dmg_bytes="$(/usr/bin/stat -f%z "$dmg_path" 2>/dev/null || echo 0)"
        target_bytes="$(get_disk_total_bytes "$target_disk")"
        if [ "$dmg_bytes" -gt 0 ] 2>/dev/null && [ "$target_bytes" -gt 0 ] 2>/dev/null && [ "$dmg_bytes" -gt "$target_bytes" ]; then
            emit_error "CAPACITY BLOCK: Image exceeds target disk $target_disk capacity. Aborting before erase."
            exit 1
        fi
    fi

    local manifest="${dmg_path%.dmg}.json"
    local snap_uuid=""
    if [ -f "$manifest" ]; then
        snap_uuid="$(read_manifest_field "$manifest" "sealedSnapshotUUID")"
    fi

    local ssd_name ssd_size smart dmg_name
    ssd_name="$(get_disk_field "$target_disk" "Device / Media Name:")"
    ssd_size="$(get_disk_field "$target_disk" "Disk Size:")"
    smart="$(get_disk_field "$target_disk" "SMART Status:")"
    dmg_name="$(/usr/bin/basename "$dmg_path")"

    emit_info "Model      : $model (${marketing:-Intel Mac})"
    emit_info "Serial     : ${serial:-Unknown} | CPU: $cpu | RAM: ${ram}GB"
    emit_info "Target SSD : $target_disk ($ssd_name — $ssd_size | SMART: $smart)"
    emit_info "Image      : $dmg_path (Latest Official OS: ${latest_os:-N/A})"
    [ -n "$snap_uuid" ] && emit_info "SSV Snap   : $snap_uuid"
    emit_info "T2 Chip    : $([ "$has_t2" = "1" ] && echo "YES" || echo "NO")"

    if [ "$DRY_RUN" -eq 0 ] && [ "$(/usr/bin/id -u)" -ne 0 ]; then
        emit_error "Restore requires root privileges (run in Recovery Terminal or with sudo)."
        exit 1
    fi

    if [ "$AUTO_YES" -eq 0 ]; then
        printf "ERASE %s (%s) and restore %s? Type YES to continue: " "$target_disk" "$ssd_size" "$dmg_name"
        read -r ans
        if [ "$ans" != "YES" ]; then
            emit_warn "Restore cancelled by user."
            exit 1
        fi
    fi

    local start_sec="$SECONDS"
    local vol_label="YesRestore_$$"
    local target_vol="/Volumes/$vol_label"

    echo ""
    echo "[1/3] Erasing target disk $target_disk to APFS (GPT)..."
    if [ "$DRY_RUN" -eq 1 ]; then
        emit_info "[DRY-RUN] /usr/sbin/diskutil eraseDisk APFS $vol_label GPT $target_disk"
        emit_info "[DRY-RUN] /usr/sbin/asr restore --source $dmg_path --target $target_vol --erase --noprompt --noverify"
        echo "[DONE] Dry-run simulation completed."
        return 0
    fi

    /usr/sbin/diskutil unmountDisk force "$target_disk" >/dev/null 2>&1 || true
    if ! /usr/sbin/diskutil eraseDisk APFS "$vol_label" GPT "$target_disk"; then
        emit_warn "Initial APFS erase reported locked/busy container; deleting all APFS containers and retrying..."
        local locked_synths locked_synth=""
        locked_synths="$(resolve_all_synthesized_apfs_containers "$target_disk")"
        if [ -n "$locked_synths" ]; then
            while IFS= read -r locked_synth; do
                [ -n "$locked_synth" ] || continue
                /usr/sbin/diskutil unmountDisk force "/dev/$locked_synth" >/dev/null 2>&1 || true
                /usr/sbin/diskutil apfs deleteContainer "/dev/$locked_synth" >/dev/null 2>&1 || true
            done <<EOF
$locked_synths
EOF
        fi
        /usr/sbin/diskutil unmountDisk force "$target_disk" >/dev/null 2>&1 || true
        /usr/sbin/diskutil zeroDisk short "$target_disk" >/dev/null 2>&1 || true
        if ! /usr/sbin/diskutil eraseDisk APFS "$vol_label" GPT "$target_disk"; then
            emit_error "Failed to erase $target_disk to APFS."
            exit 1
        fi
    fi

    # Resolve actual mount point (in case macOS appended a numeric suffix)
    if [ ! -d "$target_vol" ]; then
        local resolved_mnt
        resolved_mnt="$(/usr/sbin/diskutil info "$vol_label" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Mount Point:/{print $2; f=1}')"
        [ -n "$resolved_mnt" ] && target_vol="$resolved_mnt"
    fi

    echo ""
    echo "[2/3] Restoring $dmg_name via Apple Software Restore (asr)..."
    local restore_ok=0
    if [ -n "$snap_uuid" ]; then
        if run_asr_with_efi_guard "$target_disk" restore --source "$dmg_path" --target "$target_vol" --erase --noprompt --noverify --toSnapshot "$snap_uuid"; then
            restore_ok=1
        fi
    else
        if run_asr_with_efi_guard "$target_disk" restore --source "$dmg_path" --target "$target_vol" --erase --noprompt --noverify; then
            restore_ok=1
        fi
    fi

    if [ "$restore_ok" -ne 1 ]; then
        local target_synth
        target_synth="$(resolve_synthesized_apfs_container "$target_disk")"
        if [ -n "$target_synth" ]; then
            emit_warn "Retrying asr against unmounted APFS container /dev/$target_synth..."
            /usr/sbin/diskutil unmountDisk force "/dev/$target_synth" >/dev/null 2>&1 || true
            /bin/sleep 2
            if [ -n "$snap_uuid" ]; then
                if run_asr_with_efi_guard "$target_disk" restore --source "$dmg_path" --target "/dev/$target_synth" --erase --noprompt --noverify --toSnapshot "$snap_uuid"; then
                    restore_ok=1
                fi
            else
                if run_asr_with_efi_guard "$target_disk" restore --source "$dmg_path" --target "/dev/$target_synth" --erase --noprompt --noverify; then
                    restore_ok=1
                fi
            fi
        fi
    fi

    # Fallback for raw UDRW / CRawDiskImage / busy APFS containers: attach with non-destructive -shadow (or -readonly) and block-clone GPT+APFS + expand
    if [ "$restore_ok" -ne 1 ]; then
        emit_warn "Direct asr failed (possible UDRW raw disk image or APFS Resource busy); attaching $dmg_name for fallback restore..."
        local shadow_dir shadow_file
        shadow_dir="$(/usr/bin/mktemp -d /tmp/yes_restore_rec_shadow_XXXXXX)"
        register_cleanup_file "$shadow_dir"
        shadow_file="$shadow_dir/overlay.shadow"
        local attach_out phys_dev synth_dev phys_apfs_slice
        attach_out="$(/usr/bin/hdiutil attach "$dmg_path" -noverify -nobrowse -shadow "$shadow_file" -nomount 2>&1 || true)"
        if ! echo "$attach_out" | /usr/bin/grep -q "^/dev/disk[0-9]"; then
            attach_out="$(/usr/bin/hdiutil attach "$dmg_path" -noverify -nobrowse -readonly -nomount 2>&1 || true)"
        fi
        phys_dev="$(echo "$attach_out" | /usr/bin/awk '!f && /^\/dev\/disk[0-9]+[[:space:]]+(GUID_partition_scheme|FDisk_partition_scheme|Apple_partition_scheme)/{print $1; f=1}')"
        phys_apfs_slice="$(echo "$attach_out" | /usr/bin/awk '!f && /^\/dev\/disk[0-9]+s[0-9]+[[:space:]]+Apple_APFS/{print $1; f=1}')"
        if [ -z "$phys_dev" ] && [ -n "$phys_apfs_slice" ]; then
            phys_dev="$(whole_disk_node "$phys_apfs_slice")"
        fi
        if [ -n "$phys_dev" ]; then
            register_cleanup_disk "$phys_dev"
        fi
        synth_dev="$(echo "$attach_out" | /usr/bin/awk '!f && /^\/dev\/disk[0-9]+[[:space:]]+EF57347C/{sub(/^\/dev\//, "", $1); print $1; f=1}')"
        if [ -z "$synth_dev" ] && [ -n "$phys_dev" ]; then
            /bin/sleep 1
            synth_dev="$(resolve_synthesized_apfs_container "$phys_dev")"
        fi

        if [ -n "$phys_dev" ] && [ -n "$phys_apfs_slice" ]; then
            local src_bytes tgt_bytes src_bs tgt_bs
            src_bytes="$(get_disk_total_bytes "$phys_dev")"
            tgt_bytes="$(get_disk_total_bytes "$target_disk")"
            src_bs="$(/usr/sbin/diskutil info "$phys_dev" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Device Block Size:/{gsub(/[^0-9]/, "", $2); print $2; f=1}')"
            tgt_bs="$(/usr/sbin/diskutil info "$target_disk" 2>/dev/null | /usr/bin/awk -F': *' '!f && /Device Block Size:/{gsub(/[^0-9]/, "", $2); print $2; f=1}')"
            if [ -n "$src_bytes" ] && [ "$src_bytes" -gt 0 ] && [ "${src_bs:-512}" = "${tgt_bs:-512}" ]; then
                if [ -z "$tgt_bytes" ] || [ "$tgt_bytes" -eq 0 ] || [ "$src_bytes" -le "$tgt_bytes" ]; then
                    emit_info "Cloning attached GPT+APFS image $phys_dev -> $target_disk and expanding APFS container..."
                    [ -n "$synth_dev" ] && /usr/sbin/diskutil unmountDisk force "/dev/$synth_dev" >/dev/null 2>&1 || true
                    /usr/sbin/diskutil unmountDisk force "$phys_dev" >/dev/null 2>&1 || true
                    local lc_list lc=""
                    lc_list="$(resolve_all_synthesized_apfs_containers "$target_disk")"
                    if [ -n "$lc_list" ]; then
                        while IFS= read -r lc; do
                            [ -n "$lc" ] || continue
                            /usr/sbin/diskutil unmountDisk force "/dev/$lc" >/dev/null 2>&1 || true
                            /usr/sbin/diskutil apfs deleteContainer "/dev/$lc" >/dev/null 2>&1 || true
                        done <<EOF
$lc_list
EOF
                    fi
                    /usr/sbin/diskutil unmountDisk force "$target_disk" >/dev/null 2>&1 || true
                    /bin/sleep 1

                    local phys_id="${phys_dev#/dev/}"
                    local target_id="${target_disk#/dev/}"
                    if /bin/dd if="/dev/r${phys_id}" of="/dev/r${target_id}" bs=4m; then
                        /usr/bin/hdiutil detach "$phys_dev" -force >/dev/null 2>&1 || true
                        unregister_cleanup_disk "$phys_dev"
                        /usr/sbin/diskutil unmountDisk force "$target_disk" >/dev/null 2>&1 || true
                        /bin/sleep 2
                        echo y | /usr/sbin/diskutil repairDisk "$target_disk" >/dev/null 2>&1 || true
                        /bin/sleep 2
                        local target_apfs_slice=""
                        target_apfs_slice="$(/usr/sbin/diskutil list "$target_disk" 2>/dev/null | /usr/bin/awk '/Apple_APFS/{print $NF; exit}')"
                        if [ -n "$target_apfs_slice" ]; then
                            if /usr/sbin/diskutil apfs resizeContainer "/dev/$target_apfs_slice" 0; then
                                emit_info "APFS container expanded cleanly to full capacity on /dev/$target_apfs_slice."
                            else
                                emit_warn "Initial APFS container resize on /dev/$target_apfs_slice failed; repairing GPT header and retrying once..."
                                echo y | /usr/sbin/diskutil repairDisk "$target_disk" >/dev/null 2>&1 || true
                                /bin/sleep 1
                                if ! /usr/sbin/diskutil apfs resizeContainer "/dev/$target_apfs_slice" 0; then
                                    emit_warn "WARNING: APFS container resize on /dev/$target_apfs_slice failed after retry — target volume may remain at source image size until resized manually with 'diskutil apfs resizeContainer /dev/$target_apfs_slice 0'."
                                fi
                            fi
                        fi
                        if [ -n "$(resolve_synthesized_apfs_container "$target_disk")" ]; then
                            restore_ok=1
                        fi
                    else
                        /usr/bin/hdiutil detach "$phys_dev" -force >/dev/null 2>&1 || true
                        unregister_cleanup_disk "$phys_dev"
                    fi
                else
                    /usr/bin/hdiutil detach "$phys_dev" -force >/dev/null 2>&1 || true
                    unregister_cleanup_disk "$phys_dev"
                fi
            else
                /usr/bin/hdiutil detach "$phys_dev" -force >/dev/null 2>&1 || true
                unregister_cleanup_disk "$phys_dev"
            fi
        elif [ -n "$phys_dev" ]; then
            /usr/bin/hdiutil detach "$phys_dev" -force >/dev/null 2>&1 || true
            unregister_cleanup_disk "$phys_dev"
        fi
        /bin/rm -rf -- "$shadow_dir" >/dev/null 2>&1 || true
        unregister_cleanup_file "$shadow_dir"
    fi

    local elapsed=$(( SECONDS - start_sec ))
    if [ "$restore_ok" -ne 1 ]; then
        emit_error "asr restore failed for $dmg_name onto $target_disk."
        append_audit_log "$drive" "Recovery" "${serial:-Unknown}" "$model" "${marketing:-Intel Mac}" "$cpu" "$ram" "$ssd_name ($ssd_size)" "$smart" "$battery" "$dmg_name" "${latest_os:-Custom}" "$elapsed" "FAILED" "asr error"
        exit 1
    fi

    echo ""
    echo "[3/3] Finalizing volume name ('Macintosh HD')..."
    rename_restored_system_volume "$target_disk" "Macintosh HD"

    append_audit_log "$drive" "Recovery" "${serial:-Unknown}" "$model" "${marketing:-Intel Mac}" "$cpu" "$ram" "$ssd_name ($ssd_size)" "$smart" "$battery" "$dmg_name" "${latest_os:-Custom}" "$elapsed" "SUCCESS" "T2=$has_t2"

    echo ""
    echo "======================================================================"
    echo "  RESTORE COMPLETED in $((elapsed / 60))m $((elapsed % 60))s"
    echo "======================================================================"

    if [ "$has_t2" = "1" ]; then
        echo "  T2 SECURITY CHIP DETECTED ($model)"
        echo "  1. Close Terminal (stay in Recovery)."
        echo "  2. Open: Utilities > Startup Security Utility"
        echo "  3. Set Secure Boot back to: Full Security"
        echo "  4. Restart into macOS."
        echo "======================================================================"
    else
        echo "  System will reboot in 5 seconds..."
        /bin/sleep 5
        /sbin/reboot
    fi
}

cmd_logs() {
    local drive="$DRIVE_ROOT"
    local limit=20
    while [ $# -gt 0 ]; do
        case "$1" in
            --drive)
                if [ $# -lt 2 ]; then emit_error "Missing value for --drive"; exit 1; fi
                drive="$2"; shift 2 ;;
            --limit)
                if [ $# -lt 2 ]; then emit_error "Missing value for --limit"; exit 1; fi
                limit="$2"; shift 2 ;;
            *) shift ;;
        esac
    done
    local csv="$drive/logs/restore_history.csv"
    if [ ! -f "$csv" ]; then
        emit_info "No restore history found at $csv"
        return 0
    fi
    /usr/bin/tail -n "$limit" "$csv"
}

cmd_menu() {
    banner
    local model row marketing latest_os matched
    model="$(get_hw_model)"
    row="$(lookup_model_row "$model" 2>/dev/null || true)"
    marketing="$(echo "$row" | /usr/bin/awk -F'\t' '{print $2}')"
    latest_os="$(echo "$row" | /usr/bin/awk -F'\t' '{print $3}')"
    matched="$(resolve_image_for_model "$model" "$DRIVE_ROOT/imgs" 2>/dev/null || true)"

    echo "  Detected Mac  : $model (${marketing:-Intel Mac})"
    echo "  Recommended OS: ${latest_os:-Unknown}"
    echo "  Matched DMG   : ${matched:-None in $DRIVE_ROOT/imgs}"
    echo "----------------------------------------------------------------------"
    echo "  1) Auto-Restore Recommended macOS"
    echo "  2) Choose Specific .dmg from $DRIVE_ROOT/imgs"
    echo "  3) Hardware & Imaging Drive Diagnostics (info)"
    echo "  4) View Recent Restore Logs"
    echo "  q) Quit"
    echo "----------------------------------------------------------------------"
    printf "Select option: "
    read -r choice
    case "$choice" in
        1)
            cmd_restore --drive "$DRIVE_ROOT"
            ;;
        2)
            echo ""
            echo "Available .dmg images in $DRIVE_ROOT/imgs:"
            local idx=0
            local dmg
            for dmg in "$DRIVE_ROOT"/imgs/*.dmg; do
                [ -f "$dmg" ] || continue
                idx=$((idx + 1))
                echo "  $idx) $(/usr/bin/basename "$dmg")"
            done
            if [ "$idx" -eq 0 ]; then
                emit_error "No .dmg files found in $DRIVE_ROOT/imgs"
                exit 1
            fi
            printf "Enter image number (1-%d): " "$idx"
            read -r pick
            local cur=0 chosen=""
            for dmg in "$DRIVE_ROOT"/imgs/*.dmg; do
                [ -f "$dmg" ] || continue
                cur=$((cur + 1))
                if [ "$cur" = "$pick" ]; then
                    chosen="$dmg"
                    break
                fi
            done
            if [ -z "$chosen" ]; then
                emit_error "Invalid selection."
                exit 1
            fi
            cmd_restore --drive "$DRIVE_ROOT" --image "$chosen"
            ;;
        3)
            cmd_info --drive "$DRIVE_ROOT"
            ;;
        4)
            cmd_logs --drive "$DRIVE_ROOT"
            ;;
        q|Q)
            exit 0
            ;;
        *)
            emit_error "Unknown option: $choice"
            exit 1
            ;;
    esac
}

usage() {
    banner
    cat <<EOF
Usage (Intel macOS Recovery — Pure Bash 3.2 Engine):
  macdeploy                                          Interactive Recovery menu
  macdeploy info [--drive <path>]                    Hardware & catalog diagnostics
  macdeploy restore [--image <file.dmg>] [--yes]     Auto-restore internal Intel SSD
  macdeploy logs [--limit <N>]                       Show recent restore audit rows
EOF
}

main() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --operator)
                if [ $# -lt 2 ]; then emit_error "Missing value for --operator"; exit 1; fi
                AUDIT_OPERATOR="$2"
                shift 2
                ;;
            *) break ;;
        esac
    done
    if [ $# -eq 0 ]; then
        cmd_menu
        exit 0
    fi
    local subcmd="$1"
    shift
    case "$subcmd" in
        info)    cmd_info "$@" ;;
        restore) cmd_restore "$@" ;;
        logs)    cmd_logs "$@" ;;
        help|--help|-h) usage ;;
        *)
            emit_error "Command '$subcmd' requires full macOS or run 'macdeploy restore' in Recovery."
            usage
            exit 1
            ;;
    esac
}

main "$@"
