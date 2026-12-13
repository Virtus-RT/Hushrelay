//! The lists in a meeting file: speakers, segments, the summary with its
//! decisions and next steps, and chapters. Each entry is checked in the
//! spec's order, and the first rule that applies decides.

use std::collections::HashSet;

use serde_json::Value;

use super::check::{
    body, clean_body, clean_line, has_letter_or_digit, is_hidden, key, length, line, whole,
};
use super::{
    Chapter, MAX_CHAPTERS, MAX_LIST, MAX_MS, MAX_SEGMENT_TEXT, MAX_SEGMENTS, MAX_SPEAKERS,
    MAX_TEXT_TOTAL, MAX_UTC_MS, NextStep, Reader, Segment, Skip, Source, Speaker, Summary,
};

impl Reader {
    pub(super) fn speakers(&mut self, value: &Value) -> (Vec<Speaker>, HashSet<String>) {
        let mut out = Vec::new();
        let mut ids = HashSet::new();
        let Some(list) = value.as_array() else {
            self.skip("speakers", Skip::BadPart);
            return (out, ids);
        };
        for (index, entry) in list.iter().enumerate() {
            let path = format!("speakers[{index}]");
            if out.len() >= MAX_SPEAKERS {
                self.skip(path, Skip::OverLimit);
                continue;
            }
            let object = entry.as_object();
            let id = object.and_then(|o| o.get("id")).and_then(Value::as_str);
            let name = object.and_then(|o| o.get("name")).and_then(Value::as_str);
            let (Some(object), Some(id), Some(name)) = (object, id, name) else {
                self.skip(path, Skip::BadEntry);
                continue;
            };
            if !is_speaker_id(id) {
                self.skip(path, Skip::BadEntry);
                continue;
            }
            let name = match line(name, 64, true) {
                Ok(name) => name,
                Err(reason) => {
                    self.skip(path, reason);
                    continue;
                }
            };
            if !ids.insert(id.to_owned()) {
                self.skip(path, Skip::Duplicate);
                continue;
            }
            self.unknown(object, &["id", "name"], &path);
            out.push(Speaker {
                id: id.to_owned(),
                name,
            });
        }
        (out, ids)
    }

    pub(super) fn segments(&mut self, value: &Value, speakers: &HashSet<String>) -> Vec<Segment> {
        let mut out = Vec::new();
        let Some(list) = value.as_array() else {
            self.skip("segments", Skip::BadPart);
            return out;
        };
        let mut keys = HashSet::new();
        let mut total = 0;
        for (index, entry) in list.iter().enumerate() {
            let path = format!("segments[{index}]");
            if out.len() >= MAX_SEGMENTS {
                self.skip(path, Skip::OverLimit);
                continue;
            }
            let Some(object) = entry.as_object() else {
                self.skip(path, Skip::BadEntry);
                continue;
            };
            let start = object.get("startMs").and_then(whole);
            let end = object.get("endMs").and_then(whole);
            let source = object.get("source").and_then(Value::as_str);
            let text = object.get("text").and_then(Value::as_str);
            let (Some(start), Some(end), Some(source), Some(text)) = (start, end, source, text)
            else {
                self.skip(path, Skip::BadEntry);
                continue;
            };
            let Some(source) = Source::parse(source) else {
                self.skip(path, Skip::BadEntry);
                continue;
            };
            let text = clean_body(text);
            let cleaned = object
                .get("cleaned")
                .and_then(Value::as_str)
                .map(clean_body);
            let hidden = |value: &str| value.chars().any(|c| is_hidden(c, true));
            if hidden(&text) || cleaned.as_deref().is_some_and(hidden) {
                self.skip(path, Skip::HiddenCharacters);
                continue;
            }
            if !has_letter_or_digit(&text) {
                self.skip(path, Skip::NoLetters);
                continue;
            }
            if length(&text) > MAX_SEGMENT_TEXT
                || cleaned
                    .as_deref()
                    .is_some_and(|c| length(c) > MAX_SEGMENT_TEXT)
            {
                self.skip(path, Skip::TooLong);
                continue;
            }
            if end < start || end > MAX_MS {
                self.skip(path, Skip::BadTiming);
                continue;
            }
            if !keys.insert((source, start, end)) {
                self.skip(path, Skip::Duplicate);
                continue;
            }
            let kept = cleaned.clone().unwrap_or_else(|| text.clone());
            if total + length(&text) + length(&kept) > MAX_TEXT_TOTAL {
                self.skip(path, Skip::OverLimit);
                continue;
            }
            total += length(&text) + length(&kept);
            if cleaned.is_none() {
                self.skip(format!("{path}.cleaned"), Skip::BadField);
            }
            let speaker = match object.get("speaker").map(Value::as_str) {
                Some(Some(id)) if speakers.contains(id) => Some(id.to_owned()),
                Some(_) => {
                    self.skip(format!("{path}.speaker"), Skip::BadField);
                    None
                }
                None => None,
            };
            self.unknown(
                object,
                &["startMs", "endMs", "source", "text", "cleaned", "speaker"],
                &path,
            );
            out.push(Segment {
                start_ms: start,
                end_ms: end,
                source,
                text,
                cleaned: kept,
                speaker,
            });
        }
        out
    }

    fn decisions(&mut self, value: &Value) -> Vec<String> {
        let mut out = Vec::new();
        let mut keys = HashSet::new();
        let Some(list) = value.as_array() else {
            self.skip("summary.decisions", Skip::BadPart);
            return out;
        };
        for (index, entry) in list.iter().enumerate() {
            let path = format!("summary.decisions[{index}]");
            if out.len() >= MAX_LIST {
                self.skip(path, Skip::OverLimit);
                continue;
            }
            let Some(raw) = entry.as_str() else {
                self.skip(path, Skip::BadEntry);
                continue;
            };
            match body(raw, 500) {
                Ok(text) if keys.insert(key(&text)) => out.push(text),
                Ok(_) => self.skip(path, Skip::Duplicate),
                Err(reason) => self.skip(path, reason),
            }
        }
        out
    }

    fn next_steps(&mut self, value: &Value) -> Vec<NextStep> {
        let mut out = Vec::new();
        let mut keys = HashSet::new();
        let Some(list) = value.as_array() else {
            self.skip("summary.nextSteps", Skip::BadPart);
            return out;
        };
        for (index, entry) in list.iter().enumerate() {
            let path = format!("summary.nextSteps[{index}]");
            if out.len() >= MAX_LIST {
                self.skip(path, Skip::OverLimit);
                continue;
            }
            let object = entry.as_object();
            let text = object.and_then(|o| o.get("text")).and_then(Value::as_str);
            let (Some(object), Some(text)) = (object, text) else {
                self.skip(path, Skip::BadEntry);
                continue;
            };
            let text = match body(text, 500) {
                Ok(text) => text,
                Err(reason) => {
                    self.skip(path, reason);
                    continue;
                }
            };
            if !keys.insert(key(&text)) {
                self.skip(path, Skip::Duplicate);
                continue;
            }
            let owner = object.get("owner").and_then(|owner| {
                match owner.as_str().map(|raw| line(raw, 64, true)) {
                    Some(Ok(owner)) => Some(owner),
                    _ => {
                        self.skip(format!("{path}.owner"), Skip::BadField);
                        None
                    }
                }
            });
            self.unknown(object, &["text", "owner"], &path);
            out.push(NextStep { text, owner });
        }
        out
    }

    /// `None` when the summary isn't an object.
    pub(super) fn summary(&mut self, value: &Value) -> Option<Summary> {
        let Some(object) = value.as_object() else {
            self.skip("summary", Skip::BadPart);
            return None;
        };
        let text = match object
            .get("text")
            .and_then(Value::as_str)
            .map(|raw| body(raw, 4_000))
        {
            Some(Ok(text)) => text,
            _ => {
                self.skip("summary.text", Skip::BadField);
                String::new()
            }
        };
        let decisions = object
            .get("decisions")
            .map_or_else(Vec::new, |value| self.decisions(value));
        let next_steps = object
            .get("nextSteps")
            .map_or_else(Vec::new, |value| self.next_steps(value));
        let generated_at_ms = object.get("generatedAtMs").and_then(|value| {
            let ms = whole(value).filter(|ms| *ms <= MAX_UTC_MS);
            if ms.is_none() {
                self.skip("summary.generatedAtMs", Skip::BadField);
            }
            ms
        });
        let excerpted = object.get("excerpted").and_then(|value| {
            let flag = value.as_bool();
            if flag.is_none() {
                self.skip("summary.excerpted", Skip::BadField);
            }
            flag
        });
        self.unknown(
            object,
            &[
                "text",
                "decisions",
                "nextSteps",
                "generatedAtMs",
                "excerpted",
            ],
            "summary",
        );
        Some(Summary {
            text,
            decisions,
            next_steps,
            generated_at_ms,
            excerpted,
        })
    }

    pub(super) fn chapters(&mut self, value: &Value) -> Vec<Chapter> {
        let mut out = Vec::new();
        let Some(list) = value.as_array() else {
            self.skip("chapters", Skip::BadPart);
            return out;
        };
        let mut last_start = None;
        for (index, entry) in list.iter().enumerate() {
            let path = format!("chapters[{index}]");
            if out.len() >= MAX_CHAPTERS {
                self.skip(path, Skip::OverLimit);
                continue;
            }
            let object = entry.as_object();
            let title = object.and_then(|o| o.get("title")).and_then(Value::as_str);
            let start = object.and_then(|o| o.get("startMs")).and_then(whole);
            let (Some(object), Some(title), Some(start)) = (object, title, start) else {
                self.skip(path, Skip::BadEntry);
                continue;
            };
            let title = match line(title, 120, true) {
                Ok(title) => title,
                Err(reason) => {
                    self.skip(path, reason);
                    continue;
                }
            };
            if start > MAX_MS || last_start.is_some_and(|last| start <= last) {
                self.skip(path, Skip::BadTiming);
                continue;
            }
            last_start = Some(start);
            let mut summary = String::new();
            if let Some(raw) = object.get("summary") {
                match raw.as_str() {
                    Some(raw) if clean_line(raw).is_empty() => {}
                    Some(raw) => match line(raw, 500, false) {
                        Ok(text) => summary = text,
                        Err(_) => self.skip(format!("{path}.summary"), Skip::BadField),
                    },
                    None => self.skip(format!("{path}.summary"), Skip::BadField),
                }
            }
            self.unknown(object, &["title", "summary", "startMs"], &path);
            out.push(Chapter {
                title,
                summary,
                start_ms: start,
            });
        }
        out
    }
}

fn is_speaker_id(id: &str) -> bool {
    id.strip_prefix('s').is_some_and(|digits| {
        (1..=6).contains(&digits.len())
            && !digits.starts_with('0')
            && digits.bytes().all(|byte| byte.is_ascii_digit())
    })
}
