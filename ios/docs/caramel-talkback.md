# Talk back with Caramel-2

Part of [Hushrelay for iPhone](../README.md).

Labs › **Talk back with Caramel-2** is an opt-in, fully on-device voice for the
iPhone app. Dictate a question on Home. Hushrelay transcribes
it and uses a built-in answer, Apple Intelligence or a local Qwen model. Caramel-2 replies
out loud in a natural female or male voice. The Home card can also make
Caramel-2 say anything typed into its box, even when Apple Intelligence answers
aren't available. Nothing is sent to a server.

The feature is off until turned on in **Settings › Labs › Output › Talk back
with Caramel-2**, in line with Hushrelay's Labs rule for unproven features.

## Voice chat

Tap **Start chat** on Home and speak. A pause of about 1.1 seconds sends the
turn. For an earlier finish, tap Done on the recording bar. Speak during
playback to interrupt the reply. On supported routes,
the microphone and speaker share an iOS voice-processing engine with echo
cancellation. Sustained sound above the estimated background for about
180 ms stops playback. A rolling half-second of audio stays in memory and
joins the temporary dictation recording only when you interrupt. Loud
background sounds can trigger an interruption and quiet speech may be missed.

Tap **Interrupt** to take a turn while an answer is being prepared or played.
This also works on routes without voice processing. If playback finishes
normally, listening resumes after 350 milliseconds. Each new chat starts
with empty conversation history.

**End chat** stops the current recording or reply. Leaving Home, opening
setup, an audio interruption, or twelve seconds without detected speech ends
the chat. Continuous speech is sent at thirty seconds. The detector uses
microphone levels, so sustained background sound can delay the pause. Normal
dictation retains its existing behavior and never starts another recording.

## Where it lives

| Path | What it does |
| --- | --- |
| `ios/CaramelTTS/` | A Swift package (iOS 17+, macOS 14+) with the complete Swift/MLX port: tokenizer, transformer backbone, patch encoder, FSQ bottleneck, flow estimator, vocoder, mastering, WAV writer and streaming engine. It also builds `caramel-cli` for macOS. |
| `ios/CaramelWeights/` | The fetched, quantized checkpoint. Not committed; `README.md` in the folder is tracked and `ios/scripts/fetch-caramel.sh` creates the files. |
| `ios/HushrelayMobile/CaramelTalkBack.swift` | Reply writer (`FoundationModels`), spoken-text cleanup, `CaramelTalkBackController`, and the Home card. |
| `ios/HushrelayMobile/VoiceChat.swift` | Foreground chat controls, turn boundaries and interruption handling. |
| `ios/HushrelayMobile/VoiceChatInput.swift` | Echo-cancelled microphone, speech detector and handoff to dictation. |
| `ios/HushrelayMobile/CaramelSpeechPlayer.swift` | Sentence playback and shared audio engine ownership. |
| `ios/HushrelayShared/CaramelTalkBackSettings.swift` | The opt-in Labs switch, voice and tone in the App Group. Default: off, female, normal. |
| `ios/scripts/fetch-caramel.sh` | Clones `naklecha/caramel-2`, installs its Python environment, downloads the upstream model and runs the quantizer. |
| `scripts/quantize-caramel.py` | Quantizes the acoustic model and writes the compact checkpoint. |
| `ios/HushrelayMobileTests/CaramelTalkBackTests.swift` | Spoken-text cleanup, shared settings, bundled checkpoint and physical-device inference checks. |

## The model, ported and quantized

Caramel-2 is Apache-2.0 (keep its LICENSE and NOTICE). The upstream model is
about 2.2 GB of BF16 acoustic weights plus a 183 MB F32 vocoder. The Swift port
runs the same maths on MLX with the same public API shapes as `caramel.py`:

- SentencePiece-style BPE tokenizer, including byte fallback and the
  `<p:200>`, `<p:500>` and `<p:900>` pause hints (`73442`–`73444`).
- 14-layer language backbone (2 KV heads, RoPE), 4-layer residual backbone,
  12-layer patch encoder, FSQ bottleneck and 12-layer flow estimator.
- Guided flow sampling with the cosine guidance schedule and the same seed
  handling as Python. `MLXRandom` in Swift produces the same noise tensor as
  Python MLX for seed 697 (verified against `caramel.py`).
- Causal vocoder with convolution history for streaming, two voices, six tones.
- Mastering: 72 Hz high-pass, +1 dB presence peak at 2.7 kHz, −16 LUFS
  loudness target and the smooth true-peak limiter. The Python version's
  optional libopus round-trip is omitted because iOS has no ffmpeg.
- Output: 48 kHz mono PCM-24 WAV, or live `[Float]` chunks roughly every 320 ms
  (two latent patches) for playback while the rest is still being generated.
- The Swift engine makes one take (Python's `--best-of 1` / `stream`); the
  four-candidate clarity ranker in `caramel.py`'s `generate` is not ported.

### Quantization findings

MLX affine group-wise quantization (`group_size = 64`) was evaluated with
`whisper-small` transcripts on a 24-sentence suite covering both voices, all
six tones, pauses, hesitations and different seeds. Earlier spot checks used
two sentences; the suite exposed failures those missed.

| Configuration | Acoustic weights | Result |
| --- | ---: | --- |
| BF16 (upstream) | 2.2 GB | Reference: 23/24 (one number-formatting miss, one pause artefact) |
| All 2-bit | ~344 MB | Runaway/garbled audio; unusable |
| All 3-bit | ~480 MB | Runaway/garbled audio; unusable |
| Encoder 2-bit, rest 4-bit | 567.6 MB | Failed the seed-3 pause line: "Oh, I love that. <p:200> Say less." became 6 s of babble |
| All 4-bit | ~620 MB | 4/6 on the spot checks; the same seed/pause line became 22 s of babble |
| Flow estimator 4-bit or lower | — | Occasional catastrophic failures even with projections at 8-bit |
| Flow 5-bit, sensitive small layers 8-bit, backbone + encoder + embedding 4-bit | **656.5 MB** | **Chosen**: 23/24, matching BF16 on the same suite (same two artefacts) |

The "sensitive small layers" are `fsq_layer.*`, `feat_encoder.in_proj`,
`enc_to_lm_proj`, `lm_to_dit_proj`, `res_to_dit_proj`, `fusion_concat_proj`,
`stop_proj` and `stop_head` (about 11 MB more than leaving them 4-bit). The
vocoder is stored as F16 and cast to F32 when loaded.

The voice checkpoint uses about **754 MB on disk**. The offline answer model adds 281 MB, including its tokenizer.

| File | Size |
| --- | ---: |
| `model.safetensors` | 656.5 MB |
| `vocoder.safetensors` (F16) | 91.5 MB |
| `voices.safetensors` | 1.8 MB |
| `tokenizer.json` | 3.7 MB |
| `config.json` | 4 KB |

In memory the voice weights are about 657 MB plus roughly 183 MB for the F32
vocoder, plus KV caches (about 10 MB) and activations. No
`com.apple.developer.kernel.increased-memory-limit` entitlement is used; the app
entitlements remain unchanged. Available memory varies by device and current
workload. Low-memory phones have not been tested.

### Measured speed

`caramel-cli` on the M5 Max (Release build, quantized checkpoint, warm OS cache):

- Load: ~0.1 s (weights load lazily).
- 2.9 s of audio with 16 flow steps in **0.82 s** (about 3.5x faster than real
  time).
- With 7 flow steps in the CLI, six test lines of
  2–6 s of audio were generated in 0.44–1.20 s each and all transcribed
  correctly.

The first invocation can include one-time Metal shader setup. For an isolated
device measurement run only `testHushrelayAnswerStreamsOnDevice`. It measures
from a completed synthetic transcript to the first PCM chunk, records the test
process peak footprint and attaches a WAV of the fixed answer. It never opens
the microphone or plays audio. A full suite run includes previous tests in the
process peak. The open-ended test runs with either Apple Intelligence or the local reply model.

The app uses 16 flow steps and masters each sentence before scheduling it
as one continuous 48 kHz buffer. The next sentence can synthesize during
playback. This increases the wait for the first words and can leave a pause
between sentences, but a slow generation step cannot interrupt a word.

In a physical iPhone debug suite, “What is Hushrelay?” produced the first
mastered sentence in 3.08 s and 3.84 s of audio in 4.73 s. Whisper Small
transcribed the answer correctly. The open-ended test also produced audio
using the local reply model. These figures exclude microphone capture,
transcription and speaker latency. The suite peaked at 2,487 MiB across tests.

## Requirements and limits

- **Physical iPhone only for the voice runtime.** MLX Swift's Metal device
  construction fails inside the iOS Simulator (its GPU architecture name is
  nil), so the controller disables the Labs switch and shows "Caramel-2's voice
  runs on a physical iPhone, not the Simulator" there. The app builds for the
  Simulator and for generic iOS devices. Physical device tests cover both
  whole-utterance and streaming inference.
- **iPhone target**: project deployment target is iOS 18, but Caramel-2's
  streaming runtime uses MLX Swift and requires a Metal-capable device.
- **Built-in answers** cover “What is Hushrelay?”, “Does Hushrelay work
  offline?” and “How do I turn off Talk back?” on the device. Open-ended
  questions use Foundation Models when available. Otherwise Talk back uses
  the bundled four-bit Qwen2.5-0.5B-Instruct model. Home observes system
  availability, so the next question can use Apple Intelligence when ready.
  A refusal or error from an available model is never retried with another.
  Typed speech works independently of either reply model.
- **Home only.** Keyboard dictation does not trigger speech. Starting another
  recording or leaving the foreground stops playback. Turning off the lab
  clears the draft and conversation and releases the voice engine.
- **English only**, matching upstream Caramel-2. The reply prompt asks the
  language model for one or two short, markdown-free spoken sentences; the
  cleanup pass removes stray markup and caps replies at 320 characters.
- **Conversation** keeps up to eight turns in memory and uses the last four
  for Apple follow-ups. Qwen uses the last two turns and up to 64 output tokens. Replies are never written to disk by the app.

## Using it

On a Mac with Apple Silicon:

```sh
# 1. Prepare voice and reply models (about 1.04 GB in ios/CaramelWeights)
ios/scripts/fetch-caramel.sh

# 2. Try the Swift port from the command line
cd ios/CaramelTTS
swift test
swift run -c release caramel-cli --weights ../CaramelWeights --answer "What is the capital of France?"
swift run -c release caramel-cli --weights ../CaramelWeights \
  --voice caramel-2-female --tone happy -o /tmp/hello.wav "Hello there."

# 3. Build (and, with a physical iPhone connected and unlocked, test)
cd ..
xcodegen generate
xcodebuild build -project HushrelayMobile.xcodeproj -scheme HushrelayMobile \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
xcodebuild test -project HushrelayMobile.xcodeproj -scheme HushrelayMobile \
  -destination 'platform=iOS,id=<DEVICE_UDID>' -only-testing:HushrelayMobileTests/CaramelTalkBackTests
```

On a physical iPhone, turn on **Settings › Labs › Talk back with Caramel-2**,
then dictate once: the card shows the answer and plays it. Type in **Say
something…** and tap Play to make Caramel-2 speak any text directly. Choose
Female or Male and one of the six tones in the card.

`CaramelTTS` is linked into the app, Research and test targets, never
the keyboard or widget extensions.

## Offline replies

`scripts/prepare-caramel-replies.py` downloads the pinned MLX conversion of
Qwen2.5-0.5B-Instruct and converts its tokenizer to a byte vocabulary and
ranked merge table. This runs only on the build machine. The Swift runtime
in `LocalReply.swift` uses a per-answer KV cache and releases its weights
before speech generation. No network or extra entitlement is needed.
This small model can make mistakes. It has no tools or access to current
information. Other Labs that require Apple Intelligence remain separate.

## Checkpoint verification without the app

The Swift port can be compared with Python on macOS:

```sh
cd ios/CaramelTTS
swift run -c release caramel-cli --weights ../CaramelWeights --seed 697 \
  -o /tmp/swift.wav "Hello there. This is a quick test of the voice."
ffmpeg -y -loglevel error -i /tmp/swift.wav -ar 16000 /tmp/swift-16k.wav
# Transcribe with any ASR; whisper-small produced:
# "Hello there, this is a quick test of the voice"
```
