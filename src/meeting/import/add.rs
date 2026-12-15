//! Adds a read `.hushrelaymeeting` file to this computer's Meetings library
//! (docs/specs/hushrelay-meeting.md, "What the desktop makes of an added
//! meeting"). The meeting is written whole into a hidden staging folder and
//! renamed into place, so no reader ever sees half of it.

use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::Path;

use color_eyre::eyre::{Result, WrapErr, eyre};

use super::meeting_file::{Engine, MeetingFile, Source, Summary};
use super::sidecar::{CleanedLine, ImportedFile, SIDECAR_FILE};
use crate::app_settings::MeetingRetention;
use crate::meeting::delete::delete_in;
use crate::meeting::generator::NotesWriter;
use crate::meeting::speakers::{NameSource, SpeakerId};
use crate::meeting::{
    Chapter, MeetingManifest, MeetingNotes, MeetingSource, MeetingStatus, SAMPLE_RATE, SpeakerName,
    Speakers, TitleSource, TrackManifest, TranscriptEntry, default_title, publish_transcript_files,
    set_owner_only, sync_directory, write_manifest,
};

/// Where the file's meeting already is in this library, by the file's `id`.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum Here {
    New,
    /// This computer imported a file with the same id into this folder: kept
    /// unless the person chooses to replace it.
    Imported(String),
    /// This computer recorded it (its folder is named by the file's id):
    /// always kept, since this copy has the audio.
    Recorded(String),
}

/// What adding did.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum Outcome {
    Added(String),
    Replaced { id: String, previous: String },
    KeptMine(String),
    KeptRecorded(String),
}

/// The meeting as this computer stores it.
struct Prepared {
    manifest: MeetingManifest,
    entries: Vec<TranscriptEntry>,
    sidecar: ImportedFile,
}

pub fn here(root: &Path, file_id: &str) -> Here {
    let recorded = root.join(file_id);
    if recorded.join("manifest.json").is_file() && !recorded.join(SIDECAR_FILE).exists() {
        return Here::Recorded(file_id.into());
    }
    let Ok(entries) = fs::read_dir(root) else {
        return Here::New;
    };
    let mut imported = entries
        .flatten()
        .filter_map(|entry| entry.file_name().into_string().ok())
        .filter(|folder| !folder.starts_with('.'))
        .filter(|folder| ImportedFile::read_id(&root.join(folder)).as_deref() == Some(file_id))
        .collect::<Vec<_>>();
    imported.sort();
    imported
        .into_iter()
        .next()
        .map_or(Here::New, Here::Imported)
}

/// How long an added meeting is kept: imported meetings follow the
/// person's Meetings retention like any new meeting.
pub fn retention() -> MeetingRetention {
    crate::app_settings::meeting_retention().unwrap_or(MeetingRetention::DEFAULT)
}

/// Whether the meeting ended longer ago than `retention` keeps meetings, so
/// it would move to the Trash as soon as it was added.
pub fn past_retention(file: &MeetingFile, retention: MeetingRetention, now_ms: u64) -> bool {
    let ended = file.start.utc_ms.saturating_add(file.duration_ms);
    retention
        .max_age_ms()
        .is_some_and(|max_age_ms| now_ms.saturating_sub(ended) > max_age_ms)
}

/// Adds `file` to the meetings in `root`, or keeps the copy already here.
pub fn add(root: &Path, file: &MeetingFile, replace: bool, now_ms: u64) -> Result<Outcome> {
    add_with(
        root,
        file,
        replace,
        retention(),
        now_ms,
        crate::meeting::move_to_trash,
    )
}

pub(super) fn add_with(
    root: &Path,
    file: &MeetingFile,
    replace: bool,
    retention: MeetingRetention,
    now_ms: u64,
    move_to_trash: impl FnMut(&Path) -> Result<()>,
) -> Result<Outcome> {
    let previous = match here(root, &file.id) {
        Here::Recorded(folder) => return Ok(Outcome::KeptRecorded(folder)),
        Here::Imported(folder) if !replace => return Ok(Outcome::KeptMine(folder)),
        Here::Imported(folder) => Some(folder),
        Here::New => None,
    };
    if past_retention(file, retention, now_ms) {
        return Err(eyre!(
            "This meeting ended more than {} ago, longer than Meetings keeps meetings, so it \
would move to the Trash at once. Nothing was added.",
            retention.label()
        ));
    }
    let id = free_id(root, file.start.utc_ms);
    let prepared = prepare(file, &id, now_ms);
    write(root, &id, &prepared)?;
    tracing::info!(
        meeting = id,
        lines = prepared.entries.len(),
        skipped = file.skipped.len(),
        "added a meeting file"
    );
    let Some(previous) = previous else {
        return Ok(Outcome::Added(id));
    };
    delete_in(root, &previous, move_to_trash).map_err(|error| {
        eyre!(
            "Added {id}, but the earlier copy {previous} stayed: {}",
            error.message()
        )
    })?;
    Ok(Outcome::Replaced { id, previous })
}

/// `<start ms>-<n>`, named by Hushrelay and never by the file.
fn free_id(root: &Path, utc_ms: u64) -> String {
    (u64::from(std::process::id())..)
        .map(|n| format!("{utc_ms}-{n}"))
        .find(|id| !root.join(id).exists() && !root.join(staging_name(id)).exists())
        .expect("a free folder name")
}

fn staging_name(id: &str) -> String {
    format!(".{id}.importing")
}

fn write(root: &Path, id: &str, prepared: &Prepared) -> Result<()> {
    fs::create_dir_all(root).wrap_err("could not create the meetings folder")?;
    let staging = root.join(staging_name(id));
    let written = (|| -> Result<()> {
        fs::create_dir(&staging)?;
        set_owner_only(&staging, true)?;
        publish_transcript_files(&staging, &prepared.manifest, &prepared.entries)?;
        let mut sidecar = serde_json::to_vec_pretty(&prepared.sidecar)?;
        sidecar.push(b'\n');
        crate::durable::write_private(&staging.join(SIDECAR_FILE), &sidecar)?;
        write_manifest(&staging, &prepared.manifest)?;
        sync_directory(&staging)?;
        fs::rename(&staging, root.join(id))?;
        sync_directory(root)?;
        Ok(())
    })();
    if written.is_err() {
        let _ = fs::remove_dir_all(&staging);
    }
    written.wrap_err("could not add the meeting")
}

/// The manifest, transcript and sidecar `file` becomes under folder `id`.
fn prepare(file: &MeetingFile, id: &str, now_ms: u64) -> Prepared {
    let mut speakers = Speakers::default();
    let mut names: HashMap<&str, SpeakerId> = HashMap::new();
    let mut unnamed = 0;
    for speaker in &file.speakers {
        match SpeakerName::parse(&speaker.name) {
            Some(name) => {
                names.insert(&speaker.id, speakers.add(name, NameSource::CallApp));
            }
            None => unnamed += 1,
        }
    }
    let mut keys = HashSet::new();
    let mut left_out = 0;
    let mut kept = Vec::new();
    for segment in &file.segments {
        let source = match segment.source {
            Source::Microphone => MeetingSource::Microphone,
            Source::System | Source::Room => MeetingSource::System,
        };
        if !keys.insert((source, segment.start_ms, segment.end_ms)) {
            left_out += 1;
            continue;
        }
        let mut entry =
            TranscriptEntry::new(source, segment.start_ms, segment.end_ms, &segment.text);
        if source == MeetingSource::System {
            entry.speaker = segment
                .speaker
                .as_deref()
                .and_then(|speaker| names.get(speaker).cloned());
        }
        kept.push((entry, segment.cleaned.clone()));
    }
    kept.sort_by_key(|(entry, _)| entry.start_ms);
    let transcript_chars = kept
        .iter()
        .map(|(entry, _)| entry.text.chars().count())
        .sum();
    let lines = kept
        .iter()
        .map(|(entry, cleaned)| CleanedLine {
            source: entry.source,
            start_ms: entry.start_ms,
            end_ms: entry.end_ms,
            cleaned: cleaned.clone(),
        })
        .collect();
    let entries = kept.into_iter().map(|(entry, _)| entry).collect();
    let summary = file.summary.as_ref();
    let mut manifest = manifest(file, id, speakers, transcript_chars, now_ms);
    // What this computer could not keep is said, never dropped silently.
    if left_out > 0 {
        manifest.warnings.push(format!(
            "{left_out} line(s) of the meeting file were left out: a room line had the same \
span as a system line"
        ));
    }
    if unnamed > 0 {
        manifest.warnings.push(format!(
            "{unnamed} speaker name(s) in the meeting file are labels Hushrelay keeps for itself, \
so their lines carry no name"
        ));
    }
    Prepared {
        manifest,
        entries,
        sidecar: ImportedFile {
            id: file.id.clone(),
            file_version: file.version,
            made_by: file.made_by.clone(),
            start: file.start.clone(),
            device: file.device.clone(),
            cleanup: file.cleanup,
            summarizer: file.summarizer.clone(),
            decisions: summary.map_or_else(Vec::new, |summary| summary.decisions.clone()),
            next_steps: summary.map_or_else(Vec::new, |summary| summary.next_steps.clone()),
            moments: file.moments.clone(),
            template_name: file.template_name.clone(),
            lines,
        },
    }
}

fn manifest(
    file: &MeetingFile,
    id: &str,
    speakers: Speakers,
    transcript_chars: usize,
    now_ms: u64,
) -> MeetingManifest {
    let created_at_ms = file.start.utc_ms;
    let track = |name: &str| TrackManifest {
        file: name.into(),
        sample_rate: Some(SAMPLE_RATE),
        ..TrackManifest::default()
    };
    MeetingManifest {
        schema_version: 1,
        id: id.into(),
        title: file
            .title
            .clone()
            .unwrap_or_else(|| default_title(None, created_at_ms)),
        status: MeetingStatus::Complete,
        created_at_ms,
        ended_at_ms: Some(created_at_ms.saturating_add(file.duration_ms)),
        duration_ms: Some(file.duration_ms),
        system: track("system.wav"),
        microphone: track("microphone.wav"),
        live_transcription_error: None,
        error: None,
        app: file.call_app.clone(),
        export_path: None,
        export_error: None,
        echo_suppressed_utterances: 0,
        provisional_title: None,
        notes: file
            .summary
            .as_ref()
            .map(|summary| notes(file, summary, transcript_chars, now_ms)),
        notes_error: None,
        calendar: None,
        title_source: Some(if file.title.is_some() {
            TitleSource::User
        } else {
            TitleSource::Default
        }),
        chapters: file
            .chapters
            .iter()
            .map(|chapter| Chapter {
                title: chapter.title.clone(),
                summary: chapter.summary.clone(),
                start_ms: chapter.start_ms,
            })
            .collect(),
        tags: crate::meeting::tags::normalize(&file.tags),
        chapters_refined: file.chapters_refined,
        retention_applies: true,
        export_sha256: None,
        export_marked: false,
        notes_export_path: None,
        notes_export_sha256: None,
        notes_export_removed: false,
        // There never was audio: the meeting reads as one whose audio is gone.
        audio_removed_at_ms: Some(now_ms),
        transcript_language: None,
        summary_template: None,
        // One microphone that heard everyone reads as `Speaker`, as an
        // imported audio file's one track does; a desktop's two tracks keep
        // `You` and `Them`.
        imported: file
            .segments
            .iter()
            .any(|segment| segment.source == Source::Room),
        speakers,
        diarizer_version: None,
        warnings: Vec::new(),
    }
}

fn notes(
    file: &MeetingFile,
    summary: &Summary,
    transcript_chars: usize,
    now_ms: u64,
) -> MeetingNotes {
    let (excerpt_chars, transcript_chars) = if summary.excerpted == Some(true) {
        (0, transcript_chars.max(1))
    } else {
        (transcript_chars, transcript_chars)
    };
    MeetingNotes {
        title: file.title.clone().unwrap_or_default(),
        summary: summary.text.clone(),
        generated_at_ms: summary.generated_at_ms.unwrap_or(now_ms),
        elapsed_ms: 0,
        excerpt_chars,
        transcript_chars,
        written_by: match file.summarizer.engine {
            Engine::AppleFoundationModels => Some(NotesWriter::AppleIntelligence),
            Engine::Opencode => Some(NotesWriter::OpenCode {
                model: file.summarizer.model.clone(),
            }),
            Engine::GeminiNano | Engine::None | Engine::Unknown => None,
        },
        // The summary is the file's, so it keeps the template the file names;
        // a summary written here again replaces both.
        template: file.template_name.clone(),
        // The file's decisions and next steps are kept in imported.json.
        outcomes: None,
    }
}

#[cfg(test)]
#[path = "add_tests.rs"]
mod tests;
