//! Timed subtitles for `hushrelay meetings show --srt|--vtt`.

use crate::meeting::export_formats::{Document, Format, Line};
use crate::meeting::{Labels, TranscriptEntry};

/// A timed subtitle format for `hushrelay meetings show --srt|--vtt`.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(super) enum SubtitleFormat {
    Srt,
    Vtt,
}

impl SubtitleFormat {
    pub(super) fn from_flags(srt: bool, vtt: bool) -> Option<Self> {
        match (srt, vtt) {
            (true, _) => Some(Self::Srt),
            (false, true) => Some(Self::Vtt),
            (false, false) => None,
        }
    }
}

/// One cue per transcript entry (a speaker turn), timed by the entry's
/// offsets from the meeting's start and labelled You, Them, or the remote
/// speaker's name. The cues are the meeting export's
/// (`crate::meeting::export_formats`).
pub(super) fn render_subtitles<'a>(
    entries: impl IntoIterator<Item = &'a TranscriptEntry>,
    labels: Labels<'_>,
    format: SubtitleFormat,
) -> String {
    let lines = entries
        .into_iter()
        .map(|entry| Line {
            start_ms: entry.start_ms,
            end_ms: entry.end_ms,
            label: Some(labels.of(entry).to_string()),
            text: entry.text.clone(),
        })
        .collect();
    let document = Document {
        lines,
        ..Document::default()
    };
    document.render(match format {
        SubtitleFormat::Srt => Format::Srt,
        SubtitleFormat::Vtt => Format::Vtt,
    })
}
