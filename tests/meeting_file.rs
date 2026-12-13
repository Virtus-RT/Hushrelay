//! The `.hushrelaymeeting` reader, held to the shared cases in
//! `tests/fixtures/hushrelay-meeting/` (docs/specs/hushrelay-meeting.md).
//!
//! The reader is a reference implementation of "Reading, step by step". The desktop
//! importer does not exist yet; when it does, this reader moves into `src/meeting/` and
//! this file keeps the harness. The check pass is written out here because
//! `serde_json` accepts repeated keys and comments nothing out, and the format refuses both.

use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};

use serde_json::{Map, Value, json};
use unicode_normalization::UnicodeNormalization;
use unicode_normalization::char::is_combining_mark;

const MAX_BYTES: usize = 16 * 1024 * 1024;
const MAX_DEPTH: usize = 8;
const MAX_MS: u64 = 172_800_000;
const MAX_UTC_MS: u64 = 4_102_444_800_000;
const MAX_OFFSET_SECONDS: i64 = 64_800;
const MAX_SEGMENTS: usize = 10_000;
const MAX_TEXT_TOTAL: usize = 2_000_000;
const MAX_SEGMENT_TEXT: usize = 4_000;
const MAX_SPEAKERS: usize = 64;
const MAX_CHAPTERS: usize = 200;
const MAX_LIST: usize = 50;

type Skips = Vec<(String, &'static str)>;

// ---------------------------------------------------------------------------
// The check pass: one walk over the text, before any parser builds values.

#[derive(Debug)]
enum Problem {
    TooDeep,
    DuplicateKey,
    NotJson,
}

struct Scan<'a> {
    bytes: &'a [u8],
    at: usize,
}

impl Scan<'_> {
    fn peek(&self) -> Option<u8> {
        self.bytes.get(self.at).copied()
    }

    fn space(&mut self) {
        while matches!(self.peek(), Some(b' ' | b'\t' | b'\n' | b'\r')) {
            self.at += 1;
        }
    }

    fn eat(&mut self, byte: u8) -> Result<(), Problem> {
        if self.peek() == Some(byte) {
            self.at += 1;
            Ok(())
        } else {
            Err(Problem::NotJson)
        }
    }

    fn word(&mut self, word: &[u8]) -> Result<(), Problem> {
        if self.bytes[self.at..].starts_with(word) {
            self.at += word.len();
            Ok(())
        } else {
            Err(Problem::NotJson)
        }
    }

    /// `depth` is the number of `{` and `[` already open around this value.
    fn value(&mut self, depth: usize) -> Result<(), Problem> {
        self.space();
        match self.peek().ok_or(Problem::NotJson)? {
            b'{' => {
                if depth + 1 > MAX_DEPTH {
                    return Err(Problem::TooDeep);
                }
                self.at += 1;
                self.space();
                if self.peek() == Some(b'}') {
                    self.at += 1;
                    return Ok(());
                }
                let mut keys = HashSet::new();
                loop {
                    self.space();
                    let key = self.string()?;
                    if !keys.insert(key) {
                        return Err(Problem::DuplicateKey);
                    }
                    self.space();
                    self.eat(b':')?;
                    self.value(depth + 1)?;
                    self.space();
                    match self.peek() {
                        Some(b',') => self.at += 1,
                        Some(b'}') => {
                            self.at += 1;
                            return Ok(());
                        }
                        _ => return Err(Problem::NotJson),
                    }
                }
            }
            b'[' => {
                if depth + 1 > MAX_DEPTH {
                    return Err(Problem::TooDeep);
                }
                self.at += 1;
                self.space();
                if self.peek() == Some(b']') {
                    self.at += 1;
                    return Ok(());
                }
                loop {
                    self.value(depth + 1)?;
                    self.space();
                    match self.peek() {
                        Some(b',') => self.at += 1,
                        Some(b']') => {
                            self.at += 1;
                            return Ok(());
                        }
                        _ => return Err(Problem::NotJson),
                    }
                }
            }
            b'"' => self.string().map(|_| ()),
            b't' => self.word(b"true"),
            b'f' => self.word(b"false"),
            b'n' => self.word(b"null"),
            b'-' | b'0'..=b'9' => self.number(),
            _ => Err(Problem::NotJson),
        }
    }

    fn digits(&mut self) -> Result<(), Problem> {
        let from = self.at;
        while matches!(self.peek(), Some(b'0'..=b'9')) {
            self.at += 1;
        }
        if self.at == from {
            return Err(Problem::NotJson);
        }
        Ok(())
    }

    fn number(&mut self) -> Result<(), Problem> {
        let from = self.at;
        if self.peek() == Some(b'-') {
            self.at += 1;
        }
        match self.peek() {
            Some(b'0') => self.at += 1,
            Some(b'1'..=b'9') => self.digits()?,
            _ => return Err(Problem::NotJson),
        }
        if self.peek() == Some(b'.') {
            self.at += 1;
            self.digits()?;
        }
        if matches!(self.peek(), Some(b'e' | b'E')) {
            self.at += 1;
            if matches!(self.peek(), Some(b'+' | b'-')) {
                self.at += 1;
            }
            self.digits()?;
        }
        // A number a 64-bit float cannot hold is refused wherever it is.
        let text = std::str::from_utf8(&self.bytes[from..self.at]).map_err(|_| Problem::NotJson)?;
        match text.parse::<f64>() {
            Ok(number) if number.is_finite() => Ok(()),
            _ => Err(Problem::NotJson),
        }
    }

    fn hex4(&mut self) -> Result<u32, Problem> {
        let digits = self
            .bytes
            .get(self.at..self.at + 4)
            .ok_or(Problem::NotJson)?;
        let text = std::str::from_utf8(digits).map_err(|_| Problem::NotJson)?;
        if !text.bytes().all(|byte| byte.is_ascii_hexdigit()) {
            return Err(Problem::NotJson);
        }
        self.at += 4;
        u32::from_str_radix(text, 16).map_err(|_| Problem::NotJson)
    }

    /// A string, decoded: keys are compared after their escapes are resolved.
    fn string(&mut self) -> Result<String, Problem> {
        self.eat(b'"')?;
        let mut out = Vec::new();
        loop {
            let byte = self.peek().ok_or(Problem::NotJson)?;
            self.at += 1;
            match byte {
                b'"' => return String::from_utf8(out).map_err(|_| Problem::NotJson),
                0x00..=0x1F => return Err(Problem::NotJson),
                b'\\' => {
                    let escape = self.peek().ok_or(Problem::NotJson)?;
                    self.at += 1;
                    let decoded = match escape {
                        b'"' => '"',
                        b'\\' => '\\',
                        b'/' => '/',
                        b'b' => '\u{8}',
                        b'f' => '\u{c}',
                        b'n' => '\n',
                        b'r' => '\r',
                        b't' => '\t',
                        b'u' => {
                            let first = self.hex4()?;
                            let code = match first {
                                0xD800..=0xDBFF => {
                                    self.eat(b'\\')?;
                                    self.eat(b'u')?;
                                    let second = self.hex4()?;
                                    if !(0xDC00..=0xDFFF).contains(&second) {
                                        return Err(Problem::NotJson);
                                    }
                                    0x10000 + ((first - 0xD800) << 10) + (second - 0xDC00)
                                }
                                0xDC00..=0xDFFF => return Err(Problem::NotJson),
                                other => other,
                            };
                            char::from_u32(code).ok_or(Problem::NotJson)?
                        }
                        _ => return Err(Problem::NotJson),
                    };
                    let mut buffer = [0; 4];
                    out.extend_from_slice(decoded.encode_utf8(&mut buffer).as_bytes());
                }
                other => out.push(other),
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Cleaning text.

fn is_space(c: char) -> bool {
    matches!(c as u32,
        0x09..=0x0D | 0x20 | 0x85 | 0xA0 | 0x1680 | 0x2000..=0x200A | 0x2028 | 0x2029
        | 0x202F | 0x205F | 0x3000)
}

fn is_hidden(c: char, body: bool) -> bool {
    match c as u32 {
        0x09 | 0x0A if body => false,
        0x00..=0x1F | 0x7F..=0x9F => true,
        0xAD
        | 0x61C
        | 0x180E
        | 0x200B
        | 0x200E
        | 0x200F
        | 0x202A..=0x202E
        | 0x2060..=0x2064
        | 0x2066..=0x2069
        | 0xFEFF
        | 0xFFF9..=0xFFFB => true,
        _ => false,
    }
}

/// Unicode letters and numbers. Rust has no general-category lookup in this
/// crate's dependencies, so a letter is "alphabetic and not a mark"; the two
/// differ only for a few symbols (circled letters).
fn has_letter_or_digit(text: &str) -> bool {
    text.chars()
        .any(|c| (c.is_alphabetic() && !is_combining_mark(c)) || c.is_numeric())
}

fn clean_line(raw: &str) -> String {
    let composed: String = raw.nfc().collect();
    composed
        .split(is_space)
        .filter(|piece| !piece.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
}

fn clean_body(raw: &str) -> String {
    let composed: String = raw.nfc().collect();
    composed.replace("\r\n", "\n").replace('\r', "\n")
}

/// The key two strings are compared by.
fn key(text: &str) -> String {
    text.to_lowercase().replace('\u{3C2}', "\u{3C3}")
}

fn length(text: &str) -> usize {
    text.chars().count()
}

/// A short single-line string: cleaned, then checked, in the spec's order.
fn line(raw: &str, max: usize, need_letter: bool) -> Result<String, &'static str> {
    let text = clean_line(raw);
    if text.chars().any(|c| is_hidden(c, false)) {
        return Err("hiddenCharacters");
    }
    if text.is_empty() || (need_letter && !has_letter_or_digit(&text)) {
        return Err("noLetters");
    }
    if length(&text) > max {
        return Err("tooLong");
    }
    Ok(text)
}

fn body(raw: &str, max: usize) -> Result<String, &'static str> {
    let text = clean_body(raw);
    if text.chars().any(|c| is_hidden(c, true)) {
        return Err("hiddenCharacters");
    }
    if !has_letter_or_digit(&text) {
        return Err("noLetters");
    }
    if length(&text) > max {
        return Err("tooLong");
    }
    Ok(text)
}

fn whole(value: &Value) -> Option<u64> {
    if let Some(number) = value.as_u64() {
        return Some(number);
    }
    let number = value.as_f64()?;
    (number.fract() == 0.0 && (0.0..=9_007_199_254_740_991.0).contains(&number))
        .then_some(number as u64)
}

fn integer(value: &Value) -> Option<i64> {
    if let Some(number) = value.as_i64() {
        return Some(number);
    }
    let number = value.as_f64()?;
    (number.fract() == 0.0 && number.abs() <= 9_007_199_254_740_991.0).then_some(number as i64)
}

// ---------------------------------------------------------------------------
// Reading.

struct Reader {
    skipped: Skips,
}

impl Reader {
    fn skip(&mut self, path: impl Into<String>, reason: &'static str) {
        self.skipped.push((path.into(), reason));
    }

    /// Keys of `object` that this version does not know.
    fn unknown(&mut self, object: &Map<String, Value>, known: &[&str], prefix: &str) {
        for name in object.keys() {
            if !known.contains(&name.as_str()) {
                let path = if prefix.is_empty() {
                    name.clone()
                } else {
                    format!("{prefix}.{name}")
                };
                self.skip(path, "unknownField");
            }
        }
    }

    fn short_string(
        &mut self,
        object: &Map<String, Value>,
        name: &str,
        path: &str,
        max: usize,
    ) -> Option<String> {
        let value = object.get(name)?;
        let path = format!("{path}{name}");
        match value.as_str().map(|raw| line(raw, max, false)) {
            Some(Ok(text)) => Some(text),
            _ => {
                self.skip(path, "badField");
                None
            }
        }
    }

    fn made_by(&mut self, value: &Value) -> Value {
        let Some(object) = value.as_object() else {
            self.skip("madeBy", "badField");
            return json!({});
        };
        let mut out = Map::new();
        for (name, max) in [("app", 64), ("version", 32)] {
            if let Some(text) = self.short_string(object, name, "madeBy.", max) {
                out.insert(name.into(), text.into());
            }
        }
        self.unknown(object, &["app", "version"], "madeBy");
        Value::Object(out)
    }

    fn device(&mut self, value: &Value) -> Value {
        let Some(object) = value.as_object() else {
            self.skip("device", "badField");
            return json!({});
        };
        let mut out = Map::new();
        match object.get("kind").map(|kind| kind.as_str()) {
            Some(Some(kind @ ("mac" | "windows" | "linux" | "iphone" | "ipad" | "android"))) => {
                out.insert("kind".into(), kind.into());
            }
            Some(_) => self.skip("device.kind", "badField"),
            None => {}
        }
        for name in ["model", "os"] {
            if let Some(text) = self.short_string(object, name, "device.", 64) {
                out.insert(name.into(), text.into());
            }
        }
        self.unknown(object, &["kind", "model", "os"], "device");
        Value::Object(out)
    }

    fn summarizer(&mut self, value: Option<&Value>, has_summary: bool) -> Value {
        let missing = if has_summary { "unknown" } else { "none" };
        let Some(value) = value else {
            return json!({"engine": missing});
        };
        let Some(object) = value.as_object() else {
            self.skip("summarizer", "badField");
            return json!({"engine": "unknown"});
        };
        let mut out = Map::new();
        match object.get("engine").map(|engine| engine.as_str()) {
            Some(Some(engine @ ("appleFoundationModels" | "geminiNano" | "opencode" | "none"))) => {
                out.insert("engine".into(), engine.into());
            }
            Some(_) => {
                self.skip("summarizer.engine", "badField");
                out.insert("engine".into(), "unknown".into());
            }
            None => {
                self.skip("summarizer.engine", "badField");
                out.insert("engine".into(), "unknown".into());
            }
        }
        if let Some(text) = self.short_string(object, "model", "summarizer.", 128) {
            out.insert("model".into(), text.into());
        }
        self.unknown(object, &["engine", "model"], "summarizer");
        Value::Object(out)
    }

    fn cleanup(&mut self, value: Option<&Value>) -> Value {
        let Some(value) = value else {
            return json!({"method": "unknown"});
        };
        let method = value
            .as_object()
            .and_then(|object| object.get("method"))
            .and_then(Value::as_str);
        if let Some(object) = value.as_object() {
            self.unknown(object, &["method"], "cleanup");
        }
        match method {
            Some(method @ ("rules" | "none")) => json!({"method": method}),
            _ => {
                self.skip("cleanup", "badField");
                json!({"method": "unknown"})
            }
        }
    }

    fn speakers(&mut self, value: &Value) -> (Vec<Value>, HashSet<String>) {
        let mut out = Vec::new();
        let mut ids = HashSet::new();
        let Some(list) = value.as_array() else {
            self.skip("speakers", "badPart");
            return (out, ids);
        };
        for (index, entry) in list.iter().enumerate() {
            let path = format!("speakers[{index}]");
            if out.len() >= MAX_SPEAKERS {
                self.skip(path, "overLimit");
                continue;
            }
            let object = entry.as_object();
            let id = object.and_then(|o| o.get("id")).and_then(Value::as_str);
            let name = object.and_then(|o| o.get("name")).and_then(Value::as_str);
            let (Some(object), Some(id), Some(name)) = (object, id, name) else {
                self.skip(path, "badEntry");
                continue;
            };
            if !is_speaker_id(id) {
                self.skip(path, "badEntry");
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
                self.skip(path, "duplicate");
                continue;
            }
            self.unknown(object, &["id", "name"], &path);
            out.push(json!({"id": id, "name": name}));
        }
        (out, ids)
    }

    fn segments(&mut self, value: &Value, speakers: &HashSet<String>) -> Vec<Value> {
        let mut out: Vec<Value> = Vec::new();
        let Some(list) = value.as_array() else {
            self.skip("segments", "badPart");
            return out;
        };
        let mut keys = HashSet::new();
        let mut total = 0;
        for (index, entry) in list.iter().enumerate() {
            let path = format!("segments[{index}]");
            if out.len() >= MAX_SEGMENTS {
                self.skip(path, "overLimit");
                continue;
            }
            let Some(object) = entry.as_object() else {
                self.skip(path, "badEntry");
                continue;
            };
            let start = object.get("startMs").and_then(whole);
            let end = object.get("endMs").and_then(whole);
            let source = object.get("source").and_then(Value::as_str);
            let text = object.get("text").and_then(Value::as_str);
            let (Some(start), Some(end), Some(source), Some(text)) = (start, end, source, text)
            else {
                self.skip(path, "badEntry");
                continue;
            };
            if !matches!(source, "system" | "microphone" | "room") {
                self.skip(path, "badEntry");
                continue;
            }
            let text = clean_body(text);
            let cleaned = object
                .get("cleaned")
                .and_then(Value::as_str)
                .map(clean_body);
            let hidden = |value: &str| value.chars().any(|c| is_hidden(c, true));
            if hidden(&text) || cleaned.as_deref().is_some_and(hidden) {
                self.skip(path, "hiddenCharacters");
                continue;
            }
            if !has_letter_or_digit(&text) {
                self.skip(path, "noLetters");
                continue;
            }
            if length(&text) > MAX_SEGMENT_TEXT
                || cleaned
                    .as_deref()
                    .is_some_and(|c| length(c) > MAX_SEGMENT_TEXT)
            {
                self.skip(path, "tooLong");
                continue;
            }
            if end < start || end > MAX_MS {
                self.skip(path, "badTiming");
                continue;
            }
            if !keys.insert((source.to_owned(), start, end)) {
                self.skip(path, "duplicate");
                continue;
            }
            let kept = cleaned.clone().unwrap_or_else(|| text.clone());
            if total + length(&text) + length(&kept) > MAX_TEXT_TOTAL {
                self.skip(path, "overLimit");
                continue;
            }
            total += length(&text) + length(&kept);
            if cleaned.is_none() {
                self.skip(format!("{path}.cleaned"), "badField");
            }
            let mut segment = json!({
                "startMs": start, "endMs": end, "source": source, "text": text, "cleaned": kept,
            });
            match object.get("speaker").map(Value::as_str) {
                Some(Some(id)) if speakers.contains(id) => {
                    segment["speaker"] = id.into();
                }
                Some(_) => self.skip(format!("{path}.speaker"), "badField"),
                None => {}
            }
            self.unknown(
                object,
                &["startMs", "endMs", "source", "text", "cleaned", "speaker"],
                &path,
            );
            out.push(segment);
        }
        out
    }

    fn decisions(&mut self, value: &Value) -> Vec<Value> {
        let mut out: Vec<Value> = Vec::new();
        let mut keys = HashSet::new();
        let Some(list) = value.as_array() else {
            self.skip("summary.decisions", "badPart");
            return out;
        };
        for (index, entry) in list.iter().enumerate() {
            let path = format!("summary.decisions[{index}]");
            if out.len() >= MAX_LIST {
                self.skip(path, "overLimit");
                continue;
            }
            let Some(raw) = entry.as_str() else {
                self.skip(path, "badEntry");
                continue;
            };
            match body(raw, 500) {
                Ok(text) if keys.insert(key(&text)) => out.push(text.into()),
                Ok(_) => self.skip(path, "duplicate"),
                Err(reason) => self.skip(path, reason),
            }
        }
        out
    }

    fn next_steps(&mut self, value: &Value) -> Vec<Value> {
        let mut out: Vec<Value> = Vec::new();
        let mut keys = HashSet::new();
        let Some(list) = value.as_array() else {
            self.skip("summary.nextSteps", "badPart");
            return out;
        };
        for (index, entry) in list.iter().enumerate() {
            let path = format!("summary.nextSteps[{index}]");
            if out.len() >= MAX_LIST {
                self.skip(path, "overLimit");
                continue;
            }
            let object = entry.as_object();
            let text = object.and_then(|o| o.get("text")).and_then(Value::as_str);
            let (Some(object), Some(text)) = (object, text) else {
                self.skip(path, "badEntry");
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
                self.skip(path, "duplicate");
                continue;
            }
            let mut step = json!({"text": text});
            if let Some(owner) = object.get("owner") {
                match owner.as_str().map(|raw| line(raw, 64, true)) {
                    Some(Ok(owner)) => step["owner"] = owner.into(),
                    _ => self.skip(format!("{path}.owner"), "badField"),
                }
            }
            self.unknown(object, &["text", "owner"], &path);
            out.push(step);
        }
        out
    }

    fn summary(&mut self, value: &Value) -> Value {
        let Some(object) = value.as_object() else {
            self.skip("summary", "badPart");
            return Value::Null;
        };
        let text = match object
            .get("text")
            .and_then(Value::as_str)
            .map(|raw| body(raw, 4_000))
        {
            Some(Ok(text)) => text,
            _ => {
                self.skip("summary.text", "badField");
                String::new()
            }
        };
        let mut out = json!({"text": text, "decisions": [], "nextSteps": []});
        if let Some(value) = object.get("decisions") {
            out["decisions"] = self.decisions(value).into();
        }
        if let Some(value) = object.get("nextSteps") {
            out["nextSteps"] = self.next_steps(value).into();
        }
        if let Some(value) = object.get("generatedAtMs") {
            match whole(value).filter(|ms| *ms <= MAX_UTC_MS) {
                Some(ms) => out["generatedAtMs"] = ms.into(),
                None => self.skip("summary.generatedAtMs", "badField"),
            }
        }
        if let Some(value) = object.get("excerpted") {
            match value.as_bool() {
                Some(flag) => out["excerpted"] = flag.into(),
                None => self.skip("summary.excerpted", "badField"),
            }
        }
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
        out
    }

    fn chapters(&mut self, value: &Value) -> Vec<Value> {
        let mut out: Vec<Value> = Vec::new();
        let Some(list) = value.as_array() else {
            self.skip("chapters", "badPart");
            return out;
        };
        let mut last_start = None;
        for (index, entry) in list.iter().enumerate() {
            let path = format!("chapters[{index}]");
            if out.len() >= MAX_CHAPTERS {
                self.skip(path, "overLimit");
                continue;
            }
            let object = entry.as_object();
            let title = object.and_then(|o| o.get("title")).and_then(Value::as_str);
            let start = object.and_then(|o| o.get("startMs")).and_then(whole);
            let (Some(object), Some(title), Some(start)) = (object, title, start) else {
                self.skip(path, "badEntry");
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
                self.skip(path, "badTiming");
                continue;
            }
            last_start = Some(start);
            let mut summary = String::new();
            if let Some(raw) = object.get("summary") {
                match raw.as_str() {
                    Some(raw) if clean_line(raw).is_empty() => {}
                    Some(raw) => match line(raw, 500, false) {
                        Ok(text) => summary = text,
                        Err(_) => self.skip(format!("{path}.summary"), "badField"),
                    },
                    None => self.skip(format!("{path}.summary"), "badField"),
                }
            }
            self.unknown(object, &["title", "summary", "startMs"], &path);
            out.push(json!({"title": title, "summary": summary, "startMs": start}));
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

fn is_meeting_id(id: &str) -> bool {
    let mut chars = id.chars();
    id.len() <= 64
        && chars.next().is_some_and(|c| c.is_ascii_alphanumeric())
        && chars.all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-'))
}

fn refused(reason: &str) -> Value {
    json!({"result": "refused", "reason": reason})
}

/// Reads a file's bytes: a refusal, or what could be read.
fn read_meeting(bytes: &[u8]) -> Value {
    if bytes.len() > MAX_BYTES {
        return refused("tooLarge");
    }
    let bytes = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(bytes);
    let Ok(text) = std::str::from_utf8(bytes) else {
        return refused("notUTF8");
    };
    if text
        .bytes()
        .all(|byte| matches!(byte, b' ' | b'\t' | b'\n' | b'\r'))
    {
        return refused("empty");
    }
    let mut scan = Scan {
        bytes: text.as_bytes(),
        at: 0,
    };
    let checked = scan.value(0).and_then(|()| {
        scan.space();
        if scan.at == scan.bytes.len() {
            Ok(())
        } else {
            Err(Problem::NotJson)
        }
    });
    match checked {
        Err(Problem::TooDeep) => return refused("tooDeep"),
        Err(Problem::DuplicateKey) => return refused("duplicateKey"),
        Err(Problem::NotJson) => return refused("notJSON"),
        Ok(()) => {}
    }
    let Ok(parsed) = serde_json::from_str::<Value>(text) else {
        return refused("notJSON");
    };
    let Value::Object(top) = parsed else {
        return refused("notAnObject");
    };
    if top.get("format").and_then(Value::as_str) != Some("hushrelay.meeting") {
        return refused("notHushrelayMeeting");
    }
    let Some(version) = top
        .get("version")
        .and_then(whole)
        .filter(|version| *version >= 1)
    else {
        return refused("badVersion");
    };

    // The three things a library cannot place a meeting without.
    let id = top
        .get("id")
        .and_then(Value::as_str)
        .filter(|id| is_meeting_id(id));
    let start = top
        .get("start")
        .and_then(Value::as_object)
        .and_then(|start| {
            let utc = start
                .get("utcMs")
                .and_then(whole)
                .filter(|ms| *ms <= MAX_UTC_MS)?;
            let offset = start
                .get("offsetSeconds")
                .and_then(integer)
                .filter(|offset| offset.abs() <= MAX_OFFSET_SECONDS)?;
            Some((start, utc, offset))
        });
    let duration = top
        .get("durationMs")
        .and_then(whole)
        .filter(|ms| *ms <= MAX_MS);
    let (Some(id), Some((start, utc, offset)), Some(duration)) = (id, start, duration) else {
        return refused("badMeeting");
    };

    let mut reader = Reader {
        skipped: Vec::new(),
    };
    let mut start_out = json!({"utcMs": utc, "offsetSeconds": offset});
    if let Some(name) = start.get("timeZone") {
        match name.as_str() {
            Some(name)
                if (1..=64).contains(&name.len())
                    && name
                        .chars()
                        .all(|c| c.is_ascii_alphanumeric() || "_+-/".contains(c)) =>
            {
                start_out["timeZone"] = name.into();
            }
            _ => reader.skip("start.timeZone", "badField"),
        }
    }
    reader.unknown(start, &["utcMs", "offsetSeconds", "timeZone"], "start");

    let mut out = json!({
        "result": "read",
        "version": version,
        "newerVersion": version > 1,
        "madeBy": top.get("madeBy").map_or_else(|| json!({}), |value| reader.made_by(value)),
        "id": id,
        "start": start_out,
        "durationMs": duration,
        "device": top.get("device").map_or_else(|| json!({}), |value| reader.device(value)),
    });
    if let Some(value) = top.get("title") {
        match value.as_str().map(|raw| line(raw, 200, true)) {
            Some(Ok(title)) => out["title"] = title.into(),
            _ => reader.skip("title", "badField"),
        }
    }
    if let Some(app) = reader.short_string(&top, "callApp", "", 64) {
        out["callApp"] = app.into();
    }
    out["cleanup"] = reader.cleanup(top.get("cleanup"));
    let (speakers, speaker_ids) = top.get("speakers").map_or_else(
        || (Vec::new(), HashSet::new()),
        |value| reader.speakers(value),
    );
    out["speakers"] = speakers.into();
    out["segments"] = top
        .get("segments")
        .map_or_else(Vec::new, |value| reader.segments(value, &speaker_ids))
        .into();
    out["summary"] = top
        .get("summary")
        .map_or(Value::Null, |value| reader.summary(value));
    out["summarizer"] = reader.summarizer(top.get("summarizer"), !out["summary"].is_null());
    out["chapters"] = top
        .get("chapters")
        .map_or_else(Vec::new, |value| reader.chapters(value))
        .into();
    out["chaptersRefined"] = false.into();
    if let Some(value) = top.get("chaptersRefined") {
        match value.as_bool() {
            Some(flag) => out["chaptersRefined"] = flag.into(),
            None => reader.skip("chaptersRefined", "badField"),
        }
    }
    reader.unknown(
        &top,
        &[
            "format",
            "version",
            "madeBy",
            "id",
            "title",
            "start",
            "durationMs",
            "device",
            "callApp",
            "cleanup",
            "speakers",
            "segments",
            "summary",
            "summarizer",
            "chapters",
            "chaptersRefined",
        ],
        "",
    );
    out["skipped"] = reader
        .skipped
        .iter()
        .map(|(path, reason)| json!({"path": path, "reason": reason}))
        .collect::<Vec<_>>()
        .into();
    out
}

// ---------------------------------------------------------------------------
// The shared cases.

fn fixtures() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/hushrelay-meeting")
}

fn case_bytes(case: &Value) -> Vec<u8> {
    if let Some(file) = case.get("file").and_then(Value::as_str) {
        return fs::read(fixtures().join(file)).unwrap();
    }
    let generate = &case["generate"];
    if let Some(size) = generate.get("padWithSpacesTo").and_then(Value::as_u64) {
        let base = generate["base"].as_str().unwrap();
        let mut bytes = fs::read(fixtures().join(base)).unwrap();
        bytes.resize(size as usize, b' ');
        return bytes;
    }
    let count = generate["segmentCount"].as_u64().unwrap();
    let word = generate
        .get("textLength")
        .and_then(Value::as_u64)
        .map_or_else(|| "word".to_owned(), |length| "a".repeat(length as usize));
    let segments: Vec<Value> = (0..count)
        .map(|i| {
            json!({"startMs": i * 10, "endMs": i * 10 + 9, "source": "room", "text": word, "cleaned": word})
        })
        .collect();
    serde_json::to_vec(&json!({
        "format": "hushrelay.meeting",
        "version": 1,
        "id": "generated-segments",
        "start": {"utcMs": 1_790_000_000_000_u64, "offsetSeconds": 0},
        "durationMs": count * 10,
        "segments": segments,
    }))
    .unwrap()
}

fn pairs(value: &Value) -> Vec<String> {
    let mut pairs: Vec<String> = value
        .as_array()
        .unwrap()
        .iter()
        .map(|skip| {
            format!(
                "{} | {}",
                skip["path"].as_str().unwrap(),
                skip["reason"].as_str().unwrap()
            )
        })
        .collect();
    pairs.sort();
    pairs
}

fn counts(value: &Value) -> Value {
    let mut counts = Map::new();
    for skip in value.as_array().unwrap() {
        let entry = counts
            .entry(skip["reason"].as_str().unwrap())
            .or_insert(json!(0));
        *entry = json!(entry.as_u64().unwrap() + 1);
    }
    Value::Object(counts)
}

#[test]
fn meeting_file_the_shared_read_cases_agree() {
    let cases: Value =
        serde_json::from_str(&fs::read_to_string(fixtures().join("read.json")).unwrap()).unwrap();
    let cases = cases["cases"].as_array().unwrap();
    assert!(cases.len() >= 6, "the suite names at least six cases");
    let mut failures = Vec::new();
    for case in cases {
        let name = case["name"].as_str().unwrap();
        let got = read_meeting(&case_bytes(case));
        let expect = case["expect"].as_object().unwrap();
        for (field, want) in expect {
            let ok = match field.as_str() {
                "skipped" => got
                    .get("skipped")
                    .is_some_and(|skipped| pairs(skipped) == pairs(want)),
                "skippedCounts" => got
                    .get("skipped")
                    .is_some_and(|skipped| counts(skipped) == *want),
                "segmentCount" => {
                    got["segments"].as_array().map(Vec::len) == want.as_u64().map(|n| n as usize)
                }
                _ => got.get(field) == Some(want),
            };
            if !ok {
                failures.push(format!(
                    "{name}\n  {field}: expected {want}\n  got      {}",
                    got.get(field)
                        .map_or_else(|| "nothing".to_owned(), ToString::to_string)
                ));
            }
        }
    }
    assert!(
        failures.is_empty(),
        "{} case(s) disagree:\n{}",
        failures.len(),
        failures.join("\n")
    );
}

// 10,000 segments of 4,000-character raw and cleaned text would be 80 million characters;
// the total-text limit is what keeps the file inside 16 MiB. Worst case: every text
// character is 4 bytes, plus 200 bytes of structure per segment, plus the summary,
// chapters and lists at their own limits.
const _: () = {
    assert!(MAX_SEGMENTS * MAX_SEGMENT_TEXT * 2 > MAX_TEXT_TOTAL);
    let summary = (4_000 + MAX_LIST * 500 + MAX_LIST * (500 + 64) + MAX_CHAPTERS * (120 + 500)) * 4;
    assert!(MAX_TEXT_TOTAL * 4 + MAX_SEGMENTS * 200 + summary + 100_000 < MAX_BYTES);
};
