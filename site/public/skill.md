---
name: hushrelay
description: Read Hushrelay's local dictation history and meeting transcripts, or drive Hushrelay dictation, settings, and models from the command line. Use when asked what was said in a meeting, for a transcript or notes, to search past dictations, or to install and manage Hushrelay. Everything is local; Hushrelay has no cloud API.
---

# Hushrelay

Hushrelay is a local voice appliance for macOS, Windows, and Linux: dictation, no-bot
meeting transcription, screen capture, and a read-only MCP server. The `hushrelay`
command reads files on this machine. It never sends audio or text anywhere.

Source: https://github.com/Virtus-RT/Hushrelay (MIT). Docs:
https://virtusrt.ai/hushrelay/llms-full.txt.

## Check what is installed

```sh
hushrelay --version
hushrelay status --json
```

`hushrelay status --json` names what Hushrelay is doing and the OS's capabilities. If
`hushrelay` is missing on a Mac, the app may still be installed:

```sh
ln -s /Applications/Hushrelay.app/Contents/MacOS/hushrelay ~/.local/bin/hushrelay
```

Linux and Windows installs put it on the PATH. Do not install Hushrelay unless the
person asks; read-only commands need no running app.

## Read meetings

Meetings runs on macOS, Windows, and Linux, off until it is turned on in the
Meetings tab. The read commands work on all three and can read a mirrored
folder with `--meetings-dir <path>`.

```sh
hushrelay meetings list --since 7d --json          # ids, titles, times, durations
hushrelay meetings show latest --md                # the whole transcript as Markdown
hushrelay meetings show <id> --from 12:30 --to 18:00 --md
hushrelay meetings chapters latest --json          # topics with time spans
hushrelay meetings search 'release schedule'       # ranked passages across meetings
hushrelay meetings search --meeting latest 'plan'
hushrelay meetings show latest --srt > call.srt
```

- `latest` is the newest finished meeting. A meeting still recording reports
  only its transcript so far.
- Transcripts are speech recognition, so words can be misheard. Search is
  stemmed and fuzzy; quote a phrase to require it exactly.
- Speakers are `You` (the microphone) and `Them` (system audio). Remote
  speakers are not separated.
- Notes are a stored title and at most two sentences. Decisions and action items
  are in the transcript, not the notes.
- Every command takes `--json`, for a stable shape. Output is versioned.

## Read dictation history

```sh
hushrelay history --since 3d --json
hushrelay history --since 7d --search 'problems board' --json
hushrelay history --app 'OpenCode' --grep 'migration' --json
hushrelay history stats --since 7d --json
```

History keeps 7 days by default, up to 10,000 entries or 16 MiB. It stores text,
never audio, unless Keep recordings was turned on. Do not clear history without
an explicit request: `hushrelay history clear --yes` is permanent.

## Use MCP instead of shelling out

If the client supports MCP, prefer the server: it exposes typed tools and never
starts Hushrelay.

OpenCode, `opencode.json`:

```json
{ "mcp": { "servers": { "hushrelay": { "type": "local", "command": ["hushrelay", "mcp"] } } } }
```

Claude Code:

```sh
claude mcp add hushrelay -- hushrelay mcp
```

Claude Desktop and Cursor:

```json
{ "mcpServers": { "hushrelay": { "command": "hushrelay", "args": ["mcp"] } } }
```

Tools: `list_meetings`, `search_transcripts`, `get_transcript`,
`get_meeting_notes`, `get_chapters`. Resource:
`hushrelay-meeting://<meeting_id>`. The server is read-only: it cannot record, edit,
delete, or generate anything. Setup for each client:
https://virtusrt.ai/hushrelay/mcp.

## Drive the app

Only run these when asked; they change the person's machine.

```sh
hushrelay start
hushrelay dictation toggle
hushrelay dictation stop --print                    # answers with the transcript
hushrelay transcribe meeting.m4a                   # a file, no app needed
hushrelay settings list                            # every setting key
hushrelay settings get dictation_hotkey
hushrelay settings set dictation_hotkey menu
hushrelay settings set meetings.enabled true
hushrelay labs list
```

Settings keys are dotted paths (`dictation_hotkey`, `history_retention`,
`meetings.retention`). Read before writing, and never change a setting the
person did not name. Managed Macs may lock features; a locked setting refuses
the write.

## Transcribe a file

```sh
hushrelay transcribe meeting.m4a
hushrelay transcribe interview.wav > transcript.txt
```

It reads WAV, AIFF, CAF, FLAC, MP3, Ogg, WebM, and MP4/M4A/MOV, including a
video's soundtrack, and works whether or not the app is running. Exit 4 means
no speech was heard; nothing is printed.

## Rules

- Never upload or copy Hushrelay audio, transcripts, or history to another service
  unless the person asks for that exact transfer.
- Never delete meetings, clear history, or change retention on your own.
- Say when a transcript is machine recognition, and quote the meeting id and
  time range with any excerpt.
- A read command never launches Hushrelay. Don't start it just to read.