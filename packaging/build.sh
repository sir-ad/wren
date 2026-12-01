#!/bin/bash
# Build Wren.app — one bundle holding everything:
#   the notch app (app), every wren-* CLI, the shared Python lib,
#   the voice-mode workspace (CLAUDE.md, .claude/settings.json, MCP config),
#   LaunchAgent templates and the Wren Glow screen saver.
# Then optionally wrap it as a .pkg and a .dmg.
#
#   packaging/build.sh             app only            → dist/Wren.app
#   packaging/build.sh --pkg       app + installer pkg → dist/Wren-<ver>.pkg
#   packaging/build.sh --dmg       app + disk image    → dist/Wren-<ver>.dmg
#   packaging/build.sh --all       all of the above
#
# Nothing here touches the installed system. Install with dist/Wren.app/Contents/Resources/install.sh
# (or the .pkg / the "Install Wren" command in the .dmg).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
DIST="$ROOT/dist"
VERSION="${WREN_VERSION:-$(date +%Y.%m.%d)}"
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

APP="$DIST/Wren.app"
RES="$APP/Contents/Resources"
step() { printf '\n\033[1m▸ %s\033[0m\n' "$*"; }

# ---------------------------------------------------------------- app binary
step "Building the notch app (swift, release)"
( cd "$ROOT/app/macapp" && swift build -c release )
BIN="$ROOT/app/macapp/.build/release/Wren"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$RES"
cp "$BIN" "$APP/Contents/MacOS/Wren"

# Same bundle id as Wren.app, so Microphone / Accessibility / Camera grants carry over.
PL="$APP/Contents/Info.plist"
cp "$ROOT/app/macapp/Info.plist" "$PL"
mkdir -p "$RES" && cp "$ROOT/app/macapp/AppIcon.icns" "$RES/AppIcon.icns"   # drawn by scripts/brand/render.swift
pb() { /usr/libexec/PlistBuddy -c "$1" "$PL" >/dev/null; }
pb "Set :CFBundleName Wren"
pb "Set :CFBundleDisplayName Wren"
pb "Set :CFBundleShortVersionString $VERSION"
pb "Set :CFBundleVersion $VERSION"
pb "Set :NSMicrophoneUsageDescription Wren records your voice while you hold the push-to-talk key or after \"Hey Jarvis\", and transcribes it on this Mac."
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$PL")

# ---------------------------------------------------------------- workspace
step "Staging the Wren workspace"
WS="$RES/wren"
mkdir -p "$WS/.claude"
cp -R "$ROOT/bin" "$ROOT/lib" "$ROOT/launchd" "$ROOT/data" "$WS/"
# The voice runtime lives in runtime/ (the root CLAUDE.md is the coding guide and must not ship).
cp "$ROOT/runtime/CLAUDE.md" "$ROOT/DESIGN.md" \
   "$ROOT/runtime/voice-settings.json" "$ROOT/runtime/wren-mcp.json" "$WS/"
cp "$ROOT/docs/GUIDE.md" "$WS/README.md"   # the feature guide, for the voice agent
cp "$ROOT/runtime/.claude/settings.json" "$WS/.claude/settings.json"   # never settings.local.json
find "$WS" \( -name '__pycache__' -o -name '.DS_Store' -o -name '*.pyc' \) -prune -exec rm -rf {} +

# Turn the author's absolute home into a placeholder; install.sh writes the installing user's $HOME back.
AUTHOR_HOME="${WREN_AUTHOR_HOME:-$HOME}"
{ grep -rlI --null -F "$AUTHOR_HOME" "$WS" || true; } | while IFS= read -r -d '' f; do   # no match is fine
  LC_ALL=C sed -i '' "s#${AUTHOR_HOME}#__WREN_HOME__#g" "$f"
done
left=$(grep -rlI -F "$AUTHOR_HOME" "$WS" || true)
[[ -z "$left" ]] || { echo "author paths left in: $left" >&2; exit 1; }
chmod 755 "$WS"/bin/*

# ---------------------------------------------------------------- screen saver
step "Building the Wren Glow screen saver"
"$ROOT/saver/build.sh" --no-install
cp -R "$ROOT/saver/build/WrenGlow.saver" "$RES/WrenGlow.saver"

# ---------------------------------------------------------------- installer scripts
cp "$HERE/install.sh" "$HERE/uninstall.sh" "$RES/"
chmod 755 "$RES/install.sh" "$RES/uninstall.sh"
echo "$VERSION" > "$RES/VERSION"

# ---------------------------------------------------------------- sign
step "Signing (ad hoc, requirement pinned to $BUNDLE_ID)"
codesign --force --sign - "$RES/WrenGlow.saver"
codesign --force --sign - -r="designated => identifier \"$BUNDLE_ID\"" "$APP"
codesign --verify --strict "$APP"
echo "✓ $APP ($(du -sh "$APP" | cut -f1))"

# ---------------------------------------------------------------- pkg
if (( WANT_PKG )); then
  step "Building the installer package"
  WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
  mkdir -p "$WORK/root/Applications" "$WORK/scripts"
  ditto "$APP" "$WORK/root/Applications/Wren.app"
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
           --identifier io.github.sir-ad.wren.pkg --version "$VERSION" \
           --install-location / "$WORK/Wren-component.pkg"
  sed "s/__VERSION__/$VERSION/g" "$HERE/distribution.xml" > "$WORK/distribution.xml"
  mkdir -p "$WORK/resources"; cp "$HERE/pkg-welcome.html" "$WORK/resources/welcome.html"
  productbuild --distribution "$WORK/distribution.xml" --resources "$WORK/resources" \
               --package-path "$WORK" "$DIST/Wren-$VERSION.pkg"
  echo "✓ $DIST/Wren-$VERSION.pkg"
fi

# ---------------------------------------------------------------- dmg
if (( WANT_DMG )); then
  step "Building the disk image"
  STAGE="$(mktemp -d)"
  ditto "$APP" "$STAGE/Wren.app"
  ln -s /Applications "$STAGE/Applications"
  cp "$HERE/Install Wren.command" "$STAGE/Install Wren.command"; chmod 755 "$STAGE/Install Wren.command"
  cp "$HERE/INSTALL.md" "$STAGE/READ ME.md"
  rm -f "$DIST/Wren-$VERSION.dmg"
  hdiutil create -volname "Wren $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov \
                 "$DIST/Wren-$VERSION.dmg" >/dev/null
  rm -rf "$STAGE"
  echo "✓ $DIST/Wren-$VERSION.dmg"
fi
