//! Markdown and text views of one meeting: its notes, the whole meeting, and
//! its chapters.
use super::*;

impl Library {
    pub fn notes(&self, id: &str) -> Result<String> {
        let meeting = self.meeting(id)?;
        let mut output = String::new();
        let _ = writeln!(output, "{}", meeting.heading());
        let Some(notes) = &meeting.manifest.notes else {
            if meeting.in_progress {
                let _ = writeln!(
                    output,
                    "No notes yet: the meeting is still {}. Hushrelay writes a title and summary after it is transcribed.",
                    status_name(meeting.status)
                );
            } else {
                let _ = writeln!(
                    output,
                    "No Apple Intelligence notes are stored for this meeting."
                );
                if let Some(error) = &meeting.manifest.notes_error {
                    let _ = writeln!(output, "Last notes attempt failed: {error}");
                }
                let _ = writeln!(
                    output,
                    "This read-only server never generates notes. Use get_transcript to read the meeting."
                );
            }
            return Ok(output);
        };
        let imported = meeting.imported_file.as_ref();
        let _ = writeln!(
            output,
            "{} title and summary, generated {}{}",
            imported.map_or("Apple Intelligence", |file| file.summarizer.engine.shown()),
            iso_local(notes.generated_at_ms),
            if notes.excerpted() {
                " from an excerpt of the transcript"
            } else {
                ""
            }
        );
        if !notes.title.trim().is_empty() {
            let _ = writeln!(output, "Title: {}", notes.title.trim());
        }
        if let Some(template) = &notes.template {
            let _ = writeln!(output, "Template: {template}");
        }
        let summary = notes.summary.trim();
        let _ = writeln!(
            output,
            "Summary: {}",
            if summary.is_empty() {
                "(none)"
            } else {
                summary
            }
        );
        if let Some(file) = imported
            && file.outcomes().next().is_some()
        {
            for (heading, items) in outcomes(file) {
                let _ = writeln!(output, "{heading}:");
                for item in items {
                    let _ = writeln!(output, "- {item}");
                }
            }
            let _ = writeln!(
                output,
                "\nModel-written on the recording device and may be wrong. Read the transcript with \
get_transcript or search_transcripts for details."
            );
            return Ok(output);
        }
        // Labs › Decisions and next steps, found on this Mac.
        if let Some(found) = notes.outcomes.as_ref().filter(|found| !found.is_empty()) {
            for (heading, items) in outcome_lists(&found.decisions, &found.next_steps) {
                let _ = writeln!(output, "{heading}:");
                for item in items {
                    let _ = writeln!(output, "- {item}");
                }
            }
            let _ = writeln!(
                output,
                "\nModel-written and may be wrong{}. Read the transcript with get_transcript or \
search_transcripts for details.",
                if found.partial {
                    ", from the first part of a long meeting"
                } else {
                    ""
                }
            );
            return Ok(output);
        }
        let _ = writeln!(
            output,
            "\nThis is only a short model-written overview and may be wrong. Read the transcript \
with get_transcript or search_transcripts for details, decisions, and action items."
        );
        Ok(output)
    }

    /// The meeting as Markdown: metadata, stored notes, and labeled turns,
    /// limited to the entries overlapping `range`.
    pub fn markdown(&self, id: &str, range: OffsetRange, now_ms: u64) -> Result<String> {
        let meeting = self.meeting(id)?;
        let entries = meeting
            .entries_in(range, now_ms)?
            .into_iter()
            .cloned()
            .collect::<Vec<_>>();
        let mut output = markdown_header(&meeting, now_ms);
        if range.is_bounded() {
            let _ = writeln!(output, "- Range: {}", range.describe());
        }
        if let Some(notes) = &meeting.manifest.notes {
            if let Some(template) = &notes.template {
                let _ = writeln!(output, "- Summary template: {template}");
            }
            let _ = write!(output, "\n{}\n", notes_markdown(notes));
        }
        if let Some(file) = &meeting.imported_file
            && file.outcomes().next().is_some()
        {
            for (heading, items) in outcomes(file) {
                let _ = write!(output, "\n## {heading}\n\n");
                for item in items {
                    let _ = writeln!(output, "- {item}");
                }
            }
            let _ = writeln!(
                output,
                "\nWritten by {} on the recording device; may be wrong.",
                file.summarizer.engine.shown()
            );
        }
        let chapters = meeting.chapter_views(now_ms);
        if !chapters.is_empty() {
            output.push_str("\n## Chapters\n\n");
            for view in &chapters {
                let _ = write!(
                    output,
                    "{}. {} · {}",
                    view.number,
                    format_duration(view.chapter.start_ms),
                    view.chapter.title
                );
                if !view.chapter.summary.is_empty() {
                    let _ = write!(output, " — {}", view.chapter.summary);
                }
                output.push('\n');
            }
        }
        let transcript = if entries.is_empty() && range.is_bounded() {
            "No transcript entries in this range.".into()
        } else {
            transcript_markdown(&meeting.manifest, &entries)
        };
        let _ = write!(output, "\n## Transcript\n\n{transcript}\n");
        Ok(output)
    }

    /// One chapter as Markdown: the meeting's metadata, then the chapter's
    /// name, line, and turns.
    pub fn chapter_markdown(&self, id: &str, number: usize, now_ms: u64) -> Result<String> {
        let meeting = self.meeting(id)?;
        let view = meeting.chapter(number, now_ms)?;
        let mut output = markdown_header(&meeting, now_ms);
        let _ = writeln!(
            output,
            "- Chapter: {} of {} · {}",
            view.number,
            meeting.manifest.chapters.len(),
            view.span()
        );
        let _ = write!(output, "\n{}\n", view.markdown());
        Ok(output)
    }

    /// A meeting's chapters with their spans and lines.
    pub fn chapters(&self, id: &str, now_ms: u64) -> Result<String> {
        let meeting = self.meeting(id)?;
        let mut output = String::new();
        let _ = writeln!(output, "{}", meeting.heading());
        let chapters = meeting.chapter_views(now_ms);
        if chapters.is_empty() {
            let _ = writeln!(
                output,
                "{}",
                if meeting.in_progress {
                    "No chapters yet. Chapters appear every few minutes while a meeting records \
with live chapters on."
                } else {
                    "No chapters are stored for this meeting. This read-only reader never \
generates them; read the meeting with get_transcript or `hushrelay meetings show`."
                }
            );
            return Ok(output);
        }
        let _ = writeln!(
            output,
            "{} chapters, {}:",
            chapters.len(),
            if meeting.manifest.chapters_refined {
                "boundaries corrected over the whole transcript"
            } else if meeting.in_progress {
                "named live while recording"
            } else {
                "named live while recording; boundaries not corrected"
            }
        );
        for view in &chapters {
            let _ = writeln!(
                output,
                "{}. {} · {}",
                view.number,
                view.span(),
                view.chapter.title
            );
            if !view.chapter.summary.is_empty() {
                let _ = writeln!(output, "   {}", view.chapter.summary);
            }
        }
        let _ = writeln!(
            output,
            "\nModel-written names that may be wrong. Read a chapter with get_transcript (start \
and end as shown) or `hushrelay meetings show {} --chapter N`.",
            meeting.id
        );
        Ok(output)
    }
}

fn markdown_header(meeting: &Meeting, now_ms: u64) -> String {
    let mut output = format!("# {}\n\n", meeting.title());
    let _ = writeln!(output, "- Meeting: {}", meeting.id);
    let _ = writeln!(output, "- Started: {}", iso_local(meeting.start_ms()));
    if let Some(file) = &meeting.imported_file {
        let _ = writeln!(output, "- Recorder's clock: {}", file.recorder_start());
        let recorded_on = file.recorded_on();
        if !recorded_on.is_empty() {
            let _ = writeln!(output, "- Recorded on: {recorded_on}");
        }
    }
    let _ = writeln!(
        output,
        "- Duration: {}",
        format_duration(meeting.duration_ms(now_ms))
    );
    if let Some(app) = &meeting.manifest.app {
        let _ = writeln!(output, "- App: {app}");
    }
    let _ = writeln!(
        output,
        "- Status: {} · {}",
        meeting.status_label(),
        meeting.source.label()
    );
    output
}

/// The decisions and next steps a meeting file carried, as non-empty lists
/// of one-line items.
fn outcomes(file: &ImportedFile) -> Vec<(&'static str, Vec<String>)> {
    outcome_lists(&file.decisions, &file.next_steps)
}

/// Decisions and next steps as non-empty lists of one-line items.
fn outcome_lists(
    decisions: &[String],
    next_steps: &[crate::meeting::import::meeting_file::NextStep],
) -> Vec<(&'static str, Vec<String>)> {
    let one_line = |text: String| text.split_whitespace().collect::<Vec<_>>().join(" ");
    [
        (
            "Decisions",
            decisions.iter().cloned().map(one_line).collect(),
        ),
        (
            "Next steps",
            next_steps
                .iter()
                .map(|step| one_line(crate::meeting::import::next_step_line(step)))
                .collect::<Vec<_>>(),
        ),
    ]
    .into_iter()
    .filter(|(_, items)| !items.is_empty())
    .collect()
}
