#!/bin/bash
# Build Jarvis.app — one bundle holding everything:
#   the notch app (claude-voice), every jarvis-* CLI, the shared Python lib,
#   the voice-mode workspace (CLAUDE.md, .claude/settings.json, MCP config),
#   LaunchAgent templates, the Jarvis Glow screen saver and the vision page.
# Then optionally wrap it as a .pkg and a .dmg.
#
#   packaging/build.sh             app only            → dist/Jarvis.app
#   packaging/build.sh --pkg       app + installer pkg → dist/Jarvis-<ver>.pkg
#   packaging/build.sh --dmg       app + disk image    → dist/Jarvis-<ver>.dmg
#   packaging/build.sh --all       all of the above
#
# Nothing here touches the installed system. Install with dist/Jarvis.app/Contents/Resources/install.sh
# (or the .pkg / the "Install Jarvis" command in the .dmg).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
DIST="$ROOT/dist"
VERSION="${JARVIS_VERSION:-$(date +%Y.%m.%d)}"
WANT_PKG=0; WANT_DMG=0
for a in "$@"; do
  case "$a" in
    --pkg) WANT_PKG=1 ;;
    --dmg) WANT_DMG=1 ;;
    --all) WANT_PKG=1; WANT_DMG=1 ;;
    -h|--help) sed -n 2,13p "$0"; exit 0 ;;
    *) echo "unknown option: $a" >&2; exit 2 ;;
  esac
done

APP="$DIST/Jarvis.app"
RES="$APP/Contents/Resources"
step() { printf '\n\033[1m▸ %s\033[0m\n' "$*"; }

# ---------------------------------------------------------------- app binary
step "Building the notch app (swift, release)"
( cd "$ROOT/claude-voice/macapp" && swift build -c release )
BIN="$ROOT/claude-voice/macapp/.build/release/ClaudeVoice"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$RES"
cp "$BIN" "$APP/Contents/MacOS/ClaudeVoice"

# Same bundle id as ClaudeVoice.app, so Microphone / Accessibility / Camera grants carry over.
PL="$APP/Contents/Info.plist"
cp "$ROOT/claude-voice/macapp/Info.plist" "$PL"
pb() { /usr/libexec/PlistBuddy -c "$1" "$PL" >/dev/null; }
pb "Set :CFBundleName Jarvis"
pb "Set :CFBundleDisplayName Jarvis"
pb "Set :CFBundleShortVersionString $VERSION"
pb "Set :CFBundleVersion $VERSION"
pb "Set :NSMicrophoneUsageDescription Jarvis records your voice while you hold the push-to-talk key or after \"Hey Jarvis\", and transcribes it on this Mac."
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$PL")

# ---------------------------------------------------------------- workspace
step "Staging the Jarvis workspace"
WS="$RES/jarvis"
mkdir -p "$WS/.claude"
cp -R "$ROOT/bin" "$ROOT/lib" "$ROOT/launchd" "$ROOT/data" "$WS/"
# The voice runtime lives in runtime/ (the root CLAUDE.md is the coding guide and must not ship).
cp "$ROOT/runtime/CLAUDE.md" "$ROOT/DESIGN.md" "$ROOT/README.md" \
   "$ROOT/runtime/voice-settings.json" "$ROOT/runtime/jarvis-mcp.json" "$WS/"
cp "$ROOT/runtime/.claude/settings.json" "$WS/.claude/settings.json"   # never settings.local.json
find "$WS" \( -name '__pycache__' -o -name '.DS_Store' -o -name '*.pyc' \) -prune -exec rm -rf {} +

# Turn the author's absolute home into a placeholder; install.sh writes the installing user's $HOME back.
AUTHOR_HOME="${JARVIS_AUTHOR_HOME:-$HOME}"
grep -rlI --null -F "$AUTHOR_HOME" "$WS" | while IFS= read -r -d '' f; do
  LC_ALL=C sed -i '' "s#${AUTHOR_HOME}#__JARVIS_HOME__#g" "$f"
done
left=$(grep -rlI -F "$AUTHOR_HOME" "$WS" || true)
[[ -z "$left" ]] || { echo "author paths left in: $left" >&2; exit 1; }
chmod 755 "$WS"/bin/*

# ---------------------------------------------------------------- vision page
step "Adding the vision page"
mkdir -p "$RES/vision"
cp "$ROOT/vision/index.html" "$RES/vision/index.html"

# ---------------------------------------------------------------- screen saver
step "Building the Jarvis Glow screen saver"
"$ROOT/saver/build.sh" --no-install
cp -R "$ROOT/saver/build/JarvisGlow.saver" "$RES/JarvisGlow.saver"

# ---------------------------------------------------------------- installer scripts
cp "$HERE/install.sh" "$HERE/uninstall.sh" "$RES/"
chmod 755 "$RES/install.sh" "$RES/uninstall.sh"
echo "$VERSION" > "$RES/VERSION"

# ---------------------------------------------------------------- sign
step "Signing (ad hoc, requirement pinned to $BUNDLE_ID)"
codesign --force --sign - "$RES/JarvisGlow.saver"
codesign --force --sign - -r="designated => identifier \"$BUNDLE_ID\"" "$APP"
codesign --verify --strict "$APP"
echo "✓ $APP ($(du -sh "$APP" | cut -f1))"

# ---------------------------------------------------------------- pkg
if (( WANT_PKG )); then
  step "Building the installer package"
  WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
  mkdir -p "$WORK/root/Applications" "$WORK/scripts"
  ditto "$APP" "$WORK/root/Applications/Jarvis.app"
  cp "$HERE/pkg-postinstall.sh" "$WORK/scripts/postinstall"; chmod 755 "$WORK/scripts/postinstall"
  # Bundles are relocatable by default: the installer would update any old copy with the same
  # bundle id wherever it lives. Always install to /Applications.
  pkgbuild --analyze --root "$WORK/root" "$WORK/components.plist" >/dev/null
  /usr/bin/python3 -I - "$WORK/components.plist" <<'PY'
import plistlib, sys
path = sys.argv[1]
with open(path, "rb") as f: comps = plistlib.load(f)
def pin(items):
    for c in items:
        c["BundleIsRelocatable"] = False
        pin(c.get("ChildBundles", []))
pin(comps)
with open(path, "wb") as f: plistlib.dump(comps, f)
PY
  pkgbuild --root "$WORK/root" --scripts "$WORK/scripts" --component-plist "$WORK/components.plist" \
           --identifier local.jarvis.pkg --version "$VERSION" \
           --install-location / "$WORK/Jarvis-component.pkg"
  sed "s/__VERSION__/$VERSION/g" "$HERE/distribution.xml" > "$WORK/distribution.xml"
  mkdir -p "$WORK/resources"; cp "$HERE/pkg-welcome.html" "$WORK/resources/welcome.html"
  productbuild --distribution "$WORK/distribution.xml" --resources "$WORK/resources" \
               --package-path "$WORK" "$DIST/Jarvis-$VERSION.pkg"
  echo "✓ $DIST/Jarvis-$VERSION.pkg"
fi

# ---------------------------------------------------------------- dmg
if (( WANT_DMG )); then
  step "Building the disk image"
  STAGE="$(mktemp -d)"
  ditto "$APP" "$STAGE/Jarvis.app"
  ln -s /Applications "$STAGE/Applications"
  cp "$HERE/Install Jarvis.command" "$STAGE/Install Jarvis.command"; chmod 755 "$STAGE/Install Jarvis.command"
  cp "$HERE/INSTALL.md" "$STAGE/READ ME.md"
  rm -f "$DIST/Jarvis-$VERSION.dmg"
  hdiutil create -volname "Jarvis $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov \
                 "$DIST/Jarvis-$VERSION.dmg" >/dev/null
  rm -rf "$STAGE"
  echo "✓ $DIST/Jarvis-$VERSION.dmg"
fi
