#!/bin/bash
# Build ClaudeVoice.app (menu-bar push-to-talk for Claude Code)
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

APP=ClaudeVoice.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/ClaudeVoice "$APP/Contents/MacOS/ClaudeVoice"
cp Info.plist "$APP/Contents/Info.plist"
# Ad-hoc signatures default to a cdhash requirement, so every rebuild looked like a new app
# to macOS and silently lost its Accessibility grant (dictation stopped typing). Pin the
# designated requirement to the bundle id instead so permissions survive rebuilds.
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" Info.plist)
codesign --force --sign - -r="designated => identifier \"$BUNDLE_ID\"" "$APP"

echo "✓ built $PWD/$APP"
echo "  install:  cp -r $APP /Applications/   (or run in place:  open $APP)"
echo "  first run: grant Microphone + Accessibility when prompted, then relaunch."
