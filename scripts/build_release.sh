#!/bin/zsh
# ==============================================================================
# Yes Restore & Backup — Universal macOS Release Builder (arm64 + x86_64)
# Developed by Muhammad Muzammal Ashraf
# ==============================================================================
# Builds a standalone, zero-dependency Universal macOS .app bundle, .zip archive,
# drag-to-Applications .dmg installer, SHA256SUMS.txt, and update.json manifest.
# Works cleanly on GitHub Actions (macos-15/26 + Xcode 26+) and local Xcode 27+.
#
# Optional Developer ID signing & Apple notarization via environment variables:
#   CODESIGN_IDENTITY / DEVELOPER_ID_APPLICATION  (e.g. "Developer ID Application: ...")
#   NOTARY_KEYCHAIN_PROFILE                       (keychain profile for xcrun notarytool)
#   - or -
#   NOTARY_APPLE_ID, NOTARY_TEAM_ID, NOTARY_APP_PASSWORD
# ==============================================================================

set -euo pipefail
setopt NULL_GLOB

ROOT_DIR="${0:A:h:h}"
DEFAULT_VERSION="$(/usr/bin/grep -E 'static let baseVersion[[:space:]]*=' "$ROOT_DIR/MyApp/Models/AppModels.swift" | /usr/bin/sed -E 's/.*"([0-9]+\.[0-9]+\.[0-9]+)".*/\1/' | /usr/bin/head -n 1 || true)"
VERSION="${DEFAULT_VERSION:-3.0.0}"
BUILD_NUM="1"
REPO_SLUG="mpabutt2014/Yes-Restore-and-Backup"
OUTPUT_DIR="dist"
RELEASE_NOTES="Automated release build of Yes Restore & Backup."

while [[ $# -gt 0 ]]; do
    case "$1" in
        --version)
            [[ $# -lt 2 ]] && { echo "ERROR: Missing value for --version" >&2; exit 1; }
            VERSION="$2"; shift 2 ;;
        --build)
            [[ $# -lt 2 ]] && { echo "ERROR: Missing value for --build" >&2; exit 1; }
            BUILD_NUM="$2"; shift 2 ;;
        --repo)
            [[ $# -lt 2 ]] && { echo "ERROR: Missing value for --repo" >&2; exit 1; }
            REPO_SLUG="$2"; shift 2 ;;
        --out)
            [[ $# -lt 2 ]] && { echo "ERROR: Missing value for --out" >&2; exit 1; }
            OUTPUT_DIR="$2"; shift 2 ;;
        --notes)
            [[ $# -lt 2 ]] && { echo "ERROR: Missing value for --notes" >&2; exit 1; }
            RELEASE_NOTES="$2"; shift 2 ;;
        *) echo "Unknown argument: $1" >&2; exit 1 ;;
    esac
done

APP_NAME="Yes Restore & Backup"
APP_NAME_XML="Yes Restore &amp; Backup"
BUNDLE_ID="com.muzammal.yes-restore-backup"
MODULE_NAME="YesRestoreBackup"
MIN_MACOS="14.0"

if [[ "$OUTPUT_DIR" == /* ]]; then
    RAW_OUT="$OUTPUT_DIR"
else
    RAW_OUT="$ROOT_DIR/$OUTPUT_DIR"
fi
OUT_ABS="${RAW_OUT:A}"

# Safety guard: refuse destructive rm -rf on /, $ROOT_DIR, or any ancestor of $ROOT_DIR
if [[ -z "$OUT_ABS" || "$OUT_ABS" == "/" || "$OUT_ABS" == "$ROOT_DIR" || "$ROOT_DIR" == "$OUT_ABS"/* ]]; then
    echo "ERROR: Refusing unsafe --out directory: '$OUTPUT_DIR' (resolved: '$OUT_ABS')" >&2
    exit 1
fi

WORK_DIR="$OUT_ABS/.build_work"
APP_BUNDLE="$OUT_ABS/${APP_NAME}.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

cleanup_work() {
    [[ -n "${WORK_DIR:-}" && -d "$WORK_DIR" ]] && /bin/rm -rf "$WORK_DIR" >/dev/null 2>&1 || true
}
trap cleanup_work EXIT

echo "======================================================================"
echo "  Building ${APP_NAME} v${VERSION} (Build ${BUILD_NUM})"
echo "  Target: Universal macOS (arm64 + x86_64), macOS ${MIN_MACOS}+"
echo "  Author: Muhammad Muzammal Ashraf"
echo "======================================================================"

/bin/rm -rf "$OUT_ABS"
/bin/mkdir -p "$WORK_DIR" "$MACOS_DIR" "$RESOURCES_DIR"

# 1. Verify bundled CLI scripts syntax first
echo "[1/7] Validating bundled CLI scripts..."
/bin/zsh -n "$ROOT_DIR/MyApp/Resources/macdeploy.sh"
/bin/bash --noprofile --norc -n "$ROOT_DIR/MyApp/Resources/recovery_restore.sh"
/bin/zsh -n "$ROOT_DIR/MyApp/Resources/sysprep.sh"

# 2. Collect all Swift source files
SWIFT_FILES=()
while IFS= read -r file; do
    SWIFT_FILES+=("$file")
done < <(/usr/bin/find "$ROOT_DIR/MyApp" -type f -name "*.swift" | /usr/bin/sort)

if [[ ${#SWIFT_FILES[@]} -eq 0 ]]; then
    echo "ERROR: No Swift source files found in $ROOT_DIR/MyApp" >&2
    exit 1
fi
echo "[2/7] Compiling ${#SWIFT_FILES[@]} Swift source files for arm64 and x86_64..."

SDK_PATH="$(/usr/bin/xcrun --sdk macosx --show-sdk-path)"
COMMON_SWIFT_FLAGS=(
    -sdk "$SDK_PATH"
    -module-name "$MODULE_NAME"
    -parse-as-library
    -O
    -swift-version 5
    -default-isolation=MainActor
    -enable-bare-slash-regex
    -enable-upcoming-feature DisableOutwardActorInference
    -enable-upcoming-feature InferSendableFromCaptures
    -enable-upcoming-feature GlobalActorIsolatedTypesUsability
    -enable-upcoming-feature MemberImportVisibility
    -enable-upcoming-feature InferIsolatedConformances
    -enable-upcoming-feature NonisolatedNonsendingByDefault
)

echo "  -> Compiling arm64-apple-macos${MIN_MACOS}..."
/usr/bin/xcrun --sdk macosx swiftc \
    -target "arm64-apple-macos${MIN_MACOS}" \
    "${COMMON_SWIFT_FLAGS[@]}" \
    "${SWIFT_FILES[@]}" \
    -o "$WORK_DIR/${APP_NAME}_arm64"

echo "  -> Compiling x86_64-apple-macos${MIN_MACOS}..."
/usr/bin/xcrun --sdk macosx swiftc \
    -target "x86_64-apple-macos${MIN_MACOS}" \
    "${COMMON_SWIFT_FLAGS[@]}" \
    "${SWIFT_FILES[@]}" \
    -o "$WORK_DIR/${APP_NAME}_x86_64"

echo "  -> Creating Universal binary with lipo..."
/usr/bin/lipo -create \
    "$WORK_DIR/${APP_NAME}_arm64" \
    "$WORK_DIR/${APP_NAME}_x86_64" \
    -output "$MACOS_DIR/${APP_NAME}"
/bin/chmod 755 "$MACOS_DIR/${APP_NAME}"
/usr/bin/lipo -info "$MACOS_DIR/${APP_NAME}"

# 3. Compile Assets.xcassets & Generate AppIcon.icns
echo "[3/7] Compiling Asset Catalog & AppIcon.icns..."
if [[ -d "$ROOT_DIR/MyApp/Assets.xcassets" ]]; then
    /usr/bin/xcrun actool \
        "$ROOT_DIR/MyApp/Assets.xcassets" \
        --compile "$RESOURCES_DIR" \
        --platform macosx \
        --minimum-deployment-target "$MIN_MACOS" \
        --app-icon AppIcon \
        --accent-color AccentColor \
        --output-partial-info-plist "$WORK_DIR/assetcatalog_info.plist" >/dev/null

    # Also build AppIcon.icns via iconutil for rock-solid Finder/Dock/DMG icon rendering
    APPICONSET_DIR="$ROOT_DIR/MyApp/Assets.xcassets/AppIcon.appiconset"
    if [[ -d "$APPICONSET_DIR" && ! -f "$RESOURCES_DIR/AppIcon.icns" ]]; then
        ICONSET_STAGE="$WORK_DIR/AppIcon.iconset"
        /bin/mkdir -p "$ICONSET_STAGE"
        for png in "$APPICONSET_DIR"/icon_*.png; do
            [[ -f "$png" ]] && /bin/cp "$png" "$ICONSET_STAGE/"
        done
        /usr/bin/iconutil -c icns "$ICONSET_STAGE" -o "$RESOURCES_DIR/AppIcon.icns"
    fi
fi

# 4. Copy bundled standalone CLI, catalogs, and compile Universal native C helpers
echo "[4/7] Bundling standalone CLI engine, Intel + M-Series catalogs & native Universal C helpers..."
/bin/cp -R "$ROOT_DIR/MyApp/Resources/"* "$RESOURCES_DIR/"
/usr/bin/sed -i "" "s/^ENGINE_VERSION=.*/ENGINE_VERSION=\"${VERSION}\"/" "$RESOURCES_DIR/macdeploy.sh"
/usr/bin/sed -i "" "s/^ENGINE_VERSION=.*/ENGINE_VERSION=\"${VERSION}\"/" "$RESOURCES_DIR/recovery_restore.sh"
/bin/chmod 755 "$RESOURCES_DIR/macdeploy.sh" "$RESOURCES_DIR/recovery_restore.sh" "$RESOURCES_DIR/sysprep.sh"

if [[ -f "$ROOT_DIR/Helpers/yes_vdm_helper.c" ]]; then
    echo "  -> Compiling Universal native yes-vdm-helper (arm64 + x86_64)..."
    /usr/bin/xcrun clang -Wall -Wextra -Werror -O2 \
        -isysroot "$SDK_PATH" -mmacosx-version-min="${MIN_MACOS}" -arch arm64 \
        "$ROOT_DIR/Helpers/yes_vdm_helper.c" \
        -framework IOKit -framework CoreFoundation \
        -o "$WORK_DIR/yes-vdm-helper_arm64"
    /usr/bin/xcrun clang -Wall -Wextra -Werror -O2 \
        -isysroot "$SDK_PATH" -mmacosx-version-min="${MIN_MACOS}" -arch x86_64 \
        "$ROOT_DIR/Helpers/yes_vdm_helper.c" \
        -framework IOKit -framework CoreFoundation \
        -o "$WORK_DIR/yes-vdm-helper_x86_64"
    /usr/bin/lipo -create \
        "$WORK_DIR/yes-vdm-helper_arm64" \
        "$WORK_DIR/yes-vdm-helper_x86_64" \
        -output "$RESOURCES_DIR/yes-vdm-helper"
    /bin/chmod 755 "$RESOURCES_DIR/yes-vdm-helper"
    /usr/bin/lipo -info "$RESOURCES_DIR/yes-vdm-helper"
fi

if [[ -f "$ROOT_DIR/Helpers/yes_apfs_efi_embed.c" ]]; then
    echo "  -> Compiling Universal native yes-apfs-efi-embed (arm64 + x86_64)..."
    /usr/bin/xcrun clang -Wall -Wextra -Werror -O2 \
        -isysroot "$SDK_PATH" -mmacosx-version-min="${MIN_MACOS}" -arch arm64 \
        "$ROOT_DIR/Helpers/yes_apfs_efi_embed.c" \
        -o "$WORK_DIR/yes-apfs-efi-embed_arm64"
    /usr/bin/xcrun clang -Wall -Wextra -Werror -O2 \
        -isysroot "$SDK_PATH" -mmacosx-version-min="${MIN_MACOS}" -arch x86_64 \
        "$ROOT_DIR/Helpers/yes_apfs_efi_embed.c" \
        -o "$WORK_DIR/yes-apfs-efi-embed_x86_64"
    /usr/bin/lipo -create \
        "$WORK_DIR/yes-apfs-efi-embed_arm64" \
        "$WORK_DIR/yes-apfs-efi-embed_x86_64" \
        -output "$RESOURCES_DIR/yes-apfs-efi-embed"
    /bin/chmod 755 "$RESOURCES_DIR/yes-apfs-efi-embed"
    /usr/bin/lipo -info "$RESOURCES_DIR/yes-apfs-efi-embed"
fi

# 5. Write macOS-only Info.plist & PkgInfo (zero iOS/visionOS keys)
echo "[5/7] Generating & validating Info.plist (v${VERSION} build ${BUILD_NUM})..."
printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"

cat << PLIST > "$CONTENTS_DIR/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME_XML}</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME_XML}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME_XML}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUM}</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>LSMinimumSystemVersion</key>
    <string>${MIN_MACOS}</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>Yes Restore &amp; Backup uses Apple Events to prompt for macOS administrator authentication when running privileged disk restore, backup, and EFI repair operations.</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2025-2026 Muhammad Muzammal Ashraf. All rights reserved.</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSRemovableVolumesUsageDescription</key>
    <string>Yes Restore &amp; Backup needs access to external drives and Target Disk Mode Macs to inspect, backup, and restore macOS images.</string>
    <key>NSSystemAdministrationUsageDescription</key>
    <string>Yes Restore &amp; Backup requires administrator privileges to erase Target Disk Mode volumes, run Apple Software Restore (asr), embed Intel APFS EFI Jumpstart drivers, trigger Apple Silicon DFU/Restart signals, and manage Host Content Caching.</string>
</dict>
</plist>
PLIST

/usr/bin/plutil -lint "$CONTENTS_DIR/Info.plist"

# 6. Strip Finder/quarantine xattrs, sign explicitly inside-out (no deprecated --deep), and verify
echo "[6/7] Signing and verifying app bundle (inside-out)..."
/usr/bin/xattr -cr "$APP_BUNDLE" 2>/dev/null || true

SIGN_IDENTITY="${CODESIGN_IDENTITY:-${DEVELOPER_ID_APPLICATION:--}}"
CODESIGN_ARGS=(--force --sign "$SIGN_IDENTITY")
IS_DEV_ID=0
if [[ "$SIGN_IDENTITY" != "-" ]]; then
    IS_DEV_ID=1
    CODESIGN_ARGS+=(--options runtime --timestamp)
    echo "  -> Using signing identity: $SIGN_IDENTITY (Hardened Runtime + Timestamp)"
else
    echo "  -> Using ad-hoc signature (-)"
fi

# Sign nested native helper Mach-O executables first (inside-out)
for helper_bin in "$RESOURCES_DIR/yes-vdm-helper" "$RESOURCES_DIR/yes-apfs-efi-embed"; do
    if [[ -x "$helper_bin" ]]; then
        /usr/bin/codesign "${CODESIGN_ARGS[@]}" "$helper_bin"
        /usr/bin/codesign --verify --strict --verbose=2 "$helper_bin"
    fi
done

# Sign any bundled frameworks/dylibs if ever added in the future
if [[ -d "$CONTENTS_DIR/Frameworks" ]]; then
    while IFS= read -r fw; do
        [[ -n "$fw" ]] && /usr/bin/codesign "${CODESIGN_ARGS[@]}" "$fw"
    done < <(/usr/bin/find "$CONTENTS_DIR/Frameworks" -maxdepth 2 \( -name "*.dylib" -o -name "*.framework" \) | /usr/bin/sort)
fi

# Sign top-level .app bundle explicitly without deprecated --deep
/usr/bin/codesign "${CODESIGN_ARGS[@]}" "$APP_BUNDLE"
/usr/bin/codesign --verify --strict --verbose=2 "$APP_BUNDLE"

# 7. Package .zip (for Auto App Updater & GitHub Releases), .dmg, optional notarization, SHA256SUMS.txt, and update.json
echo "[7/7] Packaging release artifacts..."
ZIP_NAME="Yes-Restore-and-Backup-v${VERSION}-macOS-Universal.zip"
DMG_NAME="Yes-Restore-and-Backup-v${VERSION}-macOS-Universal.dmg"
PDF_NAME="Yes_Restore_and_Backup_User_Guide.pdf"
ZIP_PATH="$OUT_ABS/$ZIP_NAME"
DMG_PATH="$OUT_ABS/$DMG_NAME"
PDF_OUT_PATH="$OUT_ABS/$PDF_NAME"

/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

DMG_STAGE="$WORK_DIR/dmg_stage"
/bin/mkdir -p "$DMG_STAGE"
/usr/bin/ditto "$APP_BUNDLE" "$DMG_STAGE/${APP_NAME}.app"
/bin/ln -s /Applications "$DMG_STAGE/Applications"
if [[ -f "$ROOT_DIR/docs/${PDF_NAME}" ]]; then
    /bin/cp "$ROOT_DIR/docs/${PDF_NAME}" "$DMG_STAGE/"
    /bin/cp "$ROOT_DIR/docs/${PDF_NAME}" "$PDF_OUT_PATH"
fi

# Create DMG with retry & stale volume detach handling for transient CI "Resource busy" errors
DMG_VOLNAME="${APP_NAME} v${VERSION}"
DMG_CREATED=0
for attempt in 1 2 3 4 5; do
    if [[ -d "/Volumes/${DMG_VOLNAME}" ]]; then
        /usr/bin/hdiutil detach "/Volumes/${DMG_VOLNAME}" -force >/dev/null 2>&1 || true
    fi
    /bin/rm -f "$DMG_PATH"
    if /usr/bin/hdiutil create \
        -volname "$DMG_VOLNAME" \
        -srcfolder "$DMG_STAGE" \
        -ov \
        -format UDZO \
        "$DMG_PATH" >/dev/null; then
        DMG_CREATED=1
        break
    fi
    echo "  -> hdiutil create attempt ${attempt}/5 failed (transient busy); retrying after cleanup..." >&2
    /usr/bin/hdiutil detach "/Volumes/${DMG_VOLNAME}" -force >/dev/null 2>&1 || true
    /bin/sleep $((attempt * 2))
done
if [[ "$DMG_CREATED" -ne 1 ]]; then
    echo "ERROR: hdiutil create failed after 5 attempts." >&2
    exit 1
fi

# Sign DMG when using Developer ID
if [[ "$IS_DEV_ID" -eq 1 ]]; then
    /usr/bin/codesign --force --sign "$SIGN_IDENTITY" --timestamp "$DMG_PATH"
fi

# Optional Apple Notarization when Developer ID + notarytool credentials are configured
if [[ "$IS_DEV_ID" -eq 1 ]]; then
    if [[ -n "${NOTARY_KEYCHAIN_PROFILE:-}" ]]; then
        echo "  -> Submitting DMG for Apple notarization (keychain profile: ${NOTARY_KEYCHAIN_PROFILE})..."
        /usr/bin/xcrun notarytool submit "$DMG_PATH" \
            --keychain-profile "$NOTARY_KEYCHAIN_PROFILE" \
            --wait
        /usr/bin/xcrun stapler staple "$APP_BUNDLE"
        /usr/bin/xcrun stapler staple "$DMG_PATH"
        /bin/rm -f "$ZIP_PATH"
        /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"
    elif [[ -n "${NOTARY_APPLE_ID:-}" && -n "${NOTARY_TEAM_ID:-}" && -n "${NOTARY_APP_PASSWORD:-}" ]]; then
        echo "  -> Submitting DMG for Apple notarization (Apple ID credentials)..."
        /usr/bin/xcrun notarytool submit "$DMG_PATH" \
            --apple-id "$NOTARY_APPLE_ID" \
            --team-id "$NOTARY_TEAM_ID" \
            --password "$NOTARY_APP_PASSWORD" \
            --wait
        /usr/bin/xcrun stapler staple "$APP_BUNDLE"
        /usr/bin/xcrun stapler staple "$DMG_PATH"
        /bin/rm -f "$ZIP_PATH"
        /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"
    fi
fi

ZIP_SHA256="$(/usr/bin/shasum -a 256 "$ZIP_PATH" | /usr/bin/awk '{print $1}')"
DMG_SHA256="$(/usr/bin/shasum -a 256 "$DMG_PATH" | /usr/bin/awk '{print $1}')"

cat << SUMS > "$OUT_ABS/SHA256SUMS.txt"
${ZIP_SHA256}  ${ZIP_NAME}
${DMG_SHA256}  ${DMG_NAME}
SUMS

if [[ -f "$PDF_OUT_PATH" ]]; then
    PDF_SHA256="$(/usr/bin/shasum -a 256 "$PDF_OUT_PATH" | /usr/bin/awk '{print $1}')"
    printf '%s  %s\n' "$PDF_SHA256" "$PDF_NAME" >> "$OUT_ABS/SHA256SUMS.txt"
fi

PUBLISHED_AT="$(/bin/date -u +"%Y-%m-%dT%H:%M:%SZ")"
DOWNLOAD_URL="https://github.com/${REPO_SLUG}/releases/download/v${VERSION}/${ZIP_NAME}"

/usr/bin/python3 - "$VERSION" "$BUILD_NUM" "$RELEASE_NOTES" "$DOWNLOAD_URL" "$ZIP_SHA256" "$PUBLISHED_AT" "$MIN_MACOS" "$OUT_ABS/update.json" << 'PY'
import json, sys
version, build, notes, url, sha, pub, min_os, out_path = sys.argv[1:9]
manifest = {
    "version": version,
    "build": build,
    "releaseNotes": notes,
    "downloadURL": url,
    "sha256": sha,
    "publishedAt": pub,
    "minimumMacOS": min_os,
}
with open(out_path, "w", encoding="utf-8") as f:
    json.dump(manifest, f, indent=2, sort_keys=True)
    f.write("\n")
PY

/bin/rm -rf "$WORK_DIR"

echo "======================================================================"
echo "  Release Build Complete!"
echo "  ZIP : $ZIP_PATH"
echo "  DMG : $DMG_PATH"
echo "  SHA : $ZIP_SHA256"
echo "======================================================================"
