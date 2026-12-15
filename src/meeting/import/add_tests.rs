use std::cell::RefCell;
use std::path::{Path, PathBuf};

use super::*;
use crate::meeting::import::meeting_file::{self, Cleanup, MeetingFile};
use crate::meeting::query::{Library, OffsetRange};

const NOW: u64 = 1_790_100_000_000;

fn fixture(name: &str) -> MeetingFile {
    let path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures/hushrelay-meeting/files")
        .join(format!("{name}.hushrelaymeeting"));
    meeting_file::read(&fs::read(path).unwrap()).unwrap()
}

/// The fixture, recorded an hour before the real clock, so the query
/// library's retention filter keeps it.
fn recent(name: &str) -> MeetingFile {
    let mut file = fixture(name);
    file.start.utc_ms = crate::desktop::events::now_ms() - 3_600_000;
    file
}

struct Root(PathBuf);

impl Root {
    fn new(name: &str) -> Self {
        let path = std::env::temp_dir().join(format!(
            "hushrelay-meeting-file-{name}-{}",
            std::process::id()
        ));
        let _ = fs::remove_dir_all(&path);
        fs::create_dir_all(&path).unwrap();
        Self(path)
    }
}

impl Drop for Root {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn no_trash(path: &Path) -> Result<()> {
    panic!("nothing should move to the Trash: {}", path.display())
}

fn add_now(root: &Path, file: &MeetingFile, replace: bool) -> Result<Outcome> {
    add_with(
        root,
        file,
        replace,
        MeetingRetention::Week,
        crate::desktop::events::now_ms(),
        no_trash,
    )
}

#[test]
fn a_phone_meeting_keeps_its_raw_lines_summary_chapters_and_device() {
    let file = fixture("valid-phone");
    let prepared = prepare(&file, "1790000500000-7", NOW);
    let manifest = &prepared.manifest;
    assert_eq!(manifest.id, "1790000500000-7");
    assert_eq!(manifest.title, "Roadmap review");
    assert_eq!(manifest.title_source, Some(TitleSource::User));
    assert_eq!(manifest.status, MeetingStatus::Complete);
    assert_eq!(manifest.created_at_ms, 1_790_000_500_000);
    assert_eq!(manifest.ended_at_ms, Some(1_790_000_565_000));
    assert_eq!(manifest.duration_ms, Some(65_000));
    assert!(manifest.imported, "one microphone that heard everyone");
    assert!(manifest.retention_applies);
    assert_eq!(manifest.audio_removed_at_ms, Some(NOW));
    assert!(manifest.chapters_refined);
    assert!(manifest.warnings.is_empty());
    assert_eq!(
        manifest
            .chapters
            .iter()
            .map(|chapter| (chapter.title.as_str(), chapter.start_ms))
            .collect::<Vec<_>>(),
        [("Roadmap", 0), ("Owners", 12_500)]
    );
    let notes = manifest.notes.as_ref().unwrap();
    assert_eq!(
        notes.summary,
        "The team reviewed the desktop roadmap and agreed on the order of work."
    );
    assert_eq!(notes.generated_at_ms, 1_790_000_600_000);
    assert!(!notes.excerpted());
    assert_eq!(notes.written_by, Some(NotesWriter::AppleIntelligence));

    assert_eq!(prepared.entries.len(), 4);
    assert!(
        prepared
            .entries
            .iter()
            .all(|entry| entry.source == MeetingSource::System)
    );
    assert_eq!(
        prepared.entries[0].text,
        "So um let's review the roadmap for the, the desktop app."
    );
    let sidecar = &prepared.sidecar;
    assert_eq!(sidecar.id, "4f6c1e2a-8d3b-4c55-9a1e-2b7f0c9d1e11");
    assert_eq!(sidecar.start.offset_seconds, 3_600);
    assert_eq!(sidecar.start.time_zone.as_deref(), Some("Europe/Oslo"));
    assert_eq!(sidecar.cleanup, Cleanup::Rules);
    assert_eq!(sidecar.decisions, ["Ship the keyboard first."]);
    assert_eq!(sidecar.next_steps.len(), 2);
    assert_eq!(sidecar.next_steps[0].owner.as_deref(), Some("Maya"));
    assert_eq!(
        sidecar.lines[0].cleaned,
        "So let's review the roadmap for the desktop app."
    );
    assert_eq!(
        sidecar.recorded_on(),
        "iPhone · iPhone17,1 · iOS 26.1 · Hushrelay for iPhone 1.0.0"
    );
    assert_eq!(
        sidecar.recorder_start(),
        "2026-09-21T15:21:40+01:00 (Europe/Oslo)"
    );
}

#[test]
fn a_desktop_meeting_keeps_you_them_and_its_named_speaker() {
    let file = fixture("valid-desktop");
    let prepared = prepare(&file, "1790000500000-8", NOW);
    assert!(!prepared.manifest.imported, "two tracks stay You and Them");
    assert_eq!(prepared.manifest.app.as_deref(), Some("Zoom"));
    let labels = prepared.manifest.labels();
    let shown = prepared
        .entries
        .iter()
        .map(|entry| labels.of(entry).to_string())
        .collect::<HashSet<_>>();
    assert!(shown.contains("Dana"), "named remote speaker: {shown:?}");
    assert!(shown.contains("You"), "microphone lines: {shown:?}");
}

#[test]
fn a_room_line_on_a_system_line_s_span_is_left_out() {
    let mut file = fixture("valid-phone");
    let mut twin = file.segments[0].clone();
    twin.source = meeting_file::Source::System;
    file.segments.push(twin);
    let prepared = prepare(&file, "x-1", NOW);
    assert_eq!(prepared.entries.len(), 4);
    assert_eq!(prepared.manifest.warnings.len(), 1);
    assert!(prepared.manifest.warnings[0].starts_with("1 line(s)"));
}

#[test]
fn adding_writes_a_meeting_the_query_library_reads() {
    let root = Root::new("readback");
    let file = recent("valid-phone");
    let Outcome::Added(id) = add_now(&root.0, &file, false).unwrap() else {
        panic!("a new meeting is added");
    };
    let folder = root.0.join(&id);
    for name in [
        "manifest.json",
        "transcript.ndjson",
        "transcript.md",
        SIDECAR_FILE,
    ] {
        assert!(folder.join(name).is_file(), "{name} is written");
    }
    let staging = fs::read_dir(&root.0)
        .unwrap()
        .flatten()
        .filter(|entry| entry.file_name().to_string_lossy().starts_with('.'))
        .count();
    assert_eq!(staging, 0, "no staging folder is left behind");

    let library = Library::new(&root.0);
    let meeting = library.meeting(&id).unwrap();
    assert_eq!(meeting.title(), "Roadmap review");
    assert_eq!(meeting.entries.len(), 4);
    assert_eq!(meeting.manifest.chapters.len(), 2);
    let imported = meeting.imported_file.as_ref().expect("the sidecar is read");
    assert_eq!(imported.decisions, ["Ship the keyboard first."]);
    let markdown = library
        .markdown(
            &id,
            OffsetRange::default(),
            crate::desktop::events::now_ms(),
        )
        .unwrap();
    assert!(markdown.contains("## Decisions"), "{markdown}");
    assert!(markdown.contains("- Write the spec (Maya)"), "{markdown}");
    assert!(markdown.contains("Recorded on: iPhone"), "{markdown}");
    assert!(markdown.contains("**Speaker**"), "{markdown}");
}

#[test]
fn the_same_file_again_keeps_the_copy_here_unless_replaced() {
    let root = Root::new("again");
    let file = recent("valid-phone");
    let Outcome::Added(first) = add_now(&root.0, &file, false).unwrap() else {
        panic!("a new meeting is added");
    };
    assert_eq!(here(&root.0, &file.id), Here::Imported(first.clone()));
    assert_eq!(
        add_now(&root.0, &file, false).unwrap(),
        Outcome::KeptMine(first.clone())
    );

    let trashed = RefCell::new(Vec::new());
    let replaced = add_with(
        &root.0,
        &file,
        true,
        MeetingRetention::Week,
        crate::desktop::events::now_ms(),
        |path: &Path| {
            trashed.borrow_mut().push(path.to_path_buf());
            let name = path.file_name().unwrap().to_string_lossy();
            fs::rename(path, path.with_file_name(format!(".trashed-{name}")))?;
            Ok(())
        },
    )
    .unwrap();
    let Outcome::Replaced { id, previous } = replaced else {
        panic!("the earlier copy is replaced");
    };
    assert_eq!(previous, first);
    assert_ne!(id, first);
    assert_eq!(*trashed.borrow(), [root.0.join(&first)]);
    assert_eq!(here(&root.0, &file.id), Here::Imported(id));
}

#[test]
fn a_meeting_this_computer_recorded_is_always_kept() {
    let root = Root::new("recorded");
    let file = recent("valid-desktop");
    let recorded = root.0.join(&file.id);
    fs::create_dir_all(&recorded).unwrap();
    fs::write(recorded.join("manifest.json"), b"{}").unwrap();
    assert_eq!(
        add_now(&root.0, &file, true).unwrap(),
        Outcome::KeptRecorded(file.id.clone())
    );
}

#[test]
fn a_meeting_past_retention_is_refused_and_nothing_is_written() {
    let root = Root::new("expired");
    let file = fixture("valid-phone");
    let error = add_with(
        &root.0,
        &file,
        false,
        MeetingRetention::Week,
        file.start.utc_ms + 8 * 86_400_000,
        no_trash,
    )
    .unwrap_err();
    assert!(error.to_string().contains("7 days"), "{error}");
    assert_eq!(fs::read_dir(&root.0).unwrap().count(), 0);
    assert!(!past_retention(
        &file,
        MeetingRetention::Forever,
        u64::MAX / 2
    ));
}

/// The shared `template-name.json` cases: the template a meeting's summary
/// was written with is the one its export names, the file's until a summary
/// is written here again, and every preset has the shared English name.
#[test]
fn the_shared_template_name_cases_agree() {
    let fixtures = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/hushrelay-meeting");
    let cases: serde_json::Value =
        serde_json::from_slice(&fs::read(fixtures.join("template-name.json")).unwrap()).unwrap();
    let presets = cases["presets"].as_array().unwrap();
    assert_eq!(presets.len(), crate::meeting::templates::Preset::ALL.len());
    for preset in presets {
        let found =
            crate::meeting::templates::Preset::from_id(preset["rust"].as_str().unwrap()).unwrap();
        assert_eq!(found.name(), preset["name"].as_str().unwrap());
    }
    let write = cases["write"].as_array().unwrap();
    assert!(write.len() >= 4);
    for case in write {
        let name = case["name"].as_str().unwrap();
        let root = Root::new("template-name");
        let mut file = fixture(
            Path::new(case["file"].as_str().unwrap())
                .file_stem()
                .unwrap()
                .to_str()
                .unwrap(),
        );
        file.start.utc_ms = crate::desktop::events::now_ms() - 3_600_000;
        let came_with = file.template_name.clone();
        let Outcome::Added(id) = add_now(&root.0, &file, false).unwrap() else {
            panic!("{name}: a new meeting is added");
        };
        let library = Library::new(&root.0);
        let exported = crate::meeting::export_formats::from_meeting(&library.meeting(&id).unwrap());
        assert_eq!(
            exported.template_name, came_with,
            "{name}: the file's own summary keeps its name"
        );

        // A summary written here, with the case's template or none.
        let path = root.0.join(&id).join("manifest.json");
        let mut manifest: serde_json::Value =
            serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        manifest["notes"]["template"] = case["templateName"].clone();
        fs::write(&path, manifest.to_string()).unwrap();
        let exported = crate::meeting::export_formats::from_meeting(&library.meeting(&id).unwrap());
        assert_eq!(
            exported.template_name.as_deref(),
            case["expect"]["templateName"].as_str(),
            "{name}"
        );
    }
}
