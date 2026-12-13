# Meetings

Part of [Hushrelay for iPhone](../README.md).

Record a meeting on the iPhone, read it as text, and move it to another Hushrelay as a file. The file
format is [`docs/specs/hushrelay-meeting.md`](../../docs/specs/hushrelay-meeting.md); the reader and writer
(`HushrelayShared/HushrelayMeeting/`) run its shared cases in `tests/fixtures/hushrelay-meeting/`
(`HushrelayMeetingSharedCasesTests`).

## What it does

Settings › **Meetings** is on by default, and recording starts only when the person presses **Record**.

1. **Record.** The microphone permission, then the speech model (the engine dictation already uses: Apple
   `SpeechTranscriber` on iOS 26, Parakeet or the on-device recognizer before it, so a meeting never loads a
   second model). The start is stored with its offset from UTC and the time zone in force at that moment.
   Recording runs in the main app (`UIBackgroundModes: audio`) with a Live Activity (Lock Screen and Dynamic
   Island: time run, Stop). It records **the iPhone's microphone**: the room, or a call on speakerphone. It
   cannot hear other apps' call audio, and the page says so.
2. **Hear.** `MeetingRecorder` cuts the microphone into 16 kHz mono chunks of about 20 to 40 s, at the first
   pause after 20 s (`MeetingChunker`). Each chunk is transcribed on the iPhone as it arrives and its audio is
   deleted at once. Audio is never kept; a quit or crash leaves none (it is swept at launch).
3. **Clean.** Every line keeps the raw `text` the recognizer heard and gains a `cleaned` line from
   `TranscriptFormatter`'s polished rules (`cleanup.method: rules`): fillers and false starts out, spacing and
   capitals fixed, nothing translated or summarized. A line of only fillers has an empty `cleaned`.
4. **Summarize.** With Apple Intelligence, Apple's `FoundationModels` writes the summary, decisions, next steps and
   chapters on the iPhone (`summarizer: appleFoundationModels`). Its context is small, so the transcript is cut
   into stretches of at most 4,000 characters, each stretch is read (map), and their summaries are folded into
   one (reduce, as many rounds as it takes). Decisions and next steps come from the stretches, so no fold drops
   one. A stretch the model refuses leaves the rest and marks the summary `excerpted`. Without Apple
   Intelligence (or in a language it doesn't write) the meeting is a transcript, `summarizer: none`, and says
   why. There is no other summarizer and no route off the iPhone: no remote LLM fallback.
5. **Export.** A finished meeting's **Export meeting file** shows what the file holds (transcript, summary,
   chapters, no audio, not encrypted) and opens the share sheet (AirDrop, Save to Files…). The file is named
   `hushrelay-meeting-<yyyymmdd>-<hhmm>.hushrelaymeeting` from the UTC start and written atomically to a private
   temporary folder that is deleted when the sheet closes. The writer leaves out anything a reader would skip and
   the sheet says how many parts it left out.

A meeting is a `StoredMeeting` (`Application Support/Meetings/<id>.json`, not backed up): the portable
`HushrelayMeeting` plus its status. One value is both what is stored and what the file carries. A meeting cut
short by Hushrelay ending keeps the lines it has and says so; **Summarize on this iPhone** writes a missing
summary later.

## Not built yet

Opening a `.hushrelaymeeting` file on the iPhone (the review sheet, Add, Undo, the `ai.virtus.hushrelay.meeting`
document type) and `merge.json` / `write.json` shared cases: the reader already implements the whole of step 1 to
19 of the spec. The exported type `ai.virtus.hushrelay.meeting` is declared so the share sheet names the file's type.
