#!/bin/bash
# Remove Jarvis for the current user.
#   uninstall.sh            remove the app, CLI links, workspace copy, saver and LaunchAgents
#   uninstall.sh --purge    also delete models, the voice environment and ~/.jarvis (memory, knowledge, logs)
#
# A developer checkout (install.sh --dev) is never deleted, only unlinked.
set -euo pipefail
PURGE=0; [[ "${1:-}" == --purge ]] && PURGE=1

SUPPORT="$HOME/Library/Application Support/Jarvis"
SHARE="$HOME/.local/share/jarvis"
LOCAL_BIN="$HOME/.local/bin"
ok() { printf '  ✓ %s\n' "$*"; }

echo "Uninstalling Jarvis…"
pkill -f "/Jarvis.app/Contents/MacOS/ClaudeVoice" 2>/dev/null && sleep 1 || true

for label in com.jarvis.preflight com.jarvis.screenpipe; do
  plist="$HOME/Library/LaunchAgents/$label.plist"
  [[ -f "$plist" ]] || continue
  launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
  rm -f "$plist"; ok "removed $label"
done

# CLI links: only ones that point at a Jarvis workspace, the app, or our share dir.
for l in "$LOCAL_BIN"/jarvis-* "$LOCAL_BIN"/screenpipe-jarvis; do
  [[ -L "$l" ]] || continue
  t="$(readlink "$l")"
  case "$t" in */bin/jarvis-*|*/bin/screenpipe-jarvis|"$SHARE"/*) rm -f "$l" ;; esac
done
ok "removed command-line links"
if [[ -L "$SHARE/jarvis_common.py" ]]; then rm -f "$SHARE/jarvis_common.py"; fi
rm -f "$SHARE/jarvis-vision"

rm -rf "$HOME/Library/Screen Savers/JarvisGlow.saver" && ok "removed the screen saver"
rm -rf "$SUPPORT" && ok "removed $SUPPORT"

for app in /Applications/Jarvis.app "$HOME/Applications/Jarvis.app"; do
  [[ -d "$app" ]] || continue
  if rm -rf "$app" 2>/dev/null; then ok "removed $app"
  else echo "  ! couldn't remove $app (try: sudo rm -rf \"$app\")"; fi
done
pkgutil --pkgs 2>/dev/null | grep -qx local.jarvis.pkg && sudo -n pkgutil --forget local.jarvis.pkg >/dev/null 2>&1 || true

if (( PURGE )); then
  rm -rf "$SHARE" "$HOME/Library/Application Support/ClaudeVoice/models" "$HOME/.jarvis"
  defaults delete dev.bernardo.claudevoice 2>/dev/null || true
  ok "purged models, voice environment, settings and ~/.jarvis"
else
  echo "  Kept: ~/.jarvis (memory, knowledge), models and the voice environment. Use --purge to delete them."
fi
echo "Done. Homebrew packages (whisper-cpp, ffmpeg, llama.cpp, uv) were left installed."
