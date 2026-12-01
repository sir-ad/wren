# Third-party software and models

Wren's own code is under the [MIT License](LICENSE). It builds on other people's work.

## Code in this repository

| Project | Where | License |
|---|---|---|
| [claude-voice](https://github.com/bernabranco/claude-voice) by Bernardo Branco | `app/` began as a fork of it | MIT ([app/LICENSE](app/LICENSE)) |

## Fetched when you build or install (not stored in this repository)

The installer downloads these from their publishers. Each one keeps its own license, and some models carry terms that
differ from Wren's. **Check the upstream license before you redistribute a build that bundles them.**

| Component | Used for | License (check upstream) |
|---|---|---|
| [FluidAudio](https://github.com/FluidInference/FluidAudio) (Swift package) | On-device speech recognition | Apache-2.0 |
| [Parakeet TDT v3](https://huggingface.co/FluidInference) | Speech recognition model | CC-BY-4.0 |
| [whisper.cpp](https://github.com/ggerganov/whisper.cpp) and its models | Speech to text | MIT |
| [Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) via [kokoro-onnx](https://github.com/thewh1teagle/kokoro-onnx) | Spoken replies | Apache-2.0 / MIT |
| [openWakeWord](https://github.com/dscripka/openWakeWord) | Wake word | Code: Apache-2.0. **Pretrained models (including "hey jarvis"): CC BY-NC-SA 4.0, non-commercial** |
| [livekit-wakeword](https://github.com/livekit/livekit-wakeword) | Wake word (second opinion) | See upstream |
| [Silero VAD](https://github.com/snakers4/silero-vad) | Voice activity detection | MIT |
| [Smart Turn v3](https://huggingface.co/pipecat-ai/smart-turn-v3) | End-of-turn detection | See upstream |
| [WeSpeaker ResNet34](https://huggingface.co/Wespeaker/wespeaker-voxceleb-resnet34-LM) | Voice match | See upstream |
| [llama.cpp](https://github.com/ggerganov/llama.cpp) | Local embeddings and on-device polish | MIT |
| EmbeddingGemma, Qwen (optional GGUF models) | Local search and text polish | Gemma Terms of Use / Qwen license |

## Optional companions you install yourself

| Tool | Used for | License |
|---|---|---|
| [Claude Code](https://claude.com/claude-code) | The brain: Wren runs `claude -p` | Anthropic's terms |
| [Peekaboo](https://github.com/steipete/Peekaboo) | Seeing the screen and clicking for you | MIT |
| [screenpipe](https://github.com/mediar-ai/screenpipe) | Screen and audio memory | See upstream |
| [Meetily](https://github.com/Zackriya-Solutions/meeting-minutes) | Meeting transcripts | MIT |

## Trademarks

Wren isn't affiliated with or endorsed by Anthropic. "Claude" and "Claude Code" are trademarks of Anthropic, PBC.
"Hey Jarvis" is only the wake phrase of a freely available pretrained model. Wren isn't connected to any film or
comic character, or to their owners.
