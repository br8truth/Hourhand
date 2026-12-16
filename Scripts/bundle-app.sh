#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_DEST="/Applications/Hourhand.app"
APP_STAGING="/Applications/.Hourhand.app.staging.$$"
APP_BACKUP="/Applications/.Hourhand.app.prev.$$"
CLI_DEST="$HOME/.local/bin/hourhand-cli"
CLI_STAGING="${CLI_DEST}.staging.$$"
APP_SUPPORT="$HOME/Library/Application Support/Hourhand"
LAUNCH_AGENTS="$HOME/Library/LaunchAgents"
PLIST_PATH="$LAUNCH_AGENTS/com.hourhand.orca-watcher.plist"
CODESIGN_IDENTITY="${HOURHAND_CODESIGN_IDENTITY:--}"

cleanup() {
    rm -rf "$APP_STAGING" "$CLI_STAGING"
}
trap cleanup EXIT

sign_binary() {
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
ICON_PATH="$REPO_ROOT/.build/AppIcon.icns"
THEME_ICONS_DIR="$REPO_ROOT/.build/ThemeIcons"
rm -rf "$THEME_ICONS_DIR"
swift "$REPO_ROOT/Scripts/generate-icon.swift" "$ICON_PATH" "$THEME_ICONS_DIR"

echo "==> Staging and signing $APP_DEST..."
rm -rf "$APP_STAGING" "$APP_BACKUP"
mkdir -p "$APP_STAGING/Contents/MacOS" "$APP_STAGING/Contents/Resources/ThemeIcons"
cp "$APP_BIN" "$APP_STAGING/Contents/MacOS/Hourhand"
cp "$ICON_PATH" "$APP_STAGING/Contents/Resources/AppIcon.icns"
cp "$THEME_ICONS_DIR"/*.png "$APP_STAGING/Contents/Resources/ThemeIcons/"

cat > "$APP_STAGING/Contents/Info.plist" << 'EOF'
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
    <string>1.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

sign_binary "$APP_STAGING"
codesign --verify --deep --strict "$APP_STAGING"

# Quit any running Hourhand.app BEFORE replacing the bundle on disk.
# Replacing a running .app invalidates its on-disk code signature, causing macOS
# ViewBridge / openAndSavePanelService to reject NSSavePanel with SecCode error 100002.
WAS_RUNNING=0
if pgrep -x "Hourhand" >/dev/null 2>&1; then
    WAS_RUNNING=1
    echo "==> Quitting running Hourhand.app before replacing bundle..."
    osascript -e 'tell application id "com.hourhand.app" to quit' 2>/dev/null || true
    for _ in $(seq 1 20); do
        if ! pgrep -x "Hourhand" >/dev/null 2>&1; then
            break
        fi
        sleep 0.15
    done
    if pgrep -x "Hourhand" >/dev/null 2>&1; then
        killall "Hourhand" 2>/dev/null || true
        sleep 0.3
    fi
fi

# Atomic-style swap so a mid-script failure never leaves /Applications/Hourhand.app missing
if [ -e "$APP_DEST" ]; then
    mv "$APP_DEST" "$APP_BACKUP"
fi
if mv "$APP_STAGING" "$APP_DEST"; then
    rm -rf "$APP_BACKUP"
else
    if [ -e "$APP_BACKUP" ]; then
        mv "$APP_BACKUP" "$APP_DEST" || true
    fi
    exit 1
fi

echo "==> Installing hourhand-cli to $CLI_DEST..."
mkdir -p "$(dirname "$CLI_DEST")"
cp "$CLI_BIN" "$CLI_STAGING"
chmod 755 "$CLI_STAGING"
sign_binary "$CLI_STAGING"
codesign --verify --strict "$CLI_STAGING"
mv -f "$CLI_STAGING" "$CLI_DEST"

# Also symlink into /usr/local/bin if writable
if [ -d "/usr/local/bin" ] && [ -w "/usr/local/bin" ]; then
    ln -sf "$CLI_DEST" /usr/local/bin/hourhand-cli
    echo "    Symlinked /usr/local/bin/hourhand-cli -> $CLI_DEST"
fi

echo "==> Hardening $APP_SUPPORT permissions..."
UID_NUM="$(id -u)"

mkdir -p -m 700 "$APP_SUPPORT"
chmod 700 "$APP_SUPPORT"

# Enforce 0600 permissions on sensitive database, ledger, and watcher files
for f in \
    "$APP_SUPPORT/hourhand.sqlite3" \
    "$APP_SUPPORT/hourhand.sqlite3-wal" \
    "$APP_SUPPORT/hourhand.sqlite3-shm" \
    "$APP_SUPPORT/events.jsonl" \
    "$APP_SUPPORT/watcher-state.json" \
    "$APP_SUPPORT/watcher-status.json" \
    "$APP_SUPPORT/watcher.lock" \
    "$APP_SUPPORT/watcher.log" \
    "$APP_SUPPORT/watcher.log.1" \
    "$APP_SUPPORT/watcher.log.2" \
    "$APP_SUPPORT/watcher.log.3" \
    "$APP_SUPPORT/watcher.stdout.log" \
    "$APP_SUPPORT/watcher.stderr.log"; do
    if [ -f "$f" ] && [ ! -L "$f" ]; then
        chmod 600 "$f"
    fi
done

if [ -d "$APP_SUPPORT/Backups" ] && [ ! -L "$APP_SUPPORT/Backups" ]; then
    chmod 700 "$APP_SUPPORT/Backups"
    find "$APP_SUPPORT/Backups" -maxdepth 1 -type f -exec chmod 600 {} +
fi

ORCA_WATCHER_INSTALLED=0
if [ "${HOURHAND_INSTALL_ORCA_WATCHER:-0}" = "1" ] \
    || command -v orca >/dev/null 2>&1 \
    || [ -x "/Applications/Orca.app/Contents/Resources/bin/orca" ]; then
    echo "==> Orca detected; installing optional Orca auto-tracker LaunchAgent..."
    # Stop running LaunchAgent BEFORE replacing watcher script or plist
    launchctl bootout "gui/$UID_NUM/com.hourhand.orca-watcher" 2>/dev/null || true

    mkdir -p "$LAUNCH_AGENTS"

    WATCHER_STAGING="$APP_SUPPORT/.orca-watcher.py.staging.$$"
    cp "$REPO_ROOT/Scripts/orca-watcher.py" "$WATCHER_STAGING"
    chmod 700 "$WATCHER_STAGING"
    mv -f "$WATCHER_STAGING" "$APP_SUPPORT/orca-watcher.py"

    # Generate LaunchAgent plist safely using plistlib (no unescaped XML interpolation)
    /usr/bin/python3 - "$PLIST_PATH" "$APP_SUPPORT" "$HOME" << 'PYEOF'
import os
import plistlib
import sys
import tempfile
from pathlib import Path

plist_path = Path(sys.argv[1])
app_support = sys.argv[2]
home_dir = sys.argv[3]

payload = {
    "Label": "com.hourhand.orca-watcher",
    "ProgramArguments": [
        "/usr/bin/python3",
        f"{app_support}/orca-watcher.py",
    ],
    "EnvironmentVariables": {
        "PATH": f"{home_dir}/.local/bin:/Applications/Orca.app/Contents/Resources/bin:/usr/local/bin:/usr/bin:/bin",
        "HOURHAND_POLL_SECONDS": "15",
    },
    "RunAtLoad": True,
    "KeepAlive": {
        "SuccessfulExit": False,
    },
    "ThrottleInterval": 30,
    "ProcessType": "Background",
    "LowPriorityIO": True,
    "Umask": 63,  # octal 0077 -> files created as 0600 / dirs as 0700
    "StandardOutPath": f"{app_support}/watcher.stdout.log",
    "StandardErrorPath": f"{app_support}/watcher.stderr.log",
}

tmp_name = None
try:
    with tempfile.NamedTemporaryFile(
        mode="wb",
        dir=str(plist_path.parent),
        prefix=f".{plist_path.name}.",
        suffix=".tmp",
        delete=False,
    ) as f:
        tmp_name = f.name
        os.chmod(tmp_name, 0o600)
        plistlib.dump(payload, f, fmt=plistlib.FMT_XML, sort_keys=False)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp_name, plist_path)
    os.chmod(plist_path, 0o600)
except Exception:
    if tmp_name and os.path.exists(tmp_name):
        os.unlink(tmp_name)
    raise
PYEOF

    plutil -lint "$PLIST_PATH" >/dev/null
    if launchctl bootstrap "gui/$UID_NUM" "$PLIST_PATH" 2>/dev/null; then
        ORCA_WATCHER_INSTALLED=1
    else
        echo "    Warning: LaunchAgent installed at $PLIST_PATH (could not bootstrap in current session; will load on next login)."
        ORCA_WATCHER_INSTALLED=1
    fi
else
    echo "==> Orca not detected; skipping optional Orca auto-tracker LaunchAgent."
fi

echo "==> Done! Installed:"
echo "    App:         $APP_DEST"
echo "    CLI:         $CLI_DEST"
if [ "$ORCA_WATCHER_INSTALLED" = "1" ]; then
    echo "    LaunchAgent: $PLIST_PATH"
else
    echo "    LaunchAgent: skipped (optional — Orca not installed)"
fi

if [ "$WAS_RUNNING" -eq 1 ]; then
    echo "==> Relaunching $APP_DEST..."
    open "$APP_DEST"
fi
