//
//  ZeroPromptAuthService.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import Darwin
import Foundation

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
    static let pingToken = "YES_ROOT_RUNNER_OK_V2"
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
            local raw_line trimmed stripped invoked_script
            while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
                trimmed="${raw_line#"${raw_line%%[![:space:]]*}"}"
                trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
                [[ -z "$trimmed" || "$trimmed" == "#"* ]] && continue

                if [[ "$trimmed" == *'`'* || "$trimmed" == *'<('* || "$trimmed" == *'>('* ]]; then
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
                    'typeset -A CHILD_PIDS'|'typeset -A CANCEL_FLAGS'|'typeset -A CANCEL_TICKS'|\
                    'kill_tree() {'|'cleanup_children() {'|'('|') &'|'}'|\
                    'local target_pid="$1" sig="${2:-TERM}"'|'local child'|\
                    'for child in $(/usr/bin/pgrep -P "$target_pid" 2>/dev/null || true); do'|\
                    'kill_tree "$child" "$sig"'|\
                    'kill_tree "${CHILD_PIDS[$k]}" TERM'|\
                    'kill_tree "$pid" TERM'|'kill_tree "$pid" KILL'|\
                    'kill_tree "$child_pid" TERM'|'kill_tree "$child_pid" KILL'|\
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
                    'if (( ticks == 0 )); then'|'elif (( ticks >= 8 )); then'|\
                    'if (( cancel_ticks == 0 )); then'|'elif (( cancel_ticks >= 8 )); then'|\
                    'CANCEL_TICKS[$k]=$(( ticks + 1 ))'|\
                    '[[ "$alive" -eq 0 ]] && break'|\
                    'fi'|'done'|'wait "$child_pid"'|'wait || true'|'exit $?'|'exit 0')
                        continue
                        ;;
                esac

                if [[ "$trimmed" =~ ^/bin/sleep\ 0\.[0-9]+$ ]] \
                   || [[ "$trimmed" =~ ^CHILD_PIDS\[job_[0-9]+\]=\$!$ ]]; then
                    continue
                fi

                if [[ "$trimmed" == "exec >> '"*"' 2>&1" ]]; then
                    stripped="$(printf '%s' "$trimmed" | /usr/bin/sed -E "s/'\\\\''//g; s/'[^']*'//g")"
                    [[ "$stripped" == "exec >>  2>&1" ]] && continue
                fi

                if [[ "$trimmed" == 'echo "$rc" > '"'"*"'" ]]; then
                    stripped="$(printf '%s' "$trimmed" | /usr/bin/sed -E "s/'\\\\''//g; s/'[^']*'//g")"
                    [[ "$stripped" == 'echo "$rc" > ' ]] && continue
                fi

                if [[ "$trimmed" == "CANCEL_FLAGS[job_"*"='"*"'" ]]; then
                    stripped="$(printf '%s' "$trimmed" | /usr/bin/sed -E "s/^CANCEL_FLAGS\[job_[0-9]+\]=//; s/'\\\\''//g; s/'[^']*'//g")"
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
                echo "YES_ROOT_RUNNER_OK_V2"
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
                local ac_plist="/Library/Preferences/com.apple.AssetCache.plist"
                case "$ACTION" in
                    activate|deactivate|status|settings|isActivated|canActivate|reloadSettings|flushSharedCache)
                        exec /usr/bin/AssetCacheManagerUtil "$ACTION"
                        ;;
                    enable-tb-bridge)
                        /usr/bin/defaults write "$ac_plist" LocalSubnetsOnly -bool false
                        exec /usr/bin/AssetCacheManagerUtil reloadSettings
                        ;;
                    bind-interface)
                        IFACE="${1:-}"
                        RANGE_FIRST="${2:-}"
                        RANGE_LAST="${3:-}"
                        if [[ -z "$IFACE" || ! "$IFACE" =~ ^[a-z0-9]+$ ]]; then
                            echo "ERROR: Invalid interface name: $IFACE" >&2
                            exit 126
                        fi
                        /usr/bin/defaults write "$ac_plist" Interface -string "$IFACE"
                        /usr/bin/defaults write "$ac_plist" LocalSubnetsOnly -bool false
                        /usr/bin/defaults delete "$ac_plist" PublicRanges 2>/dev/null || true
                        if [[ -n "$RANGE_FIRST" && -n "$RANGE_LAST" && "$RANGE_FIRST" =~ ^[0-9.]+$ && "$RANGE_LAST" =~ ^[0-9.]+$ ]]; then
                            /usr/bin/defaults write "$ac_plist" ListenRangesOnly -bool true
                            /usr/libexec/PlistBuddy -c "Delete :ListenRanges" "$ac_plist" 2>/dev/null || true
                            /usr/libexec/PlistBuddy -c "Add :ListenRanges array" "$ac_plist"
                            /usr/libexec/PlistBuddy -c "Add :ListenRanges:0 dict" "$ac_plist"
                            /usr/libexec/PlistBuddy -c "Add :ListenRanges:0:type string IPv4" "$ac_plist"
                            /usr/libexec/PlistBuddy -c "Add :ListenRanges:0:first string $RANGE_FIRST" "$ac_plist"
                            /usr/libexec/PlistBuddy -c "Add :ListenRanges:0:last string $RANGE_LAST" "$ac_plist"
                        else
                            /usr/bin/defaults delete "$ac_plist" ListenRangesOnly 2>/dev/null || true
                            /usr/bin/defaults delete "$ac_plist" ListenRanges 2>/dev/null || true
                        fi
                        /usr/bin/AssetCacheManagerUtil reloadSettings >/dev/null 2>&1 || true
                        /usr/bin/AssetCacheManagerUtil deactivate >/dev/null 2>&1 || true
                        exec /usr/bin/AssetCacheManagerUtil activate
                        ;;
                    reset-config)
                        /usr/bin/defaults delete "$ac_plist" Interface 2>/dev/null || true
                        /usr/bin/defaults delete "$ac_plist" ListenRangesOnly 2>/dev/null || true
                        /usr/bin/defaults delete "$ac_plist" ListenRanges 2>/dev/null || true
                        /usr/bin/defaults delete "$ac_plist" PublicRanges 2>/dev/null || true
                        /usr/bin/defaults write "$ac_plist" LocalSubnetsOnly -bool false
                        /usr/bin/AssetCacheManagerUtil reloadSettings >/dev/null 2>&1 || true
                        /usr/bin/AssetCacheManagerUtil deactivate >/dev/null 2>&1 || true
                        exec /usr/bin/AssetCacheManagerUtil activate
                        ;;
                    moveCacheTo)
                        TARGET_DIR="${1:-}"
                        reject_path_traversal "$TARGET_DIR"
                        case "$TARGET_DIR" in
                            */Library/Application\ Support/Apple/AssetCache/Data)
                                ;;
                            *)
                                TARGET_DIR="${TARGET_DIR%/}/Library/Application Support/Apple/AssetCache/Data"
                                ;;
                        esac
                        /bin/mkdir -p "$TARGET_DIR"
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

        let ping = runSync("/usr/bin/sudo", arguments: ["-n", runnerPath, "--ping"])
        if ping.exitCode == 0 && ping.output.contains(pingToken) {
            return .active
        }
        if ping.exitCode == 0 && ping.output.contains("YES_ROOT_RUNNER_OK_V1") {
            return .misconfigured("One-Time Access runner is v1 (outdated). Click Enable One-Time Access once to upgrade to v2.7.0 hardened runner.")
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
    static func runWhitelisted(mode: String, arguments: [String]) -> (exitCode: Int32, output: String) {
        runSync("/usr/bin/sudo", arguments: zeroPromptSudoArguments(mode: mode, arguments: arguments))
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
                return (true, "One-Time Zero-Prompt Access enabled for '\(username)'. Future restores, backups, and DFU tools will run with zero password prompts.")
            }
            return (false, "Files installed, but non-interactive verification failed. Please check /etc/sudoers.d permissions.")
        }.value
    }

    /// Cleanly removes `/etc/sudoers.d/yes-restore-backup` and the privileged runner binary.
    /// If Zero-Prompt Access is already active, uninstalls immediately with zero prompts via `--self-uninstall`.
    static func revoke(adminPassword: String? = nil) async -> (success: Bool, message: String) {
        return await Task.detached(priority: .userInitiated) {
            if isActive() {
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

    // MARK: - Private Helpers

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func runSync(_ executable: String, arguments: [String]) -> (exitCode: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            try? pipe.fileHandleForWriting.close()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            try? pipe.fileHandleForReading.close()
            process.waitUntilExit()
            return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        } catch {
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
