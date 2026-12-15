//! Names of exported meeting Markdown files: `<YYYY-MM-DD HHMM> <title>.md`
//! in the user's meeting folder. Export and Descriptive meeting file names'
//! rename share the same sanitizer and `" (2)"` collision scheme, so a
//! rename lands on the name export would have chosen.

use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};

use color_eyre::eyre::{Result, eyre};

use super::MeetingManifest;
use super::transcript::LocalTime;

/// The longest title part, in characters.
const TITLE_CHARS: usize = 80;
/// What may end a kept word without being part of it.
const TRAILING: [char; 6] = [' ', '-', '.', ',', ';', ':'];

const MARK_OPEN: &str = "<!-- hushrelay:meeting ";
const MARK_CLOSE: &str = " -->";
/// How far into a file its line is looked for. Export writes it under the
/// heading and the details, above the notes and the transcript.
const MARK_WITHIN: u64 = 16 * 1024;

/// The line an exported Markdown file carries to say which meeting it is.
/// The manifest's `export_path` alone can't: the person can delete the file,
/// and another meeting's export or a file of their own can take its name.
pub(super) fn mark(id: &str) -> String {
    format!("{MARK_OPEN}{id}{MARK_CLOSE}")
}

/// The exported Markdown while the file at the recorded path is still this
/// meeting's: it carries the meeting's line, or the export was written
/// before the line and the file carries no other meeting's. `None` for a
/// file that is gone, that another meeting's export replaced, or that the
/// person saved under a deleted export's name; such a file is never
/// renamed, rewritten or moved to the Trash as this meeting's.
pub(super) fn owned(manifest: &MeetingManifest) -> Option<PathBuf> {
    let path = manifest.export_path.clone()?;
    let mut head = Vec::new();
    fs::File::open(&path)
        .ok()?
        .take(MARK_WITHIN)
        .read_to_end(&mut head)
        .ok()?;
    let head = String::from_utf8_lossy(&head);
    let mut named = head
        .lines()
        .filter_map(|line| {
            line.trim()
                .strip_prefix(MARK_OPEN)?
                .strip_suffix(MARK_CLOSE)
        })
        .peekable();
    let owned = if named.peek().is_some() {
        named.any(|id| id == manifest.id)
    } else {
        !manifest.export_marked
    };
    owned.then_some(path)
}

/// The title part of an exported file's name: path separators and the
/// characters Windows refuses become `-`, runs of space collapse, and it is
/// capped at [`TITLE_CHARS`] characters on a word boundary, so a long title
/// is never cut mid-word.
pub(super) fn file_title(title: &str) -> String {
    let cleaned = title
        .chars()
        .map(|character| match character {
            '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|' => '-',
            character if character.is_control() => ' ',
            character => character,
        })
        .collect::<String>();
    let cleaned = cleaned.split_whitespace().collect::<Vec<_>>().join(" ");
    let cleaned = cleaned.trim_matches(|character| character == '.' || character == '-');
    let truncated = truncate_on_word(cleaned);
    if truncated.trim().is_empty() {
        "Meeting".into()
    } else {
        truncated
    }
}

/// At most [`TITLE_CHARS`] characters, backing up to the last word separator
/// so the name ends on a whole word, then trimming separators the cut left
/// behind. A single word longer than the cap is cut at the cap: there is no
/// boundary to back up to.
fn truncate_on_word(cleaned: &str) -> String {
    if cleaned.chars().count() <= TITLE_CHARS {
        return cleaned.to_owned();
    }
    let head = cleaned.chars().take(TITLE_CHARS).collect::<String>();
    let cut = head.rfind(char::is_whitespace).unwrap_or(head.len());
    head[..cut]
        .trim_end_matches(|character: char| TRAILING.contains(&character))
        .to_owned()
}

/// `<YYYY-MM-DD HHMM> <title>` with no extension, from the meeting's start
/// time as export names it.
pub(super) fn file_stem(manifest: &MeetingManifest, title: &str) -> String {
    format!(
        "{} {}",
        LocalTime::from_ms(manifest.created_at_ms).file_stamp(),
        file_title(title)
    )
}

/// `<stamp> <title>` for a file that already exists at `current`: its own
/// leading date and time stamp when it has one, so a timezone change does not
/// shift a name export already wrote, else the meeting's computed stamp.
fn file_stem_from(current: &Path, manifest: &MeetingManifest, title: &str) -> String {
    let stamp = current
        .file_stem()
        .and_then(|stem| stem.to_str())
        .and_then(existing_stamp)
        .map_or_else(
            || LocalTime::from_ms(manifest.created_at_ms).file_stamp(),
            String::from,
        );
    format!("{stamp} {}", file_title(title))
}

/// The leading `YYYY-MM-DD HHMM` of an exported file's stem, if it has one.
fn existing_stamp(stem: &str) -> Option<&str> {
    let stamp = stem.get(..15)?;
    let bytes = stamp.as_bytes();
    let shaped = bytes[4] == b'-'
        && bytes[7] == b'-'
        && bytes[10] == b' '
        && [0, 1, 2, 3, 5, 6, 8, 9, 11, 12, 13, 14]
            .iter()
            .all(|&index| bytes[index].is_ascii_digit());
    (shaped && stem.as_bytes().get(15) == Some(&b' ')).then_some(stamp)
}

/// The first free `<stem>.md`, `<stem> (2).md`, … path in `folder`.
/// `current`, the file's own path, never counts as a collision, including a
/// case-only spelling a case-insensitive volume resolves to that same file.
pub(super) fn path_without_collision(
    folder: &Path,
    stem: &str,
    current: Option<&Path>,
) -> Result<PathBuf> {
    (1..=100)
        .map(|attempt| {
            folder.join(if attempt == 1 {
                format!("{stem}.md")
            } else {
                format!("{stem} ({attempt}).md")
            })
        })
        .find(|path| {
            current.is_some_and(|current| is_current_file(path, current)) || !path.exists()
        })
        .ok_or_else(|| eyre!("too many meeting files named {stem}"))
}

/// Whether `candidate` is the file at `current` itself. `current` is exact
/// path bytes off Unix; on Unix the same device and inode count, so a case
/// change on a case-insensitive volume is not a collision.
pub(super) fn is_current_file(candidate: &Path, current: &Path) -> bool {
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if let (Ok(candidate), Ok(current)) = (fs::metadata(candidate), fs::metadata(current)) {
            return candidate.dev() == current.dev() && candidate.ino() == current.ino();
        }
    }
    candidate == current
}

/// Renames the exported Markdown to the meeting's current title, keeping
/// the date and time prefix and a `.transcript` suffix when the export has
/// one, and moves a tracked notes file to its matching `<stem>.notes.md`.
/// A tracked notes file the user deleted stops being tracked instead.
///
/// Returns the transcript's new path when the transcript itself renamed;
/// `None` when only the notes file moved, nothing changed, or a rename
/// failed and left the pair where it was. If the transcript moves but its
/// notes file cannot, the transcript is renamed back; if that rollback also
/// fails, the manifest keeps the paths the files actually have. The bytes do
/// not change, so `export_sha256` stays valid for retention.
/// `enabled` is the caller's Descriptive meeting file names switch.
pub(super) fn rename_to_title(
    manifest: &mut MeetingManifest,
    title: &str,
    enabled: bool,
) -> Option<PathBuf> {
    if !enabled {
        return None;
    }
    let current = owned(manifest)?;
    let folder = current.parent()?;
    let notes_current = match manifest.notes_export_path.clone() {
        Some(path) if path.exists() => Some(path),
        Some(path) => {
            tracing::info!(
                meeting = manifest.id,
                path = %path.display(),
                "stopped tracking a meeting notes file that is gone"
            );
            manifest.notes_export_path = None;
            manifest.notes_export_sha256 = None;
            manifest.notes_export_removed = true;
            None
        }
        None => None,
    };
    let stem = file_stem_from(&current, manifest, title);
    let suffix = super::notes_file::transcript_suffix(&current);

    // With no notes file to move and no `.transcript` suffix, this is the
    // single-file rename it was before the notes file lab: an untracked
    // `<stem>.notes.md` is someone else's file and never pushes the
    // transcript to " (2)".
    if notes_current.is_none() && suffix.is_empty() {
        let target = match path_without_collision(folder, &stem, Some(&current)) {
            Ok(path) => path,
            Err(error) => {
                tracing::warn!(%error, meeting = manifest.id, "could not name meeting Markdown");
                return None;
            }
        };
        if target == current {
            return None;
        }
        if let Err(error) = crate::durable::rename_atomic(&current, &target) {
            tracing::warn!(
                %error,
                meeting = manifest.id,
                from = %current.display(),
                to = %target.display(),
                "could not rename meeting Markdown"
            );
            return None;
        }
        sync_after_rename(&manifest.id, folder);
        tracing::info!(
            meeting = manifest.id,
            from = %current.display(),
            to = %target.display(),
            "renamed meeting Markdown"
        );
        manifest.export_path = Some(target.clone());
        return Some(target);
    }

    let (target, notes_target) = match super::notes_file::pair_without_collision(
        folder,
        &stem,
        suffix,
        Some(&current),
        notes_current.as_deref(),
    ) {
        Ok(pair) => pair,
        Err(error) => {
            tracing::warn!(%error, meeting = manifest.id, "could not name meeting Markdown");
            return None;
        }
    };
    let transcript_renamed = target != current;
    let notes_move = notes_current.filter(|notes| *notes != notes_target);
    if !transcript_renamed && notes_move.is_none() {
        return None;
    }
    if transcript_renamed && let Err(error) = crate::durable::rename_atomic(&current, &target) {
        tracing::warn!(
            %error,
            meeting = manifest.id,
            from = %current.display(),
            to = %target.display(),
            "could not rename meeting Markdown"
        );
        return None;
    }
    if let Some(notes) = notes_move {
        if let Err(error) = crate::durable::rename_atomic(&notes, &notes_target) {
            tracing::warn!(
                %error,
                meeting = manifest.id,
                from = %notes.display(),
                to = %notes_target.display(),
                "could not rename the meeting's notes file"
            );
            if transcript_renamed {
                match crate::durable::rename_atomic(&target, &current) {
                    Ok(()) => {
                        tracing::warn!(
                            meeting = manifest.id,
                            "renamed the Markdown back after its notes file could not move"
                        );
                        sync_after_rename(&manifest.id, folder);
                        return None;
                    }
                    Err(rollback) => {
                        tracing::warn!(
                            %rollback,
                            meeting = manifest.id,
                            from = %target.display(),
                            to = %current.display(),
                            "could not rename the Markdown back; keeping the paths the files have"
                        );
                        manifest.export_path = Some(target.clone());
                        sync_after_rename(&manifest.id, folder);
                        return Some(target);
                    }
                }
            }
            sync_after_rename(&manifest.id, folder);
            return None;
        }
        manifest.notes_export_path = Some(notes_target.clone());
        tracing::info!(
            meeting = manifest.id,
            path = %notes_target.display(),
            "renamed the meeting's notes file"
        );
    }
    sync_after_rename(&manifest.id, folder);
    if !transcript_renamed {
        return None;
    }
    tracing::info!(
        meeting = manifest.id,
        from = %current.display(),
        to = %target.display(),
        "renamed meeting Markdown"
    );
    manifest.export_path = Some(target.clone());
    Some(target)
}

fn sync_after_rename(meeting: &str, folder: &Path) {
    if let Err(error) = super::sync_directory(folder) {
        tracing::warn!(
            %error,
            meeting,
            folder = %folder.display(),
            "could not sync the meeting folder after a rename"
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const STARTED: u64 = 1_760_000_000_000;

    fn folder(name: &str) -> PathBuf {
        let folder = std::env::temp_dir().join(format!(
            "hushrelay-meeting-file-name-{name}-{}-{}",
            std::process::id(),
            crate::desktop::events::now_ms()
        ));
        fs::create_dir_all(&folder).unwrap();
        folder
    }

    fn manifest(export: PathBuf) -> MeetingManifest {
        serde_json::from_value(serde_json::json!({
            "schema_version": 1,
            "id": "1760000000000-1",
            "title": "Meeting — 2:18 PM",
            "status": "complete",
            "created_at_ms": STARTED,
            "ended_at_ms": STARTED + 60_000,
            "duration_ms": 60_000,
            "system": {"file": "system.wav", "samples": 0, "dropped_packets": 0},
            "microphone": {"file": "microphone.wav", "samples": 0, "dropped_packets": 0},
            "error": null,
            "export_path": export,
        }))
        .unwrap()
    }

    #[test]
    fn the_file_name_follows_the_title_and_keeps_the_date_and_time() {
        let folder = folder("rename");
        let stamp = LocalTime::from_ms(STARTED).file_stamp();
        let current = folder.join(format!("{stamp} Teams call 2.00 PM.md"));
        fs::write(&current, "# Teams call 2.00 PM\n").unwrap();
        let mut manifest = manifest(current.clone());

        let renamed = rename_to_title(&mut manifest, "Quarterly planning", true).expect("renamed");

        assert_eq!(
            renamed.file_name().unwrap().to_string_lossy(),
            format!("{stamp} Quarterly planning.md")
        );
        assert!(!current.exists());
        assert_eq!(
            fs::read_to_string(&renamed).unwrap(),
            "# Teams call 2.00 PM\n"
        );
        assert_eq!(manifest.export_path, Some(renamed));
        fs::remove_dir_all(folder).unwrap();
    }

    #[test]
    fn an_untracked_notes_file_does_not_number_a_plain_rename() {
        let folder = folder("untracked-notes");
        let stamp = LocalTime::from_ms(STARTED).file_stamp();
        let current = folder.join(format!("{stamp} Old title.md"));
        fs::write(&current, "the meeting\n").unwrap();
        let theirs = folder.join(format!("{stamp} Arcade planning.notes.md"));
        fs::write(&theirs, "someone else's notes\n").unwrap();
        let mut manifest = manifest(current.clone());

        let renamed = rename_to_title(&mut manifest, "Arcade planning", true).expect("renamed");

        assert_eq!(renamed, folder.join(format!("{stamp} Arcade planning.md")));
        assert!(!current.exists());
        assert_eq!(
            fs::read_to_string(&theirs).unwrap(),
            "someone else's notes\n"
        );
        assert_eq!(manifest.export_path, Some(renamed));
        fs::remove_dir_all(folder).unwrap();
    }

    #[test]
    fn a_taken_name_gets_the_next_number_without_overwriting() {
        let folder = folder("collision");
        let stamp = LocalTime::from_ms(STARTED).file_stamp();
        let current = folder.join(format!("{stamp} Old title.md"));
        fs::write(&current, "the meeting\n").unwrap();
        let taken = folder.join(format!("{stamp} Arcade planning.md"));
        fs::write(&taken, "another meeting\n").unwrap();
        let mut manifest = manifest(current.clone());

        let renamed =
            rename_to_title(&mut manifest, "Arcade planning", true).expect("renamed with a suffix");

        assert_eq!(
            renamed,
            folder.join(format!("{stamp} Arcade planning (2).md"))
        );
        assert_eq!(fs::read_to_string(&taken).unwrap(), "another meeting\n");
        assert!(!current.exists());
        fs::remove_dir_all(folder).unwrap();
    }

    #[test]
    fn a_rename_keeps_the_stamp_export_wrote() {
        let folder = folder("keep-stamp");
        let current = folder.join("2020-01-02 0930 Old title.md");
        fs::write(&current, "the meeting\n").unwrap();
        let mut manifest = manifest(current.clone());
        assert_ne!(LocalTime::from_ms(STARTED).file_stamp(), "2020-01-02 0930");

        let renamed = rename_to_title(&mut manifest, "New title", true).expect("renamed");

        assert_eq!(
            renamed.file_name().unwrap().to_string_lossy(),
            "2020-01-02 0930 New title.md"
        );
        assert!(!current.exists());
        fs::remove_dir_all(folder).unwrap();
    }

    #[test]
    fn only_a_leading_date_and_time_stamp_is_kept() {
        assert_eq!(
            existing_stamp("2026-10-15 1418 Title"),
            Some("2026-10-15 1418")
        );
        assert_eq!(existing_stamp("2026-10-15 1418"), None);
        assert_eq!(existing_stamp("2026-1-15 1418 Title"), None);
        assert_eq!(existing_stamp("2026/10/15 1418 Title"), None);
        assert_eq!(existing_stamp("Title"), None);
    }

    #[cfg(unix)]
    #[test]
    fn the_same_file_under_another_spelling_is_not_a_collision() {
        let folder = folder("same-file");
        let current = folder.join("2026-10-15 1418 arcade planning.md");
        fs::write(&current, "the meeting\n").unwrap();
        let target = folder.join("2026-10-15 1418 Arcade planning.md");
        // APFS already resolves the case-only name to the same file; a
        // case-sensitive volume needs the hard link to make one.
        if let Err(error) = fs::hard_link(&current, &target) {
            assert_eq!(error.kind(), std::io::ErrorKind::AlreadyExists);
        }

        assert_eq!(
            path_without_collision(&folder, "2026-10-15 1418 Arcade planning", Some(&current))
                .unwrap(),
            target
        );
        fs::remove_dir_all(folder).unwrap();
    }

    #[test]
    fn a_numbered_current_name_stays_when_the_plain_name_is_taken() {
        let folder = folder("numbered");
        let stamp = LocalTime::from_ms(STARTED).file_stamp();
        let taken = folder.join(format!("{stamp} Arcade planning.md"));
        fs::write(&taken, "another meeting\n").unwrap();
        let current = folder.join(format!("{stamp} Arcade planning (2).md"));
        fs::write(&current, "the meeting\n").unwrap();
        let mut manifest = manifest(current.clone());

        assert_eq!(
            rename_to_title(&mut manifest, "Arcade planning", true),
            None
        );

        assert!(current.exists());
        assert_eq!(fs::read_to_string(&current).unwrap(), "the meeting\n");
        assert_eq!(manifest.export_path, Some(current));
        fs::remove_dir_all(folder).unwrap();
    }

    #[test]
    fn a_title_with_no_name_left_falls_back_to_meeting() {
        let folder = folder("empty-title");
        let stamp = LocalTime::from_ms(STARTED).file_stamp();
        let current = folder.join(format!("{stamp} Old title.md"));
        fs::write(&current, "the meeting\n").unwrap();
        let mut manifest = manifest(current.clone());

        let renamed = rename_to_title(&mut manifest, "///", true).expect("renamed");

        assert_eq!(
            renamed.file_name().unwrap().to_string_lossy(),
            format!("{stamp} Meeting.md")
        );
        fs::remove_dir_all(folder).unwrap();
    }

    #[test]
    fn a_missing_or_unchanged_name_renames_nothing() {
        let folder = folder("noop");
        let stamp = LocalTime::from_ms(STARTED).file_stamp();

        let missing = folder.join(format!("{stamp} Missing.md"));
        let mut missing_manifest = manifest(missing.clone());
        assert_eq!(
            rename_to_title(&mut missing_manifest, "New title", true),
            None
        );
        assert_eq!(missing_manifest.export_path, Some(missing));

        let current = folder.join(format!("{stamp} Arcade planning.md"));
        fs::write(&current, "the meeting\n").unwrap();
        let mut unchanged = manifest(current.clone());
        assert_eq!(
            rename_to_title(&mut unchanged, "Arcade planning", true),
            None
        );
        assert!(current.exists());
        assert_eq!(unchanged.export_path, Some(current));
        fs::remove_dir_all(folder).unwrap();
    }

    #[test]
    fn the_lab_gate_off_leaves_the_file_alone() {
        let folder = folder("gate-off");
        let stamp = LocalTime::from_ms(STARTED).file_stamp();
        let current = folder.join(format!("{stamp} Old title.md"));
        fs::write(&current, "the meeting\n").unwrap();
        let mut manifest = manifest(current.clone());

        assert_eq!(rename_to_title(&mut manifest, "New title", false), None);

        assert!(current.exists());
        assert_eq!(manifest.export_path, Some(current));
        fs::remove_dir_all(folder).unwrap();
    }

    /// Nothing a reader sees may be half a word: every word of the result is
    /// a whole word of the title.
    fn assert_whole_words(title: &str, shown: &str) {
        let words = title
            .split_whitespace()
            .map(|word| word.trim_matches(|character: char| !character.is_alphanumeric()))
            .collect::<Vec<_>>();
        for word in shown
            .split_whitespace()
            .map(|word| word.trim_matches(|character: char| !character.is_alphanumeric()))
            .filter(|word| !word.is_empty())
        {
            assert!(words.contains(&word), "{shown:?} invented {word:?}");
        }
        assert!(shown.chars().count() <= 80, "{shown:?}");
    }

    #[test]
    fn a_long_title_is_cut_on_a_word_boundary() {
        let title =
            "Weekly design owner sync with the platform team about the new collaboration surface";
        let shown = file_title(title);
        assert_eq!(
            shown,
            "Weekly design owner sync with the platform team about the new collaboration"
        );
        assert_whole_words(title, &shown);
    }

    #[test]
    fn the_audit_title_never_loses_a_partial_word() {
        for title in [
            "Tech Conference Timing and Costs - small talk tech, artifacts feature, hex word fixer",
            "Tech Conference Timing and Costs - small talk tech, artifacts feature, hex word fixer v2",
        ] {
            let shown = file_title(title);
            assert_eq!(
                shown,
                "Tech Conference Timing and Costs - small talk tech, artifacts feature, hex word"
            );
            assert!(!shown.ends_with(" f") && !shown.ends_with(" fi"), "{shown}");
            assert_whole_words(title, &shown);
        }
    }

    #[test]
    fn separators_left_by_the_cut_are_trimmed() {
        let title = "planning, roadmap, budget, hiring, travel, platform, reviews, quarterly, \
                     consolidation, planning, roadmap, budget, hiring, travel,";
        assert_eq!(
            file_title(title),
            "planning, roadmap, budget, hiring, travel, platform, reviews, quarterly"
        );
    }

    #[test]
    fn one_word_longer_than_the_cap_is_cut_at_the_cap() {
        let long = "a".repeat(120);
        let shown = file_title(&long);
        assert_eq!(shown.chars().count(), 80);
    }

    #[test]
    fn a_short_title_is_kept_as_it_is() {
        assert_eq!(file_title("  Standup  "), "Standup");
        assert_eq!(file_title("a/b: c?"), "a-b- c");
        assert_eq!(file_title(""), "Meeting");
        assert_eq!(file_title(" - "), "Meeting");
    }

    /// A finished meeting in `base/meetings/<id>` whose Markdown was just
    /// exported into `base`.
    fn exported(base: &Path, id: &str) -> (PathBuf, MeetingManifest) {
        let directory = base.join("meetings").join(id);
        fs::create_dir_all(&directory).unwrap();
        let mut manifest = manifest(PathBuf::new());
        manifest.id = id.into();
        manifest.title = "Standup".into();
        manifest.export_path = None;
        let entries = [crate::meeting::TranscriptEntry::new(
            crate::meeting::MeetingSource::Microphone,
            0,
            1_000,
            format!("Said in {id}."),
        )];
        crate::meeting::export_final_markdown_to(base, &mut manifest, &entries);
        crate::meeting::write_manifest(&directory, &manifest).unwrap();
        (directory, manifest)
    }

    fn trashed_by_delete(directory: &Path) -> Vec<PathBuf> {
        let mut trashed = Vec::new();
        crate::meeting::delete::delete_meeting(directory, |path| {
            trashed.push(path.to_path_buf());
            Ok(())
        })
        .unwrap();
        trashed
    }

    #[test]
    fn a_name_another_meeting_s_export_took_is_not_the_first_meeting_s_file() {
        let base = folder("stale-export");
        let (first_directory, mut first) = exported(&base, "first");
        let path = first.export_path.clone().unwrap();
        // The person deletes the file, and the next meeting's export takes its name.
        fs::remove_file(&path).unwrap();
        let (_, second) = exported(&base, "second");
        assert_eq!(second.export_path.as_ref(), Some(&path));
        let theirs = fs::read_to_string(&path).unwrap();
        assert!(theirs.contains("Said in second."));

        assert_eq!(crate::meeting::exported_markdown(&first), None);
        assert_eq!(rename_to_title(&mut first, "Review", true), None);
        crate::meeting::notes::rewrite_export_transcript(&mut first, &[]).unwrap();
        assert_eq!(
            trashed_by_delete(&first_directory),
            std::slice::from_ref(&first_directory)
        );
        assert_eq!(fs::read_to_string(&path).unwrap(), theirs);
        assert_eq!(owned(&second), Some(path.clone()));
        // An export from before the line is taken at its path, but never
        // when the file there says it is another meeting's.
        first.export_marked = false;
        assert_eq!(owned(&first), None);
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn an_export_the_person_edited_or_put_back_is_still_the_meeting_s() {
        let base = folder("edited-export");
        let (directory, mut manifest) = exported(&base, "first");
        let path = manifest.export_path.clone().unwrap();
        let written = fs::read_to_string(&path).unwrap();
        assert!(written.contains(&mark("first")), "{written}");

        // Edited, then deleted and put back (a sync, or out of the Trash).
        let edited = format!("{written}\nMy own follow-up.\n");
        fs::remove_file(&path).unwrap();
        fs::write(&path, &edited).unwrap();
        assert_eq!(owned(&manifest), Some(path.clone()));
        let renamed = rename_to_title(&mut manifest, "Review", true).expect("renamed");
        assert_eq!(fs::read_to_string(&renamed).unwrap(), edited);
        crate::meeting::write_manifest(&directory, &manifest).unwrap();
        assert_eq!(trashed_by_delete(&directory), [renamed, directory.clone()]);
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn an_export_from_before_the_line_is_the_meeting_s_at_its_path() {
        let base = folder("unmarked-export");
        let path = base.join("2025-10-09 1418 Standup.md");
        fs::write(&path, "# Standup\n\nEdited by hand.\n").unwrap();
        let mut manifest = manifest(path.clone());
        assert_eq!(owned(&manifest), Some(path.clone()));
        // Once Hushrelay has written the line, a file without it is not the meeting's.
        manifest.export_marked = true;
        assert_eq!(owned(&manifest), None);
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn a_file_the_person_saved_under_a_deleted_export_s_name_is_left_alone() {
        let base = folder("stale-export-theirs");
        let (directory, mut manifest) = exported(&base, "first");
        let path = manifest.export_path.clone().unwrap();
        fs::remove_file(&path).unwrap();
        fs::write(&path, "My own notes.\n").unwrap();

        assert_eq!(rename_to_title(&mut manifest, "Review", true), None);
        assert_eq!(
            trashed_by_delete(&directory),
            std::slice::from_ref(&directory)
        );
        assert_eq!(fs::read_to_string(&path).unwrap(), "My own notes.\n");
        fs::remove_dir_all(base).unwrap();
    }
}
