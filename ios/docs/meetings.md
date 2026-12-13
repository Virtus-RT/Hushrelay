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

## Labs

Two Settings › Labs › **Meetings** switches, off by default and read when Record is pressed. Both stay on the
iPhone: no audio, voice print or transcript leaves it, and there is no remote model.

### Speakers in meetings

`MeetingDiarizer` tells voices apart on one microphone, keeping the Mac's privacy invariant
(`src/meeting/speakers/diarize/mod.rs`): **voice prints live only in RAM**.

1. Chunks are cut shorter (4 to 15 s, `MeetingChunker.speakers`) so most lines hold one voice; a line is
   labelled whole, since the recognizer gives no word timings.
2. While a chunk's WAV still exists, `SpectralVoiceEmbedder` reads it into memory and takes one print per 1.5 s
   window (mel-cepstral coefficients 1 to 19, their mean and spread; Accelerate on the CPU, no model file, no
   download, so it runs with the screen locked). The samples are zeroed and the chunk is deleted as before.
3. Live, each line joins the nearest running voice, measured in units of how much one voice varies within a
   line; a line far from every voice starts a new one (`Speaker 1` is the first heard).
4. At Stop, every line's prints are clustered together (channel-debiased, average linkage), every line is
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
`L# [mm:ss] A: text` lines with a legend in the instructions ("A is Maya, who recorded this meeting"; `?` is a
line nobody could be sure of). A run-time schema (`DynamicGenerationSchema`) limits each next step's `owner` to
the legend's letters or `unassigned` and asks for the L number that commits it. `MeetingAttribution` then keeps an
owner only when that line exists and its speaker is that owner, or names them (they were addressed); otherwise
the next step stays unassigned. Renaming a voice later relabels the owners written with its old label.

### Live meeting notes

While a meeting records and Hushrelay is **on screen**, `MeetingLiveRunner` asks Apple's on-device model about each
3 minutes of new lines (at least 40 new words, newest 3,600 characters, at most 24 passes an hour, backing off a
minute per failure). Chapters follow the Mac's two-pass rule (`src/meeting/chapters.rs`): a new topic opens a
chapter only when the next pass departs too and the current chapter has lasted 90 s. Decisions and next steps
are gathered without owners (owners are checked only after Stop). Going to the background, a serious or critical
thermal state, or Low Power Mode cancels a pass in flight; its lines stay unread and are caught up on return.
Without Apple Intelligence it never runs and says why. Confirmed chapters are saved with the meeting as they
arrive, and at Stop two or more live chapters replace the stretch-by-stretch ones.

## Not built yet

Opening a `.hushrelaymeeting` file on the iPhone (the review sheet, Add, Undo, the `dev.hushrelay.meeting`
document type) and `merge.json` / `write.json` shared cases: the reader already implements the whole of step 1 to
19 of the spec. The exported type `dev.hushrelay.meeting` is declared so the share sheet names the file's type.
