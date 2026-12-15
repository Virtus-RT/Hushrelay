//! The final pass of a meeting whose audio is complete: its transcript and
//! the user's Markdown copy, or `final.pending` recovery when Hushrelay is
//! quitting. The caller publishes its finished event once it is kept.

use std::fs;
use std::path::Path;

use color_eyre::eyre::Result;

use super::{
    FINAL_PENDING_FILE, MeetingManifest, MeetingStatus, TranscriptEntry, transcribe, write_manifest,
};

/// Moves a meeting whose final pass succeeded with no speech to the Trash,
/// through the pane's delete path, with its exported Markdown. Returns
/// whether it was discarded: a Failed, Interrupted, or unfinished meeting, or
/// one with any transcript entry, is never touched.
pub(crate) fn discard_if_empty(manifest: &MeetingManifest) -> Result<bool> {
    discard_if_empty_in(&super::root()?, manifest, super::os::move_to_trash)
}

/// [`discard_if_empty`] against `root`, moving through `move_to_trash` as
/// [`super::delete::delete_meeting`] does. The folder's lock must be free:
/// callers have already joined the recorder or the recovery worker.
pub(super) fn discard_if_empty_in(
    root: &Path,
    manifest: &MeetingManifest,
    move_to_trash: impl FnMut(&Path) -> Result<()>,
) -> Result<bool> {
    if manifest.status != MeetingStatus::Complete
        || manifest.error.is_some()
        || !manifest.warnings.is_empty()
    {
        return Ok(false);
    }
    // Echo suppression removed utterances from this meeting: its silence is
    // not proof that nobody spoke, so keep it even with no transcript entries.
    if manifest.echo_suppressed_utterances > 0 {
        return Ok(false);
    }
    let directory = root.join(&manifest.id);
    if !super::final_transcript_exists(&directory) {
        return Ok(false);
    }
    let entries = super::read_ndjson::<TranscriptEntry>(&directory.join("transcript.ndjson"))?;
    if !entries.is_empty() {
        return Ok(false);
    }
    let trashed = super::delete::delete_in(root, &manifest.id, move_to_trash)?;
    tracing::info!(
        meeting = trashed.id,
        title = trashed.title,
        markdown = trashed.markdown,
        "discarded a meeting with no speech; moved it to the Trash"
    );
    Ok(true)
}

/// A completed meeting's fate at the end of its final pass: an empty one goes
/// to the Trash, and a kept one publishes its finished event. Returns whether
/// it was kept, so a caller can show that result. A meeting that is not
/// Complete is left alone and not announced. Notes are the caller's business.
pub(crate) fn keep_or_discard(manifest: &MeetingManifest) -> bool {
    match discard_if_empty(manifest) {
        Ok(true) => return false,
        Ok(false) => {}
        Err(error) => {
            tracing::warn!(%error, meeting = manifest.id, "could not discard a meeting with no speech");
        }
    }
    if manifest.status == MeetingStatus::Complete {
        super::finished_events::publish(&manifest.id);
    }
    true
}

/// Transcribes a meeting whose audio is complete, with the folder's lock
/// held. A failure while quitting keeps `final.pending` and
/// leaves it Interrupted for the next launch; any other failure keeps the
/// meeting Interrupted with its error.
pub(crate) fn finish_transcription(
    directory: &Path,
    mut manifest: MeetingManifest,
    selection: &crate::transcription::models::TranscriptionSelection,
) -> Result<MeetingManifest> {
    let result = transcribe(directory, &mut manifest, selection, None);
    super::keep_rename(directory, &mut manifest);
    settle_final_pass(
        directory,
        manifest,
        result,
        crate::desktop::process_exit::quitting(),
    )
}

/// Where a final pass that ended with `result` leaves its meeting: Complete,
/// Interrupted for the next launch when `quitting` cut it short, or
/// Interrupted with its error.
pub(super) fn settle_final_pass(
    directory: &Path,
    mut manifest: MeetingManifest,
    result: Result<()>,
    quitting: bool,
) -> Result<MeetingManifest> {
    match result {
        Ok(()) => {
            complete(directory, &mut manifest)?;
            Ok(manifest)
        }
        Err(error) if quitting => {
            // Quitting cut the final pass short: like quitting while
            // recording, the transcript finishes at the next launch.
            manifest.status = MeetingStatus::Interrupted;
            manifest.error = None;
            fs::write(directory.join(FINAL_PENDING_FILE), b"")?;
            write_manifest(directory, &manifest)?;
            tracing::info!(
                meeting = manifest.id,
                %error,
                "Hushrelay quit during final transcription; the transcript finishes at the next launch"
            );
            Ok(manifest)
        }
        Err(error) => {
            manifest.status = MeetingStatus::Interrupted;
            manifest.error = Some(format!("{error:#}"));
            write_manifest(directory, &manifest)?;
            let _ = fs::remove_file(directory.join(FINAL_PENDING_FILE));
            // A failed final pass is never retried, so an import's audio goes too.
            if let Err(forget) = forget_imported_audio(directory, &mut manifest) {
                tracing::warn!(error = %forget, meeting = manifest.id, "could not delete an imported file's audio");
            }
            Err(error)
        }
    }
}

/// Marks a meeting whose final pass succeeded Complete; an imported file's
/// audio goes now ([`forget_imported_audio`]).
fn complete(directory: &Path, manifest: &mut MeetingManifest) -> Result<()> {
    manifest.status = MeetingStatus::Complete;
    manifest.error = None;
    if manifest.imported {
        return forget_imported_audio(directory, manifest);
    }
    write_manifest(directory, manifest)
}

/// Deletes an imported file's decoded audio once its meeting is in a final
/// state: transcribed, failed, or abandoned by recovery. Imported audio is
/// never kept (no retention, no Keep recordings), and the file it came from
/// stays where it was: only the meeting folder's own tracks, by plain file
/// name, are deleted. They are deleted rather than moved to the Trash, so no
/// copy outlives the transcript. The manifest says so first, so a crash in
/// between leaves at worst a stray track that the launch sweep deletes. A
/// recorded meeting is left alone.
pub(super) fn forget_imported_audio(
    directory: &Path,
    manifest: &mut MeetingManifest,
) -> Result<()> {
    if !manifest.imported {
        return Ok(());
    }
    manifest
        .audio_removed_at_ms
        .get_or_insert_with(super::now_ms);
    write_manifest(directory, manifest)?;
    for file in [&manifest.system.file, &manifest.microphone.file] {
        if Path::new(file).file_name() != Some(std::ffi::OsStr::new(file)) {
            continue;
        }
        match fs::remove_file(directory.join(file)) {
            Ok(()) => {}
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
            Err(error) => {
                tracing::warn!(%error, meeting = manifest.id, "could not delete an imported file's audio");
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn meeting(name: &str, imported: bool) -> (std::path::PathBuf, MeetingManifest) {
        let directory = std::env::temp_dir().join(format!(
            "hushrelay-finish-{name}-{}-{}",
            std::process::id(),
            super::super::now_ms()
        ));
        fs::create_dir_all(&directory).unwrap();
        fs::write(directory.join("system.wav"), b"decoded").unwrap();
        fs::write(directory.join("microphone.wav"), b"empty").unwrap();
        let manifest: MeetingManifest = serde_json::from_value(serde_json::json!({
            "schema_version": 1,
            "id": "1760000000000-1",
            "title": "Interview",
            "status": "transcribing",
            "created_at_ms": 1_760_000_000_000_u64,
            "system": {"file": "system.wav", "samples": 16_000, "dropped_packets": 0},
            "microphone": {"file": "microphone.wav", "samples": 0, "dropped_packets": 0},
            "imported": imported,
        }))
        .unwrap();
        (directory, manifest)
    }

    #[test]
    fn an_imported_file_s_audio_is_deleted_once_it_is_transcribed() {
        let (directory, mut manifest) = meeting("imported", true);
        complete(&directory, &mut manifest).unwrap();
        assert!(!directory.join("system.wav").exists());
        assert!(!directory.join("microphone.wav").exists());
        let saved = super::super::read_manifest(&directory).unwrap();
        assert_eq!(saved.status, MeetingStatus::Complete);
        assert!(saved.audio_removed_at_ms.is_some());
        // Finishing again (a recovery) has nothing left to delete.
        complete(&directory, &mut manifest).unwrap();
        fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn an_imported_file_s_audio_is_deleted_when_its_final_pass_fails_and_never_its_source() {
        let (directory, mut manifest) = meeting("failed", true);
        // The person's file, beside the meeting folder.
        let name = format!("{}.m4a", directory.file_name().unwrap().to_string_lossy());
        let source = directory.parent().unwrap().join(&name);
        fs::write(&source, b"the person's file").unwrap();
        manifest.status = MeetingStatus::Interrupted;
        manifest.error = Some("the model failed".into());
        manifest.system.file = format!("../{name}");
        forget_imported_audio(&directory, &mut manifest).unwrap();
        assert!(
            source.exists(),
            "a track named outside the folder is never deleted"
        );
        manifest.system.file = "system.wav".into();
        forget_imported_audio(&directory, &mut manifest).unwrap();
        assert!(!directory.join("system.wav").exists());
        assert!(!directory.join("microphone.wav").exists());
        assert!(source.exists(), "the source file stays where it was");
        let saved = super::super::read_manifest(&directory).unwrap();
        assert_eq!(saved.status, MeetingStatus::Interrupted);
        assert!(saved.audio_removed_at_ms.is_some());
        fs::remove_file(source).unwrap();
        fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn a_recorded_meeting_keeps_its_audio_for_its_retention() {
        let (directory, mut manifest) = meeting("recorded", false);
        complete(&directory, &mut manifest).unwrap();
        manifest.status = MeetingStatus::Interrupted;
        forget_imported_audio(&directory, &mut manifest).unwrap();
        assert!(directory.join("system.wav").exists());
        assert!(directory.join("microphone.wav").exists());
        let saved = super::super::read_manifest(&directory).unwrap();
        assert_eq!(saved.status, MeetingStatus::Complete);
        assert!(saved.audio_removed_at_ms.is_none());
        fs::remove_dir_all(directory).unwrap();
    }
}
