#!/bin/bash
# claude-voice setup: venv + audio deps + local whisper model. Run once, then use ./talk
set -euo pipefail
cd "$(dirname "$0")"

python3 -m venv .venv
./.venv/bin/pip install --quiet --upgrade pip
./.venv/bin/pip install --quiet sounddevice soundfile numpy
echo "✓ python deps installed"

# Free local STT: whisper.cpp + base.en model (~142MB). Optional but recommended —
# without it, STT falls back to the OpenAI API (needs OPENAI_API_KEY).
if command -v whisper-cli >/dev/null 2>&1 || command -v whisper-cpp >/dev/null 2>&1; then
  echo "✓ whisper.cpp present"
else
  echo "→ whisper.cpp not found — install with:  brew install whisper-cpp"
fi
MODEL=models/ggml-base.en.bin
if [ ! -f "$MODEL" ]; then
  mkdir -p models
  echo "→ downloading whisper base.en model (~142MB)…"
  curl -fsSL -o "$MODEL" \
    "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin"
  echo "✓ model downloaded"
else
  echo "✓ whisper model present"
fi

echo "✓ done. Start with:  ./talk"
