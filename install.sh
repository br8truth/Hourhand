#!/usr/bin/env bash
# Hourhand quick installer for macOS
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/br8truth/Hourhand/main/install.sh | bash
#
# What this script does:
#   1. Verifies macOS, git, and Swift (Xcode Command Line Tools).
#   2. Shallow-clones https://github.com/br8truth/Hourhand.git into a temporary directory.
#   3. Builds Release binaries and installs:
#        - /Applications/Hourhand.app
#        - ~/.local/bin/hourhand-cli
#        - Optional Orca auto-tracker LaunchAgent (only if Orca is installed)
#   4. Cleans up the temporary directory automatically and launches Hourhand.

set -euo pipefail

REPO_URL="https://github.com/br8truth/Hourhand.git"
REPO_BRANCH="${HOURHAND_BRANCH:-main}"
APP_PATH="/Applications/Hourhand.app"
CLI_DIR="$HOME/.local/bin"
CLI_PATH="$CLI_DIR/hourhand-cli"

if [ -t 1 ]; then
    BOLD=$'\033[1m'
    GREEN=$'\033[0;32m'
    YELLOW=$'\033[0;33m'
    RED=$'\033[0;31m'
    CYAN=$'\033[0;36m'
    RESET=$'\033[0m'
else
    BOLD=""
    GREEN=""
    YELLOW=""
    RED=""
    CYAN=""
    RESET=""
fi

info()  { printf "%s==>%s %s\n" "$CYAN$BOLD" "$RESET" "$1"; }
warn()  { printf "%sWarning:%s %s\n" "$YELLOW$BOLD" "$RESET" "$1" >&2; }
error() { printf "%sError:%s %s\n" "$RED$BOLD" "$RESET" "$1" >&2; }

# 1. Verify macOS
if [ "$(uname -s)" != "Darwin" ]; then
    error "Hourhand is a native macOS application and can only be installed on macOS."
    exit 1
fi

# 2. Check macOS version (Hourhand targets macOS 26+ Tahoe)
MACOS_VERSION="$(sw_vers -productVersion 2>/dev/null || echo "0")"
MACOS_MAJOR="${MACOS_VERSION%%.*}"
if [ -n "$MACOS_MAJOR" ] && [ "$MACOS_MAJOR" -lt 26 ] 2>/dev/null; then
    warn "Detected macOS $MACOS_VERSION. Hourhand is built for macOS 26.0+ (Tahoe) with SwiftUI Liquid Glass."
    warn "Building or launching on older macOS releases may fail."
fi

# 3. Verify git and Swift toolchain
MISSING_TOOLS=()
if ! command -v git >/dev/null 2>&1; then
    MISSING_TOOLS+=("git")
fi
if ! command -v swift >/dev/null 2>&1; then
    MISSING_TOOLS+=("swift")
fi

if [ "${#MISSING_TOOLS[@]}" -gt 0 ]; then
    error "Missing required developer tool(s): ${MISSING_TOOLS[*]}"
    echo "" >&2
    echo "Install Apple's Xcode Command Line Tools by running:" >&2
    echo "  xcode-select --install" >&2
    echo "" >&2
    echo "Once installation finishes, re-run this installer." >&2
    exit 1
fi

# 4. Clone into a clean temporary directory that is always removed on exit
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/hourhand-install.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT

info "Installing Hourhand from $REPO_URL ($REPO_BRANCH)..."
git clone --depth 1 --branch "$REPO_BRANCH" "$REPO_URL" "$WORK_DIR/Hourhand"

# 5. Build Release binaries, generate icons, sign, and install
cd "$WORK_DIR/Hourhand"
./Scripts/bundle-app.sh

# 6. Print installation summary
echo ""
printf "%s%sHourhand installed successfully!%s\n" "$GREEN" "$BOLD" "$RESET"
echo "  App: $APP_PATH"
echo "  CLI: $CLI_PATH"

case ":${PATH:-}:" in
    *":$CLI_DIR:"*) ;;
    *)
        echo ""
        warn "$CLI_DIR is not currently in your PATH."
        echo "  Add it to your shell profile (~/.zshrc) to run 'hourhand-cli' from anywhere:"
        echo "    export PATH=\"\$HOME/.local/bin:\$PATH\""
        ;;
esac

# 7. Launch Hourhand.app
if [ "${HOURHAND_NO_OPEN:-0}" != "1" ] && [ -d "$APP_PATH" ]; then
    echo ""
    info "Launching Hourhand..."
    open "$APP_PATH"
fi
