//! `imported.json`: what a meeting file carried that `manifest.json` has no
//! field for. Hushrelay writes it from the validated file, never from the
//! file's bytes, and the readers (`hushrelay meetings`, `hushrelay mcp`)
//! show it beside the manifest.

use std::collections::HashMap;
use std::fs;
use std::path::Path;

use color_eyre::eyre::{Result, WrapErr};
use serde::{Deserialize, Serialize};

use super::meeting_file::{Cleanup, Device, MadeBy, Moment, NextStep, Start, Summarizer};
use crate::meeting::{MeetingSource, TranscriptEntryKey};

pub const SIDECAR_FILE: &str = "imported.json";

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ImportedFile {
    /// The meeting's identity in the file: how a later import of the same
    /// meeting is recognized. Never a folder name.
    pub id: String,
    /// The file's `version`.
    pub file_version: u64,
    #[serde(default)]
    pub made_by: MadeBy,
    /// When Record was pressed, in the recorder's own zone.
    pub start: Start,
    #[serde(default)]
    pub device: Device,
    pub cleanup: Cleanup,
    pub summarizer: Summarizer,
    #[serde(default)]
    pub decisions: Vec<String>,
    #[serde(default)]
    pub next_steps: Vec<NextStep>,
    /// Version 2: bookmarks with their labels, and decision moments.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub moments: Vec<Moment>,
    /// Version 2: the summary template's name.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub template_name: Option<String>,
    /// Each transcript line's cleaned text, by the line's track and span.
    #[serde(default)]
    pub lines: Vec<CleanedLine>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CleanedLine {
    pub source: MeetingSource,
    pub start_ms: u64,
    pub end_ms: u64,
    pub cleaned: String,
}

impl ImportedFile {
    /// The sidecar in `directory`; `None` for a meeting not imported from a
    /// meeting file.
    pub fn read(directory: &Path) -> Result<Option<Self>> {
        let path = directory.join(SIDECAR_FILE);
        let data = match fs::read(&path) {
            Ok(data) => data,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
            Err(error) => return Err(error).wrap_err("could not read imported.json"),
        };
        serde_json::from_slice(&data)
            .map(Some)
            .wrap_err("could not decode imported.json")
    }

    /// Only the file's id, for recognizing a meeting already here without
    /// decoding its lines.
    pub(super) fn read_id(directory: &Path) -> Option<String> {
        #[derive(Deserialize)]
        struct Id {
            id: String,
        }
        let data = fs::read(directory.join(SIDECAR_FILE)).ok()?;
        serde_json::from_slice::<Id>(&data).ok().map(|id| id.id)
    }

    /// Each line's cleaned text, by the line's key.
    pub fn cleaned_lines(&self) -> HashMap<TranscriptEntryKey, &str> {
        self.lines
            .iter()
            .map(|line| {
                (
                    TranscriptEntryKey {
                        source: line.source,
                        start_ms: line.start_ms,
                        end_ms: line.end_ms,
                    },
                    line.cleaned.as_str(),
                )
            })
            .collect()
    }

    /// The decisions, then each next step with its owner, one line each.
    pub fn outcomes(&self) -> impl Iterator<Item = String> + '_ {
        self.decisions
            .iter()
            .cloned()
            .chain(self.next_steps.iter().map(next_step_line))
    }

    pub fn recorded_on(&self) -> String {
        recorded_on(&self.device, &self.made_by)
    }

    /// The start on the recorder's own clock, `2026-09-21T15:01:40+01:00`,
    /// with the zone's name when the file gave one.
    pub fn recorder_start(&self) -> String {
        let local = recorder_clock(self.start.utc_ms, self.start.offset_seconds);
        match &self.start.time_zone {
            Some(zone) => format!("{local} ({zone})"),
            None => local,
        }
    }
}

/// `iPhone · iPhone17,1 · iOS 26.1 · Hushrelay for iPhone 1.0.0`, from what
/// the file claims.
pub fn recorded_on(device: &Device, made_by: &MadeBy) -> String {
    let app = [made_by.app.as_deref(), made_by.version.as_deref()]
        .into_iter()
        .flatten()
        .collect::<Vec<_>>()
        .join(" ");
    [
        device.kind.map(|kind| kind.shown().to_owned()),
        device.model.clone(),
        device.os.clone(),
        Some(app).filter(|app| !app.is_empty()),
    ]
    .into_iter()
    .flatten()
    .collect::<Vec<_>>()
    .join(" · ")
}

/// `Write the spec (Maya)`: a next step and, when it has one, its owner.
pub fn next_step_line(step: &NextStep) -> String {
    match &step.owner {
        Some(owner) => format!("{} ({owner})", step.text),
        None => step.text.clone(),
    }
}

/// `utc_ms` on a clock `offset_seconds` from UTC, as RFC 3339.
pub fn recorder_clock(utc_ms: u64, offset_seconds: i64) -> String {
    let seconds = (utc_ms / 1_000) as i64 + offset_seconds;
    let (days, of_day) = (seconds.div_euclid(86_400), seconds.rem_euclid(86_400));
    let (year, month, day) = civil_from_days(days);
    let sign = if offset_seconds < 0 { '-' } else { '+' };
    let offset = offset_seconds.abs();
    format!(
        "{year:04}-{month:02}-{day:02}T{:02}:{:02}:{:02}{sign}{:02}:{:02}",
        of_day / 3_600,
        of_day % 3_600 / 60,
        of_day % 60,
        offset / 3_600,
        offset % 3_600 / 60
    )
}

/// Howard Hinnant's `civil_from_days`: days since 1970-01-01 to a date.
fn civil_from_days(days: i64) -> (i64, i64, i64) {
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let day_of_era = z - era * 146_097;
    let year_of_era =
        (day_of_era - day_of_era / 1_460 + day_of_era / 36_524 - day_of_era / 146_096) / 365;
    let day_of_year = day_of_era - (365 * year_of_era + year_of_era / 4 - year_of_era / 100);
    let month_index = (5 * day_of_year + 2) / 153;
    let day = day_of_year - (153 * month_index + 2) / 5 + 1;
    let month = if month_index < 10 {
        month_index + 3
    } else {
        month_index - 9
    };
    let year = year_of_era + era * 400 + i64::from(month <= 2);
    (year, month, day)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_recorder_clock_reads_the_instant_at_its_own_offset() {
        assert_eq!(recorder_clock(0, 0), "1970-01-01T00:00:00+00:00");
        assert_eq!(
            recorder_clock(1_790_000_500_000, 3_600),
            "2026-09-21T15:21:40+01:00"
        );
        assert_eq!(
            recorder_clock(1_790_000_500_000, -25_200),
            "2026-09-21T07:21:40-07:00"
        );
        assert_eq!(
            recorder_clock(951_782_400_000, 19_800),
            "2000-02-29T05:30:00+05:30"
        );
    }
}
