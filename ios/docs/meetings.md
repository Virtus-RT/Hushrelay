# Meetings

Part of [Hushrelay for iPhone](../README.md).

Record a meeting on the iPhone, read it as text, and move it between Hushrelays as a file. The file
format is [`docs/specs/hushrelay-meeting.md`](../../docs/specs/hushrelay-meeting.md); the reader and writer
(`HushrelayShared/HushrelayMeeting/`) run its shared cases in `tests/fixtures/hushrelay-meeting/`
(`HushrelayMeetingSharedCasesTests`).

## What it does

Settings › **Meetings** is on by default, and recording starts only when the person presses **Record**: in
Hushrelay, or through **Record or stop meeting** (Shortcuts, Siri, the Action Button and the Control Center
control `HushrelayMeetingControl`). `StartHushrelayMeetingIntent` and `ToggleHushrelayMeetingIntent` are
`AudioRecordingIntent`s, so they start the microphone without opening Hushrelay and the meeting's Live Activity shows
it is recording. **Stop meeting** and **Bookmark meeting moment** are intents too. All of them reach
`MeetingController` through `HushrelayMeetingCommandBus`.

1. **Record.** The microphone permission, then the speech model (the engine dictation already uses: Apple
   `SpeechTranscriber` on iOS 26, Parakeet or the on-device recognizer before it, so a meeting never loads a
   second model). The start is stored with its offset from UTC and the time zone in force at that moment.
   Recording runs in the main app (`UIBackgroundModes: audio`) with a Live Activity (Lock Screen and Dynamic
   Island: time run, how many moments were bookmarked, **Bookmark** and **Stop**).
2. **The microphone.** A meeting records **this iPhone's built-in microphone**, one track for the whole room.
   The session has no Bluetooth hands-free route and prefers the built-in input (`MeetingInput`), so connected
   AirPods never become the microphone and hear only their wearer. The page shows the input in use. A phone or
   FaceTime call on the same iPhone takes the microphone and pauses the recording; other apps' call audio is not
   available to it. The page says both. The microphone tap runs on the audio thread, so its block is
   built outside the main-actor recorder (`MeetingRecorder.tapBlock`); TestFlight build 1 trapped on the first
   buffer after Record (`MeetingTurnWriterTests.testTheMicrophoneTapRunsOnTheAudioThreadWithoutTrapping`).
3. **Hear, in turns.** `MeetingTurnDetector` cuts the microphone into turns: a turn starts when someone speaks
   (sound twice the room's level, which follows a steady hum within about a minute) and ends at a 0.8 s
   pause, at the first gap after 30 s, or at 40 s. The silence between turns is never written. Each turn is a
   16 kHz mono file with 0.3 s of pre-roll, timed from the audio itself (`MeetingTurnWriter`), transcribed on the
   iPhone as it arrives and deleted at once. Where the engine times its words (Parakeet), each line starts at its
   first word and ends at its last, and a silence of 0.9 s or more inside a turn starts a new line
   (`MeetingPipeline.segments`). Audio is never kept; a quit or crash leaves none (it is swept at launch).
4. **Clean.** Every line keeps the raw `text` the recognizer heard and gains a `cleaned` line from
   `TranscriptFormatter`'s polished rules (`cleanup.method: rules`): fillers and false starts out, spacing and
   capitals fixed, nothing translated or summarized. A line of only fillers has an empty `cleaned`.
5. **Bookmark.** **Bookmark** on the Lock Screen, in the Dynamic Island, in Hushrelay or through the shortcut marks
   the moment. A bookmark points at the line that had begun by then (`MeetingMoments`), is listed with that line
   under **Bookmarks**, and that line reaches the summarizer starred so the summary covers it. The Lock Screen
   shows only a count. Version 1 of the file has no place for bookmarks, so they stay on the iPhone.
6. **Calendar (opt-in).** Settings › Meetings › **Use Calendar** is off until the person turns it on and allows full
   calendar access (`NSCalendarsFullAccessUsageDescription`). Then, at Record, the event happening now (or starting
   within 10 minutes; all-day events never count; one with other people invited wins) names the meeting, and the
   invitees' first names (`MeetingCalendarMatch`) are hints: vocabulary for the recognizer where the engine takes
   hints (Apple's `SpeechTranscriber`; Parakeet ignores them), and a closed list of names for next steps' owners. The names are other people's data: they stay in the stored meeting on this
   iPhone and are never in an exported file.
7. **Summarize.** With Apple Intelligence, Apple's `FoundationModels` writes the summary, decisions, next steps and
   chapters on the iPhone (`summarizer: appleFoundationModels`). The transcript is cut into stretches that fit the
   model's token budget: its runtime `contextSize`, less the instructions, the notes' schema and room for the
   answer, counted with `tokenCount(for:)` on iOS 26.4 and later and estimated before it (a token a character for
   Chinese, Japanese, Korean and Thai, a third of one for other letters). Each stretch is read (map) and their
   summaries folded into one (reduce, as many rounds as it takes). A stretch the model says is too long is halved
   and read again. The prompts name the language to write in, and the model uses the permissive
   content-transformation guardrails, since a meeting can be about anything. Decisions and next steps come from
   the stretches, so no fold drops one. A stretch the model refuses leaves the rest and marks the summary
   `excerpted`. Without Apple Intelligence (or in a language it doesn't write) the meeting is a transcript,
   `summarizer: none`, and says why. There is no other summarizer and no route off the iPhone: no remote LLM
   fallback.
8. **When the summary is written.** Stop saves the whole transcript first, under the background time iOS gives any
   app, as `queued`. The summary is written only while Hushrelay is in front: after Stop in Hushrelay, after
   **Summarize on this iPhone**, and whenever Hushrelay opens with a summary waiting. On iOS 26 that work runs as a
   `BGContinuedProcessingTask` (`MeetingSummaryRun`, identifiers `<bundle id>.meeting-summary.*`), so it finishes
   with progress shown if the person leaves; before iOS 26 it gets the usual half minute. Stop from the Lock Screen
   leaves the Live Activity saying the summary is written when Hushrelay opens. A summary the model can't write
   now (busy, rate-limited, or out of time) is never written partly: the meeting stays `queued` and is tried again.
9. **Export.** A finished meeting's **Export meeting file** shows what the file holds (transcript, summary,
   chapters, no audio, not encrypted) and opens the share sheet (AirDrop, Save to Files…). The file is named
   `hushrelay-meeting-<yyyymmdd>-<hhmm>.hushrelaymeeting` from the UTC start and written atomically to a private
   temporary folder that is deleted when the sheet closes. The writer leaves out anything a reader would skip and
   the sheet says how many parts it left out.
10. **Open a meeting file.** `dev.hushrelay.meeting` is a document type Hushrelay owns, copied in
    (`LSSupportsOpeningDocumentsInPlace` NO). AirDrop, Files and Open in Hushrelay reach `HushrelayInbox`, which
    tells a meeting file from a words file by what it holds (`HushrelayInbox.classify`), never by its name, and
    reads at most 16 MiB. `MeetingReviewSheet` shows the title, the start in the recorder's zone (and in this
    iPhone's when that differs), the length and line count, who made it, the summary with its decisions and next
    steps, the chapters, what the file skipped as counts with examples, and whether the meeting is already here.
    Every string is shown verbatim, shortened and direction-isolated. Nothing changes until **Add**
    (`MeetingImport`): a new meeting is added whole and marked **Added from a file**; one recorded on this iPhone is
    always kept; one added from a file before is kept unless the person picks **Replace**. **Undo** takes the last
    added meeting back out and puts back one it replaced, until another file is added, across restarts (also as a
    row on the Meetings page). The iPhone has no Trash for app data, so Undo deletes the added copy, as **Delete
    meeting** does. Meetings off refuses the file. The file itself is never kept.

A meeting is a `StoredMeeting` (`Application Support/Meetings/<id>.json`, not backed up): the portable
`HushrelayMeeting` plus its status and what only this iPhone keeps (bookmarks, invitees' first names, the
transcript's language, whether it came from a file). Meetings saved by earlier versions read with none of those. A
meeting cut short by Hushrelay ending keeps the lines it has and says so; **Summarize on this iPhone** writes a
missing summary later.

## Labs

Two Settings › Labs › **Meetings** switches, off by default and read when Record is pressed. Both stay on the
iPhone: no audio, voice print or transcript leaves it, and there is no remote model.

### Speakers in meetings

`MeetingDiarizer` tells voices apart on one microphone, keeping the Mac's privacy invariant
(`src/meeting/speakers/diarize/mod.rs`): **voice prints live only in RAM**.

1. Turns are cut shorter (a quiet moment after 12 s, at most 15 s, `MeetingTurnDetector.speakers`) so most
   hold one voice. A turn is labelled whole: every line it became (word timings can split it) gets its voice.
2. While a turn's WAV still exists, `SpectralVoiceEmbedder` reads it into memory and takes one print per 1.5 s
   window (mel-cepstral coefficients 1 to 19, their mean and spread; Accelerate on the CPU, no model file, no
   download, so it runs with the screen locked). The samples are zeroed and the turn is deleted as before.
3. Live, each turn joins the nearest running voice, measured in units of how much one voice varies within a
   turn; a turn far from every voice starts a new one (`Speaker 1` is the first heard).
4. At Stop, every turn's prints are clustered together (channel-debiased, average linkage), every line is
   labelled again, and names given while recording follow the voice they were given to. Then every print and
   running voice is zeroed (`MeetingVoicePrint` is neither `Codable` nor printable, and zeroes itself when freed).
5. **Abstain rule**, as on the Mac: a line under two windows, a line whose windows are split between voices
   (overlap or a hand-off), and a line whose best voice wins by too small a margin stay unattributed. A voice
   with under 8 s of speech is dropped, and a meeting with fewer than two voices gets no labels at all.

The meeting stores only labels (`StoredMeeting.voices`: number, optional name, "This is me"). The detail view
shows speaker chips: one tap for **This is me**, or **Rename…**. Names are cleaned as the Mac's `SpeakerName`
(`HushrelayMeetingSpeakerName`): one line, no markup, at most 64 characters, and never `You`, `Them`, `Speaker`,
`Notes` or `Speaker <digits>`. The writer applies the same rule, and only named speakers reach an exported file
(version 1 has no place for an anonymous voice). The thresholds are tuned on synthetic voices only: an
on-device bake-off against a trained speaker model (CAM++, FluidAudio's diarizer) is still to do;
`MeetingVoiceEmbedding` lets one replace the built-in print without touching the diarizer.

**Speaker-attributed summaries.** With voices, each stretch reaches `FoundationModels` as
`L# [mm:ss] A: text` lines (a bookmarked line's text starred) with a legend in the instructions ("A is Maya, who recorded this meeting"; `?` is a
line nobody could be sure of). A run-time schema (`DynamicGenerationSchema`) limits each next step's `owner` to
the legend's letters or `unassigned` and asks for the L number that commits it. `MeetingAttribution` then keeps an
owner only when that line exists and its speaker is that owner, or names them (they were addressed); otherwise
the next step stays unassigned. Renaming a voice later relabels the owners written with its old label. These
stretches use the same token budget (the legend and schema counted in), halving, permissive guardrails,
language line and queue as plain summaries.

### Live meeting notes

While a meeting records and Hushrelay is **on screen**, `MeetingLiveRunner` asks Apple's on-device model about each
3 minutes of new lines (at least 40 new words, newest 3,600 characters, at most 24 passes an hour, backing off a
minute per failure). Chapters follow the Mac's two-pass rule (`src/meeting/chapters.rs`): a new topic opens a
chapter only when the next pass departs too and the current chapter has lasted 90 s. Decisions and next steps
are gathered without owners (owners are checked only after Stop). Going to the background, a serious or critical
thermal state, or Low Power Mode cancels a pass in flight; its lines stay unread and are caught up on return.
Without Apple Intelligence it never runs and says why. Confirmed chapters are saved with the meeting as they
arrive, wait with the queued transcript, and two or more live chapters replace the stretch-by-stretch ones when
the summary is written.

## Not built yet

`merge.json` / `write.json` shared cases, speaker turns (diarization) and a version 2 of the file that would carry
bookmarks.
