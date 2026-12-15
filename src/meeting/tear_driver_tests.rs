//! JSON-lines drivers for the model-based tests in `tests/tear/`: each reads
//! one action per stdin line, runs it against the real meetings code in a
//! temporary folder, and answers with a snapshot of what is on disk. They
//! are `#[ignore]`d tests, so they run only when `tests/tear` starts them
//! (`--ignored --exact`) and are never in any build but the test binary.
//!
//! - [`serve_meeting_files`]: add, Replace, Undo, the Undo check, the
//!   `.replaced` expiry sweep, and audio imports' final passes, recovery and
//!   launch sweep.
//! - [`serve_export_names`]: the Markdown export's file names: first export,
//!   rewrite, rename to a new title, and files the person makes or deletes.

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::io::{BufRead, Write};
use std::path::{Path, PathBuf};

use color_eyre::eyre::{Result, eyre};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};

use super::import::meeting_file::{self, MeetingFile};
use super::import::undo;
use super::{MeetingManifest, MeetingSource, TitleSource, TranscriptEntry};

/// Answers each stdin line with `handle`'s snapshot, one JSON line each,
/// prefixed so the harness can tell them from the test runner's own output.
fn serve(mut handle: impl FnMut(&Value) -> Value) {
    let stdin = std::io::stdin();
    let mut stdout = std::io::stdout();
    for line in stdin.lock().lines() {
        let Ok(line) = line else { break };
        let request: Value = serde_json::from_str(&line).unwrap_or(Value::Null);
        let reply = handle(&request);
        writeln!(stdout, "TEAR {reply}").unwrap();
        stdout.flush().unwrap();
    }
}

fn base(name: &str) -> PathBuf {
    let base = std::env::temp_dir().join(format!(
        "hushrelay-tear-{name}-{}-{}",
        std::process::id(),
        super::now_ms()
    ));
    let _ = fs::remove_dir_all(&base);
    fs::create_dir_all(&base).unwrap();
    base
}

fn sha(path: &Path) -> Option<String> {
    let bytes = fs::read(path).ok()?;
    Some(
        Sha256::digest(bytes)
            .iter()
            .map(|byte| format!("{byte:02x}"))
            .collect(),
    )
}

fn names(folder: &Path) -> Vec<String> {
    let mut names = fs::read_dir(folder)
        .map(|entries| {
            entries
                .flatten()
                .filter(|entry| entry.path().join("manifest.json").is_file())
                .map(|entry| entry.file_name().to_string_lossy().into_owned())
                .collect::<Vec<_>>()
        })
        .unwrap_or_default();
    names.sort();
    names
}

/// A Trash: each path moves here under a fresh name, and its name is kept.
struct Trash {
    folder: PathBuf,
    moved: Vec<String>,
}

impl Trash {
    fn take(&mut self, path: &Path) -> Result<()> {
        let name = path
            .file_name()
            .ok_or_else(|| eyre!("no name"))?
            .to_string_lossy()
            .into_owned();
        fs::rename(
            path,
            self.folder.join(format!("{}-{name}", self.moved.len())),
        )?;
        self.moved.push(name);
        Ok(())
    }
}

struct MeetingFiles {
    base: PathBuf,
    root: PathBuf,
    sources: PathBuf,
    trash: Trash,
    /// Every meeting folder seen in the root or held in `.replaced`.
    seen: BTreeSet<String>,
    /// What the expiry sweep moved that the Undo record named as it ran.
    swept_named: Vec<String>,
    /// Each audio import's source file and its bytes' hash when it arrived.
    sources_hash: BTreeMap<String, String>,
    imports: u32,
}

const FILES: [(&str, &str); 3] = [
    ("A", "valid-phone"),
    ("B", "v2-tags-moments"),
    ("A2", "valid-phone"),
];

impl MeetingFiles {
    fn new() -> Self {
        let base = base("meeting-files");
        let state = Self {
            base: base.clone(),
            root: base.join("meetings"),
            sources: base.join("sources"),
            trash: Trash {
                folder: base.join("trash"),
                moved: Vec::new(),
            },
            seen: BTreeSet::new(),
            swept_named: Vec::new(),
            sources_hash: BTreeMap::new(),
            imports: 0,
        };
        for folder in [&state.root, &state.sources, &state.trash.folder] {
            fs::create_dir_all(folder).unwrap();
        }
        state
    }

    fn file(which: &str) -> Result<MeetingFile> {
        let name = FILES
            .iter()
            .find(|(key, _)| *key == which)
            .ok_or_else(|| eyre!("no file {which}"))?
            .1;
        let path = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("tests/fixtures/hushrelay-meeting/files")
            .join(format!("{name}.hushrelaymeeting"));
        let mut file = meeting_file::read(&fs::read(path)?).map_err(|error| eyre!("{error:?}"))?;
        // An hour ago, so retention keeps it; A2 is A again with another title.
        file.start.utc_ms = super::now_ms() - 3_600_000;
        if which == "A2" {
            file.title = Some("Roadmap review, take two".into());
        }
        Ok(file)
    }

    fn record(&self) -> Option<Value> {
        serde_json::from_slice(&fs::read(self.root.join(".import-undo.json")).ok()?).ok()
    }

    fn act(&mut self, request: &Value) -> Result<()> {
        let op = request["op"].as_str().unwrap_or_default();
        let root = self.root.clone();
        match op {
            "add" => {
                let file = Self::file(request["file"].as_str().unwrap_or("A"))?;
                let replace = request["replace"].as_bool().unwrap_or(false);
                let trash = &mut self.trash;
                undo::add(&root, &file, replace, super::now_ms(), |path: &Path| {
                    trash.take(path)
                })?;
            }
            "undo" => {
                let trash = &mut self.trash;
                undo::undo(&root, |path: &Path| trash.take(path))?;
            }
            "check" => {
                let trash = &mut self.trash;
                undo::current(&root, |path: &Path| trash.take(path));
            }
            "edit" => {
                // The person renames the added meeting, which ends its Undo.
                let added = self
                    .record()
                    .and_then(|record| record["added"].as_str().map(String::from));
                let added = added.ok_or_else(|| eyre!("nothing added"))?;
                let directory = root.join(added);
                let mut manifest = super::read_manifest(&directory)?;
                manifest.title.push_str(" (edited)");
                super::write_manifest(&directory, &manifest)?;
            }
            "lose_record" => {
                let _ = fs::remove_file(root.join(".import-undo.json"));
            }
            "expiry" => {
                let named = self
                    .record()
                    .and_then(|record| record["previous"].as_str().map(String::from));
                let before = self.trash.moved.len();
                let trash = &mut self.trash;
                undo::sweep_stranded(&root, |path: &Path| trash.take(path))?;
                for moved in &self.trash.moved[before..] {
                    if named.as_deref() == Some(moved.as_str()) {
                        self.swept_named.push(moved.clone());
                    }
                }
            }
            "import_audio" => self.import_audio()?,
            "final_pass" => {
                let directory = root.join(request["id"].as_str().unwrap_or_default());
                let mut manifest = super::read_manifest(&directory)?;
                let (result, quitting) = match request["outcome"].as_str() {
                    Some("ok") => {
                        // What a transcription that worked leaves behind.
                        super::publish_transcript_files(&directory, &manifest, &[])?;
                        let _ = fs::remove_file(directory.join(super::FINAL_PENDING_FILE));
                        (Ok(()), false)
                    }
                    Some("quit") => (Err(eyre!("Hushrelay is quitting")), true),
                    _ => (Err(eyre!("the speech model failed")), false),
                };
                manifest.status = super::MeetingStatus::Transcribing;
                let _ = super::finish::settle_final_pass(&directory, manifest, result, quitting);
            }
            "abandon" => {
                // A recovery that died twice on this meeting's audio.
                let directory = root.join(request["id"].as_str().unwrap_or_default());
                let mut manifest = super::read_manifest(&directory)?;
                super::recovery::write_attempt(&directory)?;
                super::recovery::write_attempt(&directory)?;
                super::recovery::settle_attempt(&directory, &mut manifest)?;
            }
            "launch" => {
                super::sweep::remove_orphaned_in(&root);
                super::sweep::forget_settled_in(&root);
            }
            other => return Err(eyre!("unknown op {other}")),
        }
        Ok(())
    }

    /// An audio file decoded into a meeting folder whose final pass is still
    /// to run, as `import::audio::import` leaves it; the person's file stays
    /// in `sources/`.
    fn import_audio(&mut self) -> Result<()> {
        self.imports += 1;
        let id = format!("1790000000000-{}", self.imports);
        let source = self.sources.join(format!("{id}.m4a"));
        fs::write(&source, format!("the person's recording {id}"))?;
        self.sources_hash
            .insert(id.clone(), sha(&source).unwrap_or_default());
        let directory = self.root.join(&id);
        fs::create_dir_all(&directory)?;
        fs::write(directory.join("system.wav"), b"decoded")?;
        fs::write(directory.join("microphone.wav"), b"empty")?;
        fs::write(directory.join(super::FINAL_PENDING_FILE), b"")?;
        let manifest: MeetingManifest = serde_json::from_value(json!({
            "schema_version": 1,
            "id": id,
            "title": "Imported",
            "status": "transcribing",
            "created_at_ms": 1_790_000_000_000_u64,
            "system": {"file": "system.wav", "samples": 16_000, "dropped_packets": 0},
            "microphone": {"file": "microphone.wav", "samples": 0, "dropped_packets": 0},
            "imported": true,
        }))?;
        super::write_manifest(&directory, &manifest)
    }

    fn snapshot(&mut self, error: Option<String>) -> Value {
        let in_root = names(&self.root);
        let held = names(&self.root.join(".replaced"));
        self.seen.extend(in_root.iter().cloned());
        self.seen.extend(held.iter().cloned());
        let imports = in_root
            .iter()
            .filter_map(|name| {
                let directory = self.root.join(name);
                let manifest = super::read_manifest(&directory).ok()?;
                manifest.imported.then(|| {
                    let tracks = [&manifest.system.file, &manifest.microphone.file]
                        .iter()
                        .filter(|file| directory.join(file).exists())
                        .count();
                    json!({
                        "id": name,
                        "audioImport": self.sources_hash.contains_key(name),
                        "status": format!("{:?}", manifest.status),
                        "error": manifest.error.is_some(),
                        "pending": directory.join(super::FINAL_PENDING_FILE).exists(),
                        "tracks": tracks,
                    })
                })
            })
            .collect::<Vec<_>>();
        let sources = self
            .sources_hash
            .iter()
            .map(|(id, hash)| {
                json!({
                    "id": id,
                    "intact": sha(&self.sources.join(format!("{id}.m4a"))).as_ref() == Some(hash),
                })
            })
            .collect::<Vec<_>>();
        json!({
            "error": error,
            "record": self.record().map(|record| json!({
                "added": record["added"],
                "previous": record["previous"],
            })),
            "root": in_root,
            "held": held,
            "trashed": self.trash.moved,
            "seen": self.seen,
            "sweptNamed": self.swept_named,
            "imports": imports,
            "sources": sources,
        })
    }
}

#[test]
#[ignore = "a driver for tests/tear; it reads actions from stdin"]
fn serve_meeting_files() {
    let mut state = MeetingFiles::new();
    serve(|request| {
        let error = if request["op"] == "observe" {
            None
        } else {
            state.act(request).err().map(|error| format!("{error:#}"))
        };
        state.snapshot(error)
    });
    let _ = fs::remove_dir_all(&state.base);
}

/// Meetings whose Markdown is exported into one folder.
struct ExportNames {
    base: PathBuf,
    folder: PathBuf,
    meetings: Vec<(PathBuf, MeetingManifest, Vec<TranscriptEntry>)>,
    /// Files the person made in the folder, with their bytes' hash.
    theirs: BTreeMap<String, String>,
}

/// Three meetings started in the same minute and one an hour later, so
/// their names meet.
const STARTS: [u64; 4] = [
    1_790_000_400_000,
    1_790_000_410_000,
    1_790_000_420_000,
    1_790_004_000_000,
];

impl ExportNames {
    fn new() -> Self {
        let base = base("export-names");
        let folder = base.join("out");
        fs::create_dir_all(&folder).unwrap();
        let meetings = STARTS
            .iter()
            .enumerate()
            .map(|(index, start)| {
                let id = format!("m{index}");
                let directory = base.join("meetings").join(&id);
                fs::create_dir_all(&directory).unwrap();
                let mut manifest: MeetingManifest = serde_json::from_value(json!({
                    "schema_version": 1,
                    "id": id,
                    "title": "Standup",
                    "status": "complete",
                    "created_at_ms": start,
                    "system": {"file": "system.wav", "samples": 0, "dropped_packets": 0},
                    "microphone": {"file": "microphone.wav", "samples": 0, "dropped_packets": 0},
                }))
                .unwrap();
                manifest.title_source = Some(TitleSource::User);
                let entries = vec![TranscriptEntry::new(
                    MeetingSource::Microphone,
                    0,
                    1_000,
                    format!("Marker {id} first line."),
                )];
                (directory, manifest, entries)
            })
            .collect();
        Self {
            base,
            folder,
            meetings,
            theirs: BTreeMap::new(),
        }
    }

    fn act(&mut self, request: &Value) -> Result<Option<String>> {
        let op = request["op"].as_str().unwrap_or_default();
        let index = request["m"].as_u64().unwrap_or(0) as usize;
        if op == "theirs" {
            // The person saves their own file under a name export would pick.
            let title = request["title"].as_str().unwrap_or("Standup");
            let (_, manifest, _) = &self.meetings[index];
            let name = format!("{}.md", super::export_name::file_stem(manifest, title));
            let path = self.folder.join(&name);
            if !path.exists() {
                fs::write(
                    &path,
                    format!("The person's own notes {}", self.theirs.len()),
                )?;
                self.theirs.insert(name, sha(&path).unwrap_or_default());
            }
            return Ok(None);
        }
        let folder = self.folder.clone();
        let (directory, manifest, entries) = self
            .meetings
            .get_mut(index)
            .ok_or_else(|| eyre!("no meeting {index}"))?;
        let before =
            super::exported_markdown(manifest).map(|path| path.to_string_lossy().into_owned());
        match op {
            "finish" => super::export_final_markdown_to(&folder, manifest, entries),
            "rewrite" => {
                let line = entries.len() as u64;
                entries.push(TranscriptEntry::new(
                    MeetingSource::System,
                    line * 1_000,
                    line * 1_000 + 900,
                    format!("Line {line} of {}.", manifest.id),
                ));
                super::notes::rewrite_export_transcript(manifest, entries)?;
            }
            "rename" => {
                manifest.title = request["title"].as_str().unwrap_or("Standup").into();
                manifest.title_source = Some(TitleSource::User);
                let title = super::display_title(manifest);
                super::export_name::rename_to_title(manifest, &title, true);
            }
            "delete_file" => {
                if let Some(path) = super::exported_markdown(manifest) {
                    let _ = fs::remove_file(path);
                }
            }
            other => return Err(eyre!("unknown op {other}")),
        }
        super::write_manifest(directory, manifest)?;
        Ok(before)
    }

    fn snapshot(&self, before: Option<String>, error: Option<String>) -> Value {
        let meetings = self
            .meetings
            .iter()
            .map(|(_, manifest, _)| {
                // The file Hushrelay takes as this meeting's: the one a rename
                // moves, a rewrite touches and Delete sends to the Trash.
                let path = super::exported_markdown(manifest);
                let text = path.as_ref().and_then(|path| fs::read_to_string(path).ok());
                json!({
                    "id": manifest.id,
                    "title": manifest.title,
                    "path": path.map(|path| path.to_string_lossy().into_owned()),
                    "exists": text.is_some(),
                    "own": text.as_deref().is_some_and(|text| {
                        text.contains(&format!("Marker {} first line.", manifest.id))
                    }),
                })
            })
            .collect::<Vec<_>>();
        let theirs = self
            .theirs
            .iter()
            .map(|(name, hash)| {
                json!({"name": name, "intact": sha(&self.folder.join(name)).as_ref() == Some(hash)})
            })
            .collect::<Vec<_>>();
        json!({
            "error": error,
            "before": before,
            "meetings": meetings,
            "theirs": theirs,
        })
    }
}

#[test]
#[ignore = "a driver for tests/tear; it reads actions from stdin"]
fn serve_export_names() {
    let mut state = ExportNames::new();
    serve(|request| {
        if request["op"] == "observe" {
            return state.snapshot(None, None);
        }
        match state.act(request) {
            Ok(before) => state.snapshot(before, None),
            Err(error) => state.snapshot(None, Some(format!("{error:#}"))),
        }
    });
    let _ = fs::remove_dir_all(&state.base);
}
