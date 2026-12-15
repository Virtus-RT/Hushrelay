//! Labs › More ways to import meetings, in the Meetings pane: Import… for
//! several audio and video files at once, files dropped on the pane, and
//! Open meeting file… with its review card (docs/specs/hushrelay-meeting.md,
//! "Arrival": nothing changes until Add, and a meeting already here is kept).
//!
//! Audio and video go to the meeting controller, which queues them behind
//! one another and transcribes each with the model dictation already loaded.
//! A meeting file is read and added on worker threads, never the window's.

use std::path::{Path, PathBuf};
use std::sync::mpsc::{Receiver, TryRecvError, sync_channel};

use rune::{El, Tx, col, row, text};

use super::super::Ui;
use super::super::controls::{ButtonKind, DESCRIPTION, Paint, button};
use super::super::platform::MeetingRequest;
use super::{ask, length};
use crate::desktop::file_dialog::{Dialog, Filter, Pending, Target};
use crate::desktop::i18n::{tr, tr_fill};
use crate::labs::Feature;
use crate::meeting::import::Kind;
use crate::meeting::import::add::{Here, Outcome};
use crate::meeting::import::meeting_file::{self, MAX_BYTES, MeetingFile};
use crate::meeting::import::undo::{self, Undo};

/// The audio and video Import… offers with the lab on.
const MEDIA: &[&str] = &[
    "wav", "m4a", "mp3", "aiff", "aif", "caf", "flac", "mp4", "mov", "m4v",
];

/// Every extension the pane takes with the lab on, for the drop target.
const DROPPED: &[&str] = &[
    "wav",
    "m4a",
    "mp3",
    "aiff",
    "aif",
    "caf",
    "flac",
    "mp4",
    "mov",
    "m4v",
    "hushrelaymeeting",
];

/// At most this many decisions and next steps each show on the review card.
const SHOWN_OUTCOMES: usize = 5;

#[derive(Default)]
pub(in crate::rune_ui) struct Files {
    /// Import… while its dialog is open.
    media_chooser: Option<Pending<Vec<PathBuf>>>,
    /// Open meeting file… while its dialog is open.
    file_chooser: Option<Pending>,
    /// A meeting file being read for review, or being added.
    reading: Option<Receiver<Result<Review, String>>>,
    adding: Option<Receiver<Result<Added, String>>>,
    /// The meeting file read for review.
    pub(super) review: Option<Review>,
    /// The last add's Undo while it lasts (spec "Undo"), read again from disk
    /// every few seconds, and whether its line is hidden for now.
    undo: Option<Undo>,
    undo_hidden: bool,
    checking: Option<Receiver<Result<Option<Undo>, String>>>,
    checked_at: Option<std::time::Instant>,
    undoing: Option<Receiver<Result<Undo, String>>>,
    /// "Already here · kept yours", after Keep mine.
    kept: bool,
    /// Files the meeting controller holds behind the one importing now.
    waiting: usize,
    /// A scene's fixture: nothing is read from disk or the controller.
    scene: bool,
}

/// What Add or Replace did, for the confirmation.
type Added = (Outcome, Option<Undo>);

/// How often the pane reads the Undo again: an edit made since ends it.
const UNDO_CHECK: std::time::Duration = std::time::Duration::from_secs(5);

pub(in crate::rune_ui) struct Review {
    pub(super) file: MeetingFile,
    pub(super) here: Here,
}

/// Whether this window has the lab: its own saved switch, on this OS. The
/// controller checks `crate::labs` again before it queues a second file.
pub(super) fn on(ui: &Ui) -> bool {
    ui.settings.labs.meeting_more_imports && Feature::MeetingMoreImports.on_this_os()
}

/// The pane's ways in beside its main action: Import audio… as before, or
/// with the lab Import… and Open meeting file….
pub(super) fn buttons(ui: &Ui, p: Paint) -> Vec<El> {
    if !on(ui) {
        return vec![button(
            p,
            "import-meeting",
            tr("Import audio…"),
            ButtonKind::Secondary,
            |ui: &mut Ui, _| super::choose_import(ui),
        )];
    }
    vec![
        button(
            p,
            "import-meeting",
            tr("Import…"),
            ButtonKind::Secondary,
            |ui: &mut Ui, _| choose_media(ui),
        ),
        button(
            p,
            "open-meeting-file",
            tr("Open meeting file…"),
            ButtonKind::Secondary,
            |ui: &mut Ui, _| choose_meeting_file(ui),
        ),
    ]
}

fn waker(ui: &Ui) -> impl Fn() + Send + 'static {
    let waker = ui.modes.waker.clone();
    move || {
        if let Some(waker) = &waker {
            waker();
        }
    }
}

fn choose_media(ui: &mut Ui) {
    if ui.meetings.files.media_chooser.is_some() {
        return;
    }
    ui.meetings.action_error = None;
    let wake = waker(ui);
    ui.meetings.files.media_chooser = Some(crate::desktop::file_dialog::open_files(
        Dialog {
            title: tr("Import audio or video").into(),
            target: Target::File(vec![Filter {
                label: tr("Audio and video files").into(),
                extensions: MEDIA,
            }]),
            directory: crate::app_paths::audio_dir(),
        },
        wake,
    ));
}

fn choose_meeting_file(ui: &mut Ui) {
    if ui.meetings.files.file_chooser.is_some() || ui.meetings.files.reading.is_some() {
        return;
    }
    ui.meetings.action_error = None;
    let wake = waker(ui);
    ui.meetings.files.file_chooser = Some(crate::desktop::file_dialog::open(
        Dialog {
            title: tr("Open meeting file").into(),
            target: Target::File(vec![Filter {
                label: tr("Hushrelay meeting files").into(),
                extensions: &["hushrelaymeeting"],
            }]),
            directory: crate::app_paths::downloads_dir(),
        },
        wake,
    ));
}

/// The window root's drop target with the lab on: audio, video, and meeting
/// files dropped anywhere on the Meetings pane.
pub(super) fn drop_target(ui: &Ui, pane: El) -> El {
    if !on(ui) || !ui.platform.caps.meeting_import {
        return pane;
    }
    pane.on_drop_files(|ui: &mut Ui, files, tx: &mut Tx| {
        take(ui, files.to_vec());
        tx.instant();
    })
    .accepts_extensions(DROPPED)
    .on_drop_rejected(|ui: &mut Ui, files, tx: &mut Tx| {
        take(ui, files.to_vec());
        tx.instant();
    })
}

/// Chosen or dropped files: audio and video queue for import in order, the
/// first meeting file opens for review, and the rest are named as refused.
fn take(ui: &mut Ui, files: Vec<PathBuf>) {
    let mut media = Vec::new();
    let mut refused = Vec::new();
    let mut meeting_file = None;
    for path in files {
        match crate::meeting::import::kind(&path, true) {
            Kind::Media => media.push(path),
            Kind::MeetingFile if meeting_file.is_none() => meeting_file = Some(path),
            Kind::MeetingFile | Kind::Other => refused.push(name(&path)),
        }
    }
    // One request for them all: the recorder's request channel holds eight,
    // too few for a request per file.
    if !media.is_empty() {
        ask(ui, MeetingRequest::Import(media));
    }
    if let Some(path) = meeting_file {
        read(ui, path);
    }
    if !refused.is_empty() {
        ui.meetings.import_error = Some(tr_fill(
            "Hushrelay can't import {}. Choose audio, video, or meeting files.",
            &refused.join(", "),
        ));
    }
}

fn name(path: &Path) -> String {
    path.file_name().map_or_else(
        || path.display().to_string(),
        |name| name.to_string_lossy().into_owned(),
    )
}

/// Reads a meeting file on a worker thread for its review.
fn read(ui: &mut Ui, path: PathBuf) {
    let (sender, receiver) = sync_channel(1);
    let wake = waker(ui);
    ui.meetings.files.review = None;
    ui.meetings.files.reading = Some(receiver);
    let _ = std::thread::Builder::new()
        .name("meeting-file-read".into())
        .spawn(move || {
            let _ = sender.send(review(&path));
            wake();
        });
}

fn review(path: &Path) -> Result<Review, String> {
    use std::io::Read;
    let mut bytes = Vec::new();
    std::fs::File::open(path)
        .and_then(|file| file.take(MAX_BYTES as u64 + 1).read_to_end(&mut bytes))
        .map_err(|error| format!("{}: {error}", name(path)))?;
    let file = meeting_file::read(&bytes)
        .map_err(|refusal| format!("{} ({})", refusal.sentence(), refusal.name()))?;
    let root = crate::meeting::root().map_err(|error| format!("{error:#}"))?;
    let here = crate::meeting::import::add::here(&root, &file.id);
    Ok(Review { file, here })
}

/// Add, or Replace (`replace`), on the review card: the meeting is written
/// on a worker thread, which ends the last add's Undo first; the pane lists
/// it on its next scan.
fn add(ui: &mut Ui, replace: bool) {
    let Some(review) = ui.meetings.files.review.take() else {
        return;
    };
    ui.meetings.files.kept = false;
    let (sender, receiver) = sync_channel(1);
    let wake = waker(ui);
    ui.meetings.files.adding = Some(receiver);
    let _ = std::thread::Builder::new()
        .name("meeting-file-add".into())
        .spawn(move || {
            let added = crate::meeting::root()
                .and_then(|root| {
                    undo::add(
                        &root,
                        &review.file,
                        replace,
                        crate::desktop::events::now_ms(),
                        crate::meeting::move_to_trash,
                    )
                })
                .map_err(|error| format!("{error:#}"));
            let _ = sender.send(added);
            wake();
        });
}

/// Keep mine: nothing changes, and the confirmation says so.
fn keep_mine(ui: &mut Ui) {
    ui.meetings.files.review = None;
    ui.meetings.files.kept = true;
}

/// Undo on the confirmation, on a worker thread.
fn undo_last(ui: &mut Ui) {
    if ui.meetings.files.undoing.is_some() {
        return;
    }
    let (sender, receiver) = sync_channel(1);
    let wake = waker(ui);
    ui.meetings.files.undoing = Some(receiver);
    let _ = std::thread::Builder::new()
        .name("meeting-file-undo".into())
        .spawn(move || {
            let undone = crate::meeting::root()
                .and_then(|root| undo::undo(&root, crate::meeting::move_to_trash))
                .map_err(|error| format!("{error:#}"));
            let _ = sender.send(undone);
            wake();
        });
}

/// Reads the Undo from disk on a worker thread every [`UNDO_CHECK`].
fn check_undo(ui: &mut Ui) {
    let files = &mut ui.meetings.files;
    if files.checking.is_some()
        || files.undoing.is_some()
        || files.adding.is_some()
        || files.checked_at.is_some_and(|at| at.elapsed() < UNDO_CHECK)
    {
        return;
    }
    files.checked_at = Some(std::time::Instant::now());
    let (sender, receiver) = sync_channel(1);
    files.checking = Some(receiver);
    let _ = std::thread::Builder::new()
        .name("meeting-file-undo-check".into())
        .spawn(move || {
            let current = crate::meeting::root()
                .map(|root| undo::current(&root, crate::meeting::move_to_trash))
                .map_err(|error| format!("{error:#}"));
            let _ = sender.send(current);
        });
}

/// The dialogs' and workers' answers. True when the pane changed.
pub(super) fn poll(ui: &mut Ui) -> bool {
    let mut changed = false;
    if let Some(choice) = ui
        .meetings
        .files
        .media_chooser
        .as_ref()
        .and_then(Pending::poll)
    {
        ui.meetings.files.media_chooser = None;
        match choice {
            Ok(paths) => take(ui, paths),
            Err(error) => ui.meetings.action_error = Some(error),
        }
        changed = true;
    }
    if let Some(choice) = ui
        .meetings
        .files
        .file_chooser
        .as_ref()
        .and_then(Pending::poll)
    {
        ui.meetings.files.file_chooser = None;
        match choice {
            Ok(Some(path)) => read(ui, path),
            Ok(None) => {}
            Err(error) => ui.meetings.action_error = Some(error),
        }
        changed = true;
    }
    if let Some(answer) = answer(&mut ui.meetings.files.reading) {
        match answer {
            Ok(review) => ui.meetings.files.review = Some(review),
            Err(error) => ui.meetings.import_error = Some(error),
        }
        changed = true;
    }
    if let Some(answer) = answer(&mut ui.meetings.files.adding) {
        match answer {
            Ok((Outcome::KeptMine(_) | Outcome::KeptRecorded(_), _)) => {
                ui.meetings.files.kept = true;
            }
            Ok((_, undo)) => {
                ui.meetings.files.undo = undo;
                ui.meetings.files.undo_hidden = false;
            }
            Err(error) => ui.meetings.import_error = Some(error),
        }
        changed = true;
    }
    if let Some(answer) = answer(&mut ui.meetings.files.undoing) {
        ui.meetings.files.undo = None;
        if let Err(error) = answer {
            ui.meetings.import_error = Some(error);
        }
        changed = true;
    }
    if let Some(answer) = answer(&mut ui.meetings.files.checking) {
        let current = answer.ok().flatten();
        changed |= current != ui.meetings.files.undo;
        ui.meetings.files.undo = current;
    }
    if on(ui) && !ui.meetings.files.scene {
        check_undo(ui);
        let waiting = crate::meeting::imports_waiting();
        changed |= waiting != ui.meetings.files.waiting;
        ui.meetings.files.waiting = waiting;
    }
    changed
}

/// The confirmation after Add (with Undo while it lasts), after Keep mine,
/// and how many files wait to import.
pub(super) fn confirmations(ui: &Ui, p: Paint) -> Vec<El> {
    let files = &ui.meetings.files;
    let mut lines = Vec::new();
    let line = |key: &str, words: String| {
        row()
            .key(key)
            .gap(8.0)
            .px(12.0)
            .py(6.0)
            .center_y()
            .radius(p.k.radius.md)
            .fill(p.k.c.layer_01)
            .child(
                text(words)
                    .key("text")
                    .font(DESCRIPTION)
                    .color(p.text())
                    .wrap()
                    .grow(1.0)
                    .shrink(),
            )
    };
    if files.waiting > 0 {
        lines.push(line(
            "imports-waiting",
            tr_fill("{} more waiting to import", &files.waiting.to_string()),
        ));
    }
    if let Some(undo) = files.undo.as_ref().filter(|_| !files.undo_hidden) {
        lines.push(
            line("meeting-file-added", added_line(undo))
                .child(button(
                    p,
                    "undo-meeting-file",
                    tr("Undo"),
                    ButtonKind::Secondary,
                    |ui: &mut Ui, _| undo_last(ui),
                ))
                .child(button(
                    p,
                    "hide-meeting-file-undo",
                    tr("Hide"),
                    ButtonKind::Secondary,
                    |ui: &mut Ui, _| ui.meetings.files.undo_hidden = true,
                )),
        );
    }
    if files.kept {
        lines.push(
            line(
                "meeting-file-kept",
                tr("Already here · kept yours").to_owned(),
            )
            .child(button(
                p,
                "hide-meeting-file-kept",
                tr("Hide"),
                ButtonKind::Secondary,
                |ui: &mut Ui, _| ui.meetings.files.kept = false,
            )),
        );
    }
    lines
}

/// `Added "Roadmap review" · 42 lines · summary by Apple Foundation Models`.
fn added_line(undo: &Undo) -> String {
    let title = if undo.title.trim().is_empty() {
        tr("Imported meeting")
    } else {
        undo.title.trim()
    };
    let mut parts = vec![
        tr_fill("Added “{}”", title),
        match undo.lines {
            1 => tr("1 line").to_owned(),
            lines => tr_fill("{} lines", &lines.to_string()),
        },
    ];
    if let Some(engine) = &undo.summary_by {
        parts.push(tr_fill("summary by {}", engine));
    }
    parts.join(" · ")
}

/// A worker's one answer, taking its receiver once it has spoken or gone.
fn answer<T>(receiver: &mut Option<Receiver<Result<T, String>>>) -> Option<Result<T, String>> {
    let answer = match receiver.as_ref()?.try_recv() {
        Ok(answer) => answer,
        Err(TryRecvError::Empty) => return None,
        Err(TryRecvError::Disconnected) => Err("the meeting file could not be read".into()),
    };
    *receiver = None;
    Some(answer)
}

/// The review card: what the file holds, whether it is already here, and
/// Add (only for a new meeting) or Cancel.
pub(super) fn review_card(ui: &Ui, p: Paint) -> Option<El> {
    let review = ui.meetings.files.review.as_ref()?;
    let file = &review.file;
    let title = file
        .title
        .clone()
        .unwrap_or_else(|| tr("Imported meeting").to_owned());
    let now = crate::desktop::events::now_ms();
    let day = crate::meeting::day_label(file.start.utc_ms, now);
    let meta = format!(
        "{} {} · {} · {}",
        super::day_label(&day),
        crate::meeting::clock(file.start.utc_ms),
        length(file.duration_ms),
        match file.segments.len() {
            1 => tr("1 line").to_owned(),
            lines => tr_fill("{} lines", &lines.to_string()),
        },
    );
    let muted = |key: &str, line: String| {
        text(line)
            .key(key)
            .font(DESCRIPTION)
            .color(p.muted())
            .wrap()
    };
    let mut card = col()
        .key("meeting-file-review")
        .gap(6.0)
        .px(12.0)
        .py(10.0)
        .radius(p.k.radius.md)
        .fill(p.k.c.layer_01)
        .child(
            text(title)
                .key("title")
                .font(p.k.ty.ui_medium)
                .color(p.text())
                .wrap(),
        )
        .child(muted("meta", meta));
    if let Some(summary) = &file.summary {
        card = card.child(
            text(summary.text.clone())
                .key("summary")
                .font(DESCRIPTION)
                .color(p.text())
                .wrap(),
        );
        let steps = summary
            .next_steps
            .iter()
            .map(crate::meeting::import::next_step_line)
            .collect::<Vec<_>>();
        for (key, heading, items) in [
            ("decisions", tr("Decisions"), summary.decisions.clone()),
            ("next-steps", tr("Next steps"), steps),
        ] {
            if items.is_empty() {
                continue;
            }
            card = card.child(
                text(heading)
                    .key(key)
                    .font(p.k.ty.body_medium)
                    .color(p.text()),
            );
            for (index, item) in items.iter().take(SHOWN_OUTCOMES).enumerate() {
                card = card.child(muted(&format!("{key}{index}"), format!("• {item}")));
            }
        }
    }
    let mut actions = row().key("actions").gap(8.0);
    let note = match review.here {
        Here::New => {
            actions = actions
                .child(button(
                    p,
                    "add-meeting-file",
                    tr("Add"),
                    ButtonKind::Secondary,
                    |ui: &mut Ui, _| add(ui, false),
                ))
                .child(cancel(p));
            tr("The file holds a transcript and summary, unencrypted. Nothing changes until Add.")
        }
        // Keep mine comes first and is the default; Replace is its own
        // choice, with what it loses said above it.
        Here::Imported(_) => {
            actions = actions
                .child(button(
                    p,
                    "keep-meeting-file",
                    tr("Keep mine"),
                    ButtonKind::Secondary,
                    |ui: &mut Ui, _| keep_mine(ui),
                ))
                .child(button(
                    p,
                    "replace-meeting-file",
                    tr("Replace"),
                    ButtonKind::Secondary,
                    |ui: &mut Ui, _| add(ui, true),
                ));
            tr(
                "Already here: you added this meeting from a file before. Replace swaps the whole meeting for this file's, and edits made here to its transcript are lost.",
            )
        }
        Here::Recorded(_) => {
            actions = actions.child(cancel(p));
            tr("Already here: this Mac recorded this meeting, so it is kept.")
        }
    };
    Some(card.child(muted("note", note.to_owned())).child(actions))
}

fn cancel(p: Paint) -> El {
    button(
        p,
        "cancel-meeting-file",
        tr("Cancel"),
        ButtonKind::Secondary,
        |ui: &mut Ui, _| ui.meetings.files.review = None,
    )
}

impl super::MeetingsPane {
    /// The `meetings-more-imports` scene: a meeting file under review, and
    /// the selected recording's decisions and next steps.
    pub(in crate::rune_ui) fn more_imports_fixture(&mut self) {
        let file = meeting_file::read(
            br#"{"format": "hushrelay.meeting", "version": 1, "id": "phone-roadmap",
            "title": "Roadmap review", "start": {"utcMs": 1790000000000, "offsetSeconds": 3600},
            "durationMs": 1860000, "madeBy": {"app": "Hushrelay for iPhone", "version": "1.0"},
            "cleanup": {"method": "rules"},
            "segments": [{"startMs": 0, "endMs": 4000, "source": "room", "text": "Let's ship the keyboard first."}],
            "summarizer": {"engine": "appleFoundationModels"},
            "summary": {"text": "The team chose to ship the keyboard before the widget.",
            "decisions": ["Ship the keyboard first."],
            "nextSteps": [{"text": "Draft the release notes", "owner": "Ana"}]}}"#,
        )
        .expect("the fixture meeting file reads");
        self.files.review = Some(Review {
            file,
            here: Here::New,
        });
        self.files.undo = Some(Undo::scene(
            "Design sync",
            42,
            Some("Apple Foundation Models"),
        ));
        self.files.waiting = 2;
        self.files.scene = true;
        // Nothing records, so the header shows the ways in.
        self.meetings.retain(|meeting| !meeting.status.is_active());
        if let Some(meeting) = self
            .meetings
            .iter_mut()
            .find(|meeting| meeting.id == "preview-notes")
        {
            meeting.outcomes = Some(crate::meeting::outcomes::MeetingOutcomes {
                decisions: vec!["One login for every Arcade game.".into()],
                next_steps: vec![meeting_file::NextStep {
                    text: "Write the build screen proposal".into(),
                    owner: Some("Dax".into()),
                }],
                partial: false,
            });
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::meeting::import::{AUDIO_EXTENSIONS, MEETING_FILE_EXTENSION, MORE_EXTENSIONS};

    #[test]
    fn the_drop_target_takes_every_listed_kind() {
        for extension in AUDIO_EXTENSIONS.iter().chain(MORE_EXTENSIONS) {
            assert!(DROPPED.contains(extension), "{extension}");
        }
        assert!(DROPPED.contains(&MEETING_FILE_EXTENSION));
        assert_eq!(
            DROPPED.len(),
            AUDIO_EXTENSIONS.len() + MORE_EXTENSIONS.len() + 1
        );
        assert_eq!(MEDIA, &DROPPED[..MEDIA.len()]);
    }

    /// Chosen and dropped files go through `take`: more audio and video
    /// than the recorder's request channel holds still arrives, in order.
    #[test]
    fn every_chosen_file_reaches_the_recorder_in_one_request() {
        use super::super::super::platform::{PlatformHost, PlatformRequest};
        use super::super::super::{AppSettings, Service};

        let mut ui = Ui::with(AppSettings::default(), Service::Fixture(Vec::new()));
        ui.host = PlatformHost::Fixture(Vec::new());
        let media = (0..20)
            .map(|number| PathBuf::from(format!("/recordings/call-{number}.mov")))
            .collect::<Vec<_>>();
        let mut files = media.clone();
        files.push(PathBuf::from("/recordings/notes.txt"));
        take(&mut ui, files);
        let PlatformHost::Fixture(sent) = &ui.host else {
            panic!("the fixture host records platform requests");
        };
        assert_eq!(
            sent,
            &[PlatformRequest::Meeting(MeetingRequest::Import(media))]
        );
        assert!(
            ui.meetings
                .import_error
                .as_deref()
                .is_some_and(|error| error.contains("notes.txt")),
            "the pane names the file it can't import"
        );
    }

    #[test]
    fn the_scene_s_meeting_file_reads_whole() {
        let mut pane = super::super::MeetingsPane::fixture();
        pane.more_imports_fixture();
        let review = pane.files.review.as_ref().unwrap();
        let summary = review.file.summary.as_ref().unwrap();
        assert_eq!(summary.decisions, ["Ship the keyboard first."]);
        assert_eq!(summary.next_steps[0].owner.as_deref(), Some("Ana"));
        assert!(
            pane.meetings
                .iter()
                .any(|meeting| meeting.outcomes.is_some())
        );
    }

    #[test]
    fn the_confirmation_names_the_meeting_its_lines_and_its_summarizer() {
        assert_eq!(
            added_line(&Undo::scene(
                "Roadmap review",
                42,
                Some("Apple Foundation Models")
            )),
            "Added “Roadmap review” · 42 lines · summary by Apple Foundation Models"
        );
        assert_eq!(
            added_line(&Undo::scene(" ", 1, None)),
            "Added “Imported meeting” · 1 line"
        );
    }
}
