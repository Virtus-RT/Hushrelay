//! Version 2's top-level fields: `tags`, `moments` and `templateName`
//! (docs/specs/hushrelay-meeting.md, "Version 2").

use std::collections::HashSet;

use serde_json::Value;

use super::check::{key, line, whole};
use super::{MAX_MOMENTS, MAX_TAGS, Moment, MomentKind, Reader, Skip};

impl Reader {
    pub(super) fn tags(&mut self, value: &Value) -> Vec<String> {
        let mut out = Vec::new();
        let Some(list) = value.as_array() else {
            self.skip("tags", Skip::BadPart);
            return out;
        };
        let mut keys = HashSet::new();
        for (index, entry) in list.iter().enumerate() {
            let path = format!("tags[{index}]");
            if out.len() >= MAX_TAGS {
                self.skip(path, Skip::OverLimit);
                continue;
            }
            let Some(raw) = entry.as_str() else {
                self.skip(path, Skip::BadEntry);
                continue;
            };
            match line(raw, 64, false) {
                Ok(tag) if keys.insert(key(&tag)) => out.push(tag),
                Ok(_) => self.skip(path, Skip::Duplicate),
                Err(reason) => self.skip(path, reason),
            }
        }
        out
    }

    pub(super) fn moments(
        &mut self,
        value: &Value,
        duration_ms: u64,
        decisions: &[String],
    ) -> Vec<Moment> {
        let mut out: Vec<Moment> = Vec::new();
        let Some(list) = value.as_array() else {
            self.skip("moments", Skip::BadPart);
            return out;
        };
        let decided: HashSet<String> = decisions.iter().map(|text| key(text)).collect();
        for (index, entry) in list.iter().enumerate() {
            let path = format!("moments[{index}]");
            if out.len() >= MAX_MOMENTS {
                self.skip(path, Skip::OverLimit);
                continue;
            }
            let object = entry.as_object();
            let at_ms = object.and_then(|o| o.get("atMs")).and_then(whole);
            let kind = object
                .and_then(|o| o.get("kind"))
                .and_then(Value::as_str)
                .and_then(MomentKind::parse);
            let text = object.and_then(|o| o.get("text"));
            let shaped = matches!(text, None | Some(Value::String(_)))
                && !(kind == Some(MomentKind::Decision) && text.is_none());
            let (Some(object), Some(at_ms), Some(kind), true) = (object, at_ms, kind, shaped)
            else {
                self.skip(path, Skip::BadEntry);
                continue;
            };
            let text = match text.and_then(Value::as_str).map(|raw| line(raw, 120, true)) {
                Some(Ok(text)) => Some(text),
                Some(Err(reason)) => {
                    self.skip(path, reason);
                    continue;
                }
                None => None,
            };
            if at_ms > duration_ms || out.last().is_some_and(|last| at_ms < last.at_ms) {
                self.skip(path, Skip::BadTiming);
                continue;
            }
            if kind == MomentKind::Decision
                && !text
                    .as_deref()
                    .is_some_and(|text| decided.contains(&key(text)))
            {
                self.skip(path, Skip::BadEntry);
                continue;
            }
            self.unknown(object, &["atMs", "kind", "text"], &path);
            out.push(Moment { at_ms, kind, text });
        }
        out
    }

    pub(super) fn template_name(&mut self, value: &Value) -> Option<String> {
        match value.as_str().map(|raw| line(raw, 64, true)) {
            Some(Ok(name)) => Some(name),
            _ => {
                self.skip("templateName", Skip::BadField);
                None
            }
        }
    }
}
