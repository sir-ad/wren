#!/bin/bash
# .pkg postinstall: the payload put Jarvis.app in /Applications as root.
# Finish the per-user setup as the person who is logged in.
set -uo pipefail
APP="$2/Applications/Jarvis.app"; [[ -d "$APP" ]] || APP=/Applications/Jarvis.app
xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true

USER_NAME="$(stat -f %Su /dev/console)"
if [[ -z "$USER_NAME" || "$USER_NAME" == root || "$USER_NAME" == loginwindow ]]; then
  echo "No one is logged in; run $APP/Contents/Resources/install.sh --skip-app after logging in."
  exit 0
fi
USER_UID="$(id -u "$USER_NAME")"
USER_HOME="$(dscl . -read "/Users/$USER_NAME" NFSHomeDirectory | awk '{print $2}')"

LOG="/tmp/jarvis-install-$USER_NAME.log"
launchctl asuser "$USER_UID" sudo -u "$USER_NAME" -H env HOME="$USER_HOME" \
  /bin/bash "$APP/Contents/Resources/install.sh" --skip-app --yes >"$LOG" 2>&1
rc=$?
chown "$USER_NAME" "$LOG" 2>/dev/null || true
echo "Jarvis per-user setup finished with status $rc; log: $LOG"
exit 0   # never fail the package over an optional download
