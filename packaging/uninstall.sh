#!/bin/bash
# Remove Wren for the current user.
#   uninstall.sh            remove the app, CLI links, workspace copy, saver and LaunchAgents
#   uninstall.sh --purge    also delete models, the voice environment and ~/.wren (memory, knowledge, logs)
#
# A developer checkout (install.sh --dev) is never deleted, only unlinked.
set -euo pipefail
PURGE=0; [[ "${1:-}" == --purge ]] && PURGE=1

SUPPORT="$HOME/Library/Application Support/Wren"
SHARE="$HOME/.local/share/wren"
LOCAL_BIN="$HOME/.local/bin"
ok() { printf '  ✓ %s\n' "$*"; }

echo "Uninstalling Wren…"
pkill -f "/Wren.app/Contents/MacOS/Wren" 2>/dev/null && sleep 1 || true

for label in io.github.sir-ad.wren.preflight io.github.sir-ad.wren.screenpipe; do
  plist="$HOME/Library/LaunchAgents/$label.plist"
  [[ -f "$plist" ]] || continue
  launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
  rm -f "$plist"; ok "removed $label"
done

# CLI links: only ones that point at a Wren workspace, the app, or our share dir.
for l in "$LOCAL_BIN"/wren-* "$LOCAL_BIN"/screenpipe-wren; do
  [[ -L "$l" ]] || continue
  t="$(readlink "$l")"
  case "$t" in */bin/wren-*|*/bin/screenpipe-wren|"$SHARE"/*) rm -f "$l" ;; esac
done
ok "removed command-line links"
if [[ -L "$SHARE/wren_common.py" ]]; then rm -f "$SHARE/wren_common.py"; fi
rm -f "$SHARE/wren-vision"

rm -rf "$HOME/Library/Screen Savers/WrenGlow.saver" && ok "removed the screen saver"
rm -rf "$SUPPORT" && ok "removed $SUPPORT"

for app in /Applications/Wren.app "$HOME/Applications/Wren.app"; do
  [[ -d "$app" ]] || continue
  if rm -rf "$app" 2>/dev/null; then ok "removed $app"
  else echo "  ! couldn't remove $app (try: sudo rm -rf \"$app\")"; fi
done
pkgutil --pkgs 2>/dev/null | grep -qx io.github.sir-ad.wren.pkg && sudo -n pkgutil --forget io.github.sir-ad.wren.pkg >/dev/null 2>&1 || true

if (( PURGE )); then
  rm -rf "$SHARE" "$HOME/Library/Application Support/Wren/models" "$HOME/.wren"
  defaults delete io.github.sir-ad.wren 2>/dev/null || true
  ok "purged models, voice environment, settings and ~/.wren"
else
  echo "  Kept: ~/.wren (memory, knowledge), models and the voice environment. Use --purge to delete them."
fi
echo "Done. Homebrew packages (whisper-cpp, ffmpeg, llama.cpp, uv) were left installed."
