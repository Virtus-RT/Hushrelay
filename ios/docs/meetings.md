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
it is recording. **Stop meeting** and **Bookmark meeting moment** are intents too, and with Labs › Pause meetings, **Pause
meeting**, **Resume meeting** and **Pause or resume meeting**. All of them reach `MeetingController` through
`HushrelayMeetingCommandBus`.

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
   shows only a count. Bookmarks (with their labels) are the meeting's own `moments` and travel in version 2 of the
   file; a meeting saved before that keeps its bookmarks, moved into the meeting when it is read.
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
   Summaries are written one at a time, oldest first (`MeetingSummaryQueue`), and the list is read again after
   each, so a meeting that finishes meanwhile (an import) is written next; one asked for while **Summarize again**
   runs is written once that is done. Tags, bookmark labels and voice names changed while a summary is written
   are kept with it (`MeetingPipeline.keep`); a meeting undone, replaced or deleted meanwhile takes no summary, and
   one whose transcript changed is written again once from what it is now.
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

Settings › Labs › **Meetings** switches, off by default. All stay on the iPhone: no audio, voice print or
transcript leaves it, and there is no remote model. Speakers in meetings, Live meeting notes, Live transcript and
Pause meetings are read when Record is pressed; Meeting widget and Import audio and video apply at once; summary
templates and chat show on a finished meeting's page. Without Apple Intelligence, or in a language it doesn't
write, Live meeting notes, Summary templates and Chat with a meeting are greyed out in Labs and the meeting page
says why instead of offering them.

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

### Pause meetings

Adds **Pause** and **Resume** to a meeting: on the Meetings page, in the Live Activity (Lock Screen and Dynamic
Island), through **Pause meeting**, **Resume meeting** and **Pause or resume meeting** (Shortcuts, Siri) and the
Control Center control `HushrelayMeetingPauseControl`. Each reaches `MeetingController` through
`HushrelayMeetingCommandBus`. Resume is an `AudioRecordingIntent`, as Record is, so it starts the microphone again
from the Lock Screen without opening Hushrelay.

1. **Nothing is heard while paused.** Pause ends the turn being written (its audio is transcribed and deleted as
   usual), removes the microphone tap, stops the engine and lets go of the audio session, so iOS shows no
   microphone in use. Resume starts them again; the tap is built outside the main actor as at Record. Turns still
   to hear when the microphone stops are heard under the background time iOS gives any app, as at Stop, so a
   pause from the Lock Screen doesn't leave their audio on disk until Resume.
2. **Two causes, one state machine.** `MeetingPauseState` keeps the person's Pause apart from a call or another
   app taking the microphone; the microphone runs only when neither holds. A call that ends never resumes a
   meeting paused by hand. Pausing during a call keeps it paused after the call. A call that ends without iOS
   saying to resume leaves the meeting paused, and Resume tries the microphone. A Resume while a call still has
   the microphone fails, says so, and waits for the call to end.
3. **The time counts only recorded time.** `MeetingClock` stops during a pause, by hand or by a call, so the
   timer on the page, in the Live Activity and in the widget, the lines' times, the bookmarks and the meeting's
   `durationMs` all count recorded time. The audio thread times each turn from the same clock
   (`MeetingSharedClock`). Without this lab the clock runs through a call, as before.
4. **Limits.** A paused meeting still ends after 6 hours from Record. While paused with Hushrelay in the
   background, iOS may suspend Hushrelay (no audio session holds it); Resume from the Live Activity wakes it. If
   iOS ends Hushrelay while paused, the meeting is cut short and keeps its lines, as any meeting is.

### Live transcript

While a meeting records and Hushrelay is on screen, the Meetings page shows the cleaned lines heard so far
(`MeetingLiveTranscriptCard`), newest at the bottom, with speaker labels where Speakers in meetings gave them. A
line appears when its turn is transcribed, after a pause in speech. The card says where it stands
(`MeetingLiveTranscriptStatus`): listening, transcribing what was just said, or catching up with how many turns are
still to transcribe (after Hushrelay was in the background, say), or paused. Each line is one VoiceOver element
(time, speaker, text), and the status line updates for VoiceOver. The transcript is never on the Lock Screen, in
the Live Activity or in a widget.

### Meeting widget

A Home Screen widget (small, medium) and a Lock Screen widget (rectangular, circular), `HushrelayMeetingWidget`:
**Record meeting** (`Button(intent: StartHushrelayMeetingIntent())`, which starts the microphone without opening
Hushrelay), the meeting being recorded with its timer and **Stop** (or **Resume** while paused), and the last
meeting's start, length and state. The widget reads only the App Group snapshot Hushrelay writes
(`HushrelayMeetingWidgetSnapshot` in `group.dev.hushrelay`, `MeetingWidgetSync`), never the meetings themselves,
and the snapshot holds no transcript or summary. Reading the App Group's defaults is a required-reason API, so
the widget extension declares it in its own privacy manifest (`HushrelayWidgets/PrivacyInfo.xcprivacy`, `1C8F.1`),
as the share extension does. With the lab off Hushrelay writes an empty snapshot and the widget
asks for it to be turned on. The last meeting's title shows on the Home Screen, hidden while the iPhone is locked
(`privacySensitive`, which covers StandBy), and on the Lock Screen only after **Meeting titles on the Lock Screen**
is turned on. If Hushrelay ends during a meeting, the widget's timeline goes back to Record 6 hours after the
start (`HushrelayMeetingWidgetTimeline`), and the next launch writes the snapshot again.

### Import audio and video

`MeetingMediaImporter` turns audio and video files into meetings on this iPhone. The switch lives in the
App Group (`MeetingMediaImportSettings`, `meetings.labs.mediaImport`) so the share extension reads it too.
Turning it off stops the import and deletes the files waiting.

1. **Arrival.** Three ways in, all of them sound or video only (`MeetingMediaKind`: `public.audio`,
   `public.movie`):
   - **Import audio or video…** on the Meetings page (`fileImporter`, several files at once). Each file is
     read where it is, under its security scope, and never copied.
   - **Open in Hushrelay** (`CFBundleDocumentTypes` Audio and Video, rank Alternate). iOS hands over its own
     copy in the Inbox (`LSSupportsOpeningDocumentsInPlace` stays NO for the Hushrelay file types). Hushrelay
     moves that copy into the hand-off on Transcribe and deletes it on Cancel. It never deletes or moves a file
     outside its Inbox.
   - **Share to Hushrelay** from Voice Memos, Files and other apps: the `HushrelayShare` extension
     (`dev.hushrelay.ios.share`). It takes up to 20 audio or video files, shows the consent line, and on
     **Add to Hushrelay** moves each file the system gives it into the App Group (`MeetingMediaHandoff`,
     `group.dev.hushrelay/MeetingMediaInbox/<id>/`, excluded from backup, protected until first unlock). It
     never reads a file into memory or loads a speech model (an extension has about 120 MB), and it can't
     open Hushrelay. Shared files join the queue the next time Hushrelay comes to the front. With the lab
     off it says so and takes nothing.
2. **Review.** Picked and opened files show a sheet first: the files, what happens to them, and the consent
   line ("Only transcribe recordings you're allowed to…"). Nothing is transcribed before **Transcribe**.
   The share extension and the shortcut's description carry the same line.
3. **Queue.** One file at a time, oldest first, each once, at most 50 waiting (`MeetingMediaQueue`). Between
   turns the import waits while dictation records or transcribes, or a meeting is being recorded
   (`MeetingController.speechModelIsFree`). It uses the meeting's own `MeetingTranscribing` engine, so a
   second model is never loaded. The run is a `BGContinuedProcessingTask` on iOS 26
   (`MeetingSummaryRun(.mediaImport)`, identifiers `<bundle id>.meeting-import.*`) with progress shown, or the
   usual half minute before it. A file cut off by iOS waits for the next time Hushrelay is open and starts
   again from its beginning. **Stop importing** drops the file being read and everything waiting.
4. **Read.** `MeetingMediaTranscription` checks the file first (`MeetingMediaCheck`): missing, a folder, not
   audio or video, in iCloud and not downloaded (it asks iCloud for it and waits up to 10 minutes),
   copy-protected, a video without sound, unreadable, empty, or longer than 24 hours. Each problem is
   reported in words with the file's name. `MeetingMediaDecoder` then reads the first sound track with
   `AVAssetReader` in steps of at most 20 s, at the file's own rate and up to two channels.
   `StreamingAudioResampler` turns that into 16 kHz mono, and `MeetingTurnWriter` cuts it into turns, timed
   from the file's first frame instead of the clock. Each turn is transcribed and deleted at once, as when
   recording. Only one turn exists as audio at a time.
5. **The meeting.** It is named after the file, starts at the recording's own creation date from its metadata
   (Voice Memos and the Camera write one; otherwise the time of import) in this iPhone's time zone, and is
   marked **Transcribed from a file** (`StoredMeeting.fromMedia`). It is saved `queued`, and its summary is
   written as after Stop. A file with no speech in it adds no meeting.
6. **Leftovers.** Copies a quit or a crash left behind are deleted without anyone asking. A hand-off folder
   with no manifest (the share extension or Hushrelay ended while a file was moving in) goes once it is an
   hour old, each time Hushrelay comes to the front (`MeetingMediaHandoff.sweepAbandoned`). At launch a
   shortcut's temporary file (`tmp/HushrelayIntentFiles`, `MeetingIntentFile.sweep`), turn audio
   (`tmp/HushrelayMeetingAudio`) and Inbox copies that arrived over an hour ago (`HushrelayInbox.sweep`) go
   too. An Inbox copy's age is counted from when iOS added it, never from its modification date: the copy
   keeps the original's dates, so an older recording opened from a cold start would otherwise be deleted
   before its review sheet. Coming to the front also starts a queue that was left waiting again, picked
   files included.

**Shortcuts.** Both actions refuse with a clear message while the lab or Meetings is off, and neither is a
suggested App Shortcut.
- **Transcribe audio file** takes an `IntentFile` (audio or video) and an **Include timestamps** option. Up to
  five minutes of sound is transcribed while the shortcut waits, under a 25 s deadline
  (`MeetingMediaIntentPlan`, `MeetingMediaDeadline`). A longer file, a file that arrives while the model is
  busy, or one that runs out of time is staged in the hand-off. The shortcut returns no value and says the
  file will be transcribed the next time Hushrelay is open.
- **Get last transcript** returns the transcript finished last (`MeetingLastTranscript`: a meeting just
  stopped or a file just transcribed).

Both return a `HushrelayTranscriptEntity`. Its **Text** and **File** (the same text as a `.txt` file) give
text or file output, and as text it is the transcript itself (`Transferable`).

### Export, search and tags

Four more Settings › Labs › **Meetings** switches, off by default. None of them sends anything anywhere.

- **Export as text and subtitles.** A finished meeting's **Export…** picks the meeting file or Markdown (with YAML
  front matter), plain text, text with timestamps, text with speakers (only when a line has a speaker), SRT or
  WebVTT, and shares it through `ShareLink` (`MeetingTextExport`, a `Transferable` file). **Export meetings…** on
  the Meetings page exports several finished meetings in one format, one file each. The text is the transcript the
  person is reading (cleaned, or as heard) under the labels shown here (`Speaker 2`, a name, "(you)"). The bytes
  come from `HushrelayMeetingExport`, a port of the desktop's `src/meeting/export_formats.rs` held to the shared
  cases in `tests/fixtures/hushrelay-meeting/export/` (`HushrelayMeetingExportTests`), so the same meeting exports
  the same file on the Mac, the iPhone and Android. Files are named from the UTC start, never the title, and are
  written to a private temporary folder deleted when the sheet closes.
- **Search meetings.** A search field on the Meetings page (`.searchable`) finds the query in titles, speakers,
  tags, summaries (with decisions and next steps) and transcripts, cleaned and as heard, ignoring case and accents
  and matching literally (`MeetingSearch`). Each result shows where it matched with the match in bold. Nothing is
  indexed: no Core Spotlight, no system search.
- **Tags and bookmark labels.** A meeting's **Tags** row edits its tags (the desktop's rules from
  `src/meeting/tags.rs`, ported as `HushrelayMeetingTags` and held to `tags.json`: one line, at most 64 characters,
  each tag once ignoring case, at most 20), with tags used before offered again. The Meetings page filters by
  tag. Tapping a bookmark labels it (one line, at most 120 characters). Tags and labels travel in version 2 of the
  file (`tags`, `moments[].text`), which every Hushrelay reads.
- **Save Markdown to a folder.** The person picks a folder in Files (`fileImporter`); Hushrelay keeps a
  security-scoped bookmark to it and writes each finished meeting there as Markdown, again whenever it changes
  (summary, tags, labels), through `NSFileCoordinator`. It never reads or deletes anything else in the folder. The
  file's name is the export's with eight hex digits of the meeting id's SHA-256 before the extension
  (`hushrelay-meeting-20260921-1421-3fa9c2d1.md`), so two meetings started in the same minute each keep their own
  file and a changed meeting replaces only its own.

### Summary templates

**Summarize again as…** writes a finished meeting's summary again with a preset (`MeetingPreset`: general,
one-on-one, stand-up, interview, lecture, sales call, brainstorm) or a saved prompt (`MeetingRecipe`, at most
20, each a name and up to 500 characters, kept in this app's defaults and never exported). A template adds one
line on what to look for to the map and fold instructions and describes each stretch's summary its own way
(the notes' schema is a `DynamicGenerationSchema` built per template). Decisions and next steps mean the same
in every template, so the file and the owner checks (`MeetingAttribution`) are unchanged. The old summary stays
until the new one is written: when the model writes none (it refuses, is busy or has gone), nothing is saved and
the page says the summary was kept. Writing again never changes the meeting's chapters, which may be the live
ones. The template is kept with the meeting (`StoredMeeting.summaryTemplate`, a recipe
whole, on this iPhone only), and with the lab on its name is the file's `templateName` (a preset's English name,
as on the Mac, or a saved prompt's own; `tests/fixtures/hushrelay-meeting/template-name.json`). A summary
written again with no template, or with the lab off, names none. With the lab on, Labs › Meetings ›
**Default template** (`MeetingTemplateDefault`, general until changed) is what summaries written after Stop,
**Write the summary now** and **Summarize on this iPhone** use; a saved prompt is read as it is now, and one
deleted since reads as general. With the lab off every summary is general.

### Chat with a meeting

**Ask about this meeting** opens a sheet that asks Apple's on-device model about the meeting (`MeetingChat`).
Lines are numbered `L1`… in transcript order. Each question gets a fresh `LanguageModelSession` with two tools,
`searchMeeting` (lines sharing the question's rarest words, Chinese, Japanese and Thai matched by character
pairs) and `readLines` (a range by number). The reading budget is the model's context less the instructions,
the question, the tools and 600 tokens for the answer, counted as the summarizer counts (a token a character
for Chinese, Japanese, Korean and Thai). A meeting that fits is put in the prompt whole; otherwise each tool
call returns at most 900 tokens and the tools stop when the budget is spent (`MeetingChatReader`). Every
sentence of the answer must cite L numbers, and code keeps a citation only when that line exists and a tool (or
the prompt) showed it for this question; a sentence left with none is dropped and counted
(`MeetingChatAnswer.verified`). A hot iPhone or Low Power Mode holds questions, and leaving Hushrelay cancels
one in flight. Questions and answers are never saved: closing the sheet forgets them. How well the small model
uses the tools, and the answers' quality, are untested on a device with Apple Intelligence.

## Not built yet

`merge.json` / `write.json` shared cases, and speaker turns (diarization) in the file (version 3, draft).
