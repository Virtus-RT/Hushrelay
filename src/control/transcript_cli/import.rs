//! `hushrelay meetings import FILE`: opens a `.hushrelaymeeting` file and shows
//! what it holds, as the review sheet does; `--add` then adds it
//! (docs/specs/hushrelay-meeting.md, "Arrival"). Runs without the app, like
//! `meetings tags add`; the Meetings pane shows the meeting on its next scan.

use std::collections::BTreeMap;
use std::fs::File;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};

use clap::Args;
use color_eyre::eyre::{Result, WrapErr, eyre};
use serde_json::json;

use crate::meeting::import::ImportedFile;
use crate::meeting::import::add::{self, Here, Outcome};
use crate::meeting::import::meeting_file::{self, Cleanup, MAX_BYTES, MeetingFile};
use crate::meeting::import::{next_step_line, recorded_on, recorder_clock};
use crate::meeting::query::Meeting;
use crate::meeting::query::iso_local;
use crate::meeting::{TranscriptEntry, TranscriptEntryKey, format_duration};

/// Strings from the file are shown at most this long; `meetings show` has the rest.
const SHOWN_CHARS: usize = 64;

#[derive(Args, Debug)]
pub struct ImportArgs {
    /// The `.hushrelaymeeting` file another Hushrelay exported.
    pub path: PathBuf,
    /// Add the meeting after reading it. Without this, nothing changes.
    #[arg(long)]
    pub add: bool,
    /// With --add, swap a meeting imported here before from the same file
    /// for this one; the earlier copy moves to the Trash.
    #[arg(long, requires = "add")]
    pub replace: bool,
    #[arg(long)]
    pub json: bool,
}

/// Whether Meetings is on in the saved settings (and no policy locks it).
pub(super) fn meetings_on() -> bool {
    crate::app_settings::AppSettings::read().is_ok_and(|settings| settings.meetings.available())
}

/// Reads `args.path` and shows it; with `--add`, adds it to `root`.
pub(super) fn run(
    root: &Path,
    args: &ImportArgs,
    meetings_on: bool,
    now: u64,
    out: &mut impl Write,
) -> Result<()> {
    if !meetings_on {
        return Err(eyre!("{}", crate::app_settings::meetings_off_reason()));
    }
    let file = open(&args.path)?;
    let here = add::here(root, &file.id);
    let added = if args.add {
        Some(add::add(root, &file, args.replace, now)?)
    } else {
        None
    };
    if args.json {
        serde_json::to_writer_pretty(&mut *out, &review_json(&file, &here, added.as_ref()))?;
        writeln!(out)?;
        return Ok(());
    }
    write!(out, "{}", review_text(&file, &here))?;
    writeln!(out, "{}", outcome_text(&file, &args.path, added.as_ref()))?;
    Ok(())
}

/// The file's bytes, read no further than the format allows, then read.
fn open(path: &Path) -> Result<MeetingFile> {
    let mut bytes = Vec::new();
    File::open(path)
        .wrap_err_with(|| format!("could not open {}", path.display()))?
        .take(MAX_BYTES as u64 + 1)
        .read_to_end(&mut bytes)
        .wrap_err_with(|| format!("could not read {}", path.display()))?;
    meeting_file::read(&bytes).map_err(|refusal| {
        eyre!(
            "{} Nothing was added ({}).",
            refusal.sentence(),
            refusal.name()
        )
    })
}

fn is_terminal_control(c: char) -> bool {
    c.is_control()
        || matches!(
            c,
            '\u{061c}' | '\u{200e}' | '\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}'
        )
}

fn shown(text: &str) -> String {
    let safe: String = text
        .chars()
        .map(|c| if is_terminal_control(c) { ' ' } else { c })
        .collect();
    let line = safe.split_whitespace().collect::<Vec<_>>().join(" ");
    if line.chars().count() <= SHOWN_CHARS {
        return line;
    }
    let mut short = line.chars().take(SHOWN_CHARS).collect::<String>();
    short.push('…');
    short
}

fn title(file: &MeetingFile) -> String {
    file.title.as_deref().map_or_else(
        || format!("Meeting at {}", iso_local(file.start.utc_ms)),
        shown,
    )
}

fn review_text(file: &MeetingFile, here: &Here) -> String {
    let mut lines = vec![title(file)];
    let device = recorded_on(&file.device, &file.made_by);
    if !device.is_empty() {
        lines.push(format!("- Recorded on: {device}"));
    }
    let recorder = recorder_clock(file.start.utc_ms, file.start.offset_seconds);
    let zone = file
        .start
        .time_zone
        .as_deref()
        .map_or_else(String::new, |zone| format!(" ({zone})"));
    let local = iso_local(file.start.utc_ms);
    lines.push(if local == recorder {
        format!("- Started: {recorder}{zone}")
    } else {
        format!("- Started: {recorder}{zone}, {local} here")
    });
    lines.push(format!(
        "- Duration: {} · {} lines{}",
        format_duration(file.duration_ms),
        file.segments.len(),
        match file.cleanup {
            Cleanup::Rules => ", cleaned by the recorder's rules",
            Cleanup::None | Cleanup::Unknown => "",
        }
    ));
    match &file.summary {
        Some(summary) => {
            lines.push(format!(
                "- Summary by {}: {}",
                file.summarizer.engine.shown(),
                shown(&summary.text)
            ));
            for decision in &summary.decisions {
                lines.push(format!("  - Decision: {}", shown(decision)));
            }
            for step in &summary.next_steps {
                lines.push(format!("  - Next step: {}", shown(&next_step_line(step))));
            }
        }
        None => lines.push("- No summary".into()),
    }
    if !file.chapters.is_empty() {
        let names = file
            .chapters
            .iter()
            .map(|chapter| shown(&chapter.title))
            .collect::<Vec<_>>();
        lines.push(format!("- Chapters: {}", names.join(", ")));
    }
    if !file.skipped.is_empty() {
        lines.push(format!("- Skipped in the file: {}", skipped_text(file)));
    }
    if file.newer_version {
        lines.push(format!(
            "- Made by a newer Hushrelay (version {}); parts this version doesn't know were skipped.",
            file.version
        ));
    }
    lines.push(match here {
        Here::New => "- New: not in this computer's Meetings yet".into(),
        Here::Imported(id) => format!("- Already here as {id}, imported from this file before"),
        Here::Recorded(id) => format!("- Already here as {id}, recorded on this computer"),
    });
    let mut text = lines.join("\n");
    text.push('\n');
    text
}

/// `3 (unknownField 2, badField 1), such as device.name, segments[4].cleaned`.
fn skipped_text(file: &MeetingFile) -> String {
    let mut counts = BTreeMap::new();
    for skipped in &file.skipped {
        *counts.entry(skipped.reason).or_insert(0) += 1;
    }
    let counts = counts
        .iter()
        .map(|(reason, count)| format!("{} {count}", reason.name()))
        .collect::<Vec<_>>();
    let examples = file
        .skipped
        .iter()
        .take(3)
        .map(|skipped| shown(&skipped.path))
        .collect::<Vec<_>>();
    format!(
        "{} ({}), such as {}",
        file.skipped.len(),
        counts.join(", "),
        examples.join(", ")
    )
}

fn outcome_text(file: &MeetingFile, path: &Path, added: Option<&Outcome>) -> String {
    let summary = file.summary.as_ref().map_or_else(String::new, |_| {
        format!(" · summary by {}", file.summarizer.engine.shown())
    });
    let lines = file.segments.len();
    match added {
        None => format!(
            "\nThe file holds the transcript and summary unencrypted: whoever has it can read it. \
An added meeting is kept as long as Meetings keeps meetings ({}).\nNothing was added. To add it: \
hushrelay meetings import {} --add",
            add::retention().label(),
            shell_word(path)
        ),
        Some(Outcome::Added(id)) => format!(
            "\nAdded \"{}\" as {id} · {lines} lines{summary}. To undo: hushrelay meetings delete {id}",
            title(file)
        ),
        Some(Outcome::Replaced { id, previous }) => format!(
            "\nReplaced {previous} (moved to the Trash) with {id} · {lines} lines{summary}."
        ),
        Some(Outcome::KeptMine(id)) => format!(
            "\nAlready here as {id} · kept yours. Add --replace to swap it for this file; \
changes made here to that meeting are lost."
        ),
        Some(Outcome::KeptRecorded(id)) => {
            format!("\nAlready here: this computer recorded it as {id}, so yours was kept.")
        }
    }
}

/// `path` as one shell word, quoted when it needs to be.
fn shell_word(path: &Path) -> String {
    let text = path.to_string_lossy();
    if text
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || "/._-+,:@".contains(c))
    {
        text.into_owned()
    } else {
        format!("'{}'", text.replace('\'', r"'\''"))
    }
}

fn review_json(file: &MeetingFile, here: &Here, added: Option<&Outcome>) -> serde_json::Value {
    let (result, meeting_id, replaced) = match added {
        None => ("review", None, None),
        Some(Outcome::Added(id)) => ("added", Some(id), None),
        Some(Outcome::Replaced { id, previous }) => ("replaced", Some(id), Some(previous)),
        Some(Outcome::KeptMine(id) | Outcome::KeptRecorded(id)) => ("kept", Some(id), None),
    };
    let already_here = match here {
        Here::New => serde_json::Value::Null,
        Here::Imported(id) => json!({"id": id, "recorded_here": false}),
        Here::Recorded(id) => json!({"id": id, "recorded_here": true}),
    };
    let summary = file.summary.as_ref();
    json!({
        "version": 1,
        "result": result,
        "meeting_id": meeting_id,
        "replaced": replaced,
        "already_here": already_here,
        "file": {
            "id": file.id,
            "version": file.version,
            "newer_version": file.newer_version,
            "title": file.title,
            "start": {
                "utc_ms": file.start.utc_ms,
                "offset_seconds": file.start.offset_seconds,
                "time_zone": file.start.time_zone,
            },
            "duration_ms": file.duration_ms,
            "made_by": file.made_by,
            "device": file.device,
            "cleanup": file.cleanup,
            "lines": file.segments.len(),
            "summarizer": file.summarizer,
            "summary": summary.map(|summary| &summary.text),
            "decisions": summary.map_or(&[][..], |summary| &summary.decisions),
            "next_steps": summary.map_or(&[][..], |summary| &summary.next_steps),
            "chapters": file.chapters.iter().map(|chapter| &chapter.title).collect::<Vec<_>>(),
        },
        "skipped": file.skipped,
    })
}

/// `Meeting.imported_file`: what the file said about where it was recorded.
pub(super) fn file_json(file: &ImportedFile) -> serde_json::Value {
    json!({
        "id": file.id,
        "made_by": file.made_by,
        "device": file.device,
        "start": {
            "utc_ms": file.start.utc_ms,
            "offset_seconds": file.start.offset_seconds,
            "time_zone": file.start.time_zone,
        },
        "cleanup": file.cleanup,
        "summarizer": file.summarizer,
    })
}

/// Adds a meeting file's decisions and next steps to `notes`, for a meeting
/// added from one that carried any.
pub(super) fn add_outcomes(notes: &mut serde_json::Value, meeting: &Meeting) {
    if let Some(file) = &meeting.imported_file
        && file.outcomes().next().is_some()
    {
        notes["decisions"] = json!(file.decisions);
        notes["next_steps"] = json!(file.next_steps);
        notes["summarizer"] = json!(file.summarizer);
    }
}

/// Transcript entries as JSON; a meeting file's line also carries the
/// recorder's `cleaned` text where it differs from what was heard.
pub(super) fn entries_json<'a>(
    meeting: &Meeting,
    entries: impl IntoIterator<Item = &'a TranscriptEntry>,
) -> Result<serde_json::Value> {
    let cleaned = meeting
        .imported_file
        .as_ref()
        .map(ImportedFile::cleaned_lines)
        .unwrap_or_default();
    entries
        .into_iter()
        .map(|entry| {
            let mut json = serde_json::to_value(entry)?;
            if let Some(text) = cleaned
                .get(&TranscriptEntryKey::of(entry))
                .filter(|text| **text != entry.text)
            {
                json["cleaned"] = json!(text);
            }
            Ok(json)
        })
        .collect()
}

#[cfg(test)]
#[path = "import_tests.rs"]
mod tests;
