# Hushrelay

<a href="https://opencode.ai"><picture><source media="(prefers-color-scheme: dark)" srcset="https://opencode.ai/brand/badges/opencode-built-with-g-dark-20.svg"><img alt="Built with OpenCode" src="https://opencode.ai/brand/badges/opencode-built-with-g-light-20.svg" height="20" /></picture></a>

Hushrelay is local voice dictation for Mac, Windows and Linux. Hold a key, speak, and
it pastes.

## How it works

- hold the shortcut, speak, then let go
- Hushrelay transcribes on your device and pastes into whatever app you're in
- the first run downloads a speech model; after that nothing leaves your machine
- experimental features live in Labs, at the bottom of the sidebar

## What it does

- hold the shortcut to dictate, or set Shortcut mode to Tap to start and stop
  with a press
- the text lands at the cursor in whatever app you're in
- Option-Shift-V pastes the last dictation again (Ctrl-Alt-V on Windows and Linux)
- History keeps your dictations, searchable, for 7 days by default
- Output runs every dictation through steps you choose (word replacements,
  built-in cleanups, your own scripts, an optional OpenCode rewrite), with
  different steps per app or website
- Vocabulary is one list of names Hushrelay should know; Whisper and Qwen3-ASR read
  it while transcribing, Parakeet models read it with Labs › Vocabulary help
  on, and the OpenCode rewrite uses it
- Annotate records the screen while you draw and talk, on macOS, Linux and
  Windows (GNOME Wayland needs Labs › Annotate on GNOME)
- an authenticated local API and the [TypeScript SDK](sdk/typescript/README.md)
  transcribe with the same model, for your own tools
- Meetings records a call and writes the transcript on macOS, Windows and Linux (off by default)

Output and History:

<img src="docs/images/output.png" width="600" alt="Hushrelay output: the steps every dictation runs, a Try box, and different steps per app">

<img src="docs/images/history.png" width="600" alt="Hushrelay history: past dictations, a search field, and one entry's raw transcript, app, processing and model">

## Speech models

Hushrelay downloads one model the first time it runs and transcribes with it on your
machine from then on. On an English system that's Parakeet Unified English: it
writes while you talk, so the text is ready when you let go. Other languages
start with the model recommended for them. That model also serves meetings and
`hushrelay transcribe`.

Settings' picker offers more, among others:

- Parakeet v3: 25 European languages, and it hears which one you speak
- Cohere Transcribe 2: the fewest wrong words, in 14 languages, with auto-detect and word timing
- Whisper large-v3-turbo: almost any language, and it reads your vocabulary
- Qwen3-ASR 0.6B: Chinese and 29 more, and it reads your vocabulary
- Nemotron 3.5 ASR: writes while you talk, in 27 languages
- Granite Speech 5.0: IBM's model, seven languages, with punctuation
- one-language models: ivrit.ai Whisper for Hebrew, GigaAM v3 for Russian,
  NB-Whisper for Norwegian, KB-Whisper for Swedish, QwenCleo-ASR for Egyptian
  Arabic
- more English models: Parakeet v2 and Underdog Bark 3.0

Add a GGUF model of your own with "Add model file…" in the picker.

## Downloads

Stable is the current release. Dev is the newest build of `dev` and updates
itself from the dev channel. The [changelog](https://virtusrt.ai/hushrelay/changelog)
says what each release changed.

| Platform | Stable | Dev |
| --- | --- | --- |
| macOS (Apple silicon) | [DMG](https://virtusrt.ai/hushrelay/download/macos-arm64-dmg) | [DMG](https://virtusrt.ai/hushrelay/download/dev/macos-arm64-dmg) |
| Windows x64 | [Installer](https://virtusrt.ai/hushrelay/download/windows-x64-setup) | [Installer](https://virtusrt.ai/hushrelay/download/dev/windows-x64-setup) |
| Windows ARM64 | [Installer](https://virtusrt.ai/hushrelay/download/windows-arm64-setup) | [Installer](https://virtusrt.ai/hushrelay/download/dev/windows-arm64-setup) |
| Linux x86_64 | [Executable](https://virtusrt.ai/hushrelay/download/linux-x64) | [Executable](https://virtusrt.ai/hushrelay/download/dev/linux-x64) |
| Linux x86_64 (Debian, Ubuntu) | [.deb](https://virtusrt.ai/hushrelay/download/linux-x64-deb) | [.deb](https://virtusrt.ai/hushrelay/download/dev/linux-x64-deb) |
| Linux x86_64 (Fedora, openSUSE) | [.rpm](https://virtusrt.ai/hushrelay/download/linux-x64-rpm) | [.rpm](https://virtusrt.ai/hushrelay/download/dev/linux-x64-rpm) |
| Linux ARM64 | [Executable](https://virtusrt.ai/hushrelay/download/linux-arm64) | [Executable](https://virtusrt.ai/hushrelay/download/dev/linux-arm64) |
| Linux ARM64 (Debian, Ubuntu) | [.deb](https://virtusrt.ai/hushrelay/download/linux-arm64-deb) | [.deb](https://virtusrt.ai/hushrelay/download/dev/linux-arm64-deb) |
| Linux ARM64 (Fedora, openSUSE) | [.rpm](https://virtusrt.ai/hushrelay/download/linux-arm64-rpm) | [.rpm](https://virtusrt.ai/hushrelay/download/dev/linux-arm64-rpm) |

Or install with:

- Homebrew: `brew install --cask anomalyco/tap/hex`
- AUR: `yay -S hex-bin`
- install script (Linux): `curl -fsSL https://virtusrt.ai/hushrelay/install-linux.sh | sh`
- Nix (Linux): `nix profile add github:Virtus-RT/Hushrelay`

## Command line

`hushrelay transcribe meeting.m4a` prints a recording's transcript, whether or not
the app is running. It reads WAV, AIFF, CAF, FLAC, MP3, AAC, Ogg, WebM, MKV, and
MP4/M4A/MOV, including a video's soundtrack. The same `hushrelay` controls the
running app (`hushrelay status`, `hushrelay dictation`, `hushrelay settings`); see
[`docs/cli.md`](docs/cli.md).

On macOS the CLI is inside the app. Homebrew links it for you; otherwise link
it somewhere on your `PATH` that you own:

```sh
ln -s /Applications/Hushrelay.app/Contents/MacOS/hushrelay ~/.local/bin/hushrelay
```

Linux and Windows installs put `hushrelay` on your `PATH`.

## MCP server

Hushrelay includes a built-in local Model Context Protocol (MCP) server. `hushrelay mcp`
speaks MCP over stdio and serves the meetings Hushrelay recorded on this machine,
read-only. It runs against Hushrelay's local data without launching the app, needs no
API key, and sends no audio or text anywhere. Its tools are:

- `list_meetings`: recorded meetings, newest first
- `search_transcripts`: stemmed, fuzzy, BM25-ranked search over transcripts and notes
- `get_transcript`: a meeting as You/Them turns, optionally one time range or speaker
- `get_meeting_notes`: the stored title and summary, when there is one
- `get_chapters`: the topics a meeting moved through, when it has chapters

Each meeting is also a `hushrelay-meeting://<meeting_id>` resource holding its
metadata, notes, and transcript as Markdown. Point an MCP client at it:

```json
{
  "mcpServers": {
    "hushrelay": { "command": "hushrelay", "args": ["mcp"] }
  }
}
```

The tools share their queries with `hushrelay meetings`; see
[`docs/transcript-cli.md`](docs/transcript-cli.md) and
[virtusrt.ai/hushrelay/mcp](https://virtusrt.ai/hushrelay/mcp).

More docs are in [`docs/`](docs/README.md).

## Contributing

We don't take pull requests. [Open an issue](https://github.com/Virtus-RT/Hushrelay/issues/new/choose)
describing the bug or idea, and our agents usually turn it around fast.
Diagnoses, redacted logs, or diff snippets are welcome in the issue; if your
analysis shapes the fix, we credit you in the pull request that lands it.

MIT licensed.
