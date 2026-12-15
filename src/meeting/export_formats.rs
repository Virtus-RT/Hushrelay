//! A meeting as Markdown, plain text, text with timestamps or speakers, SRT
//! and WebVTT (docs/specs/hushrelay-meeting.md, "Export as text and
//! subtitles"). The iPhone and Android ports write the same bytes, held to
//! `tests/fixtures/hushrelay-meeting/export/`.

use super::import::meeting_file::{Chapter, Engine, MomentKind, Summary};
use super::import::recorder_clock;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Format {
    Markdown,
    Text,
    TextTimestamps,
    TextSpeakers,
    Srt,
    Vtt,
}

impl Format {
    pub const ALL: [Self; 6] = [
        Self::Markdown,
        Self::Text,
        Self::TextTimestamps,
        Self::TextSpeakers,
        Self::Srt,
        Self::Vtt,
    ];

    /// The name the shared cases use.
    pub fn key(self) -> &'static str {
        match self {
            Self::Markdown => "markdown",
            Self::Text => "text",
            Self::TextTimestamps => "textTimestamps",
            Self::TextSpeakers => "textSpeakers",
            Self::Srt => "srt",
            Self::Vtt => "vtt",
        }
    }

    fn suffix(self) -> &'static str {
        match self {
            Self::Markdown => ".md",
            Self::Text => ".txt",
            Self::TextTimestamps => "-timestamps.txt",
            Self::TextSpeakers => "-speakers.txt",
            Self::Srt => ".srt",
            Self::Vtt => ".vtt",
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Line {
    pub start_ms: u64,
    pub end_ms: u64,
    pub label: Option<String>,
    pub text: String,
}

/// What every format is rendered from.
#[derive(Clone, Debug, Default)]
pub struct Document {
    pub title: Option<String>,
    pub start_utc_ms: u64,
    pub offset_seconds: i64,
    pub duration_ms: u64,
    pub call_app: Option<String>,
    pub tags: Vec<String>,
    pub template_name: Option<String>,
    pub summary: Option<(Summary, Engine)>,
    pub chapters: Vec<Chapter>,
    /// Bookmarks: when, and the label when there is one.
    pub bookmarks: Vec<(u64, Option<String>)>,
    pub lines: Vec<Line>,
}

impl Document {
    pub fn render(&self, format: Format) -> String {
        match format {
            Format::Markdown => self.markdown(),
            Format::Text => self.text(|_| String::new()),
            Format::TextTimestamps => self.text(|line| format!("[{}] ", clock(line.start_ms))),
            Format::TextSpeakers => self.text(|line| {
                line.label
                    .as_ref()
                    .map_or_else(String::new, |label| format!("{label}: "))
            }),
            Format::Srt | Format::Vtt => self.subtitles(format),
        }
    }

    fn text(&self, prefix: impl Fn(&Line) -> String) -> String {
        let mut out = String::new();
        for line in &self.lines {
            let text = one_line(&line.text);
            if !text.is_empty() {
                out.push_str(&prefix(line));
                out.push_str(&text);
                out.push('\n');
            }
        }
        out
    }

    fn subtitles(&self, format: Format) -> String {
        let escaped = |text: &str| {
            text.replace('&', "&amp;")
                .replace('<', "&lt;")
                .replace('>', "&gt;")
        };
        let mut out = String::new();
        if format == Format::Vtt {
            out.push_str("WEBVTT\n\n");
        }
        let mut number = 0_usize;
        for line in &self.lines {
            let text = cue_text(&line.text);
            if text.is_empty() {
                continue;
            }
            number += 1;
            let start = line.start_ms;
            let end = line.end_ms.max(start);
            if format == Format::Srt {
                let label = line
                    .label
                    .as_ref()
                    .map_or_else(String::new, |label| format!("{label}: "));
                out.push_str(&format!(
                    "{number}\n{} --> {}\n{label}{text}\n\n",
                    subtitle_time(start, ','),
                    subtitle_time(end, ',')
                ));
            } else {
                let voice = line
                    .label
                    .as_ref()
                    .map_or_else(String::new, |label| format!("<v {}>", escaped(label)));
                out.push_str(&format!(
                    "{} --> {}\n{voice}{}\n\n",
                    subtitle_time(start, '.'),
                    subtitle_time(end, '.'),
                    escaped(&text)
                ));
            }
        }
        out
    }

    fn markdown(&self) -> String {
        let local = recorder_clock(self.start_utc_ms, self.offset_seconds);
        let (date, time, offset) = (&local[0..10], &local[11..16], &local[19..]);
        let title = self
            .title
            .clone()
            .unwrap_or_else(|| format!("Meeting {date} {time}"));
        let mut front = format!(
            "---\ntitle: {}\ndate: {}\nduration: {}\n",
            yaml(&title),
            yaml(&local),
            yaml(&clock(self.duration_ms))
        );
        if let Some(template) = &self.template_name {
            front.push_str(&format!("template: {}\n", yaml(template)));
        }
        if !self.tags.is_empty() {
            front.push_str("tags:\n");
            for tag in &self.tags {
                front.push_str(&format!("  - {}\n", yaml(tag)));
            }
        }
        front.push_str("---");
        let mut header = format!(
            "- Started: {date} {time} (UTC{offset})\n- Duration: {}",
            clock(self.duration_ms)
        );
        if let Some(app) = &self.call_app {
            header.push_str(&format!("\n- App: {app}"));
        }
        let mut blocks = vec![front, format!("# {title}"), header];
        if let Some((summary, engine)) = &self.summary {
            blocks.push("## Summary".into());
            let text = summary.text.trim();
            if !text.is_empty() {
                blocks.push(text.into());
            }
            let decisions: Vec<String> = summary.decisions.iter().map(|d| one_line(d)).collect();
            let steps: Vec<String> = summary
                .next_steps
                .iter()
                .map(|step| match &step.owner {
                    Some(owner) => format!("{} ({owner})", one_line(&step.text)),
                    None => one_line(&step.text),
                })
                .collect();
            for (heading, items) in [("## Decisions", decisions), ("## Next steps", steps)] {
                if !items.is_empty() {
                    blocks.push(heading.into());
                    blocks.push(bullets(items));
                }
            }
            blocks.push(format!(
                "Written by {} on the recording device; may be wrong.",
                engine.shown()
            ));
        }
        if !self.bookmarks.is_empty() {
            blocks.push("## Bookmarks".into());
            blocks.push(bullets(self.bookmarks.iter().map(
                |(at_ms, label)| match label {
                    Some(label) => format!("{} · {label}", clock(*at_ms)),
                    None => clock(*at_ms),
                },
            )));
        }
        if !self.chapters.is_empty() {
            blocks.push("## Chapters".into());
            let chapters = self.chapters.iter().enumerate().map(|(index, chapter)| {
                let mut item = format!(
                    "{}. {} · {}",
                    index + 1,
                    clock(chapter.start_ms),
                    chapter.title
                );
                if !chapter.summary.is_empty() {
                    item.push_str(&format!(" — {}", chapter.summary));
                }
                item
            });
            blocks.push(chapters.collect::<Vec<_>>().join("\n"));
        }
        blocks.push("## Transcript".into());
        let before = blocks.len();
        for line in &self.lines {
            let text = one_line(&line.text);
            if text.is_empty() {
                continue;
            }
            blocks.push(match &line.label {
                Some(label) => format!("**{label}** · {}\n{text}", clock(line.start_ms)),
                None => format!("**{}**\n{text}", clock(line.start_ms)),
            });
        }
        if blocks.len() == before {
            blocks.push("_No speech was transcribed._".into());
        }
        blocks.join("\n\n") + "\n"
    }
}

/// `hushrelay-meeting-<yyyymmdd>-<hhmm>` from the UTC start, never the
/// title, with the format's suffix.
pub fn file_name(start_utc_ms: u64, format: Format) -> String {
    let utc = recorder_clock(start_utc_ms, 0);
    format!(
        "hushrelay-meeting-{}{}{}-{}{}{}",
        &utc[0..4],
        &utc[5..7],
        &utc[8..10],
        &utc[11..13],
        &utc[14..16],
        format.suffix()
    )
}

fn bullets(items: impl IntoIterator<Item = String>) -> String {
    items
        .into_iter()
        .map(|item| format!("- {item}"))
        .collect::<Vec<_>>()
        .join("\n")
}

/// YAML double-quoted, with `\` and `"` escaped.
fn yaml(text: &str) -> String {
    format!("\"{}\"", text.replace('\\', "\\\\").replace('"', "\\\""))
}

/// Every run of White_Space as one space, ends trimmed.
fn one_line(text: &str) -> String {
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// The line's own lines, trimmed, blank ones dropped, and no `-->` left to
/// end or break a cue.
fn cue_text(text: &str) -> String {
    let mut text = text.to_owned();
    while text.contains("-->") {
        text = text.replace("-->", "->");
    }
    text.split('\n')
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .collect::<Vec<_>>()
        .join("\n")
}

/// Whole seconds as `MM:SS`, minutes growing past 59.
pub fn clock(ms: u64) -> String {
    let seconds = ms / 1_000;
    format!("{:02}:{:02}", seconds / 60, seconds % 60)
}

/// `HH:MM:SS,mmm` (SRT) or `HH:MM:SS.mmm` (VTT); hours grow past 99.
pub fn subtitle_time(ms: u64, separator: char) -> String {
    let hours = ms / 3_600_000;
    let minutes = ms / 60_000 % 60;
    let seconds = ms / 1_000 % 60;
    let millis = ms % 1_000;
    format!("{hours:02}:{minutes:02}:{seconds:02}{separator}{millis:03}")
}

/// A meeting this computer keeps, under the pane's own labels (You, Them,
/// a named speaker), with the notes, chapters and tags in its manifest and
/// what a meeting file carried in its sidecar. Times read on the
/// recorder's clock: the file's for an added meeting, else this computer's.
pub fn from_meeting(meeting: &super::query::Meeting) -> Document {
    let manifest = &meeting.manifest;
    let imported = meeting.imported_file.as_ref();
    let labels = manifest.labels();
    let local = super::query::iso_local(manifest.created_at_ms);
    let offset_seconds = imported.map_or_else(
        || {
            let sign = if local.as_bytes()[19] == b'-' { -1 } else { 1 };
            let hours: i64 = local[20..22].parse().unwrap_or(0);
            let minutes: i64 = local[23..25].parse().unwrap_or(0);
            sign * (hours * 3_600 + minutes * 60)
        },
        |file| file.start.offset_seconds,
    );
    let summary = manifest
        .notes
        .as_ref()
        .filter(|notes| !notes.summary.trim().is_empty())
        .map(|notes| {
            let engine = match (imported, &notes.written_by) {
                (Some(file), _) => file.summarizer.engine,
                (None, Some(super::generator::NotesWriter::OpenCode { .. })) => Engine::Opencode,
                (None, _) => Engine::AppleFoundationModels,
            };
            let summary = Summary {
                text: notes.summary.clone(),
                decisions: imported.map_or_else(Vec::new, |file| file.decisions.clone()),
                next_steps: imported.map_or_else(Vec::new, |file| file.next_steps.clone()),
                generated_at_ms: Some(notes.generated_at_ms),
                excerpted: Some(notes.excerpted()),
            };
            (summary, engine)
        });
    Document {
        title: Some(meeting.title()),
        start_utc_ms: manifest.created_at_ms,
        offset_seconds,
        duration_ms: manifest.duration_ms.unwrap_or_default(),
        call_app: manifest.app.clone(),
        tags: manifest.tags.clone(),
        // The template the summary as it is now was written with: the file's
        // for an added meeting's own summary, none for one written here
        // without a template.
        template_name: manifest.notes.as_ref().map_or_else(
            || imported.and_then(|file| file.template_name.clone()),
            |notes| notes.template.clone(),
        ),
        summary,
        chapters: manifest
            .chapters
            .iter()
            .map(|chapter| Chapter {
                title: chapter.title.clone(),
                summary: chapter.summary.clone(),
                start_ms: chapter.start_ms,
            })
            .collect(),
        bookmarks: imported.map_or_else(Vec::new, |file| {
            file.moments
                .iter()
                .filter(|moment| moment.kind == MomentKind::Bookmark)
                .map(|moment| (moment.at_ms, moment.text.clone()))
                .collect()
        }),
        lines: meeting
            .entries
            .iter()
            .map(|entry| Line {
                start_ms: entry.start_ms,
                end_ms: entry.end_ms,
                label: Some(labels.of(entry).to_string()),
                text: entry.text.clone(),
            })
            .collect(),
    }
}

/// The pane's Export as, where its work starts: only while the lab is on.
pub fn perform(id: &str, format: Format, path: &std::path::Path) -> Result<(), String> {
    if !crate::labs::meeting_export_formats() {
        return Err("Turn on Labs › Export meetings as text and subtitles first".into());
    }
    export(id, format, path).map_err(|error| format!("{error:#}"))
}

/// Writes a finished meeting to `path` in `format`, owner-only and whole
/// (staged, then renamed).
pub fn export(id: &str, format: Format, path: &std::path::Path) -> color_eyre::Result<()> {
    let meeting = super::query::Library::new(super::root()?).meeting(id)?;
    if meeting.in_progress || meeting.status != super::MeetingStatus::Complete {
        color_eyre::eyre::bail!("Only a finished meeting can be exported");
    }
    let document = from_meeting(&meeting);
    crate::durable::write_private(path, document.render(format).as_bytes())?;
    Ok(())
}

#[cfg(test)]
#[path = "export_formats_tests.rs"]
mod tests;
