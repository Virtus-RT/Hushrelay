use std::path::{Path, PathBuf};

use serde_json::Value;

use super::*;
use crate::meeting::import::meeting_file::{self, MeetingFile, Source};

/// Which of a segment's texts the lines carry.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum TextChoice {
    Raw,
    Cleaned,
}

/// The shared cases' reading of a meeting file: the iPhone's and Android's
/// exports start here.
impl Document {
    /// A read meeting file. Each line is labelled by its speaker's name, else
    /// `You` or `Them` by its track; a `room` line has no label.
    fn from_file(file: &MeetingFile, choice: TextChoice) -> Self {
        let lines = file
            .segments
            .iter()
            .map(|segment| {
                let label = segment
                    .speaker
                    .as_ref()
                    .and_then(|id| file.speakers.iter().find(|speaker| &speaker.id == id))
                    .map(|speaker| speaker.name.clone())
                    .or_else(|| match segment.source {
                        Source::Microphone => Some("You".into()),
                        Source::System => Some("Them".into()),
                        Source::Room => None,
                    });
                let text = match choice {
                    TextChoice::Raw => &segment.text,
                    TextChoice::Cleaned => &segment.cleaned,
                };
                Line {
                    start_ms: segment.start_ms,
                    end_ms: segment.end_ms,
                    label,
                    text: text.clone(),
                }
            })
            .collect();
        Self {
            title: file.title.clone(),
            start_utc_ms: file.start.utc_ms,
            offset_seconds: file.start.offset_seconds,
            duration_ms: file.duration_ms,
            call_app: file.call_app.clone(),
            tags: file.tags.clone(),
            template_name: file.template_name.clone(),
            summary: file
                .summary
                .clone()
                .map(|summary| (summary, file.summarizer.engine)),
            chapters: file.chapters.clone(),
            bookmarks: file
                .moments
                .iter()
                .filter(|moment| moment.kind == MomentKind::Bookmark)
                .map(|moment| (moment.at_ms, moment.text.clone()))
                .collect(),
            lines,
        }
    }

    /// Whether Text with speakers has anything to show.
    fn has_labels(&self) -> bool {
        self.lines.iter().any(|line| line.label.is_some())
    }
}

fn fixtures() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/hushrelay-meeting")
}

fn document(file: &str, choice: TextChoice) -> Document {
    let bytes = std::fs::read(fixtures().join(file)).unwrap();
    Document::from_file(&meeting_file::read(&bytes).unwrap(), choice)
}

/// `HUSHRELAY_UPDATE_EXPORT_FIXTURES=1` rewrites `export/expected/` from this
/// renderer; review the diff, since the iPhone and Android ports must match it.
#[test]
fn the_shared_export_cases_agree() {
    let cases: Value =
        serde_json::from_slice(&std::fs::read(fixtures().join("export/cases.json")).unwrap())
            .unwrap();
    let update = std::env::var_os("HUSHRELAY_UPDATE_EXPORT_FIXTURES").is_some();
    let mut failures = Vec::new();
    for case in cases["cases"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let choice = match case["text"].as_str().unwrap() {
            "raw" => TextChoice::Raw,
            "cleaned" => TextChoice::Cleaned,
            other => panic!("{name}: unknown text {other}"),
        };
        let format = Format::ALL
            .into_iter()
            .find(|format| format.key() == case["format"].as_str().unwrap())
            .unwrap();
        let document = document(case["file"].as_str().unwrap(), choice);
        let got = document.render(format);
        let expected = fixtures()
            .join("export")
            .join(case["expected"].as_str().unwrap());
        if update {
            std::fs::write(&expected, &got).unwrap();
        } else if std::fs::read_to_string(&expected).unwrap() != got {
            failures.push(format!("{name}\n{got}"));
        }
        if let Some(file_name) = case.get("fileName").and_then(Value::as_str)
            && super::file_name(document.start_utc_ms, format) != file_name
        {
            failures.push(format!("{name}: file name {file_name}"));
        }
        if let Some(labels) = case.get("hasLabels").and_then(Value::as_bool)
            && document.has_labels() != labels
        {
            failures.push(format!("{name}: hasLabels"));
        }
    }
    assert!(failures.is_empty(), "{}", failures.join("\n\n"));
}

#[test]
fn a_cue_never_keeps_an_arrow() {
    assert_eq!(cue_text("a ---> b\n\n  c -->> d "), "a -> b\nc ->> d");
    assert_eq!(subtitle_time(360_000_000, ','), "100:00:00,000");
    assert_eq!(clock(3_902_999), "65:02");
}

/// A meeting this computer recorded exports under the pane's own labels,
/// on this computer's clock, with its tags.
#[test]
fn a_recorded_meeting_exports_under_its_own_labels() {
    let id = "1790000500000-1002";
    let root =
        std::env::temp_dir().join(format!("hushrelay-export-formats-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&root);
    std::fs::create_dir_all(root.join(id)).unwrap();
    for file in ["manifest.json", "transcript.ndjson", "transcript.md"] {
        std::fs::copy(
            Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("tests/fixtures/meetings")
                .join(id)
                .join(file),
            root.join(id).join(file),
        )
        .unwrap();
    }
    let path = root.join(id).join("manifest.json");
    let mut manifest: Value = serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
    manifest["tags"] = serde_json::json!(["Acme"]);
    std::fs::write(&path, manifest.to_string()).unwrap();

    let meeting = crate::meeting::query::Library::new(&root)
        .meeting(id)
        .unwrap();
    let document = from_meeting(&meeting);
    let markdown = document.render(Format::Markdown);
    assert!(
        markdown.starts_with("---\ntitle: \"Roadmap review\"\n"),
        "{markdown}"
    );
    assert!(
        markdown.contains("tags:\n  - \"Acme\"\n---\n\n# Roadmap review\n"),
        "{markdown}"
    );
    assert!(
        markdown.contains("\n**Them** · 00:00\nLet's review the roadmap for the desktop app.\n")
    );
    assert!(markdown.contains("\n**You** · 00:05\nPerformance profiling comes first"));
    let local = crate::meeting::query::iso_local(1_790_000_500_000);
    assert!(
        markdown.contains(&format!("date: \"{local}\"")),
        "{markdown}"
    );
    assert_eq!(
        document.render(Format::TextSpeakers).lines().next(),
        Some("Them: Let's review the roadmap for the desktop app.")
    );
    std::fs::remove_dir_all(&root).unwrap();
}
