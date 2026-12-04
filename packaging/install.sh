#!/bin/bash
# Install Wren for the current user. Ships inside Wren.app/Contents/Resources/.
#
#   install.sh                 full install: app, workspace, CLIs, deps, models, saver, LaunchAgents
#   install.sh --dev PATH      point the CLIs and the app at a source checkout (e.g. ~/Projects/wren)
#                              instead of copying the bundled workspace
#   --app-dir DIR              where Wren.app goes (default /Applications, else ~/Applications)
#   --skip-app                 the app is already in place (used by the .pkg)
#   --no-deps                  don't touch Homebrew or the Python voice environment
#   --no-models                don't download speech / voice models
#   --no-launchd               don't install the LaunchAgents
#   --no-saver                 don't install the Wren Glow screen saver
#   --no-open                  don't launch Wren at the end
#   --yes                      don't ask questions
#
# Safe to run again: every step checks what's there first. Your data in ~/.wren is never touched.
set -euo pipefail
# uv trusts the macOS keychain, so installs work behind TLS-inspecting company proxies too.
export UV_NATIVE_TLS="${UV_NATIVE_TLS:-1}"

SELF="$(cd "$(dirname "$0")" && pwd)"
SRC_APP="$(cd "$SELF/../.." && pwd)"            # …/Wren.app
[[ -d "$SRC_APP/Contents/MacOS" ]] || { echo "Run this from inside Wren.app/Contents/Resources." >&2; exit 1; }

APP_DIR=""; SKIP_APP=0; DEV=""; DEPS=1; MODELS=1; LAUNCHD=1; SAVER=1; OPEN=1; YES=0
while (( $# )); do
  case "$1" in
    --app-dir) APP_DIR="$2"; shift ;;
    --skip-app) SKIP_APP=1 ;;
    --dev) DEV="$(cd "$2" && pwd)"; shift ;;
    --no-deps) DEPS=0 ;;
    --no-models) MODELS=0 ;;
    --no-launchd) LAUNCHD=0 ;;
    --no-saver) SAVER=0 ;;
    --no-open) OPEN=0 ;;
    --yes|-y) YES=1 ;;
    -h|--help) sed -n 2,17p "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done
[[ -t 0 ]] || YES=1

BOLD=$'\033[1m'; DIM=$'\033[2m'; YEL=$'\033[33m'; GRN=$'\033[32m'; OFF=$'\033[0m'
step() { printf '\n%s▸ %s%s\n' "$BOLD" "$*" "$OFF"; }
ok()   { printf '  %s✓%s %s\n' "$GRN" "$OFF" "$*"; }
warn() { printf '  %s!%s %s\n' "$YEL" "$OFF" "$*"; WARNINGS+=("$*"); }
info() { printf '  %s%s%s\n' "$DIM" "$*" "$OFF"; }
ask()  { (( YES )) && return 0; read -r -p "  $1 [Y/n] " a; [[ -z "$a" || "$a" =~ ^[Yy] ]]; }
WARNINGS=()

[[ "$(uname -s)" == Darwin ]] || { echo "Wren needs macOS." >&2; exit 1; }
MACOS_MAJOR=$(sw_vers -productVersion | cut -d. -f1)
(( MACOS_MAJOR >= 13 )) || { echo "Wren needs macOS 13 or later." >&2; exit 1; }
[[ "$(uname -m)" == arm64 ]] || warn "Built for Apple Silicon; lid taps and on-device models need an M-series Mac."
[[ $EUID -ne 0 ]] || { echo "Run as your normal user, not root (the .pkg handles that for you)." >&2; exit 1; }

BREW="$(command -v brew || true)"
[[ -n "$BREW" ]] || for b in /opt/homebrew/bin/brew /usr/local/bin/brew; do [[ -x "$b" ]] && BREW="$b"; done
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"

LOCAL_BIN="$HOME/.local/bin"
SHARE="$HOME/.local/share/wren"
SUPPORT="$HOME/Library/Application Support/Wren"
MODELS_DIR="$HOME/Library/Application Support/Wren/models"
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$SRC_APP/Contents/Info.plist")
VERSION=$(cat "$SELF/VERSION" 2>/dev/null || echo dev)

echo "${BOLD}Wren $VERSION${OFF} — installing for $(id -un)"

# ------------------------------------------------------------------ 1. the app
step "App"
if (( SKIP_APP )); then
  APP="$SRC_APP"; ok "using $APP"
else
  if [[ -z "$APP_DIR" ]]; then
    if [[ -w /Applications ]]; then APP_DIR=/Applications; else APP_DIR="$HOME/Applications"; fi
  fi
  mkdir -p "$APP_DIR"
  APP="$APP_DIR/Wren.app"
  if [[ "$SRC_APP" == "$APP" ]]; then
    ok "already in $APP_DIR"
  else
    pkill -f "$APP/Contents/MacOS/Wren" 2>/dev/null && { info "quit the running Wren"; sleep 1; } || true
    rm -rf "$APP"
    ditto "$SRC_APP" "$APP"
    xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true
    ok "installed $APP"
  fi
fi
RES="$APP/Contents/Resources"

# The old standalone build shares Wren's bundle id; two copies confuse macOS permissions.
# Coming from the earlier Jarvis / ClaudeVoice builds: offer to retire them and carry your data over.
LEGACY_APPS=(/Applications/Jarvis.app "$HOME/Applications/Jarvis.app" /Applications/ClaudeVoice.app "$HOME/Applications/ClaudeVoice.app")
for old in "${LEGACY_APPS[@]}"; do
  [[ -d "$old" ]] || continue
  if [[ -t 0 ]] && (( ! YES )) && ask "Move the old $old to the Trash (Wren replaces it)?"; then
    pkill -f "$old/Contents/MacOS/" 2>/dev/null || true
    osascript -e "tell application \"Finder\" to delete POSIX file \"$old\"" >/dev/null 2>&1 \
      && ok "moved $old to the Trash" || warn "couldn't move $old; remove it yourself"
  else
    warn "$old is still installed; quit it before using Wren so they don't both answer"
  fi
done
if [[ -d "$HOME/.jarvis" && ! -e "$HOME/.wren" ]] && ask "Copy your memory, vocabulary and settings from the old ~/.jarvis to ~/.wren?"; then
  ditto "$HOME/.jarvis" "$HOME/.wren" && chmod 700 "$HOME/.wren" && ok "copied ~/.jarvis to ~/.wren (the old folder is untouched)"
  defaults export dev.bernardo.claudevoice - 2>/dev/null | defaults import "$BUNDLE_ID" - 2>/dev/null \
    && ok "carried your app settings over" || true
fi

# ------------------------------------------------------------------ 2. workspace
step "Workspace"
if [[ -n "$DEV" ]]; then
  [[ -f "$DEV/runtime/CLAUDE.md" && -d "$DEV/bin" ]] || { echo "$DEV doesn't look like a Wren checkout." >&2; exit 1; }
  # Voice Claude runs from a folder OUTSIDE the checkout: Claude Code also loads every parent CLAUDE.md,
  # so the workspace stays separate. Symlinks keep edits to runtime/ live.
  WS="$HOME/.wren/workspace"
  mkdir -p "$WS/.claude"
  for f in CLAUDE.md voice-settings.json .claude/settings.json; do
    ln -sfn "$DEV/runtime/$f" "$WS/$f"
  done
  # The MCP config names absolute paths, so it's a filled-in copy rather than a link.
  rm -f "$WS/wren-mcp.json"
  sed "s#__WREN_HOME__#${HOME}#g" "$DEV/runtime/wren-mcp.json" > "$WS/wren-mcp.json"
  ln -sfn "$DEV/bin" "$WS/bin"
  ln -sfn "$DEV/lib" "$WS/lib"
  ln -sfn "$DEV/launchd" "$WS/launchd"
  ok "workspace $WS links to the checkout at $DEV (developer mode)"
  ok "run 'claude' once in $WS and accept the trust dialog, or its permissions are ignored"
else
  WS="$SUPPORT/workspace"
  mkdir -p "$WS"
  # Keep the user's own local overrides across upgrades.
  rsync -a --delete --exclude '.claude/settings.local.json' "$RES/wren/" "$WS/"
  { grep -rlI --null -F "__WREN_HOME__" "$WS" || true; } | while IFS= read -r -d '' f; do
    LC_ALL=C sed -i '' "s#__WREN_HOME__#${HOME}#g" "$f"
  done
  chmod 755 "$WS"/bin/*
  ok "copied to $WS"
fi

# ------------------------------------------------------------------ 3. CLIs and shared lib
step "Command-line tools"
link() {  # link TARGET LINKNAME — back up a real file that's in the way
  local target="$1" name="$2"
  if [[ -e "$name" && ! -L "$name" ]]; then mv "$name" "$name.pre-wren.bak"; info "backed up $name"; fi
  ln -sfn "$target" "$name"
}
mkdir -p "$LOCAL_BIN" "$SHARE"
n=0
for f in "$WS"/bin/*; do link "$f" "$LOCAL_BIN/$(basename "$f")"; n=$((n+1)); done
link "$WS/lib/wren_common.py" "$SHARE/wren_common.py"
ok "$n tools linked into $LOCAL_BIN"
case ":$PATH:" in *":$LOCAL_BIN:"*) ;; *) warn "add $LOCAL_BIN to your PATH (e.g. in ~/.zshrc)";; esac
mkdir -p "$HOME/.wren"/{memory,knowledge,state,preflight,models}
chmod 700 "$HOME/.wren"
ok "~/.wren ready (private, 700)"

# ------------------------------------------------------------------ 4. dependencies
if (( DEPS )); then
  step "Dependencies"
  if [[ -z "$BREW" ]]; then
    warn "Homebrew isn't installed: get it from https://brew.sh, then run this again (or pass --no-deps)"
  else
    need=()
    for pair in whisper-cli:whisper-cpp whisper-server:whisper-cpp ffmpeg:ffmpeg llama-server:llama.cpp uv:uv; do
      command -v "${pair%%:*}" >/dev/null || need+=("${pair#*:}")
    done
    if (( ${#need[@]} )); then
      need=($(printf '%s\n' "${need[@]}" | sort -u))
      info "brew install ${need[*]}"
      "$BREW" install "${need[@]}" && ok "installed ${need[*]}" || warn "brew install ${need[*]} failed"
    else
      ok "whisper.cpp, ffmpeg, llama.cpp and uv present"
    fi
  fi

  VENV="$SHARE/tts-venv"
  if [[ -x "$VENV/bin/python" ]] && "$VENV/bin/python" -I -c "import kokoro_onnx, openwakeword, sounddevice" 2>/dev/null; then
    ok "voice environment present ($VENV)"
  elif command -v uv >/dev/null; then
    info "creating the voice environment (Python 3.12: kokoro-onnx, openWakeWord, sounddevice)"
    uv venv --quiet --allow-existing --python 3.12 "$VENV"   # a half-built env from a failed run is reused
    uv pip install --quiet --python "$VENV/bin/python" \
      "kokoro-onnx==0.6.1" "openwakeword==0.6.0" "livekit-wakeword==2.1.0" "sounddevice>=0.5" "numpy" \
      && ok "voice environment ready" || warn "voice environment install failed (spoken replies fall back to system voices)"
  else
    warn "uv missing, so the Kokoro voice and \"Hey Jarvis\" can't be set up"
  fi
  # LiveKit WakeWord: the main "Hey Jarvis" detector (openWakeWord stays as the fallback). Older environments get it here.
  if [[ -x "$VENV/bin/python" ]] && ! "$VENV/bin/python" -I -c "import livekit.wakeword" 2>/dev/null && command -v uv >/dev/null; then
    uv pip install --quiet --python "$VENV/bin/python" "livekit-wakeword==2.1.0" \
      && ok "LiveKit WakeWord installed" || warn "LiveKit WakeWord install failed (openWakeWord will be used)"
  fi
  WAKE_DIR="$(ls -d "$VENV"/lib/python3*/site-packages/openwakeword/resources/models 2>/dev/null | head -1 || true)"   # none yet on a fresh install
  if [[ -n "$WAKE_DIR" && -s "$WAKE_DIR/hey_jarvis_v0.1.onnx" && -s "$WAKE_DIR/embedding_model.onnx" ]]; then
    ok "\"Hey Jarvis\" wake model present"
  elif [[ -x "$VENV/bin/python" ]]; then
    "$VENV/bin/python" -I -c 'from openwakeword.utils import download_models; download_models(model_names=["hey_jarvis"])' \
      >/dev/null 2>&1 && ok "\"Hey Jarvis\" wake model ready" || warn "couldn't fetch the wake-word model"
  fi

  command -v claude >/dev/null && ok "Claude Code CLI: $(command -v claude)" \
    || warn "Claude Code CLI not found: install it (https://claude.com/claude-code) and sign in; Wren answers through it"
  command -v peekaboo >/dev/null && ok "Peekaboo present" || warn "optional: Peekaboo (lets Wren see and operate the screen)"
  [[ -d /Applications/meetily.app ]] && ok "Meetily present" || warn "optional: Meetily (meeting transcripts)"
fi

# ------------------------------------------------------------------ 5. models
fetch() {  # fetch URL DEST
  local url="$1" dest="$2"
  [[ -s "$dest" ]] && { ok "$(basename "$dest") present"; return; }
  mkdir -p "$(dirname "$dest")"
  info "downloading $(basename "$dest")"
  if curl -fL --retry 3 -C - --progress-bar -o "$dest.part" "$url"; then mv "$dest.part" "$dest"; ok "$(basename "$dest")"
  else warn "download failed: $url"; fi
}
if (( MODELS )); then
  step "Models (on-device speech and voice)"
  HF=https://huggingface.co/ggerganov/whisper.cpp/resolve/main
  fetch "$HF/ggml-base.en.bin"               "$MODELS_DIR/ggml-base.en.bin"                # 142 MB, fallback
  fetch "$HF/ggml-large-v3-turbo-q5_0.bin"   "$MODELS_DIR/ggml-large-v3-turbo-q5_0.bin"    # 547 MB, dictation
  KO=https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0
  fetch "$KO/kokoro-v1.0.int8.onnx"          "$SHARE/kokoro/kokoro-v1.0.int8.onnx"         # 92 MB, voice
  fetch "$KO/voices-v1.0.bin"                "$SHARE/kokoro/voices-v1.0.bin"
  fetch "https://huggingface.co/pipecat-ai/smart-turn-v3/resolve/main/smart-turn-v3.2-cpu.onnx" \
        "$SHARE/models/smart-turn-v3.2-cpu.onnx"                                          # 9 MB, end of turn
  fetch "https://huggingface.co/Wespeaker/wespeaker-voxceleb-resnet34-LM/resolve/main/voxceleb_resnet34_LM.onnx" \
        "$SHARE/models/wespeaker-resnet34-LM.onnx"                                        # 27 MB, voiceprint
  fetch "https://github.com/livekit/livekit-wakeword/releases/download/v2.1.0/hey_jarvis.onnx" \
        "$SHARE/models/hey_jarvis.onnx"                                                   # 7 MB, "Hey Jarvis"
  info "on-device brain (optional): drop a Qwen GGUF in ~/.wren/models, or let Meetily download its summary model"
  if command -v npm >/dev/null; then
    info "Jev Browser (fast web for wren-web)"
    mkdir -p "$SHARE/jev-browser" && ( cd "$SHARE/jev-browser" && { [[ -f package.json ]] || npm init -y >/dev/null; } \
      && PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1 npm install --no-audit --no-fund @jkudish/jev-browser@0.8.13 >/dev/null ) \
      && ok "jev-browser" || warn "jev-browser didn't install; wren-web will be unavailable"
  else
    warn "npm not found: skipping Jev Browser (wren-web). brew install node, then re-run."
  fi
fi

# ------------------------------------------------------------------ 6. screen saver
if (( SAVER )); then
  step "Wren Glow screen saver"
  DEST="$HOME/Library/Screen Savers/WrenGlow.saver"
  SNAP="$DEST/Contents/Resources/snapshot.json"; TMP_SNAP=""
  [[ -f "$SNAP" ]] && { TMP_SNAP="$(mktemp)"; cp "$SNAP" "$TMP_SNAP"; }
  mkdir -p "$HOME/Library/Screen Savers"
  rm -rf "$DEST"; ditto "$RES/WrenGlow.saver" "$DEST"
  [[ -n "$TMP_SNAP" ]] && { mv "$TMP_SNAP" "$SNAP"; }
  ok "installed (choose it in System Settings → Screen Saver)"
fi

# ------------------------------------------------------------------ 7. background jobs
if (( LAUNCHD )); then
  step "Background jobs (LaunchAgents)"
  LA="$HOME/Library/LaunchAgents"; mkdir -p "$LA"
  for plist in "$WS"/launchd/*.plist; do
    label="$(basename "$plist" .plist)"
    if [[ "$label" == io.github.sir-ad.wren.screenpipe && ! -d "$HOME/Applications/WrenScreenpipe.app" ]]; then
      info "skipping $label (screenpipe isn't installed)"; continue
    fi
    sed "s#__WREN_HOME__#${HOME}#g" "$plist" > "$LA/$label.plist"
    plutil -lint -s "$LA/$label.plist" || { warn "$label.plist is invalid"; continue; }
    # bootout returns before the job is gone; bootstrapping too soon fails with "5: Input/output error".
    launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do launchctl print "gui/$(id -u)/$label" >/dev/null 2>&1 || break; sleep 0.5; done
    loaded=0
    for _ in 1 2 3 4 5; do
      launchctl bootstrap "gui/$(id -u)" "$LA/$label.plist" 2>/dev/null && { loaded=1; break; }; sleep 1
    done
    (( loaded )) && ok "$label loaded" || warn "couldn't load $label: launchctl bootstrap gui/$(id -u) $LA/$label.plist"
  done
  mkdir -p "$HOME/.wren/preflight"
fi

# ------------------------------------------------------------------ 8. point the app at the workspace
step "Settings"
cur="$(defaults read "$BUNDLE_ID" projectDir 2>/dev/null || true)"
if [[ -n "$DEV" || -z "$cur" || ! -d "$cur" || "$cur" == "$HOME" ]]; then
  defaults write "$BUNDLE_ID" projectDir -string "$WS"; ok "Wren works from $WS"
else
  ok "keeping your project folder $cur (change it from the menu)"
fi
[[ -f "$MODELS_DIR/ggml-base.en.bin" ]] && ! defaults read "$BUNDLE_ID" whisperModel >/dev/null 2>&1 \
  && defaults write "$BUNDLE_ID" whisperModel -string "$MODELS_DIR/ggml-base.en.bin" || true

# ------------------------------------------------------------------ done
(( OPEN )) && { open "$APP" && ok "Wren launched"; } || true

cat <<EOF

${BOLD}Wren is installed.${OFF} First run, once:
  1. Allow ${BOLD}Microphone${OFF} and ${BOLD}Accessibility${OFF} when asked
     (System Settings → Privacy & Security → Accessibility → add $APP).
  2. System Settings → Keyboard → "Press 🌐 key to" → ${BOLD}Do Nothing${OFF} (fn dictation).
  3. Hold ${BOLD}Right ⌥${OFF} and ask something, or say "Hey Jarvis".
  Uninstall: $RES/uninstall.sh
EOF
if (( ${#WARNINGS[@]} )); then
  printf '\n%sNeeds attention:%s\n' "$YEL" "$OFF"; printf '  • %s\n' "${WARNINGS[@]}"
fi
