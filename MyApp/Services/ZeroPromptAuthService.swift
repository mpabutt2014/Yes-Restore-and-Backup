//
//  ZeroPromptAuthService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import Darwin
import Foundation
import os

nonisolated enum ZeroPromptStatus: Equatable, Sendable {
    case active
    case notInstalled
    case misconfigured(String)

    var isActive: Bool {
        if case .active = self { return true }
        return false
    }
}

/// Manages one-time administrator setup so technicians never face repeated password prompts
/// during Target Disk Mode restores, backups, VDM DFU restarts, Content Cache toggles, or OOBE cleanup.
///
/// Security model:
/// - Installs a root-owned (`root:wheel`, `0755`) whitelist-only runner at
///   `/Library/PrivilegedHelperTools/com.muzammal.yes-restore-backup.runner`.
/// - Installs a `visudo -cf` verified rule at `/etc/sudoers.d/yes-restore-backup` (`root:wheel`, `0440`)
///   granting `NOPASSWD` ONLY to that exact runner binary for the current macOS admin account.
/// - Because the app invokes `/usr/bin/sudo -n <runner>` directly as a child process (bypassing
///   `com.apple.authtrampoline`), macOS preserves `Yes Restore & Backup.app` as the TCC Responsible
///   Process so Full Disk Access is inherited automatically with zero popups.
nonisolated enum ZeroPromptAuthService {
    static let runnerDirectory = "/Library/PrivilegedHelperTools"
    static let runnerPath = "/Library/PrivilegedHelperTools/com.muzammal.yes-restore-backup.runner"
    static let sudoersPath = "/etc/sudoers.d/yes-restore-backup"
    static let pingToken = "YES_ROOT_RUNNER_OK_V3"
    static let whitelistedScriptHeader = "# YES_RESTORE_WHITELISTED_SCRIPT_V2"

    /// Validates a POSIX username for safe inclusion in `/etc/sudoers.d/`.
    static func isValidPosixUsername(_ username: String) -> Bool {
        guard !username.isEmpty, username.count <= 64 else { return false }
        return username.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil
    }

    /// Generates the strictly scoped sudoers rule for `username`.
    static func sudoersRuleContent(forUsername username: String) -> String {
        """
        # Yes Restore & Backup — One-Time Zero-Prompt Privileged Runner
        # Developed by Muhammad Muzammal Ashraf
        # Grants passwordless root ONLY to the whitelisted root-owned runner below.
        Defaults!\(runnerPath) !requiretty
        \(username) ALL=(root) NOPASSWD: \(runnerPath)
        """ + "\n"
    }

    /// Generates the root-owned whitelist-only runner script.
    static func runnerScriptContent() -> String {
        #"""
        #!/bin/zsh -f
        # ==============================================================================
        # Yes Restore & Backup — Whitelisted Root Runner (Zero-Prompt Access)
        # Developed by Muhammad Muzammal Ashraf
        # ==============================================================================
        set -euo pipefail
        export PATH="/usr/sbin:/usr/bin:/sbin:/bin"

        MODE="${1:-}"
        [[ -z "$MODE" ]] && { echo "ERROR: Missing runner mode." >&2; exit 126; }
        shift

        reject_path_traversal() {
            local p="$1"
            if [[ -z "$p" || "$p" == *".."* || "$p" != /* ]]; then
                echo "ERROR: Rejected unsafe path: $p" >&2
                exit 126
            fi
        }

        find_installed_bench_sha1() {
            local sys_kc="/Library/Keychains/System.keychain"
            /usr/bin/security find-identity -v -p codesigning "$sys_kc" 2>/dev/null \
                | /usr/bin/grep -F '"Yes Restore & Backup Bench Signer"' \
                | /usr/bin/grep -v "CSSMERR_" \
                | /usr/bin/awk '{ for (i=1; i<=NF; i++) if ($i ~ /^[0-9A-Fa-f]{40}$/) { print toupper($i); exit } }' || true
        }

        fix_assetcache_plist_perms() {
            local plist="$1"
            /usr/sbin/chown _assetcache:_assetcache "$plist" 2>/dev/null || true
            /bin/chmod 644 "$plist" 2>/dev/null || true
        }

        ac_defaults() {
            /usr/bin/sudo -u _assetcache /usr/bin/defaults "$@"
        }

        validate_bundled_resource() {
            local p="$1"
            local expected_name="$2"
            reject_path_traversal "$p"
            if [[ "$(/usr/bin/basename "$p")" != "$expected_name" || ! -f "$p" || -L "$p" ]]; then
                echo "ERROR: Only bundled $expected_name is allowed: $p" >&2
                exit 126
            fi
            local parent_dir real_parent
            parent_dir="$(/usr/bin/dirname "$p")"
            real_parent="$(cd "$parent_dir" 2>/dev/null && /bin/pwd -P || echo "")"
            if [[ -z "$real_parent" || -L "$parent_dir" ]]; then
                echo "ERROR: Rejected non-canonical resource directory: $p" >&2
                exit 126
            fi
            local canonical_p="${real_parent}/${expected_name}"
            case "$canonical_p" in
                *.app/Contents/Resources/"$expected_name")
                    ;;
                *)
                    echo "ERROR: Resource must reside inside an .app/Contents/Resources bundle: $canonical_p" >&2
                    exit 126
                    ;;
            esac
            local app_bundle="${canonical_p%/Contents/Resources/$expected_name}"
            if [[ -L "$app_bundle" || ! -d "$app_bundle" ]]; then
                echo "ERROR: App bundle missing or symlink: $app_bundle" >&2
                exit 126
            fi

            local app_owner_uid
            app_owner_uid="$(/usr/bin/stat -f '%u' "$app_bundle" 2>/dev/null || echo "")"
            case "$app_bundle" in
                /Applications/*.app|/Applications/*/*.app)
                    ;;
                *)
                    if [[ "$app_owner_uid" != "0" ]]; then
                        echo "ERROR: Privileged app bundle must reside under /Applications/ or be owned by root: $app_bundle" >&2
                        exit 126
                    fi
                    ;;
            esac

            local bundle_id
            bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app_bundle/Contents/Info.plist" 2>/dev/null || echo "")"
            if [[ "$bundle_id" != "com.muzammal.yes-restore-backup" ]]; then
                echo "ERROR: Untrusted app bundle identifier ($bundle_id) for $canonical_p" >&2
                exit 126
            fi

            # Fail closed: require a valid deep/strict code signature (never allow unsigned or ad-hoc bundles).
            if ! /usr/bin/codesign --verify --strict --deep "$app_bundle" >/dev/null 2>&1; then
                echo "ERROR: App bundle is unsigned or failed strict code signature verification: $app_bundle" >&2
                exit 126
            fi

            local sig_details leaf_auth sig_trusted=0
            sig_details="$(/usr/bin/codesign -dvv "$app_bundle" 2>&1 || true)"
            if printf '%s\n' "$sig_details" | /usr/bin/grep -qi '^Signature=adhoc$'; then
                echo "ERROR: Ad-hoc signed app bundle is not permitted for privileged execution: $app_bundle" >&2
                exit 126
            fi
            leaf_auth="$(printf '%s\n' "$sig_details" | /usr/bin/awk -F= '/^Authority=/{print $2; exit}' || true)"

            if [[ "$leaf_auth" == "Developer ID Application:"* || "$leaf_auth" == "Apple Development:"* ]]; then
                if /usr/bin/codesign --verify --strict --deep \
                    -R='anchor apple generic and identifier "com.muzammal.yes-restore-backup"' \
                    "$app_bundle" >/dev/null 2>&1; then
                    sig_trusted=1
                fi
            elif [[ "$leaf_auth" == "Yes Restore & Backup Bench Signer" ]]; then
                local bench_sha1
                bench_sha1="$(find_installed_bench_sha1)"
                if [[ -n "$bench_sha1" ]] && /usr/bin/codesign --verify --strict --deep \
                    -R="identifier \"com.muzammal.yes-restore-backup\" and certificate leaf = H\"$bench_sha1\"" \
                    "$app_bundle" >/dev/null 2>&1; then
                    sig_trusted=1
                fi
            fi

            if [[ "$sig_trusted" -ne 1 ]]; then
                echo "ERROR: App bundle signature is not signed by a trusted Developer ID, Apple Development, or installed Bench Signer certificate: $app_bundle" >&2
                exit 126
            fi

            if [[ -n "${SUDO_UID:-}" ]]; then
                local owner_uid
                owner_uid="$(/usr/bin/stat -f '%u' "$canonical_p" 2>/dev/null || echo "")"
                if [[ "$owner_uid" != "$SUDO_UID" && "$owner_uid" != "0" ]]; then
                    echo "ERROR: Bundled resource owner mismatch (expected $SUDO_UID or root, got $owner_uid)." >&2
                    exit 126
                fi
            fi
        }

        validate_temp_script() {
            local p="$1"
            local expected_prefix="$2"
            reject_path_traversal "$p"
            if [[ ! -f "$p" || -L "$p" ]]; then
                echo "ERROR: Runner script missing or symlink: $p" >&2
                exit 126
            fi
            local parent_dir real_parent grand_parent
            parent_dir="$(/usr/bin/dirname "$p")"
            if [[ -L "$parent_dir" || ! -d "$parent_dir" ]]; then
                echo "ERROR: Runner script parent directory invalid or symlink: $parent_dir" >&2
                exit 126
            fi
            real_parent="$(cd "$parent_dir" 2>/dev/null && /bin/pwd -P || echo "")"
            if [[ -z "$real_parent" ]]; then
                echo "ERROR: Unable to resolve canonical parent directory: $parent_dir" >&2
                exit 126
            fi
            # Ensure no symlink component between parent_dir and the OS temporary root.
            local walk_dir="$parent_dir"
            while [[ "$walk_dir" != "/" && "$walk_dir" != "/var" && "$walk_dir" != "/private" && "$walk_dir" != "/tmp" ]]; do
                if [[ -L "$walk_dir" ]]; then
                    echo "ERROR: Symlink detected in runner script parent hierarchy: $walk_dir" >&2
                    exit 126
                fi
                walk_dir="$(/usr/bin/dirname "$walk_dir")"
            done
            local dir_name
            dir_name="$(/usr/bin/basename "$real_parent")"
            if [[ "$dir_name" != ${expected_prefix}* ]]; then
                echo "ERROR: Runner script parent directory not whitelisted: $dir_name" >&2
                exit 126
            fi
            case "$real_parent" in
                /private/var/folders/*|/var/folders/*)
                    ;;
                *)
                    echo "ERROR: Runner script outside private temporary directory: $real_parent" >&2
                    exit 126
                    ;;
            esac
            local parent_mode
            parent_mode="$(/usr/bin/stat -f '%OLp' "$real_parent" 2>/dev/null || echo "777")"
            if [[ "$parent_mode" != "700" ]]; then
                echo "ERROR: Runner script parent directory must have 0700 permissions (got $parent_mode)." >&2
                exit 126
            fi
            if [[ -n "${SUDO_UID:-}" ]]; then
                local owner_uid parent_uid
                owner_uid="$(/usr/bin/stat -f '%u' "$p" 2>/dev/null || echo "")"
                parent_uid="$(/usr/bin/stat -f '%u' "$real_parent" 2>/dev/null || echo "")"
                if [[ "$owner_uid" != "$SUDO_UID" && "$owner_uid" != "0" ]] || [[ "$parent_uid" != "$SUDO_UID" && "$parent_uid" != "0" ]]; then
                    echo "ERROR: Runner script owner mismatch (expected $SUDO_UID, got file=$owner_uid dir=$parent_uid)." >&2
                    exit 126
                fi
            fi
            local mode_octal
            mode_octal="$(/usr/bin/stat -f '%OLp' "$p" 2>/dev/null || echo "777")"
            case "$mode_octal" in
                600|700)
                    ;;
                *)
                    echo "ERROR: Runner script must have 0600 or 0700 permissions (got $mode_octal)." >&2
                    exit 126
                    ;;
            esac
            local first_line second_line
            first_line="$(/usr/bin/sed -n '1p' "$p" 2>/dev/null || echo "")"
            second_line="$(/usr/bin/sed -n '2p' "$p" 2>/dev/null || echo "")"
            if [[ "$first_line" != "#!/bin/zsh -f" || "$second_line" != "# YES_RESTORE_WHITELISTED_SCRIPT_V2" ]]; then
                echo "ERROR: Runner script missing required shebang or whitelist header." >&2
                exit 126
            fi

            # Validate every line against strict runner-script command allowlist and reject shell injection.
            local found_engine=0
            local raw_line trimmed stripped unquoted_line invoked_script
            local re_ticks='^elif \(\( (cancel_)?ticks >= [0-9]+ \)\); then$'
            local re_sleep='^/bin/sleep 0\.[0-9]+$'
            local re_child_pid='^CHILD_PIDS\[job_[0-9]+\]=\$!$'
            while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
                trimmed="${raw_line#"${raw_line%%[![:space:]]*}"}"
                trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
                [[ -z "$trimmed" || "$trimmed" == "#"* ]] && continue

                # Strip single-quoted literal arguments first so volume names or passwords containing
                # backticks inside single quotes are not falsely rejected as command substitution.
                unquoted_line="$(printf '%s' "$trimmed" | /usr/bin/sed -E "s/'\\\\''//g; s/'[^']*'//g")"
                if [[ "$unquoted_line" == *'`'* || "$unquoted_line" == *'<('* || "$unquoted_line" == *'>('* ]]; then
                    echo "ERROR: Rejected forbidden shell syntax in runner script." >&2
                    exit 126
                fi

                if [[ "$trimmed" == "/bin/zsh -f '"* ]]; then
                    # Ensure only single-quoted arguments plus optional '>> <log> 2>&1' or trailing '&'
                    stripped="$(printf '%s' "$trimmed" | /usr/bin/sed -E "s/'\\\\''//g; s/'[^']*'//g; s/[[:space:]]+/ /g; s/[[:space:]]+$//")"
                    if [[ "$stripped" != "/bin/zsh -f >> 2>&1" && "$stripped" != "/bin/zsh -f &" && "$stripped" != "/bin/zsh -f" ]]; then
                        echo "ERROR: Rejected unquoted shell metacharacters in engine invocation." >&2
                        exit 126
                    fi
                    invoked_script="$(printf '%s' "$trimmed" | /usr/bin/sed -E "s|^/bin/zsh -f '([^']+)'.*|\1|")"
                    validate_bundled_resource "$invoked_script" "macdeploy.sh"
                    found_engine=1
                    continue
                fi

                case "$trimmed" in
                    'export PATH="/usr/sbin:/usr/bin:/sbin:/bin"'|\
                    'typeset -A CHILD_PIDS'|'typeset -A CANCEL_FLAGS'|'typeset -A CANCEL_TICKS'|'typeset -A EXIT_FILES'|\
                    'kill_tree() {'|'cleanup_children() {'|'('|') &'|'}'|\
                    'local target_pid="$1" sig="${2:-TERM}"'|'local child'|\
                    'for child in $(/usr/bin/pgrep -P "$target_pid" 2>/dev/null || true); do'|\
                    'kill_tree "$child" "$sig"'|\
                    'kill_tree "${CHILD_PIDS[$k]}" TERM'|\
                    'kill_tree "$pid" TERM'|'kill_tree "$pid" KILL'|\
                    'kill_tree "$child_pid" TERM'|'kill_tree "$child_pid" KILL'|\
                    'printf '\''%s\n'\'' "143" > "${EXIT_FILES[$k]}.tmp" && /bin/mv -f "${EXIT_FILES[$k]}.tmp" "${EXIT_FILES[$k]}"'|\
                    '/bin/kill -"$sig" "$target_pid" 2>/dev/null || true'|\
                    'for k in ${(k)CHILD_PIDS}; do'|\
                    'trap cleanup_children INT TERM'|\
                    "trap 'kill_tree \"\$child_pid\" TERM' INT TERM"|\
                    'rc=$?'|'child_pid=$!'|'cancel_ticks=0'|\
                    'cancel_ticks=$(( cancel_ticks + 1 ))'|\
                    'while true; do'|\
                    'while /bin/kill -0 "$child_pid" 2>/dev/null; do'|\
                    'alive=0'|'alive=1'|\
                    'pid="${CHILD_PIDS[$k]}"'|'ticks="${CANCEL_TICKS[$k]:-0}"'|\
                    'if /bin/kill -0 "$pid" 2>/dev/null; then'|\
                    'if [[ -f "${CANCEL_FLAGS[$k]}" ]]; then'|\
                    'if (( ticks == 0 )); then'|\
                    'if (( cancel_ticks == 0 )); then'|\
                    'CANCEL_TICKS[$k]=$(( ticks + 1 ))'|\
                    '[[ "$alive" -eq 0 ]] && break'|\
                    'fi'|'done'|'wait "$child_pid"'|'wait || true'|'exit $?'|'exit 0')
                        continue
                        ;;
                esac

                if [[ "$trimmed" =~ $re_sleep ]] \
                   || [[ "$trimmed" =~ $re_child_pid ]] \
                   || [[ "$trimmed" =~ $re_ticks ]]; then
                    continue
                fi

                if [[ "$trimmed" == "exec >> '"*"' 2>&1" ]]; then
                    stripped="$(printf '%s' "$trimmed" | /usr/bin/sed -E "s/'\\\\''//g; s/'[^']*'//g")"
                    [[ "$stripped" == "exec >>  2>&1" ]] && continue
                fi

                if [[ "$trimmed" == 'printf '\''%s\n'\'' "$rc" > '* ]] || [[ "$trimmed" == 'echo "$rc" > '* ]]; then
                    stripped="$(printf '%s' "$trimmed" | /usr/bin/sed -E "s/'\\\\''//g; s/'[^']*'//g; s/[[:space:]]+/ /g; s/[[:space:]]+$//")"
                    if [[ "$stripped" == 'echo "$rc" >' ]] \
                       || [[ "$stripped" == 'echo "$rc" > && /bin/mv -f' ]] \
                       || [[ "$stripped" == 'printf "$rc" > && /bin/mv -f' ]]; then
                        continue
                    fi
                fi

                if [[ "$trimmed" == "CANCEL_FLAGS[job_"*"='"*"'" ]]; then
                    stripped="$(printf '%s' "$trimmed" | /usr/bin/sed -E "s/^CANCEL_FLAGS\[job_[0-9]+\]=//; s/'\\\\''//g; s/'[^']*'//g")"
                    [[ -z "$stripped" ]] && continue
                fi

                if [[ "$trimmed" == "EXIT_FILES[job_"*"='"*"'" ]]; then
                    stripped="$(printf '%s' "$trimmed" | /usr/bin/sed -E "s/^EXIT_FILES\[job_[0-9]+\]=//; s/'\\\\''//g; s/'[^']*'//g")"
                    [[ -z "$stripped" ]] && continue
                fi

                if [[ "$trimmed" == "if [[ -f '"*"' ]]; then" ]]; then
                    stripped="$(printf '%s' "$trimmed" | /usr/bin/sed -E "s/'\\\\''//g; s/'[^']*'//g")"
                    [[ "$stripped" == "if [[ -f  ]]; then" ]] && continue
                fi

                echo "ERROR: Runner script contains disallowed command: $trimmed" >&2
                exit 126
            done < "$p"

            if [[ "$found_engine" -ne 1 ]]; then
                echo "ERROR: Runner script does not invoke bundled macdeploy.sh engine." >&2
                exit 126
            fi
        }

        case "$MODE" in
            --ping)
                echo "YES_ROOT_RUNNER_OK_V3"
                exit 0
                ;;

            --engine)
                SCRIPT_PATH="${1:-}"
                shift || true
                validate_bundled_resource "$SCRIPT_PATH" "macdeploy.sh"
                exec /bin/zsh -f "$SCRIPT_PATH" "$@"
                ;;

            --runner-script)
                RUNNER_SCRIPT="${1:-}"
                shift || true
                validate_temp_script "$RUNNER_SCRIPT" "YesRestore"
                exec /bin/zsh -f "$RUNNER_SCRIPT" "$@"
                ;;

            --vdm)
                HELPER_PATH="${1:-}"
                shift || true
                validate_bundled_resource "$HELPER_PATH" "yes-vdm-helper"
                if [[ ! -x "$HELPER_PATH" ]]; then
                    echo "ERROR: Bundled yes-vdm-helper is not executable." >&2
                    exit 126
                fi
                exec "$HELPER_PATH" "$@"
                ;;

            --efi-embed)
                HELPER_PATH="${1:-}"
                shift || true
                validate_bundled_resource "$HELPER_PATH" "yes-apfs-efi-embed"
                if [[ ! -x "$HELPER_PATH" ]]; then
                    echo "ERROR: Bundled yes-apfs-efi-embed is not executable." >&2
                    exit 126
                fi
                exec "$HELPER_PATH" "$@"
                ;;

            --asset-cache)
                ACTION="${1:-}"
                shift || true
                AC_PLIST="/Library/Preferences/com.apple.AssetCache.plist"
                case "$ACTION" in
                    activate|deactivate|status|settings|isActivated|canActivate|reloadSettings|flushSharedCache)
                        exec /usr/bin/AssetCacheManagerUtil "$ACTION"
                        ;;
                    enable-tb-bridge)
                        (/usr/bin/AssetCacheManagerUtil deactivate >/dev/null 2>&1 || true)
                        /bin/sleep 1
                        ac_defaults write "$AC_PLIST" AllowSharedCaching -bool true
                        ac_defaults write "$AC_PLIST" AllowTetheredCaching -bool true
                        ac_defaults write "$AC_PLIST" LocalSubnetsOnly -bool false
                        ac_defaults write "$AC_PLIST" PeerLocalSubnetsOnly -bool false
                        fix_assetcache_plist_perms "$AC_PLIST"
                        /usr/bin/AssetCacheManagerUtil reloadSettings >/dev/null 2>&1 || true
                        exec /usr/bin/AssetCacheManagerUtil activate
                        ;;
                    stage-tb-bridge)
                        (/usr/bin/AssetCacheManagerUtil deactivate >/dev/null 2>&1 || true)
                        /bin/sleep 1
                        ac_defaults write "$AC_PLIST" AllowSharedCaching -bool true
                        ac_defaults write "$AC_PLIST" AllowTetheredCaching -bool true
                        ac_defaults write "$AC_PLIST" LocalSubnetsOnly -bool false
                        ac_defaults write "$AC_PLIST" PeerLocalSubnetsOnly -bool false
                        fix_assetcache_plist_perms "$AC_PLIST"
                        /usr/bin/AssetCacheManagerUtil reloadSettings >/dev/null 2>&1 || true
                        exit 0
                        ;;
                    bind-interface)
                        IFACE="${1:-}"
                        RANGE_FIRST="${2:-}"
                        RANGE_LAST="${3:-}"
                        if [[ -z "$IFACE" || ! "$IFACE" =~ ^[a-z0-9]+$ ]]; then
                            echo "ERROR: Invalid interface name: $IFACE" >&2
                            exit 126
                        fi
                        (/usr/bin/AssetCacheManagerUtil deactivate >/dev/null 2>&1 || true)
                        /bin/sleep 1
                        ac_defaults write "$AC_PLIST" Interface -string "$IFACE"
                        ac_defaults write "$AC_PLIST" AllowSharedCaching -bool true
                        ac_defaults write "$AC_PLIST" AllowTetheredCaching -bool true
                        ac_defaults write "$AC_PLIST" LocalSubnetsOnly -bool false
                        ac_defaults write "$AC_PLIST" PeerLocalSubnetsOnly -bool false
                        ac_defaults delete "$AC_PLIST" PublicRanges 2>/dev/null || true
                        if [[ -n "$RANGE_FIRST" && -n "$RANGE_LAST" && "$RANGE_FIRST" =~ ^[0-9.]+$ && "$RANGE_LAST" =~ ^[0-9.]+$ ]]; then
                            ac_defaults write "$AC_PLIST" ListenRangesOnly -bool true
                            ac_defaults write "$AC_PLIST" ListenRanges -array \
                                "<dict><key>type</key><string>IPv4</string><key>first</key><string>${RANGE_FIRST}</string><key>last</key><string>${RANGE_LAST}</string></dict>"
                        else
                            ac_defaults delete "$AC_PLIST" ListenRangesOnly 2>/dev/null || true
                            ac_defaults delete "$AC_PLIST" ListenRanges 2>/dev/null || true
                        fi
                        fix_assetcache_plist_perms "$AC_PLIST"
                        /usr/bin/AssetCacheManagerUtil reloadSettings >/dev/null 2>&1 || true
                        exec /usr/bin/AssetCacheManagerUtil activate
                        ;;
                    configure-bench)
                        IFACE="${1:-}"
                        CSV_RANGES="${2:-}"
                        RESERVED="${3:-0}"
                        RE_BENCH_RANGES='^([0-9.]+-[0-9.]+)(,[0-9.]+-[0-9.]+)*$'
                        if [[ -z "$IFACE" || ( "$IFACE" != "auto" && ! "$IFACE" =~ ^[a-z0-9]+$ ) ]]; then
                            echo "ERROR: Invalid interface name: $IFACE" >&2
                            exit 126
                        fi
                        if [[ -z "$CSV_RANGES" || ( "$CSV_RANGES" != "auto" && ! "$CSV_RANGES" =~ $RE_BENCH_RANGES ) ]]; then
                            echo "ERROR: Invalid listen ranges: $CSV_RANGES" >&2
                            exit 126
                        fi
                        if [[ -z "$RESERVED" || ! "$RESERVED" =~ ^[0-9]+$ ]]; then
                            echo "ERROR: Invalid reserved bytes: $RESERVED" >&2
                            exit 126
                        fi
                        RANGE_DICTS=()
                        if [[ "$CSV_RANGES" != "auto" ]]; then
                            RANGE_ENTRIES=("${(@s:,:)CSV_RANGES}")
                            for R_ENTRY in "${RANGE_ENTRIES[@]}"; do
                                R_FIRST="${R_ENTRY%%-*}"
                                R_LAST="${R_ENTRY#*-}"
                                if [[ -z "$R_FIRST" || -z "$R_LAST" || ! "$R_FIRST" =~ ^[0-9.]+$ || ! "$R_LAST" =~ ^[0-9.]+$ ]]; then
                                    echo "ERROR: Invalid IPv4 range entry: $R_ENTRY" >&2
                                    exit 126
                                fi
                                RANGE_DICTS+=("<dict><key>type</key><string>IPv4</string><key>first</key><string>${R_FIRST}</string><key>last</key><string>${R_LAST}</string></dict>")
                            done
                        fi
                        (/usr/bin/AssetCacheManagerUtil deactivate >/dev/null 2>&1 || true)
                        /bin/sleep 1
                        ac_defaults write "$AC_PLIST" AllowSharedCaching -bool true
                        ac_defaults write "$AC_PLIST" AllowTetheredCaching -bool true
                        ac_defaults write "$AC_PLIST" LocalSubnetsOnly -bool false
                        ac_defaults write "$AC_PLIST" PeerLocalSubnetsOnly -bool false
                        ac_defaults delete "$AC_PLIST" PublicRanges 2>/dev/null || true
                        if [[ "$IFACE" == "auto" ]]; then
                            ac_defaults delete "$AC_PLIST" Interface 2>/dev/null || true
                        else
                            ac_defaults write "$AC_PLIST" Interface -string "$IFACE"
                        fi
                        if [[ "$IFACE" == "auto" || "$CSV_RANGES" == "auto" ]]; then
                            ac_defaults delete "$AC_PLIST" ListenRangesOnly 2>/dev/null || true
                            ac_defaults delete "$AC_PLIST" ListenRanges 2>/dev/null || true
                        else
                            ac_defaults write "$AC_PLIST" ListenRangesOnly -bool true
                            ac_defaults write "$AC_PLIST" ListenRanges -array "${RANGE_DICTS[@]}"
                        fi
                        if (( RESERVED > 0 )); then
                            ac_defaults write "$AC_PLIST" ReservedVolumeSpace -int "$RESERVED"
                        fi
                        fix_assetcache_plist_perms "$AC_PLIST"
                        /usr/bin/AssetCacheManagerUtil reloadSettings >/dev/null 2>&1 || true
                        exec /usr/bin/AssetCacheManagerUtil activate
                        ;;
                    reset-datapath)
                        DEFAULT_DATA="/Library/Application Support/Apple/AssetCache/Data"
                        (/usr/bin/AssetCacheManagerUtil deactivate >/dev/null 2>&1 || true)
                        /bin/sleep 1
                        ac_defaults delete "$AC_PLIST" DataPath 2>/dev/null || true
                        /bin/mkdir -p "$DEFAULT_DATA"
                        /usr/sbin/chown _assetcache:_assetcache "$DEFAULT_DATA" 2>/dev/null || true
                        ac_defaults write "$AC_PLIST" ReservedVolumeSpace -int 60000000000
                        fix_assetcache_plist_perms "$AC_PLIST"
                        /usr/bin/AssetCacheManagerUtil reloadSettings >/dev/null 2>&1 || true
                        exit 0
                        ;;
                    reset-config-only)
                        (/usr/bin/AssetCacheManagerUtil deactivate >/dev/null 2>&1 || true)
                        /bin/sleep 1
                        ac_defaults delete "$AC_PLIST" Interface 2>/dev/null || true
                        ac_defaults delete "$AC_PLIST" ListenRangesOnly 2>/dev/null || true
                        ac_defaults delete "$AC_PLIST" ListenRanges 2>/dev/null || true
                        ac_defaults delete "$AC_PLIST" PublicRanges 2>/dev/null || true
                        ac_defaults write "$AC_PLIST" AllowSharedCaching -bool true
                        ac_defaults write "$AC_PLIST" AllowTetheredCaching -bool true
                        ac_defaults write "$AC_PLIST" LocalSubnetsOnly -bool false
                        ac_defaults write "$AC_PLIST" PeerLocalSubnetsOnly -bool false
                        fix_assetcache_plist_perms "$AC_PLIST"
                        /usr/bin/AssetCacheManagerUtil reloadSettings >/dev/null 2>&1 || true
                        exit 0
                        ;;
                    reset-config)
                        (/usr/bin/AssetCacheManagerUtil deactivate >/dev/null 2>&1 || true)
                        /bin/sleep 1
                        ac_defaults delete "$AC_PLIST" Interface 2>/dev/null || true
                        ac_defaults delete "$AC_PLIST" ListenRangesOnly 2>/dev/null || true
                        ac_defaults delete "$AC_PLIST" ListenRanges 2>/dev/null || true
                        ac_defaults delete "$AC_PLIST" PublicRanges 2>/dev/null || true
                        ac_defaults write "$AC_PLIST" AllowSharedCaching -bool true
                        ac_defaults write "$AC_PLIST" AllowTetheredCaching -bool true
                        ac_defaults write "$AC_PLIST" LocalSubnetsOnly -bool false
                        ac_defaults write "$AC_PLIST" PeerLocalSubnetsOnly -bool false
                        CUR_DATAPATH="$(ac_defaults read "$AC_PLIST" DataPath 2>/dev/null || echo "")"
                        if [[ -n "$CUR_DATAPATH" ]]; then
                            CUR_DATAPATH_PARENT="$(/usr/bin/dirname "$CUR_DATAPATH")"
                            SHOULD_RESET_DATAPATH=0
                            if [[ ! -d "$CUR_DATAPATH_PARENT" ]]; then
                                SHOULD_RESET_DATAPATH=1
                            elif [[ "$CUR_DATAPATH" == /Volumes/* ]]; then
                                CUR_VOL_REL="${CUR_DATAPATH#/Volumes/}"
                                CUR_VOL_NAME="${CUR_VOL_REL%%/*}"
                                CUR_VOL_MOUNT="/Volumes/$CUR_VOL_NAME"
                                CUR_VOL_DEV="$(/usr/bin/stat -f '%d' "$CUR_VOL_MOUNT" 2>/dev/null || echo "")"
                                ROOT_VOL_DEV="$(/usr/bin/stat -f '%d' "/Volumes" 2>/dev/null || echo "")"
                                if [[ -z "$CUR_VOL_DEV" || -z "$ROOT_VOL_DEV" || "$CUR_VOL_DEV" == "$ROOT_VOL_DEV" ]]; then
                                    SHOULD_RESET_DATAPATH=1
                                fi
                            fi
                            if [[ "$SHOULD_RESET_DATAPATH" -eq 1 ]]; then
                                ac_defaults delete "$AC_PLIST" DataPath 2>/dev/null || true
                            fi
                        fi
                        fix_assetcache_plist_perms "$AC_PLIST"
                        /usr/bin/AssetCacheManagerUtil reloadSettings >/dev/null 2>&1 || true
                        exec /usr/bin/AssetCacheManagerUtil activate
                        ;;
                    moveCacheTo)
                        TARGET_DIR="${1:-}"
                        reject_path_traversal "$TARGET_DIR"
                        case "$TARGET_DIR" in
                            /Volumes/*|/Library/Application\ Support/Apple/AssetCache|/Library/Application\ Support/Apple/AssetCache/*)
                                ;;
                            *)
                                echo "ERROR: Target cache path must start with /Volumes/ or /Library/Application Support/Apple/AssetCache: $TARGET_DIR" >&2
                                exit 126
                                ;;
                        esac
                        if [[ "$TARGET_DIR" == /Volumes/* ]]; then
                            VOL_REL="${TARGET_DIR#/Volumes/}"
                            VOL_NAME="${VOL_REL%%/*}"
                            if [[ -z "$VOL_NAME" ]]; then
                                echo "ERROR: Missing external volume name in path: $TARGET_DIR" >&2
                                exit 126
                            fi
                            VOL_MOUNT="/Volumes/$VOL_NAME"
                            if [[ ! -d "$VOL_MOUNT" || -L "$VOL_MOUNT" ]]; then
                                echo "ERROR: External volume is not mounted: $VOL_MOUNT" >&2
                                exit 126
                            fi
                            VOL_DEV="$(/usr/bin/stat -f '%d' "$VOL_MOUNT" 2>/dev/null || echo "")"
                            ROOT_VOL_DEV="$(/usr/bin/stat -f '%d' "/Volumes" 2>/dev/null || echo "")"
                            if [[ -z "$VOL_DEV" || -z "$ROOT_VOL_DEV" || "$VOL_DEV" == "$ROOT_VOL_DEV" ]]; then
                                echo "ERROR: $VOL_MOUNT is not a mounted external volume (refusing to create ghost directory on internal SSD)." >&2
                                exit 126
                            fi
                        fi
                        case "$TARGET_DIR" in
                            /Library/Application\ Support/Apple/AssetCache|/Library/Application\ Support/Apple/AssetCache/)
                                TARGET_DIR="/Library/Application Support/Apple/AssetCache/Data"
                                ;;
                            */Library/Application\ Support/Apple/AssetCache/Data)
                                ;;
                            *)
                                TARGET_DIR="${TARGET_DIR%/}/Library/Application Support/Apple/AssetCache/Data"
                                ;;
                        esac
                        /bin/mkdir -p "$TARGET_DIR"
                        /usr/sbin/chown _assetcache:_assetcache "$TARGET_DIR" 2>/dev/null || true
                        exec /usr/bin/AssetCacheManagerUtil moveCacheTo "$TARGET_DIR"
                        ;;
                    *)
                        echo "ERROR: Disallowed AssetCacheManagerUtil action: $ACTION" >&2
                        exit 126
                        ;;
                esac
                ;;

            --supports-resign)
                echo "YES_ROOT_RUNNER_RESIGN_OK"
                exit 0
                ;;

            --resign-app)
                APP_PATH="${1:-}"
                CERT_SHA1="${2:-}"
                reject_path_traversal "$APP_PATH"
                if [[ ! -d "$APP_PATH" || -L "$APP_PATH" ]]; then
                    echo "ERROR: App bundle path missing or symlink: $APP_PATH" >&2
                    exit 126
                fi
                APP_PARENT="$(/usr/bin/dirname "$APP_PATH")"
                if [[ -L "$APP_PARENT" ]]; then
                    echo "ERROR: App bundle parent directory is a symlink: $APP_PARENT" >&2
                    exit 126
                fi
                REAL_APP="$(cd "$APP_PATH" 2>/dev/null && /bin/pwd -P || echo "")"
                REAL_PARENT="$(/usr/bin/dirname "$REAL_APP")"
                RESIGN_ALLOWED=0
                case "$REAL_APP" in
                    /Applications/*.app)
                        RESIGN_ALLOWED=1
                        ;;
                    /private/var/folders/*/YesRestoreUpdate-*/extracted/*.app|/var/folders/*/YesRestoreUpdate-*/extracted/*.app)
                        STAGE_ROOT="${REAL_APP%/extracted/*}"
                        STAGE_MODE="$(/usr/bin/stat -f '%OLp' "$STAGE_ROOT" 2>/dev/null || echo "777")"
                        STAGE_UID="$(/usr/bin/stat -f '%u' "$STAGE_ROOT" 2>/dev/null || echo "")"
                        if [[ ! -L "$STAGE_ROOT" && "$STAGE_MODE" == "700" ]] \
                           && [[ "$STAGE_UID" == "0" || ( -n "${SUDO_UID:-}" && "$STAGE_UID" == "$SUDO_UID" ) ]]; then
                            RESIGN_ALLOWED=1
                        fi
                        ;;
                    *)
                        PARENT_UID="$(/usr/bin/stat -f '%u' "$REAL_PARENT" 2>/dev/null || echo "")"
                        PARENT_MODE="$(/usr/bin/stat -f '%OLp' "$REAL_PARENT" 2>/dev/null || echo "777")"
                        if [[ "$REAL_APP" == *.app && "$PARENT_UID" == "0" && ( "$PARENT_MODE" == "700" || "$PARENT_MODE" == "755" ) ]]; then
                            RESIGN_ALLOWED=1
                        fi
                        ;;
                esac
                if [[ "$RESIGN_ALLOWED" -ne 1 ]]; then
                    echo "ERROR: App bundle outside allowed /Applications/ or verified staging directories (world/user-writable /tmp rejected): $REAL_APP" >&2
                    exit 126
                fi
                BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$REAL_APP/Contents/Info.plist" 2>/dev/null || echo "")"
                if [[ "$BUNDLE_ID" != "com.muzammal.yes-restore-backup" ]]; then
                    echo "ERROR: Refusing to re-sign untrusted bundle identifier: $BUNDLE_ID" >&2
                    exit 126
                fi
                # Require a valid existing code signature before re-signing (block unsigned bundle laundering).
                if ! /usr/bin/codesign --verify --deep --strict "$REAL_APP" >/dev/null 2>&1; then
                    echo "ERROR: Refusing to re-sign unsigned or tampered app bundle: $REAL_APP" >&2
                    exit 126
                fi
                if [[ -z "$CERT_SHA1" || ! "$CERT_SHA1" =~ ^[0-9A-Fa-f]{40}$ ]]; then
                    echo "ERROR: Invalid Bench Signer certificate SHA-1: $CERT_SHA1" >&2
                    exit 126
                fi
                CERT_SHA1="$(printf '%s' "$CERT_SHA1" | /usr/bin/tr '[:lower:]' '[:upper:]')"
                SYS_KC="/Library/Keychains/System.keychain"
                CERT_CN="Yes Restore & Backup Bench Signer"
                if ! /usr/bin/security find-identity -v -p codesigning "$SYS_KC" 2>/dev/null | /usr/bin/grep -i "$CERT_SHA1" | /usr/bin/grep -Fq "\"$CERT_CN\""; then
                    echo "ERROR: Certificate $CERT_SHA1 is not a valid '$CERT_CN' identity in System.keychain." >&2
                    exit 126
                fi
                if [[ ! -L "$REAL_APP" ]]; then
                    /usr/bin/xattr -cr "$REAL_APP" 2>/dev/null || true
                fi
                for script_file in \
                    "$REAL_APP/Contents/Resources/macdeploy.sh" \
                    "$REAL_APP/Contents/Resources/recovery_restore.sh" \
                    "$REAL_APP/Contents/Resources/sysprep.sh" \
                    "$REAL_APP/Contents/Resources/yes-vdm-helper" \
                    "$REAL_APP/Contents/Resources/yes-apfs-efi-embed"; do
                    if [[ -f "$script_file" && ! -L "$script_file" ]]; then
                        /bin/chmod 755 "$script_file" 2>/dev/null || true
                    fi
                done
                for helper in \
                    "$REAL_APP/Contents/Resources/yes-vdm-helper" \
                    "$REAL_APP/Contents/Resources/yes-apfs-efi-embed"; do
                    if [[ -x "$helper" && ! -L "$helper" ]]; then
                        /usr/bin/codesign --force --sign "$CERT_SHA1" --keychain "$SYS_KC" "$helper"
                    fi
                done
                DESIGNATED_REQ="identifier \"$BUNDLE_ID\" and certificate leaf = H\"$CERT_SHA1\""
                /usr/bin/codesign --force --sign "$CERT_SHA1" --keychain "$SYS_KC" \
                    --requirements "=designated => $DESIGNATED_REQ" \
                    "$REAL_APP"
                /usr/bin/codesign --verify --deep --strict "$REAL_APP"
                echo "YES_RESIGN_OK"
                exit 0
                ;;

            --self-uninstall)
                /bin/rm -f "/etc/sudoers.d/yes-restore-backup"
                /bin/rm -f "/Library/PrivilegedHelperTools/com.muzammal.yes-restore-backup.runner"
                echo "YES_ROOT_RUNNER_UNINSTALLED"
                exit 0
                ;;

            *)
                echo "ERROR: Unsupported runner mode: $MODE" >&2
                exit 126
                ;;
        esac
        """# + "\n"
    }

    /// Queries the currently installed privileged runner via non-interactive `sudo -n <runner> --ping`
    /// and returns its version handshake token (e.g. `YES_ROOT_RUNNER_OK_V3`, `YES_ROOT_RUNNER_OK_V2`),
    /// or `nil` if not installed or not authorized.
    static func installedRunnerVersionToken() -> String? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: runnerPath), fm.isExecutableFile(atPath: runnerPath) else {
            return nil
        }
        let ping = runSync("/usr/bin/sudo", arguments: ["-n", runnerPath, "--ping"], timeout: 10)
        guard ping.exitCode == 0 else { return nil }
        for rawLine in ping.output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("YES_ROOT_RUNNER_OK_") {
                return line
            }
        }
        return nil
    }

    /// Returns `true` when the root runner exists on disk and responds with an older version handshake
    /// token (e.g. `YES_ROOT_RUNNER_OK_V2` or `YES_ROOT_RUNNER_OK_V1`) instead of the current `V3` token.
    static func isRunnerUpgradeAvailable() -> Bool {
        guard FileManager.default.fileExists(atPath: runnerPath),
              let installedToken = installedRunnerVersionToken() else {
            return false
        }
        return installedToken != pingToken
    }

    /// Checks whether the running app bundle will be rejected by the root runner's `validate_bundled_resource`
    /// check (e.g., outside `/Applications/` and not root-owned, wrong bundle ID, or ad-hoc/unsigned).
    /// Returns `nil` if the bundle is compatible with Zero-Prompt execution, or a human-readable reason otherwise.
    static func currentBundleCompatibilityIssue(bundleURL: URL = Bundle.main.bundleURL) -> String? {
        let fm = FileManager.default
        let standardizedURL = bundleURL.standardizedFileURL
        guard standardizedURL.pathExtension.lowercased() == "app" else {
            return "Not running from a signed .app bundle (\(standardizedURL.lastPathComponent))."
        }

        let canonicalPath = standardizedURL.resolvingSymlinksInPath().path
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: canonicalPath, isDirectory: &isDir), isDir.boolValue else {
            return "App bundle does not exist at '\(canonicalPath)'."
        }

        let isInApplications: Bool = {
            guard canonicalPath.hasPrefix("/Applications/") else { return false }
            let relative = String(canonicalPath.dropFirst("/Applications/".count))
            let parts = relative.split(separator: "/")
            return (parts.count == 1 || parts.count == 2) && canonicalPath.hasSuffix(".app")
        }()

        if !isInApplications {
            let ownerUID = (try? fm.attributesOfItem(atPath: canonicalPath)[.ownerAccountID] as? NSNumber)?.uint32Value
            if ownerUID != 0 {
                return "App bundle is running from '\(canonicalPath)' (outside /Applications/ and not root-owned)."
            }
        }

        let bundleID = Bundle(url: standardizedURL)?.bundleIdentifier
        if bundleID != BenchCodeSigningService.bundleIdentifier {
            return "Bundle identifier '\(bundleID ?? "unknown")' does not match '\(BenchCodeSigningService.bundleIdentifier)'."
        }

        let signing = BenchCodeSigningService.evaluateStatus(bundleURL: standardizedURL)
        switch signing.signatureKind {
        case .persistentBenchSigner:
            return nil
        case .developerIDOrTrustedCert:
            let authority = signing.authorityName ?? ""
            if authority.hasPrefix("Developer ID Application:") || authority.hasPrefix("Apple Development:") {
                return nil
            }
            return "Signing authority '\(authority)' is not trusted by the Zero-Prompt runner (requires Developer ID, Apple Development, or Bench Signer)."
        case .adHoc:
            return "App bundle is ad-hoc signed or failed strict verification (sign with Local Bench Signer or Developer ID for Zero-Prompt)."
        case .unsigned:
            return "App bundle is unsigned (Zero-Prompt requires Local Bench Signer or Developer ID)."
        }
    }

    /// Evaluates whether One-Time Zero-Prompt Access is installed, root-owned, and actively working
    /// via a non-interactive `/usr/bin/sudo -n <runner> --ping` check (never prompts the user).
    static func evaluateStatus() -> ZeroPromptStatus {
        let fm = FileManager.default
        guard fm.fileExists(atPath: runnerPath) else {
            return .notInstalled
        }
        guard fm.isExecutableFile(atPath: runnerPath) else {
            return .misconfigured("Privileged runner is missing executable permissions.")
        }
        if let attrs = try? fm.attributesOfItem(atPath: runnerPath),
           let ownerID = (attrs[.ownerAccountID] as? NSNumber)?.uint32Value,
           ownerID != 0 {
            return .misconfigured("Privileged runner is not owned by root (UID \(ownerID)).")
        }

        let ping = runSync("/usr/bin/sudo", arguments: ["-n", runnerPath, "--ping"], timeout: 10)
        if ping.exitCode == 0 && ping.output.contains(pingToken) {
            return .active
        }
        if ping.exitCode == 0 && ping.output.contains("YES_ROOT_RUNNER_OK_V2") {
            return .misconfigured("Outdated v2 root runner installed — click Upgrade Runner for v3.1 compatibility.")
        }
        if ping.exitCode == 0 && ping.output.contains("YES_ROOT_RUNNER_OK_V1") {
            return .misconfigured("Outdated v1 root runner installed — click Upgrade Runner for v3.1 compatibility.")
        }
        if ping.exitCode == 0 && ping.output.contains("YES_ROOT_RUNNER_OK_") {
            return .misconfigured("Outdated root runner installed — click Upgrade Runner for v3.1 compatibility.")
        }
        return .misconfigured("One-Time Access runner is present but sudoers authorization needs re-enabling.")
    }

    static func isActive() -> Bool {
        evaluateStatus().isActive
    }

    /// Returns true if the installed root runner supports passwordless `--resign-app` for permanent FDA updates.
    static func supportsBenchResign() -> Bool {
        guard isActive() else { return false }
        let res = runWhitelisted(mode: "--supports-resign", arguments: [])
        return res.exitCode == 0 && res.output.contains("YES_ROOT_RUNNER_RESIGN_OK")
    }

    /// Re-signs a staged or installed `Yes Restore & Backup.app` bundle using the local Bench Signer
    /// without prompting for a password (requires active Zero-Prompt runner with `--resign-app`).
    static func resignAppBundle(appPath: String, certSHA1: String) -> (success: Bool, output: String) {
        let res = runWhitelisted(mode: "--resign-app", arguments: [appPath, certSHA1])
        return (res.exitCode == 0 && res.output.contains("YES_RESIGN_OK"), res.output)
    }

    /// Builds the `/usr/bin/sudo -n` argument vector for executing the whitelisted runner.
    static func zeroPromptSudoArguments(mode: String, arguments: [String]) -> [String] {
        ["-n", runnerPath, mode] + arguments
    }

    /// Runs a whitelisted mode through Zero-Prompt `sudo -n` and returns `(exitCode, combinedOutput)`.
    static func runWhitelisted(
        mode: String,
        arguments: [String],
        timeout: TimeInterval = 120
    ) -> (exitCode: Int32, output: String) {
        runSync("/usr/bin/sudo", arguments: zeroPromptSudoArguments(mode: mode, arguments: arguments), timeout: timeout)
    }

    /// Installs the root-owned whitelisted runner + `visudo -cf`-validated sudoers rule using a single
    /// direct `sudo -k -S` elevation.
    static func install(adminPassword: String) async -> (success: Bool, message: String) {
        let username = NSUserName()
        guard isValidPosixUsername(username) else {
            return (false, "Current macOS username '\(username)' is not valid for sudoers configuration.")
        }

        return await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let tempDir = fm.temporaryDirectory.appendingPathComponent("YesRestoreZeroPrompt-\(UUID().uuidString)", isDirectory: true)
            let tmpRunner = tempDir.appendingPathComponent("runner.sh")
            let tmpSudoers = tempDir.appendingPathComponent("sudoers.conf")
            let installScript = tempDir.appendingPathComponent("install.sh")

            defer { try? fm.removeItem(at: tempDir) }

            do {
                try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempDir.path)

                try runnerScriptContent().write(to: tmpRunner, atomically: true, encoding: .utf8)
                try sudoersRuleContent(forUsername: username).write(to: tmpSudoers, atomically: true, encoding: .utf8)

                let qTmpRunner = shellQuote(tmpRunner.path)
                let qTmpSudoers = shellQuote(tmpSudoers.path)
                let qRunnerDir = shellQuote(runnerDirectory)
                let qRunnerPath = shellQuote(runnerPath)
                let qSudoersPath = shellQuote(sudoersPath)

                let installerBody = """
                #!/bin/zsh -f
                set -euo pipefail
                /usr/sbin/visudo -cf \(qTmpSudoers) >/dev/null
                /bin/mkdir -p \(qRunnerDir) /etc/sudoers.d
                /bin/chmod 755 \(qRunnerDir)
                /usr/bin/install -o root -g wheel -m 0755 \(qTmpRunner) \(qRunnerPath)
                /usr/bin/install -o root -g wheel -m 0440 \(qTmpSudoers) \(qSudoersPath)
                echo "INSTALL_OK"
                """
                try installerBody.write(to: installScript, atomically: true, encoding: .utf8)
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: installScript.path)
            } catch {
                return (false, "Failed to stage One-Time Access installer: \(error.localizedDescription)")
            }

            let res = runSudoWithPassword(password: adminPassword, scriptPath: installScript.path)
            guard res.exitCode == 0 else {
                let err = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
                return (false, err.isEmpty ? "Installation failed with exit code \(res.exitCode)." : err)
            }

            if isActive() {
                return (true, "One-Time Zero-Prompt Access enabled (v3 runner) for '\(username)'. Future restores, backups, and DFU tools will run with zero password prompts.")
            }
            return (false, "Files installed, but non-interactive verification failed. Please check /etc/sudoers.d permissions.")
        }.value
    }

    /// Cleanly removes `/etc/sudoers.d/yes-restore-backup` and the privileged runner binary.
    /// If Zero-Prompt Access is already active (or an older runner is still sudoers-authorized),
    /// uninstalls immediately with zero prompts via `--self-uninstall`.
    static func revoke(adminPassword: String? = nil) async -> (success: Bool, message: String) {
        return await Task.detached(priority: .userInitiated) {
            if isActive() || installedRunnerVersionToken() != nil {
                let res = runWhitelisted(mode: "--self-uninstall", arguments: [])
                if res.exitCode == 0 && !FileManager.default.fileExists(atPath: runnerPath) {
                    return (true, "One-Time Zero-Prompt Access revoked and removed cleanly.")
                }
            }

            guard let password = adminPassword else {
                return (false, "Administrator password is required to remove damaged Zero-Prompt configuration.")
            }

            let fm = FileManager.default
            let tempDir = fm.temporaryDirectory.appendingPathComponent("YesRestoreZeroPromptRevoke-\(UUID().uuidString)", isDirectory: true)
            let uninstallScript = tempDir.appendingPathComponent("uninstall.sh")
            defer { try? fm.removeItem(at: tempDir) }

            do {
                try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempDir.path)
                let body = """
                #!/bin/zsh -f
                set -euo pipefail
                /bin/rm -f \(shellQuote(sudoersPath))
                /bin/rm -f \(shellQuote(runnerPath))
                """
                try body.write(to: uninstallScript, atomically: true, encoding: .utf8)
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: uninstallScript.path)
            } catch {
                return (false, "Failed to prepare revoke script: \(error.localizedDescription)")
            }

            let res = runSudoWithPassword(password: password, scriptPath: uninstallScript.path)
            if res.exitCode == 0 {
                return (true, "One-Time Zero-Prompt Access revoked cleanly.")
            }
            return (false, res.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }.value
    }

    // MARK: - Process Helpers

    static func sanitizeScriptArgument(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }

    private static func shellQuote(_ value: String) -> String {
        let sanitized = sanitizeScriptArgument(value)
        return "'" + sanitized.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func runSync(
        _ executable: String,
        arguments: [String],
        timeout: TimeInterval = 120
    ) -> (exitCode: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        let exitSemaphore = DispatchSemaphore(value: 0)
        let readGroup = DispatchGroup()
        let outputBox = OSAllocatedUnfairLock(initialState: Data())
        let stopReading = OSAllocatedUnfairLock(initialState: false)

        process.terminationHandler = { _ in
            exitSemaphore.signal()
        }

        do {
            try process.run()
            try? pipe.fileHandleForWriting.close()

            let readHandle = pipe.fileHandleForReading
            let fd = readHandle.fileDescriptor
            readGroup.enter()
            DispatchQueue.global(qos: .utility).async {
                defer {
                    try? readHandle.close()
                    readGroup.leave()
                }
                var collected = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while true {
                    var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                    let pollResult = Darwin.poll(&pfd, 1, 100)
                    if pollResult > 0 {
                        let bytesRead = Darwin.read(fd, &buffer, buffer.count)
                        if bytesRead > 0 {
                            collected.append(buffer, count: bytesRead)
                        } else {
                            break
                        }
                    } else if pollResult == 0 {
                        if stopReading.withLock({ $0 }) {
                            break
                        }
                    } else {
                        if errno == EINTR { continue }
                        break
                    }
                }
                let finalData = collected
                outputBox.withLock { $0 = finalData }
            }

            let effectiveTimeout = max(1.0, timeout)
            if exitSemaphore.wait(timeout: .now() + effectiveTimeout) == .timedOut {
                if process.isRunning {
                    let pid = process.processIdentifier
                    if pid > 1 {
                        let termResult = Darwin.kill(pid, SIGTERM)
                        if termResult == 0 {
                            if exitSemaphore.wait(timeout: .now() + 2.0) == .timedOut && process.isRunning {
                                let killResult = Darwin.kill(pid, SIGKILL)
                                if killResult == 0 {
                                    _ = exitSemaphore.wait(timeout: .now() + 1.0)
                                }
                            }
                        } else if errno == EPERM {
                            // Setuid child (e.g., /usr/bin/sudo) cannot be signalled by unprivileged parent;
                            // exit cleanly without cross-thread closing the pipe FileHandle.
                        }
                    }
                }
                stopReading.withLock { $0 = true }
                _ = readGroup.wait(timeout: .now() + 1.0)
                let partial = String(data: outputBox.withLock { $0 }, encoding: .utf8) ?? ""
                let timeoutNote = "ERROR: Command timed out after \(Int(effectiveTimeout))s."
                let combined = partial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? timeoutNote
                    : partial + "\n" + timeoutNote
                return (124, combined)
            }

            _ = readGroup.wait(timeout: .now() + 2.0)
            let data = outputBox.withLock { $0 }
            return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        } catch {
            try? pipe.fileHandleForWriting.close()
            try? pipe.fileHandleForReading.close()
            return (1, error.localizedDescription)
        }
    }

    private static func runSudoWithPassword(password: String, scriptPath: String) -> (exitCode: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        process.arguments = ["-k", "-S", "-p", "", "--", "/bin/zsh", "-f", scriptPath]
        let inPipe = Pipe()
        let outPipe = Pipe()
        process.standardInput = inPipe
        process.standardOutput = outPipe
        process.standardError = outPipe
        do {
            try process.run()
            if let data = (password + "\n").data(using: .utf8) {
                try? inPipe.fileHandleForWriting.write(contentsOf: data)
            }
            try? inPipe.fileHandleForWriting.close()
            try? outPipe.fileHandleForWriting.close()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            try? outPipe.fileHandleForReading.close()
            process.waitUntilExit()
            return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        } catch {
            try? inPipe.fileHandleForWriting.close()
            try? outPipe.fileHandleForWriting.close()
            return (1, error.localizedDescription)
        }
    }
}
