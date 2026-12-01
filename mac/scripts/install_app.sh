#!/bin/bash
# Author: Zeno Ren
# Builds and installs Typcho; previous bundles are retained for rollback.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$ROOT_DIR/dist/Typcho Install.app"
TARGET_APP="/Applications/Typcho.app"
LEGACY_APP="/Applications/Typefree Azure.app"

bash "$ROOT_DIR/build.sh"
codesign --verify --deep --strict "$APP_DIR"
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP_DIR/Contents/Info.plist")
# Do not replace a differently identified application at either path.
for candidate in "$TARGET_APP" "$LEGACY_APP"; do
    if [ -d "$candidate" ]; then
        existing_id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$candidate/Contents/Info.plist")
        if [ "$existing_id" != "$BUNDLE_ID" ]; then
            echo "Refusing to replace a different application: $candidate" >&2
            exit 1
        fi
    fi
done
# Avoid interrupting an active recording or replacing a running executable.
if pgrep -f '/(Typcho|Typefree Azure)\.app/Contents/MacOS/(Typcho|Typefree)$' >/dev/null; then
    echo 'Quit Typcho / Typefree Azure, then rerun this installer.' >&2
    exit 1
fi
BACKUP_DIR=$(mktemp -d "$ROOT_DIR/dist/typcho-install-$(date +%Y%m%d-%H%M%S)-XXXXXX")
# Stage and verify before moving the prior install. Configuration/history stay untouched.
STAGED_APP="/Applications/.Typcho-staged-$$.app"
trap 'if [ -d "$STAGED_APP" ]; then rm -rf "$STAGED_APP"; fi' EXIT
ditto "$APP_DIR" "$STAGED_APP"
codesign --verify --deep --strict "$STAGED_APP"
for candidate in "$TARGET_APP" "$LEGACY_APP"; do
    if [ -d "$candidate" ]; then
        mv "$candidate" "$BACKUP_DIR/$(basename "$candidate")"
    fi
done
mv "$STAGED_APP" "$TARGET_APP"
echo "Installed: $TARGET_APP"
echo "Previous bundles: $BACKUP_DIR"
