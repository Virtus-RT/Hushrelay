# @kitlangton/hushrelay

## 0.4.0

### Minor Changes

- 68908e9: `transcribe()` takes `process: "global"` on the running app and returns the processed text as `processed`, when Labs › Process API transcripts is on. Without it, responses are raw transcripts as before. `capabilities()` exposes the optional `outputProcessing` flag.
- 68908e9: `transcribe()` takes `timestamps: "segment" | "word"` and returns the speech model's own `segments` and `words` (`TimedText`: `text`, `startMs`, `endMs`, in milliseconds from the clip's start) with `timestampGranularity`, when Labs › Timestamps in API transcripts is on. The running app reads the lab live; the embedded helper loads no settings, so it reads the saved `labs.api_timestamps` once, on its first request, and a change takes effect after it restarts. `"none"` and absent send no parameter and keep the response as before. A model without that level answers `unsupported-timestamps`; the times are never estimated.
- 68908e9: `client.streams.create({ sampleFormat })` transcribes your own 16 kHz mono audio live on the running app's dictation model (`/streams`): `pushSamples`, `heartbeat`, `events()` (`ready`, `partial`, `segment`, `final`, `error`, `cancelled`), `finish({ process? })`, and `cancel`, on both the Promise and Effect clients. `dictation.start({ partials: true })` adds `recording.partials`, the text so far. `capabilities()` decodes the optional `streams` and `dictationPartials` flags; older hosts omit them.

### Patch Changes

- 68908e9: `ModelId` also takes `custom-<16 hex digits>`, a model imported with Labs › Use your own speech model, and model listings keep imported models instead of dropping them.
- 68908e9: `ModelId` gains `fluid_speech_pro`, FluidVoice's Fluid Speech Pro: a Parakeet TDT 0.6B v3 retrain for the same 25 European languages.
- 68908e9: `ModelInfo` gains `source`: `download`, `hushrelay`, `imported`, or `found: owner/name@abcdef1` for a model another app downloaded to the Hugging Face cache, which Hushrelay uses where it is. It is `null` from older hosts.
- 68908e9: `ModelId` gains `gigaam_v3`, ai-sage's GigaAM v3 e2e RNN-T: Russian only, cased and punctuated.
- 68908e9: `ModelId` gains `granite_speech_5`, IBM's Granite Speech 5.0 470M TurboCTC: English, French, German, Spanish, Portuguese, Italian, and Japanese, cased and punctuated.
- 68908e9: `connect()` reads the macOS discovery file from `~/Library/Application Support/hushrelay`, where Hushrelay now keeps its data.
- 68908e9: `ModelId` gains `ivrit_whisper_large_v3_turbo`, ivrit.ai's Hebrew fine-tune of Whisper large-v3-turbo.
- 68908e9: `ModelId` gains `kb_whisper_medium`, the National Library of Sweden's Whisper medium fine-tune for Swedish.
- 68908e9: `connect()` finds the running Hushrelay on Linux (`$XDG_DATA_HOME/hushrelay`) and Windows (`%APPDATA%\hushrelay`) as well as macOS.
- 68908e9: `ModelId` gains `nb_whisper_medium`, the National Library of Norway's Whisper medium fine-tune for Norwegian.
- 68908e9: `ModelId` gains `nemotron_3_5_asr`, NVIDIA's Nemotron 3.5 ASR Streaming 0.6B: 27 languages, streaming, and automatic language detection.
- 68908e9: `ModelId` gains `orukeet`, Oruk AI's Orukeet: a Parakeet TDT 0.6B v3 fine-tune for the same 25 European languages.
- 68908e9: `ModelId` gains `parakeet_ultra`, Moondream's Parakeet Ultra (Labs › Parakeet Ultra).
- 68908e9: `ModelId` gains `qwen3_asr_1_7b`, Qwen3-ASR 1.7B: Qwen's 1.7B speech model for Chinese, English, code-switching, and 28 other languages.

## 0.3.1

### Patch Changes

- 04a42da: Decode model progress and dictation levels with shared bounded SSE framing. Large transport chunks containing many small level events no longer fail the event limit, and CR-delimited events dispatch without waiting for more data or EOF. Cancellation, callback failures, and bounded observation buffers remain supported.

## 0.3.0

### Minor Changes

- c5bffe3: Add a model-bound `create({ model, language, onProgress })` API that returns a
  ready transcriber for WAV bytes. The Promise transcriber provides explicit,
  idempotent cleanup; the Effect transcriber is scope-owned. Failed creation and
  in-flight transcription cancellation wait for helper cleanup. Existing low-level
  `create()` and desktop `connect()` remain available.

  Effect scope cleanup failures now surface as defects instead of being logged and
  discarded. The low-level and model-bound option types are distinct so shared
  configuration cannot accidentally change the returned resource's shape.

  Startup cleanup failures are surfaced instead of hiding a potentially live child.
  Cancellation also takes precedence over a buffered result that has not settled.

  Embedded use still requires an explicit native helper command until bundled
  platform artifacts are published.

## 0.2.2

### Patch Changes

- e163753: Support Effect 4.0.0-rc.112 and newer in the Effect client, using the current tagged-error API.

## 0.2.1

### Patch Changes

- c5ba7d4: Stop dictation heartbeat timers after terminal capture errors while preserving retries for transient failures.

## 0.2.0

### Minor Changes

- Require local API v2 for owner-scoped dictation capture, rejecting legacy HUSHRELAY
  apps before a recording can start and become orphaned.
