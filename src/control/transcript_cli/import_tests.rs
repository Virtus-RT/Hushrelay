use std::fs;
use std::path::{Path, PathBuf};

use serde_json::Value;

use super::super::{MeetingListArgs, MeetingsCommand, meetings_to};
use super::*;
use crate::meeting::query::{Library, OffsetRange, SearchQuery};

fn fixture(name: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures/hushrelay-meeting/files")
        .join(format!("{name}.hushrelaymeeting"))
}

/// An empty support folder, removed afterwards.
struct Support(PathBuf);

impl Support {
    fn new(name: &str) -> Self {
        let path = std::env::temp_dir().join(format!(
            "hushrelay-meetings-import-cli-{name}-{}",
            std::process::id()
        ));
        let _ = fs::remove_dir_all(&path);
        fs::create_dir_all(path.join("meetings")).unwrap();
        Self(path)
    }

    fn meetings(&self) -> PathBuf {
        self.0.join("meetings")
    }

    /// The phone fixture, recorded an hour ago so retention keeps it.
    fn recent_phone_file(&self) -> PathBuf {
        let mut file: Value =
            serde_json::from_slice(&fs::read(fixture("valid-phone")).unwrap()).unwrap();
        file["start"]["utcMs"] = (crate::desktop::events::now_ms() - 3_600_000).into();
        let path = self.0.join("phone.hushrelaymeeting");
        fs::write(&path, serde_json::to_vec(&file).unwrap()).unwrap();
        path
    }
}

impl Drop for Support {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn import(support: &Support, path: &Path, add: bool, json: bool) -> Result<String> {
    let mut out = Vec::new();
    run(
        &support.meetings(),
        &ImportArgs {
            path: path.to_path_buf(),
            add,
            replace: false,
            json,
        },
        true,
        crate::desktop::events::now_ms(),
        &mut out,
    )?;
    Ok(String::from_utf8(out).unwrap())
}

fn query(support: &Support, command: MeetingsCommand) -> Value {
    let mut out = Vec::new();
    meetings_to(
        &support.0,
        &command,
        crate::desktop::events::now_ms(),
        false,
        &mut out,
    )
    .unwrap();
    serde_json::from_slice(&out).unwrap()
}

#[test]
fn opening_a_file_shows_it_and_adds_nothing() {
    let support = Support::new("review");
    let text = import(&support, &fixture("valid-phone"), false, false).unwrap();
    for expected in [
        "Roadmap review",
        "- Recorded on: iPhone · iPhone17,1 · iOS 26.1 · Hushrelay for iPhone 1.0.0",
        "- Started: 2026-09-21T15:21:40+01:00 (Europe/Oslo)",
        "- Duration: 01:05 · 4 lines, cleaned by the recorder's rules",
        "- Summary by Apple Foundation Models: The team reviewed the desktop roadmap and agreed on the order of…",
        "  - Decision: Ship the keyboard first.",
        "  - Next step: Write the spec (Maya)",
        "- Chapters: Roadmap, Owners",
        "- New: not in this computer's Meetings yet",
        "whoever has it can read it",
        "Nothing was added.",
    ] {
        assert!(text.contains(expected), "{expected:?} in:\n{text}");
    }
    assert_eq!(fs::read_dir(support.meetings()).unwrap().count(), 0);
}

#[test]
fn skipped_parts_are_counted_with_a_few_examples() {
    let support = Support::new("skipped");
    let text = import(&support, &fixture("unknown-fields"), false, false).unwrap();
    assert!(text.contains("- Skipped in the file: "), "{text}");
    assert!(text.contains("unknownField"), "{text}");
}

#[test]
fn a_refused_file_says_why_and_adds_nothing() {
    let support = Support::new("refused");
    let error = import(&support, &fixture("words-file"), true, false).unwrap_err();
    assert_eq!(
        error.to_string(),
        "The file isn't a Hushrelay meeting file. Nothing was added (notHushrelayMeeting)."
    );
    assert_eq!(fs::read_dir(support.meetings()).unwrap().count(), 0);
}

#[test]
fn meetings_off_refuses_before_reading() {
    let support = Support::new("off");
    let mut out = Vec::new();
    let error = run(
        &support.meetings(),
        &ImportArgs {
            path: fixture("valid-phone"),
            add: true,
            replace: false,
            json: false,
        },
        false,
        crate::desktop::events::now_ms(),
        &mut out,
    )
    .unwrap_err();
    assert_eq!(
        error.to_string(),
        crate::app_settings::meetings_off_reason()
    );
}

#[test]
fn an_added_phone_meeting_reads_back_through_every_meetings_command() {
    let support = Support::new("readback");
    let path = support.recent_phone_file();
    let added: Value = serde_json::from_str(&import(&support, &path, true, true).unwrap()).unwrap();
    assert_eq!(added["result"], "added");
    assert_eq!(added["already_here"], Value::Null);
    assert_eq!(added["file"]["decisions"][0], "Ship the keyboard first.");
    let id = added["meeting_id"].as_str().unwrap().to_owned();

    let list = query(
        &support,
        MeetingsCommand::List(MeetingListArgs {
            json: true,
            ..MeetingListArgs::default()
        }),
    );
    let row = &list["meetings"][0];
    assert_eq!(row["id"], id.as_str());
    assert_eq!(row["title"], "Roadmap review");
    assert_eq!(row["status"], "complete");
    assert_eq!(row["duration_ms"], 65_000);
    assert_eq!(row["imported_file"]["device"]["kind"], "iphone");
    assert_eq!(row["imported_file"]["start"]["time_zone"], "Europe/Oslo");
    assert_eq!(row["imported_file"]["start"]["offset_seconds"], 3_600);
    assert_eq!(
        row["imported_file"]["summarizer"]["engine"],
        "appleFoundationModels"
    );

    let show = query(
        &support,
        MeetingsCommand::Show {
            id: id.clone(),
            md: false,
            json: true,
            srt: false,
            vtt: false,
            from: None,
            to: None,
            chapter: None,
        },
    );
    assert_eq!(show["notes"]["decisions"][0], "Ship the keyboard first.");
    assert_eq!(show["notes"]["next_steps"][0]["owner"], "Maya");
    assert_eq!(
        show["notes"]["next_steps"][1]["text"],
        "Book a design review"
    );
    let entries = show["entries"].as_array().unwrap();
    assert_eq!(entries.len(), 4);
    assert_eq!(
        entries[0]["text"],
        "So um let's review the roadmap for the, the desktop app."
    );
    assert_eq!(
        entries[0]["cleaned"],
        "So let's review the roadmap for the desktop app."
    );
    assert!(
        entries[2].get("cleaned").is_none(),
        "a line the recorder did not change carries no cleaned copy"
    );

    let chapters = query(
        &support,
        MeetingsCommand::Chapters {
            id: id.clone(),
            json: true,
        },
    );
    assert_eq!(chapters["refined"], true);
    assert_eq!(chapters["chapters"][1]["title"], "Owners");

    let search = query(
        &support,
        MeetingsCommand::Search {
            query: "design review".into(),
            meeting: None,
            since: None,
            until: None,
            limit: 10,
            tag: None,
            json: true,
        },
    );
    assert_eq!(search["hits"][0]["meeting"]["id"], id.as_str());
    assert_eq!(search["hits"][0]["speaker"], "Notes");

    let again: Value = serde_json::from_str(&import(&support, &path, true, true).unwrap()).unwrap();
    assert_eq!(again["result"], "kept");
    assert_eq!(again["already_here"]["id"], id.as_str());
    assert_eq!(again["already_here"]["recorded_here"], false);
}

/// `hushrelay mcp` is a thin adapter over these library calls.
#[test]
fn mcp_notes_and_resources_carry_the_decisions_and_next_steps() {
    let support = Support::new("mcp");
    let path = support.recent_phone_file();
    let added: Value = serde_json::from_str(&import(&support, &path, true, true).unwrap()).unwrap();
    let id = added["meeting_id"].as_str().unwrap();
    let library = Library::new(support.meetings());

    let notes = library.notes(id).unwrap();
    assert!(
        notes.contains("Apple Foundation Models title and summary"),
        "{notes}"
    );
    assert!(
        notes.contains("Decisions:\n- Ship the keyboard first."),
        "{notes}"
    );
    assert!(
        notes.contains("Next steps:\n- Write the spec (Maya)\n- Book a design review"),
        "{notes}"
    );

    let markdown = library
        .markdown(id, OffsetRange::default(), crate::desktop::events::now_ms())
        .unwrap();
    assert!(markdown.contains("- Recorder's clock: "), "{markdown}");
    assert!(markdown.contains("(Europe/Oslo)"), "{markdown}");
    assert!(
        markdown.contains("## Next steps\n\n- Write the spec (Maya)"),
        "{markdown}"
    );
    assert!(
        markdown.contains("Written by Apple Foundation Models on the recording device"),
        "{markdown}"
    );

    let found = library
        .search(
            &SearchQuery {
                query: "keyboard".into(),
                since: None,
                until: None,
                meeting_id: None,
                limit: 10,
                fuzzy: true,
                include_in_progress: true,
                vocabulary: Vec::new(),
                tag: None,
            },
            crate::desktop::events::now_ms(),
        )
        .unwrap();
    assert!(found.contains(id), "{found}");
}
