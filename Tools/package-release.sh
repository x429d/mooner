#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

PROJECT_DIR="$DEFAULT_ROOT"
OUT_DIR=""
VERSION=""
BUILD_NUMBER=""
SIGN_IDENTITY="${APPLE_SIGNING_IDENTITY:--}"
TEAM_ID="${APPLE_TEAM_ID:-}"
APP_PATH=""
SKIP_XCODEGEN=0
DO_NOTARIZE=0

usage() {
    cat <<'EOF'
Usage: Tools/package-release.sh [options]

Builds a universal (arm64 + x86_64) Release Mooner.app and packages:
  - Mooner-<version>.dmg
  - Mooner-<version>.zip
  - Mooner-<version>-checksums.txt

Options:
  --version <ver>       Marketing version (e.g. 1.0.0). Defaults to project.yml version.
  --build-number <n>    Bundle build number (CURRENT_PROJECT_VERSION).
  --project-dir <dir>   Repository directory to build (default: script repo root).
  --output-dir <dir>    Output directory (default: <project-dir>/.build/release).
  --sign-identity <id>  Code signing identity (default: APPLE_SIGNING_IDENTITY or "-").
  --team-id <id>        Apple Developer Team ID (default: APPLE_TEAM_ID or "").
  --app-path <path>     Package an existing Mooner.app instead of building.
  --skip-xcodegen       Do not run xcodegen before building.
  --notarize            Notarize & staple .app and .dmg (requires Apple notary env vars).
  -h, --help            Show this help message.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --version)
            VERSION="$2"
            shift 2
            ;;
        --build-number)
            BUILD_NUMBER="$2"
            shift 2
            ;;
        --project-dir)
            PROJECT_DIR="$(cd "$2" && pwd)"
            shift 2
            ;;
        --output-dir)
            OUT_DIR="$2"
            shift 2
            ;;
        --sign-identity)
            SIGN_IDENTITY="$2"
            shift 2
            ;;
        --team-id)
            TEAM_ID="$2"
            shift 2
            ;;
        --app-path)
            APP_PATH="$2"
            shift 2
            ;;
        --skip-xcodegen)
            SKIP_XCODEGEN=1
            shift
            ;;
        --notarize)
            DO_NOTARIZE=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

if [[ -z "$OUT_DIR" ]]; then
    OUT_DIR="$PROJECT_DIR/.build/release"
fi
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"

if [[ -z "$VERSION" ]]; then
    if [[ -f "$PROJECT_DIR/project.yml" ]]; then
        VERSION="$(awk -F: '/MARKETING_VERSION:/ { gsub(/[" ]/, "", $2); print $2; exit }' "$PROJECT_DIR/project.yml")"
    fi
    VERSION="${VERSION:-1.0.0}"
fi
VERSION="${VERSION#v}"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mooner-release.XXXXXX")"
MOUNT_POINT=""
MOUNT_DEV=""

cleanup() {
    set +e
    if [[ -n "$MOUNT_DEV" ]]; then
        hdiutil detach "$MOUNT_DEV" -quiet >/dev/null 2>&1 || hdiutil detach "$MOUNT_DEV" -force -quiet >/dev/null 2>&1 || true
    elif [[ -n "$MOUNT_POINT" && -d "$MOUNT_POINT" ]]; then
        hdiutil detach "$MOUNT_POINT" -quiet >/dev/null 2>&1 || hdiutil detach "$MOUNT_POINT" -force -quiet >/dev/null 2>&1 || true
    fi
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

log() {
    printf '==> %s\n' "$*"
}

notarize_item() {
    local target="$1"
    local archive_path="$WORK_DIR/notarize-upload.zip"

    if [[ "$target" == *.dmg ]]; then
        archive_path="$target"
    else
        rm -f "$archive_path"
        ditto -c -k --keepParent "$target" "$archive_path"
    fi

    if [[ -n "${APPLE_NOTARY_KEY_PATH:-}" && -n "${APPLE_NOTARY_KEY_ID:-}" && -n "${APPLE_NOTARY_ISSUER:-}" ]]; then
        xcrun notarytool submit "$archive_path" \
            --key "$APPLE_NOTARY_KEY_PATH" \
            --key-id "$APPLE_NOTARY_KEY_ID" \
            --issuer "$APPLE_NOTARY_ISSUER" \
            --wait
    elif [[ -n "${APPLE_ID:-}" && -n "${APPLE_APP_PASSWORD:-}" && -n "${APPLE_TEAM_ID:-}" ]]; then
        xcrun notarytool submit "$archive_path" \
            --apple-id "$APPLE_ID" \
            --password "$APPLE_APP_PASSWORD" \
            --team-id "$APPLE_TEAM_ID" \
            --wait
    else
        echo "Notarization requested, but no Apple notary credentials found in environment." >&2
        return 1
    fi

    xcrun stapler staple "$target"
    xcrun stapler validate "$target"
}

if [[ -z "$APP_PATH" ]]; then
    if [[ "$SKIP_XCODEGEN" -eq 0 && -f "$PROJECT_DIR/project.yml" ]] && command -v xcodegen >/dev/null 2>&1; then
        log "Generating Xcode project with XcodeGen"
        (cd "$PROJECT_DIR" && xcodegen generate)
    fi

    DERIVED_DATA="$WORK_DIR/dd"
    XCODEBUILD_ARGS=(
        -project "$PROJECT_DIR/Mooner.xcodeproj"
        -scheme Mooner
        -configuration Release
        -derivedDataPath "$DERIVED_DATA"
        -destination "generic/platform=macOS"
        ARCHS="arm64 x86_64"
        ONLY_ACTIVE_ARCH=NO
        "MARKETING_VERSION=$VERSION"
        CODE_SIGN_STYLE=Manual
        "CODE_SIGN_IDENTITY=$SIGN_IDENTITY"
    )

    if [[ -n "$BUILD_NUMBER" ]]; then
        XCODEBUILD_ARGS+=("CURRENT_PROJECT_VERSION=$BUILD_NUMBER")
    fi

    if [[ "$SIGN_IDENTITY" == "-" ]]; then
        XCODEBUILD_ARGS+=("DEVELOPMENT_TEAM=")
    else
        if [[ -n "$TEAM_ID" ]]; then
            XCODEBUILD_ARGS+=("DEVELOPMENT_TEAM=$TEAM_ID")
        fi
        XCODEBUILD_ARGS+=("OTHER_CODE_SIGN_FLAGS=--timestamp --options=runtime")
    fi

    log "Building Mooner $VERSION (Release, arm64 + x86_64)"
    xcodebuild "${XCODEBUILD_ARGS[@]}" build

    APP_PATH="$DERIVED_DATA/Build/Products/Release/Mooner.app"
fi

if [[ ! -d "$APP_PATH" ]]; then
    echo "Expected app bundle not found at: $APP_PATH" >&2
    exit 1
fi

STAGED_APP="$WORK_DIR/Mooner.app"
ditto "$APP_PATH" "$STAGED_APP"

WIDGET_APPEX="$STAGED_APP/Contents/PlugIns/MoonerWidget.appex"
if [[ ! -d "$WIDGET_APPEX" ]]; then
    echo "Embedded widget extension missing: $WIDGET_APPEX" >&2
    exit 1
fi

log "Verifying architectures and code signature"
APP_ARCHS="$(lipo -archs "$STAGED_APP/Contents/MacOS/Mooner")"
WIDGET_ARCHS="$(lipo -archs "$WIDGET_APPEX/Contents/MacOS/MoonerWidget")"
log "Mooner architectures: $APP_ARCHS"
log "MoonerWidget architectures: $WIDGET_ARCHS"
codesign --verify --deep --strict --verbose=2 "$STAGED_APP"

if [[ "$DO_NOTARIZE" -eq 1 && "$SIGN_IDENTITY" != "-" ]]; then
    log "Notarizing and stapling Mooner.app"
    notarize_item "$STAGED_APP"
fi

ZIP_NAME="Mooner-${VERSION}.zip"
DMG_NAME="Mooner-${VERSION}.dmg"
CHECKSUM_NAME="Mooner-${VERSION}-checksums.txt"

ZIP_PATH="$OUT_DIR/$ZIP_NAME"
DMG_PATH="$OUT_DIR/$DMG_NAME"
CHECKSUM_PATH="$OUT_DIR/$CHECKSUM_NAME"

log "Creating $ZIP_NAME"
rm -f "$ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$STAGED_APP" "$ZIP_PATH"

log "Preparing DMG staging directory"
DMG_STAGE="$WORK_DIR/dmg-stage"
mkdir -p "$DMG_STAGE"
ditto "$STAGED_APP" "$DMG_STAGE/Mooner.app"
ln -s /Applications "$DMG_STAGE/Applications"

ICON_SRC="$STAGED_APP/Contents/Resources/AppIcon.icns"
if [[ -f "$ICON_SRC" ]]; then
    cp "$ICON_SRC" "$DMG_STAGE/.VolumeIcon.icns"
fi

BG_SCRIPT="$SCRIPT_DIR/render-dmg-bg.swift"
BG_IMAGE=""
if [[ -f "$BG_SCRIPT" ]]; then
    log "Rendering DMG background"
    BG_BIN="$WORK_DIR/render-dmg-bg"
    BG_IMAGE="$DMG_STAGE/.background/background.tiff"
    swiftc -O -parse-as-library "$BG_SCRIPT" -o "$BG_BIN" -framework AppKit -framework SwiftUI
    "$BG_BIN" "$BG_IMAGE" 660 400
fi

VOL_NAME="Mooner $VERSION"
RW_DMG="$WORK_DIR/Mooner-rw.dmg"

log "Creating temporary read-write DMG"
hdiutil create \
    -srcfolder "$DMG_STAGE" \
    -volname "$VOL_NAME" \
    -fs HFS+ \
    -fsargs "-c c=64,a=16,e=16" \
    -format UDRW \
    -ov \
    "$RW_DMG" >/dev/null

# Leave headroom for Finder .DS_Store and custom volume icon metadata
CUR_SIZE_KB="$(du -sk "$RW_DMG" | awk '{print $1}')"
NEW_SIZE_MB="$(( (CUR_SIZE_KB / 1024) + 20 ))"
hdiutil resize -size "${NEW_SIZE_MB}m" "$RW_DMG" >/dev/null

log "Mounting temporary DMG for layout & volume icon"
ATTACH_PLIST="$WORK_DIR/attach.plist"
hdiutil attach -readwrite -noverify -noautoopen -plist "$RW_DMG" > "$ATTACH_PLIST"
MOUNT_POINT="$(python3 - "$ATTACH_PLIST" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    data = plistlib.load(f)
for ent in data.get("system-entities", []):
    mp = ent.get("mount-point")
    dev = ent.get("dev-entry")
    if mp:
        print(f"{dev or ''}\t{mp}")
        break
PY
)"
MOUNT_DEV="${MOUNT_POINT%%$'\t'*}"
MOUNT_POINT="${MOUNT_POINT#*$'\t'}"

if [[ -z "$MOUNT_POINT" || ! -d "$MOUNT_POINT" ]]; then
    echo "Failed to determine DMG mount point" >&2
    exit 1
fi

if [[ -f "$MOUNT_POINT/.VolumeIcon.icns" ]] && xcrun -f SetFile >/dev/null 2>&1; then
    xcrun SetFile -a C "$MOUNT_POINT" || true
fi

if [[ -d "$MOUNT_POINT/.background" ]]; then
    chflags hidden "$MOUNT_POINT/.background" || true
fi

# Apply Finder window styling when a GUI session is responsive; never fail headless builds.
if [[ -n "$BG_IMAGE" ]]; then
    log "Applying Finder DMG window layout"
    VOL_DISK_NAME="$(basename "$MOUNT_POINT")"
    if ! osascript <<APPLESCRIPT >/dev/null 2>&1; then
with timeout of 20 seconds
    tell application "Finder"
        tell disk "$VOL_DISK_NAME"
            open
            set current view of container window to icon view
            set toolbar visible of container window to false
            set statusbar visible of container window to false
            set the bounds of container window to {160, 160, 820, 560}
            set viewOptions to the icon view options of container window
            set arrangement of viewOptions to not arranged
            set icon size of viewOptions to 112
            set text size of viewOptions to 13
            set background picture of viewOptions to file ".background:background.tiff"
            set position of item "Mooner.app" of container window to {175, 195}
            set position of item "Applications" of container window to {485, 195}
            close
            open
            update without registering applications
            delay 1
            close
        end tell
    end tell
end timeout
APPLESCRIPT
        echo "Warning: Finder DMG styling skipped (headless environment or Finder unavailable)." >&2
    fi
fi

sync
sleep 1

log "Detaching temporary DMG"
if ! hdiutil detach "$MOUNT_DEV" -quiet >/dev/null 2>&1; then
    sleep 2
    hdiutil detach "$MOUNT_DEV" -force -quiet
fi
MOUNT_DEV=""
MOUNT_POINT=""

log "Compressing final $DMG_NAME"
rm -f "$DMG_PATH"
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -ov -o "$DMG_PATH" >/dev/null
hdiutil verify "$DMG_PATH" >/dev/null

if [[ "$SIGN_IDENTITY" != "-" ]]; then
    codesign --force --sign "$SIGN_IDENTITY" --timestamp "$DMG_PATH"
    if [[ "$DO_NOTARIZE" -eq 1 ]]; then
        log "Notarizing and stapling $DMG_NAME"
        notarize_item "$DMG_PATH"
    fi
fi

log "Generating SHA-256 checksums"
(
    cd "$OUT_DIR"
    shasum -a 256 "$DMG_NAME" "$ZIP_NAME" > "$CHECKSUM_NAME"
)

log "Done! Release artifacts:"
ls -lh "$DMG_PATH" "$ZIP_PATH" "$CHECKSUM_PATH"
cat "$CHECKSUM_PATH"
