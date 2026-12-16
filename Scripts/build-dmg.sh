#!/usr/bin/env bash
# Build a polished, drag-to-Applications macOS .dmg installer for Hourhand.
#
# Usage:
#   ./Scripts/build-dmg.sh [--version 1.1.0] [--output-dir ./dist]
#
# Environment variables:
#   HOURHAND_VERSION            Override bundle/DMG version (default: 1.1.0)
#   HOURHAND_BUILD_NUMBER       Override CFBundleVersion (default: 1)
#   HOURHAND_CODESIGN_IDENTITY  Signing identity (default: "-" for ad-hoc)
#   SDKROOT                     Override macOS SDK path
#
# Notes:
#   - Never touches /Applications/Hourhand.app or ~/Library/Application Support/Hourhand.
#   - Bundles hourhand-cli inside Hourhand.app/Contents/Helpers/hourhand-cli.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${HOURHAND_VERSION:-1.1.0}"
BUILD_NUMBER="${HOURHAND_BUILD_NUMBER:-1}"
ARCH="$(uname -m)"
OUTPUT_DIR="$REPO_ROOT/dist"
CODESIGN_IDENTITY="${HOURHAND_CODESIGN_IDENTITY:--}"
VOLUME_NAME="Hourhand"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --version)
            VERSION="$2"
            shift 2
            ;;
        --output-dir)
            OUTPUT_DIR="$2"
            shift 2
            ;;
        -h|--help)
            sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            exit 1
            ;;
    esac
done

DMG_NAME="Hourhand-${VERSION}-${ARCH}.dmg"
FINAL_DMG="$OUTPUT_DIR/$DMG_NAME"
SHA_FILE="${FINAL_DMG}.sha256"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/hourhand-dmg-build.XXXXXX")"
STAGING_DIR="$WORK_DIR/staging"
APP_BUNDLE="$STAGING_DIR/Hourhand.app"
RW_DMG="$WORK_DIR/Hourhand-rw.dmg"
MOUNT_POINT=""
DEVICE=""

cleanup() {
    set +e
    if [ -n "$MOUNT_POINT" ] && [ -d "$MOUNT_POINT" ]; then
        hdiutil detach "$MOUNT_POINT" -quiet 2>/dev/null || hdiutil detach -force "$MOUNT_POINT" -quiet 2>/dev/null
    elif [ -n "$DEVICE" ]; then
        hdiutil detach "$DEVICE" -quiet 2>/dev/null || hdiutil detach -force "$DEVICE" -quiet 2>/dev/null
    fi
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

sign_target() {
    local target="$1"
    if [ "$CODESIGN_IDENTITY" = "-" ]; then
        codesign --force --sign - "$target"
    else
        codesign --force --options runtime --timestamp --sign "$CODESIGN_IDENTITY" "$target"
    fi
}

echo "==> Building Release binaries (Hourhand + hourhand-cli)..."
cd "$REPO_ROOT"
# On macOS 27.2 CLT without full Xcode, MacOSX26.5.sdk avoids missing SwiftUIMacros plugin
if [ -z "${SDKROOT:-}" ] && [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]; then
    export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
fi
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
APP_BIN="$BIN_DIR/Hourhand"
CLI_BIN="$BIN_DIR/hourhand-cli"

echo "==> Generating AppIcon.icns and themed Concept B icons..."
ICON_PATH="$WORK_DIR/AppIcon.icns"
THEME_ICONS_DIR="$WORK_DIR/ThemeIcons"
mkdir -p "$THEME_ICONS_DIR"
swift "$REPO_ROOT/Scripts/generate-icon.swift" "$ICON_PATH" "$THEME_ICONS_DIR"

echo "==> Staging Hourhand.app ($VERSION, $ARCH)..."
mkdir -p \
    "$APP_BUNDLE/Contents/MacOS" \
    "$APP_BUNDLE/Contents/Helpers" \
    "$APP_BUNDLE/Contents/Resources/ThemeIcons"

cp "$APP_BIN" "$APP_BUNDLE/Contents/MacOS/Hourhand"
chmod 755 "$APP_BUNDLE/Contents/MacOS/Hourhand"

cp "$CLI_BIN" "$APP_BUNDLE/Contents/Helpers/hourhand-cli"
chmod 755 "$APP_BUNDLE/Contents/Helpers/hourhand-cli"

cp "$ICON_PATH" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp "$THEME_ICONS_DIR"/*.png "$APP_BUNDLE/Contents/Resources/ThemeIcons/"

cat > "$APP_BUNDLE/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Hourhand</string>
    <key>CFBundleExecutable</key>
    <string>Hourhand</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.hourhand.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Hourhand</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

echo "==> Signing Hourhand.app and bundled hourhand-cli (identity: $CODESIGN_IDENTITY)..."
sign_target "$APP_BUNDLE/Contents/Helpers/hourhand-cli"
sign_target "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> Preparing DMG staging layout..."
ln -s /Applications "$STAGING_DIR/Applications"

# Compute staging size in MB with generous headroom for HFS+ metadata, .VolumeIcon.icns, and .DS_Store
STAGING_KB="$(du -sk "$STAGING_DIR" | awk '{print $1}')"
DMG_MB="$(( (STAGING_KB / 1024) + 24 ))"

echo "==> Creating read-write staging DMG (${DMG_MB}m)..."
hdiutil create \
    -srcfolder "$STAGING_DIR" \
    -volname "$VOLUME_NAME" \
    -fs HFS+ \
    -fsargs "-c c=64,a=16,e=16" \
    -format UDRW \
    -size "${DMG_MB}m" \
    "$RW_DMG" >/dev/null

echo "==> Mounting read-write DMG to apply Finder layout and volume icon..."
ATTACH_OUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")"
DEVICE="$(echo "$ATTACH_OUT" | awk '/^\/dev\// {print $1; exit}')"
MOUNT_POINT="$(echo "$ATTACH_OUT" | awk -F'\t' '/\/Volumes\// {print $NF; exit}')"

if [ -z "$MOUNT_POINT" ] || [ ! -d "$MOUNT_POINT" ]; then
    echo "Error: Failed to determine DMG mount point." >&2
    exit 1
fi

# Configure clean Finder icon-view layout first (gracefully degrades if Finder GUI is unavailable)
VOL_BASENAME="$(basename "$MOUNT_POINT")"
if command -v osascript >/dev/null 2>&1; then
    if osascript << APPLESCRIPT >/dev/null 2>&1
tell application "Finder"
    tell disk "${VOL_BASENAME}"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {160, 140, 760, 500}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 112
        set text size of viewOptions to 13
        set position of item "Hourhand.app" of container window to {165, 190}
        set position of item "Applications" of container window to {435, 190}
        update without registering applications
        delay 2
        close
    end tell
end tell
APPLESCRIPT
    then
        echo "    Applied Finder icon view layout (Hourhand.app @ 165,190 | Applications @ 435,190)."
    else
        echo "    Note: Finder AppleScript layout skipped (headless or Automation permission unavailable); standard DMG layout preserved."
    fi
fi

# Set custom volume icon AFTER Finder closes (macOS Finder update can clear pre-set .VolumeIcon.icns)
cp "$ICON_PATH" "$MOUNT_POINT/.VolumeIcon.icns"
if command -v SetFile >/dev/null 2>&1; then
    SetFile -a C "$MOUNT_POINT"
    SetFile -a V "$MOUNT_POINT/.VolumeIcon.icns"
fi

# Keep the DMG clean of Spotlight/Trashes noise
rm -rf "$MOUNT_POINT/.fseventsd" "$MOUNT_POINT/.Trashes" 2>/dev/null || true
sync

echo "==> Detaching staging DMG..."
for attempt in 1 2 3 4 5; do
    if hdiutil detach "$DEVICE" -quiet 2>/dev/null; then
        DEVICE=""
        MOUNT_POINT=""
        break
    fi
    sleep 1
done
if [ -n "$DEVICE" ]; then
    hdiutil detach -force "$DEVICE" -quiet
    DEVICE=""
    MOUNT_POINT=""
fi

mkdir -p "$OUTPUT_DIR"
rm -f "$FINAL_DMG" "$SHA_FILE"

echo "==> Compressing to read-only UDZO DMG: $FINAL_DMG..."
hdiutil convert "$RW_DMG" \
    -format UDZO \
    -imagekey zlib-level=9 \
    -o "$FINAL_DMG" >/dev/null

(cd "$OUTPUT_DIR" && shasum -a 256 "$DMG_NAME" > "$(basename "$SHA_FILE")")

DMG_SIZE="$(du -h "$FINAL_DMG" | awk '{print $1}')"
DMG_SHA="$(awk '{print $1}' "$SHA_FILE")"

echo ""
echo "==> Built DMG successfully!"
echo "    DMG:    $FINAL_DMG ($DMG_SIZE)"
echo "    SHA256: $DMG_SHA"
echo "    Digest: $SHA_FILE"
