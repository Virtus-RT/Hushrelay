# Hushrelay meeting file (`.hushrelaymeeting`), versions 1 and 2

A Hushrelay meeting file carries **one recorded meeting** from one Hushrelay to another: the Mac,
Windows or Linux app, Hushrelay for iPhone and Hushrelay for Android. It holds when the meeting was, how long
it ran, which device recorded it, the transcript as heard (**raw**) and the same transcript with
the fillers taken out (**cleaned**), a summary with its decisions and next steps, and the chapters. It
holds **no audio**. Any Hushrelay can write one. Any Hushrelay can open one. The person moves it themselves
(AirDrop, Files, Messages, email, a USB stick, Nearby Share). Nothing is sent anywhere by Hushrelay.

This page is the whole contract, and it is written in the shape of [`hushrelay-words.md`](hushrelay-words.md). The
apps implement it separately and prove they agree with the shared cases in
[`tests/fixtures/hushrelay-meeting/`](../../tests/fixtures/hushrelay-meeting/). Version 1 is frozen
once this page merges: a change that a version 1 reader would misread needs a new `format` name, and
anything else is a new `version` (see [Versions](#versions)).

## In one minute

- One UTF-8 JSON object, at most **16 MiB**, extension **`.hushrelaymeeting`**.
- `"format": "hushrelay.meeting"`, `"version": 1`, and an `id`, a `start` and a `durationMs` that
  place the meeting. Everything else is optional for a reader: `madeBy`, `title`, `device`,
  `segments`, `summary`, `summarizer`, `chapters` and more.
- A reader **refuses** a file that isn't one (too large, not UTF-8, not JSON, too deeply nested, a key
  repeated, another format, a bad version, no usable id, start or duration) and keeps nothing.
- Otherwise it **reads what it can**. Each entry that breaks a rule is **skipped** with a reason from a
  fixed list, and the rest is read.
- Nothing is added until the person has seen the **review sheet** and tapped Add. A meeting is added
  **whole, as a new meeting**. It never merges into one already there, and it never replaces one the
  person recorded.
- **No audio, ever.** A phone records the microphone and keeps no audio by default. The file has no place for any.

## Why JSON, and why it looks like this

- **It is the same choice as the words file.** The desktop reads it with `serde_json`, the iPhone with
  Foundation's `JSONSerialization` and Android with the small strict parser grown from the words reader, each
  after the check pass below. A person can read it in a text editor, and
  [`hushrelay-meeting.schema.json`](../../tests/fixtures/hushrelay-meeting/hushrelay-meeting.schema.json) checks
  what a writer outputs.
- **It follows what the Mac stores**, so a phone meeting opens on the desktop and the other way round.
  A Mac meeting is a folder (`manifest.json`, `transcript.ndjson`, audio tracks). The file is its
  portable part:

  | In the file | On the Mac today | Notes |
  | --- | --- | --- |
  | `id` | the folder name and `manifest.id` (`<start ms>-<process id>`) | a phone writes a UUID |
  | `start.utcMs` | `manifest.created_at_ms` | the Mac keeps no time zone: it reads the computer's zone when it lists |
  | `start.offsetSeconds`, `start.timeZone` | none | new: **a phone must carry the zone it was in** |
  | `durationMs` | `manifest.duration_ms`, else the last line's end | |
  | `title` | the shown title (`display_title`) | the Mac's title source is not carried |
  | `callApp` | `manifest.app` (`Zoom`) | desktop only |
  | `segments[].text` | `transcript.ndjson` `text` (what the recognizer heard, after echo removal) | the **raw** transcript |
  | `segments[].cleaned` | none: the Mac does not clean meeting text | new, see [Raw and cleaned](#raw-and-cleaned) |
  | `segments[].source` | `source` (`system`, `microphone`) | a phone adds `room` |
  | `segments[].startMs`, `endMs`, `speaker` | `start_ms`, `end_ms`, `speaker` | |
  | `speakers` | `manifest.speakers` | named remote speakers, when there are any |
  | `summary.text` | `manifest.notes.summary` (at most two sentences) | |
  | `summary.decisions`, `summary.nextSteps` | none: the Mac dropped them and reads old ones as joined text | new |
  | `summary.generatedAtMs`, `summary.excerpted` | `notes.generated_at_ms`, `notes.excerpted()` | |
  | `summarizer` | `notes.written_by` (`apple_intelligence`, `opencode` and its `provider/model`) | |
  | `chapters` | `manifest.chapters` (`title`, `summary`, `start_ms`) | |
  | `chaptersRefined` | `manifest.chapters_refined` | |
  | `device` | none | new |
  | not carried | audio tracks and their gaps, echo counts, speaker voiceprints, the calendar event and attendees, export and notes-file paths and hashes, retention | see [Not in version 1](#not-in-version-1) |

## The file

```json
{
  "format": "hushrelay.meeting",
  "version": 1,
  "madeBy": {"app": "Hushrelay for iPhone", "version": "1.0.0"},
  "id": "4f6c1e2a-8d3b-4c55-9a1e-2b7f0c9d1e11",
  "title": "Roadmap review",
  "start": {"utcMs": 1790000500000, "offsetSeconds": 3600, "timeZone": "Europe/Oslo"},
  "durationMs": 65000,
  "device": {"kind": "iphone", "model": "iPhone17,1", "os": "iOS 26.1"},
  "cleanup": {"method": "rules"},
  "segments": [
    {"startMs": 0, "endMs": 5000, "source": "room",
     "text": "So um let's review the roadmap for the, the desktop app.",
     "cleaned": "So let's review the roadmap for the desktop app."}
  ],
  "summarizer": {"engine": "appleFoundationModels"},
  "summary": {
    "text": "The team reviewed the desktop roadmap and agreed on the order of work.",
    "decisions": ["Ship the keyboard first."],
    "nextSteps": [{"text": "Write the spec", "owner": "Maya"}, {"text": "Book a design review"}],
    "generatedAtMs": 1790000600000,
    "excerpted": false
  },
  "chapters": [{"title": "Roadmap", "summary": "Priorities for the desktop app.", "startMs": 0}],
  "chaptersRefined": true
}
```

| Field | Required | What it is |
| --- | --- | --- |
| `format` | yes | Exactly `"hushrelay.meeting"`, case included. |
| `version` | yes | A whole number, at least 1. This page is versions 1 and 2. |
| `id` | yes | The meeting's identity, 1 to 64 characters: ASCII letters and digits first, then letters, digits, `.`, `_` or `-`. A phone writes a lowercase UUID; the Mac writes its folder name. It is how Hushrelay knows it has seen this meeting. Never a path (see [What a reader must never do](#what-a-reader-must-never-do)). |
| `start` | yes | `{utcMs, offsetSeconds, timeZone}`. `utcMs` is Unix milliseconds, a whole number from 0 to 4,102,444,800,000 (year 2100): the instant **Record** was pressed. `offsetSeconds` is the whole-number UTC offset **at that instant**, within ±64,800 (±18 h), so the local date and time can be shown without a time zone database. `timeZone` is optional: an IANA name such as `Europe/Oslo`, 1 to 64 characters of ASCII letters, digits and `_ + - /`. A reader never looks it up to change the instant; it may use it to show the zone's name. A name it doesn't know is not an error. |
| `durationMs` | yes | Whole milliseconds the recording ran, 0 to 172,800,000 (48 h). |
| `madeBy` | no | `{app, version}`, both strings: which Hushrelay wrote the file. It is shown as the file's claim, never trusted. |
| `title` | no | The name the meeting is shown by, at most 200 characters. When it is missing the reader shows the start time. |
| `device` | no | The device that **recorded**: `{kind, model, os}`. `kind` is one of `mac`, `windows`, `linux`, `iphone`, `ipad`, `android`. `model` is the hardware model (`iPhone17,1`, `Pixel 9`, `MacBookPro18,3`), `os` the system and version (`iOS 26.1`, `Android 16`), each at most 64 characters. **Never the name the person gave the device** ("Maya's iPhone"): a writer doesn't have it in the file, and a reader that sees a `name` skips it as `unknownField`. |
| `callApp` | no | The call app the desktop detected (`Zoom`), at most 64 characters. A phone leaves it out. |
| `cleanup` | no (writers always write it) | `{method}`: `rules` when the writer cleaned the text with its deterministic rules (iPhone's `TranscriptCleanup`, Android's `SpokenCleanup`), `none` when it did not clean it. A missing or unreadable one reads as `unknown`. |
| `speakers` | no | The remote speakers a desktop meeting could name: a list of `{id, name}`, at most 64. `id` is `s` and a number from 1 (`s1`, at most 6 digits, no leading zero). `name` is at most 64 characters. A segment's `speaker` is an id in this list. |
| `segments` | no | The transcript, a list of the lines below, in the writer's order (the Mac interleaves its two tracks by start time). A missing list is an empty one. |
| `summarizer` | no (writers always write it) | `{engine, model}`: which summarizer produced `summary`. `engine` is `appleFoundationModels` (Apple's on-device model), `geminiNano` (Gemini Nano through AICore), `opencode` (desktop only, with `model` as `provider/model` when Hushrelay named it, at most 128 characters) or `none` (nothing summarized this meeting). Missing reads as `none` when there is no summary and as `unknown` when there is one. An engine this version does not list reads as `unknown` and the summary stays. |
| `summary` | no | The summary below. Only a writer whose `summarizer.engine` is not `none` writes one. |
| `chapters` | no | The topics, in time order, at most 200: `{title, summary, startMs}`. |
| `chaptersRefined` | no | `true` when the chapter boundaries were corrected over the whole transcript after the recording stopped. Default `false`. |

A segment:

| Field | Required | What it is |
| --- | --- | --- |
| `startMs`, `endMs` | yes | Whole milliseconds from the start of the recording, 0 to 172,800,000, with `endMs` not before `startMs`. |
| `source` | yes | `microphone` (the recording device's microphone: on the Mac, **You**), `system` (everyone else on the call, from the computer's audio: **Them**) or `room` (**one** microphone that heard everyone: a phone, or an imported audio file). A desktop labels `room` lines **Speaker**, as it does an imported file's one track. |
| `text` | yes | The **raw** line: what the recognizer heard, with its punctuation, before any cleaning. At least one letter or digit. |
| `cleaned` | yes for a writer | The same line after the writer's cleaning: fillers and false starts removed, spacing and capitals fixed. May be empty when the line was only fillers. |
| `speaker` | no | An id from `speakers`. |

The summary:

| Field | What it is |
| --- | --- |
| `text` | The summary, at most 4,000 characters. The Mac writes at most two sentences. |
| `decisions` | A list of decisions, at most 50, each a string of at most 500 characters. |
| `nextSteps` | A list, at most 50, of `{text, owner}`. `text` is at most 500 characters. `owner` is optional: who it falls to, at most 64 characters, a name as the meeting spoke it. |
| `generatedAtMs` | Unix milliseconds when the summary was written (optional). |
| `excerpted` | `true` when a long meeting was summarized from an excerpt and not all of it (optional). |

A reader must not assume a decision or next step is true, complete or assigned to a real person: they are a
model's output (see [Disclosure](#disclosure)).

### Raw and cleaned

**Both are always kept.** The raw `text` is what the recognizer heard. The `cleaned` text is the same line after the
writer's cleaning, never instead of it. A reader that shows one transcript shows `cleaned`, and one search or
export keeps `text`. Lines pair up one to one, so a cleaned line can never drift from its raw line.

- A writer that does not clean (today the Mac, which stores meeting text as heard) writes `cleaned` equal to `text`
  and `cleanup.method` `none`.
- A phone that cleans with its rules writes `cleanup.method` `rules`. Its raw text is the recognizer's output
  joined per segment. It is **not** the cleaned text.
- A reader never produces `cleaned` by cleaning `text` itself: a missing `cleaned` is a `badField` and reads as
  the raw text.
- Cleaning only removes or fixes. It does not translate or summarize.

### Limits

| What | Limit | Counted as |
| --- | --- | --- |
| The file | 16 MiB (16,777,216 bytes) | bytes, before anything else |
| Nesting | 8 levels (the top object is level 1) | `{` and `[` outside strings |
| `segments` | 10,000 | entries read so far |
| `text` and `cleaned` | 4,000 characters each | Unicode code points, after cleaning |
| All `text` and `cleaned` together | 2,000,000 characters | code points of the segments read so far |
| `speakers` | 64, each `name` at most 64 | entries read so far |
| `decisions`, `nextSteps` | 50 each; 500 characters per item; `owner` 64 | |
| `summary.text` | 4,000 characters | |
| `chapters` | 200; `title` 120, `summary` 500 | |
| `title` | 200 characters | |
| `device.model`, `device.os`, `callApp`, `madeBy.app` | 64 characters | |
| `madeBy.version` | 32 characters | |
| `summarizer.model` | 128 characters | |

A 10,000-segment, 2,000,000-character meeting is about 20 hours of speech. A 2-hour meeting is about
100,000 characters of raw and cleaned text together. A file at every limit, written in 4-byte characters, is
about 8 MiB of text plus the structure and the summary, so a writer that keeps to the limits always fits in
16 MiB. The suite checks that sum.

## Cleaning text

Every string is cleaned before it is checked, compared or kept. The steps are the words file's
([`hushrelay-words.md`, Cleaning text](hushrelay-words.md#cleaning-text)) and are the same on every platform:
Unicode NFC; the White_Space set (U+0009–U+000D, U+0020, U+0085, U+00A0, U+1680, U+2000–U+200A, U+2028, U+2029,
U+202F, U+205F, U+3000, never a platform's own test); the same hidden characters; code points as the unit of
length; a letter or digit is Unicode general category L or N; and the comparison **key** (the cleaned text, fully
lowercased, with final sigma `ς` replaced by `σ`). The meeting file has two kinds of string:

- **Line strings** (`title`, `madeBy`, `device`, `callApp`, `summarizer.model`, `speakers[].name`,
  `nextSteps[].owner`, chapter `title` and `summary`, `start.timeZone`): whitespace runs become one space and
  the ends are trimmed.
- **Body strings** (`text`, `cleaned`, `summary.text`, `decisions`, `nextSteps[].text`): never trimmed or
  collapsed. CR LF and a lone CR become LF, and nothing else changes. Body strings may keep LF and TAB.
  Everything else in U+0000–U+001F and U+007F–U+009F is a hidden character.

An entry or field that still holds a hidden character after cleaning is skipped as `hiddenCharacters`. Nothing is
removed silently. Zero-width non-joiner U+200C and joiner U+200D are allowed.

## Reading, step by step

A reader takes the file's bytes and produces a **result**:

- **refused**, with one reason; or
- **read**, with: the version, and whether it is newer than the reader; `madeBy`; the meeting (`id`, `start`,
  `durationMs`, `title`, `device`, `callApp`, `cleanup`, `speakers`, `segments`, `summarizer`, `summary`, `chapters`,
  `chaptersRefined`), cleaned as above; and every part it skipped, as `{path, reason}`.

A refused file is never shown entry by entry and nothing of it is kept.

1. **Larger than 16 MiB:** refuse, `tooLarge`, before reading it. With a stream of unknown length, read at most
   16 MiB + 1 byte.
2. A UTF-8 byte order mark (EF BB BF) at the very start is dropped.
3. **Not valid UTF-8** (any bad byte, an overlong form, a surrogate encoded in UTF-8, or UTF-16): refuse, `notUTF8`.
4. **Empty, or only spaces, tabs and line breaks:** refuse, `empty`.
5. **The check pass.** One walk over the text, before any parser builds values. It refuses with the first of these
   problems it meets: `tooDeep` (more than 8 levels of `{` or `[` outside strings; the walk never recurses
   past that, so 10,000 levels can't exhaust a stack), `duplicateKey` (an object that repeats a key, comparing keys
   after decoding escapes), `notJSON` (anything RFC 8259 doesn't allow: no comments, trailing commas, single quotes
   or unquoted keys, `NaN` or `Infinity`, leading zeros, a raw control character inside a string, a `\u` escape for a
   lone surrogate, or a second value; and, for this format, a number a 64-bit float can't hold, wherever it is).
   A repeated key is met at its second appearance, a too-deep file at the bracket that goes past 8. A file with
   two problems is refused for the earlier one.
6. **The top level isn't an object:** refuse, `notAnObject`.
7. **`format` isn't the string `"hushrelay.meeting"`:** refuse, `notHushrelayMeeting`. A words file or a typing config
   is refused here.
8. **`version` is missing, not a number, not whole, or below 1:** refuse, `badVersion`. `1.0` counts as 1.
9. **`id`, `start` or `durationMs` missing or breaking its rule above** (an `id` that isn't a string of the allowed
   shape; a `start` that isn't an object, or whose `utcMs` or `offsetSeconds` is missing, not whole or out of range;
   a `durationMs` that isn't a whole number in range): refuse, `badMeeting`. Without them a library can't place the
   meeting.
10. **Top-level keys this version doesn't know:** skipped as `unknownField` (path: the key). Inside `start`,
    `madeBy`, `device`, `cleanup`, `summarizer`, `summary`, a segment, a speaker, a chapter and a next step the same
    rule applies, with the path `device.name`, `segments[0].confidence`. An **`audio` key is unknown**: nothing in a
    meeting file is audio, and a reader never follows or fetches what it holds.
11. **`start.timeZone`** that isn't a string of the allowed shape: `badField`, left out.
12. **`title`**, **`callApp`**, each **`madeBy`** field and each **`device`** field: a string that is empty, too
    long, or holds hidden characters (a `title` also: with no letter or digit) is `badField` and left out; a `device.kind` not in the list is `badField`. A
    `madeBy` or `device` that isn't an object is `badField`.
13. **`cleanup`**: an object whose `method` is `rules` or `none`; anything else is `badField` and reads as `unknown`.
14. **`speakers`**, if present and a list (otherwise `badPart`). For each entry the first rule that applies decides:
    the list already holds 64 → `overLimit`; not an object, or `id` or `name` missing, not a string, or an `id`
    that isn't `s` and a number → `badEntry`; hidden characters, no letter or digit, over 64 characters in the name
    → `hiddenCharacters`, `noLetters`, `tooLong`; an id already read → `duplicate`; otherwise read.
15. **`segments`**, if present and a list (otherwise `badPart`). For each entry, in order, the first rule that
    applies decides:
    1. the part already holds 10,000 segments → `overLimit`, with no other check;
    2. not an object, or `startMs` or `endMs` missing or not whole numbers, or `source` or `text` missing or not strings
       → `badEntry`;
    3. a `source` that isn't `system`, `microphone` or `room` → `badEntry`;
    4. hidden characters in `text`, or in `cleaned` when it is a string → `hiddenCharacters`;
    5. no letter or digit in `text` → `noLetters`;
    6. `text` or `cleaned` over 4,000 characters → `tooLong`;
    7. `endMs` before `startMs`, or either over 172,800,000 → `badTiming`;
    8. the same `source`, `startMs` and `endMs` as a segment already read → `duplicate`. The same span on **another**
       source is not a duplicate;
    9. adding its `text` and `cleaned` would take the total past 2,000,000 characters → `overLimit`;
    10. read. Then: a `cleaned` that is missing or not a string is `badField` (path `segments[7].cleaned`) and the
        segment reads with `cleaned` equal to `text`; a `speaker` that isn't an id in `speakers` is `badField` and is
        left out; any other key is `unknownField`.
16. **`summary`**, if present and an object (otherwise `badPart`). `text` that is missing, not a string, has no letter
    or digit, is too long or holds hidden characters is `badField` and reads as empty. `decisions` and `nextSteps`, if
    present and lists (otherwise `badPart`), for each item: the list already holds 50 → `overLimit`; a decision that
    isn't a string, or a next step that isn't an object with a string `text` → `badEntry`; then
    `hiddenCharacters`, `noLetters`, `tooLong`; the same key as an item already read (a step's key is its `text`)
    → `duplicate`. A next step's `owner` that isn't a usable string is `badField` and the step reads without it.
    `generatedAtMs` that isn't a whole number in range and `excerpted` that isn't a boolean are `badField`.
17. **`summarizer`**: an object. An `engine` that is missing or not in the list is `badField` and reads as `unknown`.
18. **`chapters`**, if present and a list (otherwise `badPart`). For each entry: the list already holds 200 →
    `overLimit`; not an object, or `title` or `startMs` missing or of the wrong type → `badEntry`;
    `hiddenCharacters`, `noLetters` or `tooLong` in the title; `startMs` over 172,800,000, or not later than the
    chapter before it that was read → `badTiming`; read. A `summary` that is not a string, or is too long or holds hidden characters, is `badField` and
    reads as empty; an empty one is fine.
19. **`chaptersRefined`** that isn't a boolean: `badField`.

Paths name the place in the file: `segments[3]`, `segments[3].speaker`, `summary.nextSteps[0].owner`,
`chapters[2]`, `device.kind`, `start.timeZone`, `madeBy.app`, `colors`. Unknown fields inside a skipped entry are not
listed.

### Reasons

| Refusals (nothing is kept) | |
| --- | --- |
| `tooLarge` | over 16 MiB |
| `notUTF8` | not UTF-8 |
| `empty` | nothing but whitespace |
| `tooDeep` | nested more than 8 levels |
| `duplicateKey` | an object repeats a key |
| `notJSON` | not strict JSON |
| `notAnObject` | the top level isn't an object |
| `notHushrelayMeeting` | `format` isn't `hushrelay.meeting` |
| `badVersion` | `version` isn't a whole number ≥ 1 |
| `badMeeting` | no usable `id`, `start` or `durationMs` |

| Skips (the rest is read) | |
| --- | --- |
| `badPart` | `segments`, `speakers`, `chapters`, `summary`, `decisions` or `nextSteps` isn't the right shape |
| `badEntry` | an entry of the wrong shape |
| `badField` | an optional field of the wrong shape (only that field is dropped) |
| `unknownField` | a key this version doesn't know (ignored) |
| `hiddenCharacters` | see [Cleaning text](#cleaning-text) |
| `noLetters` | no letter or digit, or empty |
| `tooLong` | over its character limit |
| `badTiming` | a segment or chapter out of range, backwards or out of order |
| `duplicate` | a key already read |
| `overLimit` | past a count or the total text |

These names are stable identifiers for tests and logs. The words a person sees are each app's own.

## Versions

- A reader reads any `version` ≥ 1. For one newer than it knows (today: above 2) it reads the fields it knows, lists the rest as
  `unknownField`, and the review sheet says the file was made by a newer Hushrelay.
- So a later version may only **add** fields. A field it adds must be safe to ignore: dropping it must leave a
  meeting that still means what it says. A change that would make a version 1 reader misread a file needs a new
  `format` name, which version 1 readers refuse.
- Writers write `"version": 1`, or `"version": 2` for a file that holds a [version 2](#version-2-tags-bookmarks-and-the-summary-template) field.
- A new `source` value is **not** additive: a version 1 reader would skip those lines and the transcript would
  silently lose them, so it needs a new `format` name. A new `device.kind` or `summarizer.engine` value is additive:
  a version 1 reader leaves the kind out and reads the engine as `unknown`.

### Version 2: tags, bookmarks and the summary template

Version 2 adds three top-level fields. Every one is **additive**: a version 1 reader reads a version 2 file, lists
these keys as `unknownField`, and the meeting still means what it says (it loses only its tags, its bookmarks and the
name of the template its summary followed). Readers of version 2 are the desktop's, the iPhone's and Android's, held to
the `v2-*` cases in `read.json`.

| Field | What it is |
| --- | --- |
| `tags` | The person's own labels, in their order: at most 20 line strings of at most 64 characters each, compared by key, so `Acme` and `acme` are one tag. The rules are the desktop's Labs › Meeting tags (`src/meeting/tags.rs`). |
| `moments` | Up to 200 timed marks, in time order: `{atMs, kind, text}`. `atMs` is whole milliseconds from the start of the recording, 0 to `durationMs`. `kind` is `bookmark` (the person pressed Bookmark; `text` is its optional **label**, a line string of at most 120 characters) or `decision` (`text`, required, is a decision from `summary.decisions`, compared by key). |
| `templateName` | The name of the summary template the summary followed (`Stand-up`), a line string of at most 64 characters. Missing means the default summary. It is a name to show, never a prompt: the template's own text is not in the file. A writer names the template the summary it writes was written with: a built-in one by its English name whatever the device's language, a saved prompt by its own name; a summary written again with no template (or on a device without templates) names none. `template-name.json` holds the names and the writing cases. |

Reading them, after `chapters`:

20. **`tags`**, if present and a list (otherwise `badPart`). For each entry: the list already holds 20 → `overLimit`;
    not a string → `badEntry`; hidden characters → `hiddenCharacters`; empty after cleaning → `noLetters` (a tag
    needs no letter: `🔥` is a tag); over 64 characters → `tooLong`; the same key as a tag already read →
    `duplicate`; otherwise read. Paths are `tags[3]`.
21. **`moments`**, if present and a list (otherwise `badPart`). For each entry, the first rule that applies
    decides: the list already holds 200 → `overLimit`; not an object, `atMs` missing or not whole, `kind` missing or
    not `bookmark` or `decision`, `text` present and not a string, or a `decision` without `text` → `badEntry`;
    `hiddenCharacters`, `noLetters` or `tooLong` (120) in `text`; `atMs` past `durationMs`, or before the moment read
    before it → `badTiming`; a `decision` whose `text` is not in `summary.decisions` → `badEntry`; otherwise read.
    Any other key of a read moment is `unknownField` (`moments[0].color`).
22. **`templateName`** that is not a string, or is empty, too long, without a letter or digit, or holds hidden
    characters: `badField`, left out.

A writer writes `"version": 2` when the file holds any of these fields, and `"version": 1` otherwise, so a meeting
without tags, bookmarks or a template stays a version 1 file. It writes `tags` already cleaned by the tag rules (a
tag cut at 64 characters, each key once, at most 20), and `moments` in time order.

### Version 3 (draft): who spoke, and when things were said

A later version adds what on-device speaker separation and timed notes need. Every field below is **additive**: an
earlier reader lists these keys as `unknownField`, and the meeting still means what it says (its lines lose only who
said them, its next steps only when they were said). Nothing earlier changes meaning, `source` keeps its three values
(a phone's lines stay `room`), and no field holds audio, a voiceprint or an embedding.

**Status.** Draft. No reader reads these fields yet, and no writer writes them until this section is final and
`read.json` has cases for them that the desktop, iPhone and Android readers all pass.

| Field | Where | What it is |
| --- | --- | --- |
| `voice` | `speakers[]` | A whole number from 1 to 999: the anonymous voice cluster this speaker is (`Speaker 1`, `Speaker 2`, as the desktop shows them). A speaker has a `name`, a `voice`, or both; one with only a `voice` is skipped by an earlier reader as `badEntry`, and its lines read without a speaker. |
| `from` | `speakers[]` | Where the name or voice came from: `callApp` (what the call app showed), `calendar` (the event's guests), `user` (typed or tapped by the person), or `voice` (separated by voice, unnamed). Any other value is `badField` and left out. |
| `isRecorder` | `speakers[]` | `true` for the person who recorded, as they confirmed it ("This is me"). At most one speaker; a second `true` is `badField`. Never inferred from a voiceprint the file carries: it carries none. |
| `ownerSpeaker` | `summary.nextSteps[]` | The id (from `speakers`) of the person a step falls to. A writer also writes `owner` as that speaker's name, so an earlier reader still shows who. An id not in `speakers` is `badField`. A writer leaves it out when the owner is not sure: it never guesses one. |
| `atMs` | `summary.nextSteps[]` | Whole milliseconds from the start of the recording, 0 to `durationMs`: the line where the step was agreed. Out of range is `badField`. |
| `diarizer` | top level | `{engine, version}`: what separated the voices. `engine` is `hushrelayCampPlus` (the desktop's CAM++ clustering, whose `version` is its `DIARIZER_VERSION`) or `fluidAudio` (FluidAudio's diarizer on a phone); any other engine reads as `unknown`. `version` is a whole number from 1. Written only when `speakers` has a `voice`. |

A desktop that reads these keeps `voice`, `from` and `isRecorder` in its speaker table where it has a place for
them, and the rest in `imported.json` beside the earlier pieces.

## Writing

Every writer:

- writes UTF-8 without a byte order mark, as one JSON object with `format`, `version` (1, or 2 with a version 2 field), `madeBy`, `id`, `title`,
  `start`, `durationMs`, `device`, `cleanup`, `segments`, `summarizer` and `chapters`. It writes `segments` and
  `chapters` even when empty. It writes `summary` only when the meeting has one, and `speakers`, `callApp`,
  `chaptersRefined`, `tags`, `moments` and `templateName` only when there is something to say;
- sets `madeBy.app` to "Hushrelay for Mac", "Hushrelay for Windows", "Hushrelay for Linux", "Hushrelay for iPhone" or
  "Hushrelay for Android", and `madeBy.version` to the app's version;
- sets `start` from the time **Record** was pressed, with the device's zone **at that moment** (the offset in
  force then, not the offset now), and `timeZone` when the system names one;
- writes text **cleaned** as above, and non-ASCII as UTF-8 rather than `\u` escapes; any whitespace layout is fine;
- writes **both** `text` and `cleaned` for every segment, from the same lines;
- leaves out every entry a reader would skip, applying the same rules and limits in the same order (a full list's
  limit first), and tells the person how many it left out and why. It never writes a file its own reader would skip
  anything in. Its output passes `hushrelay-meeting.schema.json`;
- never writes audio, a path, the person's name for the device, a URL it fetched, or a call link;
- names the file `hushrelay-meeting-<yyyymmdd>-<hhmm>.hushrelaymeeting` from the **UTC** start (never the title, which
  can hold private words), and writes it atomically (write, then rename).

What each app exports:

- **Desktop:** one finished meeting, `status` complete with a published transcript: `transcript.ndjson` lines as
  `text`, `cleaned` equal to `text`, `source` as stored, the stored notes as `summary` (no decisions or next steps),
  the chapters, the shown title, and `device` of this computer. The Meetings pane's export, once built. A desktop
  never exports an unfinished, interrupted or failed meeting.
- **iPhone and Android:** the meeting's raw segments, its cleaned segments, the summary with decisions and next
  steps, and the chapters, from the share sheet on a finished meeting. The summarizer is the one that ran:
  `appleFoundationModels` on iPhone with Apple Intelligence, `geminiNano` on an Android phone with AICore,
  `none` on a phone with neither (the file then has no `summary`).

## Arrival: the review sheet and adding

Opening a file reads it. A refusal shows one sentence with the reason and keeps nothing. Otherwise the review sheet shows:

- the title, the start in **the recorder's own zone** (`offsetSeconds`) and, when that differs, in this device's;
- the duration, the number of lines, which device and app made it, and which summarizer produced the summary;
- the summary, decisions and next steps as text, and the chapter names;
- whether the meeting is already here (same `id`);
- what was skipped in the file, as counts by reason with a few examples.

Nothing changes until **Add**. Cancel leaves everything as it was. Adding a meeting never changes a setting.

A meeting is **one unit**: unlike the words file, a meeting's lines, summary and chapters are not merged line by line
with anything.

| Case | Desktop | iPhone and Android |
| --- | --- | --- |
| New `id` | added as a **new meeting** in the Meetings list, as an imported meeting | added as a new meeting in the Meetings list |
| An `id` already here that this device **imported** | `alreadyHere`: **Keep mine** (default) or **Replace**, which swaps the whole imported meeting for the file's; edits made here to the transcript are lost, so the sheet says so | the same |
| An `id` already here that this device **recorded** | `alreadyHere`: always kept; the file is not added (it would be a second copy of a meeting this device holds with its audio) | the same |
| Meetings off on this device | refused with the same reason the audio import gives (`app_settings::meetings_off_reason`) | the same, where the app has a Meetings switch |
| Device full or write failed | nothing is added; the sheet says so | the same |
| `summary` missing or `summarizer` `none` | added; the meeting has no summary | the same |
| A segment's `source` | kept as stored; `room` lines read as the desktop's **Speaker** | `microphone`, `system` and `room` lines all read as **Speaker** unless the recorder named speakers |
| `speakers`, `callApp`, `chaptersRefined` | kept where the app has a place for them | the same |

**Undo.** After Add the confirmation offers Undo: it moves the added meeting to the Trash (never `rm`; see the
privacy rules in `AGENTS.md`), and for a Replace puts the earlier imported meeting back. It lasts until the person
edits the meeting or adds another file, and survives a restart. The file itself is never kept.

**The confirmation** says what happened in one line, for example "Added 'Roadmap review' · 42 lines · summary by Apple
Foundation Models · Undo", or "Already here · kept yours".

### What the desktop makes of an added meeting

`hushrelay meetings import FILE` is the desktop's review sheet: it reads the file and prints the review above
(title, the start on the recorder's clock and on this computer's, duration and line count, device and app,
summarizer, summary, decisions, next steps, chapters, whether the meeting is already here, and the skipped parts
as counts by reason with a few examples), each string shortened to 64 characters, and adds nothing. **`--add`** is
Add, and **`--replace`** with it is Replace. `--json` prints the same as `MeetingImport`
([`docs/transcript-cli.md`](../transcript-cli.md#import-a-meeting-file)). Undo is
`hushrelay meetings delete <id>`, which moves the added meeting to the Trash. The Meetings pane's **Open…** is
not built yet. The reader is `src/meeting/import/meeting_file.rs`, and `src/meeting/import/add.rs` adds the
meeting, so the existing readers (`hushrelay meetings`, `hushrelay mcp`, `/control`) open it like any other:

- A **new meeting folder** under the meetings root, named by Hushrelay (`<start utcMs>-<n>`), never by the file's
  `id`. It is written whole into a hidden `.<id>.importing` folder and renamed into place, so no reader sees
  half of it; a failed add removes its own staging folder and adds nothing.
- Its `manifest.json` has `created_at_ms` = `start.utcMs`, `duration_ms` = `durationMs`,
  `ended_at_ms` = `created_at_ms + durationMs`, status `complete`, `title` = the file's title (with `title_source`
  user; without a title, the desktop's default title for that start), `app` = `callApp` (or null), `chapters` and
  `chapters_refined` as given, and `notes` `{title, summary, generated_at_ms, written_by}`, with `written_by` set
  from `summarizer` only for `appleFoundationModels` (`apple_intelligence`) and `opencode`; a `geminiNano` summary
  has no `written_by` the desktop knows, and the engine is kept in the sidecar. `excerpted` is kept.
- `imported: true` when any line is `room`: the desktop labels the whole meeting **Speaker**, as it does an
  imported audio file's one track. A desktop's file, with only `microphone` and `system` lines, keeps **You** and
  **Them**.
- `speakers` become the meeting's named speakers (as names a call app showed), and a `system` or `room` line keeps
  its speaker. A name the desktop keeps for its own labels (`You`, `Them`, `Speaker`, `Speaker 2`) is not kept, and
  the meeting's `warnings` say how many.
- `transcript.ndjson` and `transcript.md` hold the **raw** lines (`text`), exactly what the Mac stores for any
  meeting, with `source` `room` stored as `system`. A `room` line whose span is already a `system` line's is left
  out, and the meeting's `warnings` say how many.
- The pieces the manifest has no field for are kept in a sidecar `imported.json` in the same folder: the validated
  `id`, the file's `version`, `madeBy`, `start` (with offset and zone), `device`, `cleanup`, `summarizer`,
  `decisions`, `nextSteps`, `moments`, `templateName`, and each line's `cleaned` by its track and span. The file's
  `tags` become the meeting's tags in `manifest.json`, as Labs › Meeting tags keeps them. Hushrelay writes the sidecar from the
  validated result, never by copying the file's bytes.
- No audio tracks. The meeting reads as `audio_removed_at_ms` already set. Retention follows the person's Meetings
  retention like any meeting (7 days unless they chose one), and the review says so before Add. A meeting that
  ended longer ago than that is refused with that reason, since it would move to the Trash at once; the person
  can choose a longer retention first.
- **Already here** is decided by the file's `id`: a meeting folder with that name and no sidecar is one this
  computer recorded (always kept), and a sidecar with that `id` is an earlier import (kept, or with `--replace`
  swapped: the new meeting is added first and the earlier one then moves to the Trash).
- Meetings off refuses the command with `app_settings::meetings_off_reason`, before the file is read.
- The command runs without the app, like `hushrelay meetings tags add`, and never launches it. The Meetings pane
  shows the meeting on its next scan. It logs no content: at most the new folder, line and skip counts.

### After adding: `hushrelay meetings` and `hushrelay mcp`

Both commands read the meetings root directly and never launch the app (`docs/transcript-cli.md`). An added meeting
is an ordinary folder plus its sidecar, and every addition below is a JSON field that only such a meeting carries,
so no existing consumer changes:

| Command | What it shows for an added meeting |
| --- | --- |
| `hushrelay meetings list --json` | `id` (the desktop's folder name), `title`, `timestamp_ms` = `start.utcMs`, `duration_ms`, `application` null (or `callApp`), `status` `complete`, and `imported_file`: the file's `id`, `made_by`, `device`, `start` with `offset_seconds` and `time_zone`, `cleanup` and `summarizer`. Text output prints times in the **desktop's** zone. |
| `hushrelay meetings show <id> --md` | the stored title, a `Recorder's clock` line (the start in the recorder's zone), `Recorded on` (device and app), the summary, `## Decisions` and `## Next steps` with the summarizer named beside them, the chapters, and the **raw** lines, labelled **Speaker** for a phone |
| `hushrelay meetings show <id> --json` | as above, with `notes.decisions`, `notes.next_steps` (`{text, owner?}`) and `notes.summarizer`, and each entry's `cleaned` where the recorder's cleaned line differs from `text` |
| `hushrelay meetings show … --srt/--vtt`, `--from/--to`, `--chapter N` | work on the raw lines and chapters as for any meeting |
| `hushrelay meetings chapters <id>` | the chapters |
| `hushrelay meetings search 'words'` | BM25 over the **raw** lines, and over the stored title, summary, decisions and next steps (as `Notes`) |
| `hushrelay mcp` | the same data: `get_meeting_notes` adds the decisions and next steps, the `hushrelay-meeting://…` resource is the `show --md` Markdown, and the instructions say a meeting can be a single-voice phone recording |

Decisions and next steps are model output; wherever they are shown, the summarizer is named beside them. Search and
export keep the raw text; only `show --json` carries `cleaned`.

## File name and type

| | Desktop (macOS, Windows, Linux) | iPhone | Android |
| --- | --- | --- | --- |
| Extension | `.hushrelaymeeting` | `.hushrelaymeeting` | `.hushrelaymeeting` |
| MIME type | `application/vnd.anomaly.hushrelay-meeting+json` (declared by Hushrelay; not registered with IANA; the prefix follows the words file's) | the same | the same |
| Opening | **Open…** in Meetings: a file dialog filtered to `*.hushrelaymeeting`, with All files | exported type `<app bundle id>.meeting` (today `dev.hushrelay.meeting`, following the words type), conforming to `public.json`, tags `hushrelaymeeting` and the MIME type; a document type Hushrelay owns, copied in (`LSSupportsOpeningDocumentsInPlace` NO); AirDrop, Files and Open in Hushrelay arrive there | an `ACTION_VIEW` filter and an `ACTION_SEND` filter, as the words file's, plus **Open a meeting file…** in Meetings (`ACTION_OPEN_DOCUMENT`, `*/*`) |
| Saving | **Export…**: a save dialog named `hushrelay-meeting-<yyyymmdd>-<hhmm>.hushrelaymeeting` | the share sheet (AirDrop, Save to Files…) | the share sheet (`ACTION_SEND` through a `FileProvider`) and Save to… (`ACTION_CREATE_DOCUMENT`) |
| Size a reader must accept | 16 MiB | 16 MiB | 16 MiB |

Android's intent filters are the words file's with `application/vnd.anomaly.hushrelay-meeting+json` in place of its
type, plus `application/json` and `application/octet-stream`, because Android labels an unknown extension that way. There is no
`BROWSABLE` category. Every platform decides by the content, never by the name: a renamed `.txt` still opens.

## Export as text and subtitles

Besides the meeting file, every Hushrelay can export a meeting as Markdown, plain text, text with timestamps, text with
speakers, SRT or WebVTT. These are for reading and for other apps; no Hushrelay reads them back. Each format is a
function of the meeting as a reader returns it, so the desktop, the iPhone and Android write the **same bytes** for
the same meeting. The shared cases in [`export/`](../../tests/fixtures/hushrelay-meeting/export/) prove it.

**Lines.** One entry per segment, in the meeting's order, never merged. A line's **text** is the segment's raw `text`
(as search and export keep it), or its `cleaned` text where the app exports the transcript the person is reading; a
line whose chosen text is empty is left out. Text is put on one line: every run of White_Space (see
[Cleaning text](#cleaning-text)) becomes one space and the ends are trimmed. A line's **label** is its speaker's
name; else `You` for `microphone` and `Them` for `system`; a `room` line has none. An app that shows other labels (the
desktop's `Speaker`, a phone's unnamed `Speaker 2`) passes them in its place.

**Times.** `clock` is whole seconds as `MM:SS`, minutes growing past 59 (`65:02`). Subtitle times are
`HH:MM:SS,mmm` (SRT) and `HH:MM:SS.mmm` (VTT), hours growing past 99. The start is shown on the recorder's own clock
(`offsetSeconds`), never the reader's zone.

| Format | Name | Bytes |
| --- | --- | --- |
| Plain text | `….txt` | each line's text and `\n` |
| Text with timestamps | `…-timestamps.txt` | `[clock] text\n` |
| Text with speakers | `…-speakers.txt` | `label: text\n`, or `text\n` for a line without one. Offered only when some line has a label |
| SRT | `….srt` | cues numbered from 1: `N\nstart --> end\nlabel: text\n\n` |
| WebVTT | `….vtt` | `WEBVTT\n\n`, then `start --> end\n<v label>text\n\n` with `&`, `<` and `>` escaped as `&amp;`, `&lt;` and `&gt;` in the label and the text |
| Markdown | `….md` | below |

A subtitle cue's end is never before its start. Its text keeps the segment's own lines (each trimmed, blank ones
dropped) and `-->` becomes `->`, so no text can end or break a cue; a cue without a label has no `label: ` or
`<v label>`. The file name is the meeting file's (`hushrelay-meeting-<yyyymmdd>-<hhmm>`, from the UTC start, never
the title) with the suffix and extension above.

**Markdown** is YAML front matter, then the meeting:

```markdown
---
title: "Roadmap review"
date: "2026-09-21T15:21:40+01:00"
duration: "01:05"
tags:
  - "Acme"
---

# Roadmap review

- Started: 2026-09-21 15:21 (UTC+01:00)
- Duration: 01:05
- App: Zoom

## Summary

The team reviewed the desktop roadmap and agreed on the order of work.

## Decisions

- Ship the keyboard first.

## Next steps

- Write the spec (Maya)

Written by Apple Foundation Models on the recording device; may be wrong.

## Bookmarks

- 00:30 · Pricing question

## Chapters

1. 00:00 · Roadmap — Priorities for the desktop app.

## Transcript

**Maya** · 00:00
So let's review the roadmap.

**00:05**
A line without a label.
```

- The title is the meeting's, else `Meeting <date> <time>` on the recorder's clock. Front matter strings are YAML
  double-quoted (`\` and `"` escaped); `tags` is written only when there are tags, and `template` (the
  `templateName`) only when there is one. `date` is RFC 3339 on the recorder's clock.
- `App` only with a `callApp`. `## Summary` only with a summary; `## Decisions` and `## Next steps` only when not
  empty, each item on one line, a next step with ` (owner)`; the `Written by …` line follows whenever there is a
  summary, naming the summarizer (`Apple Foundation Models`, `Gemini Nano`, `OpenCode`, `an unknown summarizer`).
- `## Bookmarks` lists `bookmark` moments as `- clock` and ` · label` when it has one. `## Chapters` numbers the
  chapters, with ` — summary` when there is one.
- `## Transcript` is each line as `**label** · clock` (or `**clock**` without a label), its text on the next line,
  and a blank line between lines. A meeting with no lines says `_No speech was transcribed._`.
- The document ends with exactly one `\n`. Headings and fixed words are English on every platform, like the
  desktop's own export, so the bytes agree.

## What a reader must never do

A meeting file is something a stranger can send, and its contents are a conversation. Treat every byte of it as
untrusted, whoever sent it.

1. **Never run anything from it.** No string is a command, a script, a transform, a format string or a pattern.
   Search over an added meeting matches its words literally.
2. **Never follow a link.** A string that looks like a URL, an email address or a phone number is plain text. The
   review sheet shows strings verbatim: no Markdown (SwiftUI `Text(verbatim:)`), no link detection, no `Linkify`. Nothing in the file is
   fetched, and `madeBy` and `start.timeZone` are never looked up. A key named `audio` is never read.
3. **Never add without the review sheet and the person's Add.** Not on launch, not from a URL scheme or QR code, not from
   a watched folder, not because the file came from another of their own devices.
4. **Never keep the file.** Copy it to a private temporary place to read it, delete the copy when the sheet closes (after
   Add, Cancel or a refusal), remove the iPhone Inbox copy, and take no persistable URI permission on Android. What
   Add keeps is the validated meeting, not the file.
5. **Never change anything but the Meetings list.** No settings, modes, models, Labs or switches. (A desktop with
   Meetings off refuses; it does not turn Meetings on.)
6. **Never log its contents.** Log counts and reasons only: no title, line, summary, owner or speaker name. This
   includes crash reports, analytics and `process.log`.
7. **Never trust its sizes.** Enforce the byte limit before reading, the depth limit before parsing, and the count
   and length limits while reading. Show long strings shortened (the first 64 characters and "…"), and the skipped
   list as counts with a few examples.
8. **Never let its text steer the screen.** Show each string in its own direction-isolated run, so a right-to-left
   line can't reorder the labels around it.
9. **Never use its strings as names:** not as file paths, folder names, preference keys or identifiers. The `id` is a
   lookup key only, and the desktop names its own folder.
10. **Never send it anywhere.** A reader does not upload, sync or share the file or the added meeting, and never
    asks a model in the cloud to read or re-summarize it. Re-summarizing an added meeting is local, with the summarizer the
    device has, and says so.

### Disclosure

A meeting file holds private speech. The sheet and the export dialog say plainly that the file contains the
transcript and the summary, that it is not encrypted, and that whoever has the file can read it. A writer never adds a
passphrase or a signature in version 1: a signed or encrypted file would be a new `format`.

## Shared cases

[`tests/fixtures/hushrelay-meeting/`](../../tests/fixtures/hushrelay-meeting/) holds the cases each app's tests load.
Each case's `name` says in a sentence what it checks.

- **`read.json`**: about 65 cases over the files in `files/`, from the smallest file to hostile ones, each with the
  expected result. Compare every key `expect` names. Compare `skipped` as a set of `{path, reason}` (or counts per
  reason where `skippedCounts` is set, or the number of segments where `segmentCount` is set). Some cases are generated
  rather than stored (the minimal file padded with spaces to exactly 16 MiB and to 16 MiB + 1 byte, and files of
  10,000 and 10,001 short segments, and of 10,000 segments of 101 letters, where the text limit stops the 9,901st); `read.json` says exactly how each is built, so each app builds the same bytes.
- **`export/cases.json`**: each case names a file in `files/`, a format and the text (raw or cleaned), and the
  exact bytes expected in `export/expected/`. **`tags.json`**: the tag rules, as raw tags in and the kept tags out.
- **`hushrelay-meeting.schema.json`**: JSON Schema 2020-12 for what a writer outputs. The files `valid-phone`,
  `valid-desktop`, `valid-android` and `valid-no-summarizer` pass it.
- **Still to come, with the first app that imports or writes**: `merge.json` (a device's meetings before, a file already read, the
  person's choice, the meetings after, for desktop and phone) and `write.json` (an app's own meeting and the file it must
  write, compared after parsing and dropping `madeBy`). They are not part of this page's first merge, because no app can run them yet.

Some files in `files/` are broken on purpose (invalid UTF-8, UTF-16, 10,000 nesting levels); keep them byte for byte
without reformatting or re-encoding.

How each app loads them:

- **Desktop:** `tests/meeting_file.rs` loads `read.json` and the files by path (`CARGO_MANIFEST_DIR`), as
  `src/updater/protocol.rs` loads `tests/fixtures/release-protocol`, and compiles the importer's own reader,
  `src/meeting/import/meeting_file.rs`, so the cases hold the code that adds meetings.
- **iPhone:** the folder as a resource of the `HushrelayMobileTests` target in `ios/project.yml` (`- path: ../tests/fixtures/hushrelay-meeting`, `type: folder`).
- **Android:** `sourceSets["test"].resources.srcDir("../../tests/fixtures/hushrelay-meeting")` in `android/app/build.gradle.kts`.

A change to this page that changes any outcome changes the cases in the same pull request. All three apps must then pass them again.

## Not in version 1

- **Audio** of any kind, and anything that points at audio (a path, a URL, a hash of it).
- Speaker voiceprints, per-word timings, echo-suppression counts and the track gaps.
- The calendar event and its attendees, the call's link, and file paths or hashes of any export.
- Encryption, signing, and any sync (iCloud, a shared folder, the local network, QR codes). Phone reachability through
  an API is a separate design, not this format.
- Merging two copies of one meeting, or editing a transcript through an import.
- Translated transcripts, and per-segment language.
- Summaries from a cloud model: a summarizer is on this device or `opencode` on a desktop.
