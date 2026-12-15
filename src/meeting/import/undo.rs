//! Undo after the Meetings pane adds a meeting file (docs/specs/hushrelay-meeting.md,
//! "Undo"): Undo moves the added meeting to the Trash and, after a Replace,
//! puts the earlier imported meeting back. It lasts until the person edits
//! the added meeting or adds another file, and survives a restart.
//!
//! A Replace therefore does not trash the earlier meeting at once: its folder
//! waits in the meetings root's hidden `.replaced` folder, which no listing,
//! expiry, or recovery scan reads (none has a manifest at its top level),
//! and its exported Markdown stays where it is. When the Undo ends, the
//! earlier meeting goes to the Trash as a Replace always sent it, never `rm`.
//! What the Undo needs is kept in the root's hidden `.import-undo.json`.
//! Anything held that no record names (a quit or a crash between setting a
//! meeting aside and writing its record) goes to the Trash on the expiry
//! pass ([`sweep_stranded`]).

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard};

use color_eyre::eyre::{Result, WrapErr, eyre};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use super::add::{Here, Outcome, add_with, retention};
use super::meeting_file::MeetingFile;
use crate::app_settings::MeetingRetention;

const RECORD: &str = ".import-undo.json";
const HELD: &str = ".replaced";

/// One add, Undo, check, or sweep at a time: the sweep must never see a
/// meeting set aside before its record is written.
static HOLD: Mutex<()> = Mutex::new(());

fn hold() -> MutexGuard<'static, ()> {
    HOLD.lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

/// What the last add left to undo.
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct Undo {
    /// The added meeting's folder.
    pub added: String,
    /// The earlier imported meeting a Replace swapped out, held to put back.
    pub previous: Option<String>,
    /// The confirmation's parts: the title, the line count, and who wrote
    /// the summary (`None` without one).
    pub title: String,
    pub lines: usize,
    pub summary_by: Option<String>,
    /// The added meeting's manifest and transcript as added: any change is
    /// an edit, which ends the Undo.
    fingerprint: String,
}

impl Undo {
    /// An Undo with nothing on disk behind it, for the Meetings pane's scenes.
    pub fn scene(title: &str, lines: usize, summary_by: Option<&str>) -> Self {
        Self {
            added: "scene".into(),
            previous: None,
            title: title.into(),
            lines,
            summary_by: summary_by.map(Into::into),
            fingerprint: String::new(),
        }
    }
}

/// Adds `file` as the pane's Add (or Replace, with `replace`) does, ending any
/// earlier Undo first, and keeps what this one needs. Keep mine and a meeting
/// this computer recorded add nothing and leave no Undo.
pub fn add(
    root: &Path,
    file: &MeetingFile,
    replace: bool,
    now_ms: u64,
    move_to_trash: impl FnMut(&Path) -> Result<()>,
) -> Result<(Outcome, Option<Undo>)> {
    let _hold = hold();
    add_in(root, file, replace, retention(), now_ms, move_to_trash)
}

fn add_in(
    root: &Path,
    file: &MeetingFile,
    replace: bool,
    retention: MeetingRetention,
    now_ms: u64,
    mut move_to_trash: impl FnMut(&Path) -> Result<()>,
) -> Result<(Outcome, Option<Undo>)> {
    // Keep mine and a meeting recorded here add nothing, so they leave the
    // last Undo as it was.
    let adds = match super::add::here(root, &file.id) {
        Here::New => true,
        Here::Imported(_) => replace,
        Here::Recorded(_) => false,
    };
    if adds {
        finish(root, &mut move_to_trash)?;
    }
    let held = root.join(HELD);
    let outcome = add_with(root, file, replace, retention, now_ms, |path| {
        // Only the earlier meeting's folder waits; its Markdown stays put
        // and goes to the Trash with it when the Undo ends.
        if path.parent() != Some(root) {
            return Ok(());
        }
        let name = path.file_name().ok_or_else(|| eyre!("no folder name"))?;
        fs::create_dir_all(&held)?;
        fs::rename(path, held.join(name)).wrap_err("could not set the earlier meeting aside")
    })?;
    let (added, previous) = match &outcome {
        Outcome::Added(id) => (id.clone(), None),
        Outcome::Replaced { id, previous } => (id.clone(), Some(previous.clone())),
        Outcome::KeptMine(_) | Outcome::KeptRecorded(_) => return Ok((outcome, None)),
    };
    let undo = Undo {
        fingerprint: fingerprint(&root.join(&added))?,
        added,
        previous,
        title: file.title.clone().unwrap_or_default(),
        lines: file.segments.len(),
        summary_by: file
            .summary
            .as_ref()
            .map(|_| file.summarizer.engine.shown().to_owned()),
    };
    let mut bytes = serde_json::to_vec_pretty(&undo)?;
    bytes.push(b'\n');
    crate::durable::write_private(&root.join(RECORD), &bytes)?;
    Ok((outcome, Some(undo)))
}

/// The Undo still on offer, or `None`. One whose meeting was edited or is
/// gone ends here, sending a held earlier meeting to the Trash.
pub fn current(root: &Path, move_to_trash: impl FnMut(&Path) -> Result<()>) -> Option<Undo> {
    let _hold = hold();
    let undo = read(root)?;
    if fingerprint(&root.join(&undo.added)).ok().as_ref() == Some(&undo.fingerprint) {
        return Some(undo);
    }
    if let Err(error) = finish(root, move_to_trash) {
        tracing::warn!(%error, "could not end a meeting file's Undo");
    }
    None
}

/// Undo: the added meeting to the Trash and, after a Replace, the earlier
/// one back in its own folder. Refused once the added meeting was edited.
pub fn undo(root: &Path, mut move_to_trash: impl FnMut(&Path) -> Result<()>) -> Result<Undo> {
    let _hold = hold();
    let undo = read(root).ok_or_else(|| eyre!("There is nothing to undo."))?;
    if fingerprint(&root.join(&undo.added)).ok().as_ref() != Some(&undo.fingerprint) {
        finish(root, &mut move_to_trash)?;
        return Err(eyre!(
            "The added meeting was changed since, so it can't be undone."
        ));
    }
    crate::meeting::delete::delete_in(root, &undo.added, &mut move_to_trash)
        .map_err(|error| eyre!("{}", error.message()))?;
    if let Some(previous) = &undo.previous {
        fs::rename(root.join(HELD).join(previous), root.join(previous))
            .wrap_err("could not put the earlier meeting back")?;
    }
    fs::remove_file(root.join(RECORD))?;
    Ok(undo)
}

/// Ends the Undo: a held earlier meeting goes to the Trash, as the Replace
/// asked, and the record goes.
fn finish(root: &Path, mut move_to_trash: impl FnMut(&Path) -> Result<()>) -> Result<()> {
    let Some(undo) = read(root) else {
        return Ok(());
    };
    if let Some(previous) = &undo.previous {
        let held = root.join(HELD).join(previous);
        if held.join("manifest.json").is_file() {
            crate::meeting::delete::delete_meeting(&held, &mut move_to_trash)
                .map_err(|error| eyre!("{}", error.message()))?;
        }
    }
    match fs::remove_file(root.join(RECORD)) {
        Err(error) if error.kind() != std::io::ErrorKind::NotFound => Err(error.into()),
        _ => Ok(()),
    }
}

/// Moves to the Trash each meeting held in `.replaced` that no Undo record
/// names, as its Replace asked, and anything else found there. Returns how
/// many went; one that can't go now stays for the next pass.
pub fn sweep_stranded(
    root: &Path,
    mut move_to_trash: impl FnMut(&Path) -> Result<()>,
) -> Result<usize> {
    let _hold = hold();
    let entries = match fs::read_dir(root.join(HELD)) {
        Ok(entries) => entries,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(0),
        Err(error) => return Err(error.into()),
    };
    let named = read(root).and_then(|undo| undo.previous);
    let mut moved = 0;
    for entry in entries {
        let path = entry?.path();
        if named
            .as_deref()
            .is_some_and(|named| path.file_name() == Some(named.as_ref()))
        {
            continue;
        }
        let trashed = if path.join("manifest.json").is_file() {
            crate::meeting::delete::delete_meeting(&path, &mut move_to_trash)
                .map(drop)
                .map_err(|error| eyre!("{}", error.message()))
        } else {
            move_to_trash(&path)
        };
        match trashed {
            Ok(()) => {
                moved += 1;
                tracing::info!(held = %path.display(), "moved a replaced meeting no Undo names to the Trash");
            }
            Err(error) => {
                tracing::info!(%error, held = %path.display(), "kept a replaced meeting for now");
            }
        }
    }
    Ok(moved)
}

fn read(root: &Path) -> Option<Undo> {
    serde_json::from_slice(&fs::read(root.join(RECORD)).ok()?).ok()
}

fn fingerprint(directory: &Path) -> Result<String> {
    let mut hash = Sha256::new();
    for name in ["manifest.json", "transcript.ndjson"] {
        let path: PathBuf = directory.join(name);
        hash.update(
            fs::read(&path).wrap_err_with(|| format!("could not read {}", path.display()))?,
        );
        hash.update([0]);
    }
    Ok(hash
        .finalize()
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect())
}

#[cfg(test)]
#[path = "undo_tests.rs"]
mod tests;
