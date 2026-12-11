#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

CONFIGURATION="${1:-release}"
DEST="${2:-$ROOT/dist/AskDroid.app}"

echo "Building AskDroid ($CONFIGURATION)…"
swift build -c "$CONFIGURATION" --product AskDroid

BIN="$(swift build -c "$CONFIGURATION" --show-bin-path)/AskDroid"
APP="$DEST"
CONTENTS="$APP/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"

# Refuse catastrophic destinations: rm -rf must only ever target an .app bundle.
if [[ -z "$APP" || "$APP" == "/" || "$APP" == "$HOME" || "$APP" != *.app ]]; then
  echo "Refusing to remove unexpected path: '$APP'" >&2
  exit 1
fi
rm -rf "$APP"
mkdir -p "$MACOS" "$RESOURCES"

cp "$BIN" "$MACOS/AskDroid"
chmod +x "$MACOS/AskDroid"
cp "$ROOT/packaging/Info.plist" "$CONTENTS/Info.plist"

# Stamp version from git tags + commit count; fall back to the plist
# literals in packaging/Info.plist when git/tags are unavailable
# (source tarball, shallow checkout). Env overrides win.
# `|| true` matters under pipefail: without it a missing tag or non-git
# folder aborts the script inside the command substitution, before the
# fallbacks below run.
SHORT_VERSION="${ASKDROID_VERSION:-$(git -C "$ROOT" describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)}"
BUILD_NUMBER="${ASKDROID_BUILD:-$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || true)}"
case "$SHORT_VERSION" in ''|*[!0-9.]*) SHORT_VERSION="0.2.0" ;; esac
case "$BUILD_NUMBER" in ''|*[!0-9]*) BUILD_NUMBER="2" ;; esac
/usr/bin/plutil -replace CFBundleShortVersionString -string "$SHORT_VERSION" "$CONTENTS/Info.plist"
/usr/bin/plutil -replace CFBundleVersion            -string "$BUILD_NUMBER" "$CONTENTS/Info.plist"

if [[ -f "$ROOT/packaging/AppIcon.icns" ]]; then
  cp "$ROOT/packaging/AppIcon.icns" "$RESOURCES/AppIcon.icns"
fi

cp "$ROOT/packaging/PrivacyInfo.xcprivacy" "$RESOURCES/PrivacyInfo.xcprivacy"

/usr/bin/codesign --force --deep --sign - "$APP" >/dev/null
/usr/bin/codesign --verify --deep --strict "$APP"

echo "Built $APP"
echo "Launch with: open \"$APP\""
echo "Optional: cp -R \"$APP\" /Applications/"
