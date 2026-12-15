//! Labs › Chat with a meeting (macOS): questions to Apple Intelligence about
//! the selected finished recording, under its summary. Each answer runs on its
//! own thread ([`crate::meeting::chat`]); every sentence shows the lines it
//! cites. Questions and answers live only while the recording stays selected:
//! nothing is saved.

use std::sync::mpsc::{Receiver, TryRecvError, channel};

use super::super::controls::button_enabled;
use super::*;
use crate::meeting::chat::{ChatLine, Outcome};
use crate::meeting::generator::GenerationError;

#[derive(Default)]
pub(in crate::rune_ui) struct Chat {
    /// The recording the turns below are about.
    meeting: Option<String>,
    pub(super) question: TextEdit,
    turns: Vec<Asked>,
    /// Why the last question could not be asked now.
    held: Option<&'static str>,
    worker: Option<Receiver<(Outcome, Vec<ChatLine>)>>,
}

struct Asked {
    question: String,
    /// `None` while the model answers.
    answer: Option<(Outcome, Vec<ChatLine>)>,
}

impl Chat {
    /// The `meetings-chat` scene: one answer with its cited lines, and one
    /// question the meeting doesn't answer.
    pub(in crate::rune_ui) fn fixture(meeting: &str) -> Self {
        use crate::meeting::chat::{Answer, Sentence};
        let line = |number, start_ms, speaker: &str, text: &str| ChatLine {
            number,
            start_ms,
            speaker: speaker.into(),
            text: text.into(),
        };
        Self {
            meeting: Some(meeting.into()),
            question: TextEdit::new("Who sends the notes?"),
            turns: vec![
                Asked {
                    question: "What did we decide about the launch?".into(),
                    answer: Some((
                        Outcome::Answered(Answer {
                            sentences: vec![
                                Sentence {
                                    text: "The beta ships on Friday without the extra polish pass."
                                        .into(),
                                    lines: vec![4],
                                },
                                Sentence {
                                    text: "Sam asks design for the review this afternoon.".into(),
                                    lines: vec![6],
                                },
                            ],
                            dropped: 1,
                        }),
                        vec![
                            line(
                                4,
                                95_000,
                                "Them",
                                "Let's ship the beta on Friday and skip the polish pass.",
                            ),
                            line(
                                6,
                                141_000,
                                "You",
                                "I'll ask design for the review this afternoon.",
                            ),
                        ],
                    )),
                },
                Asked {
                    question: "What's the budget?".into(),
                    answer: Some((Outcome::NotFound { dropped: 0 }, Vec::new())),
                },
            ],
            held: None,
            worker: None,
        }
    }
}

/// Whether the pane offers chat: Labs › Chat with a meeting, on a Mac.
pub(super) fn on(ui: &Ui) -> bool {
    cfg!(target_os = "macos") && crate::labs::Feature::MeetingChat.on(&ui.settings)
}

/// The block under a finished recording's summary, or `None` without the lab.
pub(super) fn block(ui: &Ui, p: Paint, meeting: &Meeting) -> Option<El> {
    if !on(ui) || meeting.status != Status::Complete || meeting.turns().is_empty() {
        return None;
    }
    let mut block = col().key("meeting-chat").gap(8.0).child(body_heading(
        p,
        "chat-label",
        tr("Ask about this meeting"),
    ));
    if let Some(reason) = super::super::platform_settings::clean_up_note(ui.platform.notes) {
        return Some(block.child(note(p, "chat-unavailable", &reason)));
    }
    let chat = &ui.meetings.chat;
    if chat.meeting.as_deref() == Some(meeting.id.as_str()) {
        for (index, asked) in chat.turns.iter().enumerate() {
            block = block.child(turn(p, index, asked));
        }
    }
    let running = chat.worker.is_some();
    let field = TextInput::new(&chat.question)
        .label(tr("Question"))
        .placeholder(tr("What did we decide?"))
        .on_edit(|ui: &mut Ui| &mut ui.meetings.chat.question)
        .on_submit(|ui: &mut Ui, _| send(ui))
        .build(p.k)
        .key("meeting-chat-question");
    block = block.child(
        row()
            .key("meeting-chat-ask-row")
            .gap(8.0)
            .center_y()
            .child(col().grow(1.0).shrink().min_w(0.0).child(field))
            .child(button_enabled(
                p,
                "meeting-chat-ask",
                tr("Ask"),
                ButtonKind::Secondary,
                !running && !chat.question.text.trim().is_empty(),
                |ui: &mut Ui, _| send(ui),
            )),
    );
    if let Some(held) = chat.held {
        block = block.child(note(p, "chat-held", tr(held)));
    }
    Some(block.child(note(
        p,
        "chat-about",
        tr("Answers come from Apple Intelligence on this Mac and cite the lines they use. Check them against the transcript. Questions and answers aren't saved."),
    )))
}

fn note(p: Paint, key: &str, words: &str) -> El {
    text(words)
        .key(key)
        .font(DESCRIPTION)
        .color(p.faint())
        .wrap()
}

fn turn(p: Paint, index: usize, asked: &Asked) -> El {
    let mut turn = col().key(format!("chat-turn-{index}")).gap(6.0).child(
        text(&asked.question)
            .key("chat-question")
            .font(p.label())
            .color(p.text())
            .wrap(),
    );
    let Some((outcome, cited)) = &asked.answer else {
        return turn.child(
            row()
                .key("chat-running")
                .gap(8.0)
                .center_y()
                .child(Loader::new().build(p.k))
                .child(note(p, "chat-running-label", tr("Answering on this Mac…"))),
        );
    };
    let dropped = |dropped: usize| {
        (dropped > 0).then(|| {
            note(
                p,
                "chat-dropped",
                &tr_fill(
                    "Sentences left out for citing no line the model read: {}",
                    &dropped.to_string(),
                ),
            )
        })
    };
    match outcome {
        Outcome::Answered(answer) => {
            for (number, sentence) in answer.sentences.iter().enumerate() {
                let mut sentence_el = col().key(format!("chat-sentence-{number}")).gap(2.0).child(
                    text(&sentence.text)
                        .key("chat-sentence")
                        .font(p.k.ty.body)
                        .color(p.text())
                        .wrap(),
                );
                for line in cited
                    .iter()
                    .filter(|line| sentence.lines.contains(&line.number))
                {
                    sentence_el = sentence_el.child(note(p, "chat-source", &source(line)));
                }
                turn = turn.child(sentence_el);
            }
            turn.children(dropped(answer.dropped))
        }
        Outcome::NotFound { dropped: count } => turn
            .child(note(
                p,
                "chat-not-found",
                tr("The meeting doesn't seem to say."),
            ))
            .children(dropped(*count)),
        Outcome::Failed(error) => turn.child(note(p, "chat-failed", failure(error))),
        Outcome::Unsupported => turn.child(note(
            p,
            "chat-unsupported",
            tr("Apple Intelligence doesn't answer in this meeting's language yet."),
        )),
        Outcome::Unreadable(error) => turn.child(note(p, "chat-unreadable", error)),
    }
}

/// `04:05 · Them: what was said`, the cited line under its sentence.
fn source(line: &ChatLine) -> String {
    let seconds = line.start_ms / 1000;
    format!(
        "{:02}:{:02} · {}: {}",
        seconds / 60,
        seconds % 60,
        line.speaker,
        line.text
    )
}

fn failure(error: &GenerationError) -> &'static str {
    match error {
        GenerationError::ContextWindow => tr(
            "That needed more of the meeting than Apple Intelligence can read at once. Ask about one part of it.",
        ),
        GenerationError::Refused => tr("Apple Intelligence declined to answer that."),
        GenerationError::Failed(_) => {
            tr("Apple Intelligence couldn't answer now. Try again in a moment.")
        }
    }
}

/// Asks the typed question about the selected recording on a worker thread.
/// A hot Mac or Low Power Mode holds it, and says so.
fn send(ui: &mut Ui) {
    let question = ui.meetings.chat.question.text.trim().to_owned();
    let Some(id) = ui.meetings.selected.clone() else {
        return;
    };
    if question.is_empty() || ui.meetings.chat.worker.is_some() || !on(ui) {
        return;
    }
    let chat = &mut ui.meetings.chat;
    chat.held = held();
    if chat.held.is_some() {
        return;
    }
    if chat.meeting.as_deref() != Some(id.as_str()) {
        chat.meeting = Some(id.clone());
        chat.turns.clear();
    }
    let (sender, receiver) = channel();
    let waker = ui.modes.waker.clone();
    let asked = question.clone();
    let started = std::thread::Builder::new()
        .name("hushrelay-meeting-chat".into())
        .spawn(move || {
            let _ = sender.send(crate::meeting::chat::ask_saved(&id, &asked));
            if let Some(waker) = &waker {
                waker();
            }
        });
    let chat = &mut ui.meetings.chat;
    chat.question = TextEdit::default();
    chat.turns.push(Asked {
        question,
        answer: started.is_err().then(|| {
            (
                Outcome::Failed(GenerationError::Failed("no thread".into())),
                Vec::new(),
            )
        }),
    });
    chat.worker = started.is_ok().then_some(receiver);
}

#[cfg(target_os = "macos")]
fn held() -> Option<&'static str> {
    use crate::apple_intelligence::Pressure;
    match crate::apple_intelligence::pressure()? {
        Pressure::Hot => Some("Questions wait while this Mac is hot."),
        Pressure::LowPower => Some("Questions wait in Low Power Mode."),
    }
}

#[cfg(not(target_os = "macos"))]
fn held() -> Option<&'static str> {
    None
}

/// The worker's answer, once it arrives. True when the pane changed.
pub(in crate::rune_ui) fn poll(ui: &mut Ui) -> bool {
    let chat = &mut ui.meetings.chat;
    let Some(worker) = &chat.worker else {
        return false;
    };
    let answer = match worker.try_recv() {
        Ok(answer) => answer,
        Err(TryRecvError::Empty) => return false,
        Err(TryRecvError::Disconnected) => (
            Outcome::Failed(GenerationError::Failed("stopped".into())),
            Vec::new(),
        ),
    };
    chat.worker = None;
    if let Some(last) = chat.turns.last_mut() {
        last.answer = Some(answer);
    }
    true
}
