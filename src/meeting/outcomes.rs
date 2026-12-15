//! Labs › Decisions and next steps: after a meeting's title and summary,
//! Apple Intelligence reads the whole transcript in parts that each fit its
//! context (map), and the parts' decisions and next steps are joined with
//! repeats dropped (reduce), as Hushrelay for iPhone's `MeetingSummarizer`
//! does. Only what the transcript says; the notes footer says it can be wrong.

use std::time::{Duration, Instant};

use color_eyre::eyre::{Result, eyre};
use serde::{Deserialize, Serialize};

use super::generator::{GeneratedOutcomes, GenerationError};
use super::import::meeting_file::NextStep;
use super::{Labels, TranscriptEntry};

/// The same limits as a meeting file's summary (docs/specs/hushrelay-meeting.md).
const MAX_ITEMS: usize = 50;
const MAX_ITEM_CHARS: usize = 500;
const MAX_OWNER_CHARS: usize = 64;
/// A long meeting is read in at most this many parts; the rest is left out
/// and the outcomes say so.
const MAX_CALLS: usize = 12;
const CALL_TIMEOUT: Duration = Duration::from_secs(60);
/// The whole pass, after the summary's own deadline.
pub(super) const DEADLINE: Duration = Duration::from_secs(240);

const INSTRUCTIONS: &str = "You list what a part of a meeting decided and what comes next. Each \
line starts with a timestamp and a speaker label: You is the person who recorded the meeting, and \
Them is one or more other participants. List only decisions the speakers clearly made, and things \
someone agreed to do next with the name of the person it falls to when the speakers said one. Use \
only what the transcript says; never invent names, dates, or numbers. Leave a list empty when \
there is nothing for it.";

/// A meeting's decisions and next steps, kept with its notes.
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
pub struct MeetingOutcomes {
    #[serde(default)]
    pub decisions: Vec<String>,
    #[serde(default)]
    pub next_steps: Vec<NextStep>,
    /// True when a long meeting was read only in part.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub partial: bool,
}

impl MeetingOutcomes {
    pub fn is_empty(&self) -> bool {
        self.decisions.is_empty() && self.next_steps.is_empty()
    }
}

/// Reads `lines` (the notes prompt's own `[mm:ss] Speaker: text` lines) in
/// parts of at most `max_chars`. A part the writer says is too long is read
/// again as two halves; every call gets the time left before `deadline`.
pub(super) fn outcomes(
    lines: &[String],
    language: Option<&str>,
    preamble: &str,
    max_chars: usize,
    deadline: Instant,
    mut generate: impl FnMut(&str, &str, Duration) -> Result<GeneratedOutcomes, GenerationError>,
) -> Result<MeetingOutcomes> {
    let instructions =
        super::language::naming(INSTRUCTIONS, language, "the decisions and next steps");
    let mut parts = parts(lines, max_chars.saturating_sub(preamble.len()).max(1));
    parts.reverse();
    let mut found = GeneratedOutcomes::default();
    let mut calls = 0;
    while let Some(part) = parts.pop() {
        let remaining = deadline.saturating_duration_since(Instant::now());
        if calls == MAX_CALLS || remaining.is_zero() {
            parts.push(part);
            break;
        }
        calls += 1;
        let prompt = format!(
            "{preamble}Part of the meeting transcript:\n\n{}",
            part.join("\n")
        );
        match generate(&instructions, &prompt, remaining.min(CALL_TIMEOUT)) {
            Ok(answer) => {
                found.decisions.extend(answer.decisions);
                found.next_steps.extend(answer.next_steps);
            }
            Err(GenerationError::ContextWindow) if part.len() > 1 => {
                let (first, second) = part.split_at(part.len() / 2);
                parts.push(second.to_vec());
                parts.push(first.to_vec());
            }
            // One part the writer refused leaves the others' outcomes.
            Err(GenerationError::Refused) => {}
            Err(error) => return Err(eyre!("{error}")),
        }
    }
    Ok(MeetingOutcomes {
        decisions: unique(
            found
                .decisions
                .iter()
                .map(|text| clean(text, MAX_ITEM_CHARS)),
        )
        .collect(),
        next_steps: unique_steps(found.next_steps),
        partial: !parts.is_empty(),
    })
}

/// Consecutive lines, each part at most `max_chars` (a longer line is a part
/// of its own).
fn parts(lines: &[String], max_chars: usize) -> Vec<Vec<String>> {
    let mut parts: Vec<Vec<String>> = Vec::new();
    let mut size = 0;
    for line in lines {
        let grows = line.len() + 1;
        match parts.last_mut() {
            Some(part) if size + grows <= max_chars => part.push(line.clone()),
            _ => {
                parts.push(vec![line.clone()]);
                size = 0;
            }
        }
        size += grows;
    }
    parts
}

/// One line without list marks or extra spaces, at most `limit` characters.
fn clean(text: &str, limit: usize) -> String {
    let line = text.split_whitespace().collect::<Vec<_>>().join(" ");
    line.trim_start_matches(['-', '•', '*', ' '])
        .trim()
        .chars()
        .take(limit)
        .collect()
}

/// Letters and digits only, lowercased: two wordings of the same item match.
fn key(text: &str) -> String {
    text.chars()
        .filter(|c| c.is_alphanumeric())
        .flat_map(char::to_lowercase)
        .collect()
}

fn unique(items: impl Iterator<Item = String>) -> impl Iterator<Item = String> {
    let mut seen = std::collections::HashSet::new();
    items
        .filter(move |item| !key(item).is_empty() && seen.insert(key(item)))
        .take(MAX_ITEMS)
}

fn unique_steps(steps: Vec<NextStep>) -> Vec<NextStep> {
    let mut seen = std::collections::HashSet::new();
    steps
        .into_iter()
        .map(|step| NextStep {
            text: clean(&step.text, MAX_ITEM_CHARS),
            owner: step
                .owner
                .map(|owner| clean(&owner, MAX_OWNER_CHARS))
                .filter(|owner| !key(owner).is_empty()),
        })
        .filter(|step| !key(&step.text).is_empty() && seen.insert(key(&step.text)))
        .take(MAX_ITEMS)
        .collect()
}

/// The prompt lines for `entries` under the meeting's labels.
pub(super) fn lines(entries: &[TranscriptEntry], labels: Labels<'_>) -> Vec<String> {
    super::notes::transcript_lines(entries, labels)
}

/// `## Decisions` and `## Next steps` for the exported Markdown's notes.
pub(super) fn markdown(outcomes: &MeetingOutcomes) -> String {
    let mut text = String::new();
    for (heading, items) in [
        ("Decisions", outcomes.decisions.clone()),
        (
            "Next steps",
            outcomes
                .next_steps
                .iter()
                .map(super::import::next_step_line)
                .collect(),
        ),
    ] {
        if items.is_empty() {
            continue;
        }
        text.push_str(&format!("\n## {heading}\n\n"));
        for item in items {
            text.push_str(&format!("- {item}\n"));
        }
    }
    if outcomes.partial && !text.is_empty() {
        text.push_str("\n_From the first part of a long meeting._\n");
    }
    text
}

#[cfg(test)]
mod tests {
    use super::*;

    fn line(index: usize) -> String {
        format!("[00:{index:02}] Them: line {index} about the launch")
    }

    fn answer(decisions: &[&str], steps: &[(&str, Option<&str>)]) -> GeneratedOutcomes {
        GeneratedOutcomes {
            decisions: decisions.iter().map(|text| (*text).into()).collect(),
            next_steps: steps
                .iter()
                .map(|(text, owner)| NextStep {
                    text: (*text).into(),
                    owner: owner.map(Into::into),
                })
                .collect(),
        }
    }

    #[test]
    fn every_part_is_read_and_repeats_are_dropped() {
        let lines = (0..6).map(line).collect::<Vec<_>>();
        let mut prompts = Vec::new();
        let outcomes = outcomes(
            &lines,
            None,
            "",
            90,
            Instant::now() + Duration::from_secs(60),
            |_, prompt, _| {
                prompts.push(prompt.to_owned());
                Ok(match prompts.len() {
                    1 => answer(&["Ship on Friday."], &[("Write the notes", Some(" Ana "))]),
                    2 => answer(
                        &["- ship on friday", "Keep the beta"],
                        &[("write the notes.", None)],
                    ),
                    _ => answer(&[], &[("Book the room", Some(""))]),
                })
            },
        )
        .unwrap();
        assert_eq!(prompts.len(), 3, "two lines fit in each part");
        assert!(prompts[0].contains("line 0") && prompts[2].contains("line 5"));
        assert_eq!(outcomes.decisions, ["Ship on Friday.", "Keep the beta"]);
        assert_eq!(
            outcomes.next_steps,
            [
                NextStep {
                    text: "Write the notes".into(),
                    owner: Some("Ana".into())
                },
                NextStep {
                    text: "Book the room".into(),
                    owner: None
                },
            ]
        );
        assert!(!outcomes.partial);
    }

    #[test]
    fn a_part_too_long_for_the_writer_is_read_in_halves() {
        let lines = (0..4).map(line).collect::<Vec<_>>();
        let mut calls = 0;
        let outcomes = outcomes(
            &lines,
            None,
            "",
            10_000,
            Instant::now() + Duration::from_secs(60),
            |_, prompt, _| {
                calls += 1;
                if prompt.contains("line 0") && prompt.contains("line 3") {
                    return Err(GenerationError::ContextWindow);
                }
                Ok(answer(
                    &[if prompt.contains("line 0") {
                        "First half"
                    } else {
                        "Second half"
                    }],
                    &[],
                ))
            },
        )
        .unwrap();
        assert_eq!(calls, 3);
        assert_eq!(outcomes.decisions, ["First half", "Second half"]);
    }

    #[test]
    fn a_meeting_longer_than_the_calls_allow_is_marked_partial() {
        let lines = (0..(MAX_CALLS + 3)).map(line).collect::<Vec<_>>();
        let outcomes = outcomes(
            &lines,
            None,
            "",
            1,
            Instant::now() + Duration::from_secs(60),
            |_, _, _| Ok(answer(&[], &[])),
        )
        .unwrap();
        assert!(outcomes.partial && outcomes.is_empty());
        assert_eq!(markdown(&outcomes), "", "nothing found writes nothing");
    }

    #[test]
    fn failures_other_than_a_refusal_fail_the_pass() {
        let lines = vec![line(1)];
        let deadline = Instant::now() + Duration::from_secs(60);
        assert!(
            outcomes(&lines, None, "", 1_000, deadline, |_, _, _| Err(
                GenerationError::Refused
            ))
            .unwrap()
            .is_empty()
        );
        assert!(
            outcomes(&lines, None, "", 1_000, deadline, |_, _, _| Err(
                GenerationError::Failed("down".into())
            ))
            .is_err()
        );
    }

    #[test]
    fn markdown_lists_decisions_then_next_steps_with_owners() {
        let outcomes = MeetingOutcomes {
            decisions: vec!["Ship Friday".into()],
            next_steps: vec![NextStep {
                text: "Write notes".into(),
                owner: Some("Ana".into()),
            }],
            partial: true,
        };
        assert_eq!(
            markdown(&outcomes),
            "\n## Decisions\n\n- Ship Friday\n\n## Next steps\n\n- Write notes (Ana)\n\n_From the first part of a long meeting._\n"
        );
        let json = serde_json::to_value(&outcomes).unwrap();
        assert_eq!(json["next_steps"][0]["owner"], "Ana");
        let read: MeetingOutcomes =
            serde_json::from_value(serde_json::json!({"decisions": ["A"]})).unwrap();
        assert!(!read.partial && read.next_steps.is_empty());
    }

    #[test]
    fn the_exported_notes_block_carries_the_outcomes_and_old_notes_have_none() {
        let mut notes = super::super::notes::MeetingNotes {
            title: "Launch".into(),
            summary: "Dates set.".into(),
            ..Default::default()
        };
        let plain = super::super::notes::render_notes_block(&notes);
        assert!(!plain.contains("## Decisions"));
        notes.outcomes = Some(MeetingOutcomes {
            decisions: vec!["Ship Friday".into()],
            ..Default::default()
        });
        let block = super::super::notes::render_notes_block(&notes);
        assert!(
            block.contains("Dates set.\n\n## Decisions\n\n- Ship Friday\n"),
            "{block}"
        );
        let json = serde_json::to_value(&notes).unwrap();
        assert_eq!(json["outcomes"]["decisions"][0], "Ship Friday");
        let old: super::super::notes::MeetingNotes =
            serde_json::from_value(serde_json::json!({"title": "Launch", "summary": "Dates set."}))
                .unwrap();
        assert_eq!(old.outcomes, None);
        assert!(
            serde_json::to_value(&old)
                .unwrap()
                .get("outcomes")
                .is_none()
        );
    }
}
