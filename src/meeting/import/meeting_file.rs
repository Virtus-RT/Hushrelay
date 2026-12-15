//! The `.hushrelaymeeting` reader ([`docs/specs/hushrelay-meeting.md`],
//! "Reading, step by step"): bytes in, a [`Refusal`] or a validated
//! [`MeetingFile`] out, with every skipped part named.
//!
//! It uses nothing else from the crate, so `tests/meeting_file.rs` compiles
//! this same file and holds it to the shared cases in
//! `tests/fixtures/hushrelay-meeting/`.
//!
//! [`docs/specs/hushrelay-meeting.md`]: ../../../docs/specs/hushrelay-meeting.md

use std::collections::HashSet;

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

#[path = "meeting_file/check.rs"]
mod check;
#[path = "meeting_file/parts.rs"]
mod parts;
#[path = "meeting_file/v2.rs"]
mod v2;

use check::{Problem, integer, line, whole};

pub const MAX_BYTES: usize = 16 * 1024 * 1024;
const MAX_MS: u64 = 172_800_000;
const MAX_UTC_MS: u64 = 4_102_444_800_000;
const MAX_OFFSET_SECONDS: i64 = 64_800;
pub const MAX_SEGMENTS: usize = 10_000;
pub const MAX_TEXT_TOTAL: usize = 2_000_000;
pub const MAX_SEGMENT_TEXT: usize = 4_000;
const MAX_SPEAKERS: usize = 64;
pub const MAX_CHAPTERS: usize = 200;
pub const MAX_LIST: usize = 50;
pub const MAX_TAGS: usize = 20;
const MAX_MOMENTS: usize = 200;
/// The newest `version` this reader knows.
pub const VERSION: u64 = 2;

/// Why a file was refused. Nothing of a refused file is kept or shown.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Refusal {
    TooLarge,
    NotUtf8,
    Empty,
    TooDeep,
    DuplicateKey,
    NotJson,
    NotAnObject,
    NotHushrelayMeeting,
    BadVersion,
    BadMeeting,
}

impl Refusal {
    /// The stable name tests and logs use.
    pub fn name(self) -> &'static str {
        match self {
            Self::TooLarge => "tooLarge",
            Self::NotUtf8 => "notUTF8",
            Self::Empty => "empty",
            Self::TooDeep => "tooDeep",
            Self::DuplicateKey => "duplicateKey",
            Self::NotJson => "notJSON",
            Self::NotAnObject => "notAnObject",
            Self::NotHushrelayMeeting => "notHushrelayMeeting",
            Self::BadVersion => "badVersion",
            Self::BadMeeting => "badMeeting",
        }
    }

    /// One sentence for the person who opened the file.
    pub fn sentence(self) -> &'static str {
        match self {
            Self::TooLarge => "The file is larger than 16 MiB.",
            Self::NotUtf8 => "The file isn't UTF-8 text.",
            Self::Empty => "The file is empty.",
            Self::TooDeep => "The file is nested too deeply.",
            Self::DuplicateKey => "The file repeats a key.",
            Self::NotJson => "The file isn't valid JSON.",
            Self::NotAnObject | Self::NotHushrelayMeeting => {
                "The file isn't a Hushrelay meeting file."
            }
            Self::BadVersion => "The file has no usable version.",
            Self::BadMeeting => "The file has no usable id, start or duration.",
        }
    }
}

/// Why one part of a readable file was left out.
#[derive(Clone, Copy, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
pub enum Skip {
    BadPart,
    BadEntry,
    BadField,
    UnknownField,
    HiddenCharacters,
    NoLetters,
    TooLong,
    BadTiming,
    Duplicate,
    OverLimit,
}

impl Skip {
    /// The stable name tests and logs use.
    pub fn name(self) -> &'static str {
        match self {
            Self::BadPart => "badPart",
            Self::BadEntry => "badEntry",
            Self::BadField => "badField",
            Self::UnknownField => "unknownField",
            Self::HiddenCharacters => "hiddenCharacters",
            Self::NoLetters => "noLetters",
            Self::TooLong => "tooLong",
            Self::BadTiming => "badTiming",
            Self::Duplicate => "duplicate",
            Self::OverLimit => "overLimit",
        }
    }
}

impl Serialize for Skip {
    fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(self.name())
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize)]
pub struct Skipped {
    pub path: String,
    pub reason: Skip,
}

/// A readable meeting file, every string cleaned and every limit applied.
#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MeetingFile {
    pub version: u64,
    /// Written by a newer Hushrelay: its unknown fields are listed as skipped.
    pub newer_version: bool,
    pub made_by: MadeBy,
    pub id: String,
    pub start: Start,
    pub duration_ms: u64,
    pub device: Device,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub call_app: Option<String>,
    pub cleanup: Cleanup,
    pub speakers: Vec<Speaker>,
    pub segments: Vec<Segment>,
    pub summary: Option<Summary>,
    pub summarizer: Summarizer,
    pub chapters: Vec<Chapter>,
    pub chapters_refined: bool,
    pub tags: Vec<String>,
    pub moments: Vec<Moment>,
    pub template_name: Option<String>,
    pub skipped: Vec<Skipped>,
}

/// Which Hushrelay wrote the file: its claim, never trusted.
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(default)]
pub struct MadeBy {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub app: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub version: Option<String>,
}

/// When Record was pressed, and the recorder's UTC offset at that instant.
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Start {
    pub utc_ms: u64,
    pub offset_seconds: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub time_zone: Option<String>,
}

/// The device that recorded. Never the name its owner gave it.
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(default)]
pub struct Device {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub kind: Option<DeviceKind>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub os: Option<String>,
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum DeviceKind {
    Mac,
    Windows,
    Linux,
    Iphone,
    Ipad,
    Android,
}

impl DeviceKind {
    fn parse(kind: &str) -> Option<Self> {
        Some(match kind {
            "mac" => Self::Mac,
            "windows" => Self::Windows,
            "linux" => Self::Linux,
            "iphone" => Self::Iphone,
            "ipad" => Self::Ipad,
            "android" => Self::Android,
            _ => return None,
        })
    }

    pub fn shown(self) -> &'static str {
        match self {
            Self::Mac => "Mac",
            Self::Windows => "Windows PC",
            Self::Linux => "Linux PC",
            Self::Iphone => "iPhone",
            Self::Ipad => "iPad",
            Self::Android => "Android phone",
        }
    }
}

/// How the writer made each line's `cleaned` text.
#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(tag = "method", rename_all = "lowercase")]
pub enum Cleanup {
    Rules,
    None,
    Unknown,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct Speaker {
    pub id: String,
    pub name: String,
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, Hash, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Source {
    System,
    Microphone,
    Room,
}

impl Source {
    fn parse(source: &str) -> Option<Self> {
        Some(match source {
            "system" => Self::System,
            "microphone" => Self::Microphone,
            "room" => Self::Room,
            _ => return None,
        })
    }
}

/// One transcript line: the raw text as heard, and the writer's cleaning.
#[derive(Clone, Debug, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Segment {
    pub start_ms: u64,
    pub end_ms: u64,
    pub source: Source,
    pub text: String,
    pub cleaned: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub speaker: Option<String>,
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Summary {
    pub text: String,
    pub decisions: Vec<String>,
    pub next_steps: Vec<NextStep>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub generated_at_ms: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub excerpted: Option<bool>,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct NextStep {
    pub text: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub owner: Option<String>,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct Summarizer {
    pub engine: Engine,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Engine {
    AppleFoundationModels,
    GeminiNano,
    Opencode,
    None,
    Unknown,
}

impl Engine {
    fn parse(engine: &str) -> Option<Self> {
        Some(match engine {
            "appleFoundationModels" => Self::AppleFoundationModels,
            "geminiNano" => Self::GeminiNano,
            "opencode" => Self::Opencode,
            "none" => Self::None,
            _ => return None,
        })
    }

    pub fn shown(self) -> &'static str {
        match self {
            Self::AppleFoundationModels => "Apple Foundation Models",
            Self::GeminiNano => "Gemini Nano",
            Self::Opencode => "OpenCode",
            Self::None => "nothing",
            Self::Unknown => "an unknown summarizer",
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Chapter {
    pub title: String,
    pub summary: String,
    pub start_ms: u64,
}

/// A timed mark: a bookmark the person pressed, with its optional label, or
/// the moment a decision was made.
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Moment {
    pub at_ms: u64,
    pub kind: MomentKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum MomentKind {
    Bookmark,
    Decision,
}

impl MomentKind {
    fn parse(kind: &str) -> Option<Self> {
        match kind {
            "bookmark" => Some(Self::Bookmark),
            "decision" => Some(Self::Decision),
            _ => None,
        }
    }
}

const TOP_LEVEL: &[&str] = &[
    "format",
    "version",
    "madeBy",
    "id",
    "title",
    "start",
    "durationMs",
    "device",
    "callApp",
    "cleanup",
    "speakers",
    "segments",
    "summary",
    "summarizer",
    "chapters",
    "chaptersRefined",
    "tags",
    "moments",
    "templateName",
];

/// Reads a file's bytes: a refusal, or everything that could be read.
pub fn read(bytes: &[u8]) -> Result<MeetingFile, Refusal> {
    if bytes.len() > MAX_BYTES {
        return Err(Refusal::TooLarge);
    }
    let bytes = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(bytes);
    let text = std::str::from_utf8(bytes).map_err(|_| Refusal::NotUtf8)?;
    if text
        .bytes()
        .all(|byte| matches!(byte, b' ' | b'\t' | b'\n' | b'\r'))
    {
        return Err(Refusal::Empty);
    }
    check::check(text).map_err(|problem| match problem {
        Problem::TooDeep => Refusal::TooDeep,
        Problem::DuplicateKey => Refusal::DuplicateKey,
        Problem::NotJson => Refusal::NotJson,
    })?;
    let parsed = serde_json::from_str::<Value>(text).map_err(|_| Refusal::NotJson)?;
    let Value::Object(top) = parsed else {
        return Err(Refusal::NotAnObject);
    };
    if top.get("format").and_then(Value::as_str) != Some("hushrelay.meeting") {
        return Err(Refusal::NotHushrelayMeeting);
    }
    let version = top
        .get("version")
        .and_then(whole)
        .filter(|version| *version >= 1)
        .ok_or(Refusal::BadVersion)?;

    // The three things a library cannot place a meeting without.
    let id = top
        .get("id")
        .and_then(Value::as_str)
        .filter(|id| is_meeting_id(id));
    let start = top
        .get("start")
        .and_then(Value::as_object)
        .and_then(|start| {
            let utc_ms = start
                .get("utcMs")
                .and_then(whole)
                .filter(|ms| *ms <= MAX_UTC_MS)?;
            let offset_seconds = start
                .get("offsetSeconds")
                .and_then(integer)
                .filter(|offset| offset.abs() <= MAX_OFFSET_SECONDS)?;
            Some((start, utc_ms, offset_seconds))
        });
    let duration_ms = top
        .get("durationMs")
        .and_then(whole)
        .filter(|ms| *ms <= MAX_MS);
    let (Some(id), Some((start, utc_ms, offset_seconds)), Some(duration_ms)) =
        (id, start, duration_ms)
    else {
        return Err(Refusal::BadMeeting);
    };

    let mut reader = Reader {
        skipped: Vec::new(),
    };
    let mut time_zone = None;
    if let Some(name) = start.get("timeZone") {
        match name.as_str() {
            Some(name)
                if (1..=64).contains(&name.len())
                    && name
                        .chars()
                        .all(|c| c.is_ascii_alphanumeric() || "_+-/".contains(c)) =>
            {
                time_zone = Some(name.to_owned());
            }
            _ => reader.skip("start.timeZone", Skip::BadField),
        }
    }
    reader.unknown(start, &["utcMs", "offsetSeconds", "timeZone"], "start");

    let made_by = top
        .get("madeBy")
        .map_or_else(MadeBy::default, |value| reader.made_by(value));
    let device = top
        .get("device")
        .map_or_else(Device::default, |value| reader.device(value));
    let title =
        top.get("title").and_then(
            |value| match value.as_str().map(|raw| line(raw, 200, true)) {
                Some(Ok(title)) => Some(title),
                _ => {
                    reader.skip("title", Skip::BadField);
                    None
                }
            },
        );
    let call_app = reader.short_string(&top, "callApp", "", 64);
    let cleanup = reader.cleanup(top.get("cleanup"));
    let (speakers, speaker_ids) = top.get("speakers").map_or_else(
        || (Vec::new(), HashSet::new()),
        |value| reader.speakers(value),
    );
    let segments = top
        .get("segments")
        .map_or_else(Vec::new, |value| reader.segments(value, &speaker_ids));
    let summary = top.get("summary").and_then(|value| reader.summary(value));
    let summarizer = reader.summarizer(top.get("summarizer"), summary.is_some());
    let chapters = top
        .get("chapters")
        .map_or_else(Vec::new, |value| reader.chapters(value));
    let chapters_refined = match top.get("chaptersRefined").map(Value::as_bool) {
        Some(Some(flag)) => flag,
        Some(None) => {
            reader.skip("chaptersRefined", Skip::BadField);
            false
        }
        None => false,
    };
    let tags = top
        .get("tags")
        .map_or_else(Vec::new, |value| reader.tags(value));
    let decisions = summary
        .as_ref()
        .map_or(&[][..], |summary| &summary.decisions[..]);
    let moments = top.get("moments").map_or_else(Vec::new, |value| {
        reader.moments(value, duration_ms, decisions)
    });
    let template_name = top
        .get("templateName")
        .and_then(|value| reader.template_name(value));
    reader.unknown(&top, TOP_LEVEL, "");
    Ok(MeetingFile {
        version,
        newer_version: version > VERSION,
        made_by,
        id: id.to_owned(),
        start: Start {
            utc_ms,
            offset_seconds,
            time_zone,
        },
        duration_ms,
        device,
        title,
        call_app,
        cleanup,
        speakers,
        segments,
        summary,
        summarizer,
        chapters,
        chapters_refined,
        tags,
        moments,
        template_name,
        skipped: reader.skipped,
    })
}

fn is_meeting_id(id: &str) -> bool {
    let mut chars = id.chars();
    id.len() <= 64
        && chars.next().is_some_and(|c| c.is_ascii_alphanumeric())
        && chars.all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-'))
}

struct Reader {
    skipped: Vec<Skipped>,
}

impl Reader {
    fn skip(&mut self, path: impl Into<String>, reason: Skip) {
        self.skipped.push(Skipped {
            path: path.into(),
            reason,
        });
    }

    /// Keys of `object` that this version does not know.
    fn unknown(&mut self, object: &Map<String, Value>, known: &[&str], prefix: &str) {
        for name in object.keys() {
            if !known.contains(&name.as_str()) {
                let path = if prefix.is_empty() {
                    name.clone()
                } else {
                    format!("{prefix}.{name}")
                };
                self.skip(path, Skip::UnknownField);
            }
        }
    }

    fn short_string(
        &mut self,
        object: &Map<String, Value>,
        name: &str,
        path: &str,
        max: usize,
    ) -> Option<String> {
        let value = object.get(name)?;
        match value.as_str().map(|raw| line(raw, max, false)) {
            Some(Ok(text)) => Some(text),
            _ => {
                self.skip(format!("{path}{name}"), Skip::BadField);
                None
            }
        }
    }

    fn made_by(&mut self, value: &Value) -> MadeBy {
        let Some(object) = value.as_object() else {
            self.skip("madeBy", Skip::BadField);
            return MadeBy::default();
        };
        let made_by = MadeBy {
            app: self.short_string(object, "app", "madeBy.", 64),
            version: self.short_string(object, "version", "madeBy.", 32),
        };
        self.unknown(object, &["app", "version"], "madeBy");
        made_by
    }

    fn device(&mut self, value: &Value) -> Device {
        let Some(object) = value.as_object() else {
            self.skip("device", Skip::BadField);
            return Device::default();
        };
        let kind = match object.get("kind") {
            Some(kind) => {
                let parsed = kind.as_str().and_then(DeviceKind::parse);
                if parsed.is_none() {
                    self.skip("device.kind", Skip::BadField);
                }
                parsed
            }
            None => None,
        };
        let device = Device {
            kind,
            model: self.short_string(object, "model", "device.", 64),
            os: self.short_string(object, "os", "device.", 64),
        };
        self.unknown(object, &["kind", "model", "os"], "device");
        device
    }

    fn summarizer(&mut self, value: Option<&Value>, has_summary: bool) -> Summarizer {
        let unknown = Summarizer {
            engine: Engine::Unknown,
            model: None,
        };
        let Some(value) = value else {
            return Summarizer {
                engine: if has_summary {
                    Engine::Unknown
                } else {
                    Engine::None
                },
                model: None,
            };
        };
        let Some(object) = value.as_object() else {
            self.skip("summarizer", Skip::BadField);
            return unknown;
        };
        let engine = object
            .get("engine")
            .and_then(Value::as_str)
            .and_then(Engine::parse)
            .unwrap_or_else(|| {
                self.skip("summarizer.engine", Skip::BadField);
                Engine::Unknown
            });
        let model = self.short_string(object, "model", "summarizer.", 128);
        self.unknown(object, &["engine", "model"], "summarizer");
        Summarizer { engine, model }
    }

    fn cleanup(&mut self, value: Option<&Value>) -> Cleanup {
        let Some(value) = value else {
            return Cleanup::Unknown;
        };
        if let Some(object) = value.as_object() {
            self.unknown(object, &["method"], "cleanup");
        }
        match value
            .as_object()
            .and_then(|object| object.get("method"))
            .and_then(Value::as_str)
        {
            Some("rules") => Cleanup::Rules,
            Some("none") => Cleanup::None,
            _ => {
                self.skip("cleanup", Skip::BadField);
                Cleanup::Unknown
            }
        }
    }
}

// 10,000 segments of 4,000-character raw and cleaned text would be 80 million
// characters; the total-text limit keeps the file inside 16 MiB. Worst case:
// every text character is 4 bytes, plus 200 bytes of structure per segment,
// plus the summary, chapters and lists at their own limits.
const _: () = {
    assert!(MAX_SEGMENTS * MAX_SEGMENT_TEXT * 2 > MAX_TEXT_TOTAL);
    let summary = (4_000 + MAX_LIST * 500 + MAX_LIST * (500 + 64) + MAX_CHAPTERS * (120 + 500)) * 4;
    assert!(MAX_TEXT_TOTAL * 4 + MAX_SEGMENTS * 200 + summary + 100_000 < MAX_BYTES);
};
