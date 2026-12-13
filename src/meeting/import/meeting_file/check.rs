//! The check pass and the text rules every `.hushrelaymeeting` string obeys.
//!
//! The check pass is written out because `serde_json` accepts repeated keys,
//! and the format refuses them before any parser builds values.

use std::collections::HashSet;

use serde_json::Value;
use unicode_normalization::UnicodeNormalization;
use unicode_normalization::char::is_combining_mark;

use super::Skip;

const MAX_DEPTH: usize = 8;

#[derive(Debug)]
pub(super) enum Problem {
    TooDeep,
    DuplicateKey,
    NotJson,
}

/// One walk over `text`: strict RFC 8259, at most eight levels deep, no
/// repeated key, and no number a 64-bit float cannot hold.
pub(super) fn check(text: &str) -> Result<(), Problem> {
    let mut scan = Scan {
        bytes: text.as_bytes(),
        at: 0,
    };
    scan.value(0)?;
    scan.space();
    if scan.at == scan.bytes.len() {
        Ok(())
    } else {
        Err(Problem::NotJson)
    }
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

fn is_space(c: char) -> bool {
    matches!(c as u32,
        0x09..=0x0D | 0x20 | 0x85 | 0xA0 | 0x1680 | 0x2000..=0x200A | 0x2028 | 0x2029
        | 0x202F | 0x205F | 0x3000)
}

pub(super) fn is_hidden(c: char, body: bool) -> bool {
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

/// Unicode letters and numbers. The crate has no general-category lookup,
/// so a letter is "alphabetic and not a mark"; the two differ only for a
/// few symbols (circled letters).
pub(super) fn has_letter_or_digit(text: &str) -> bool {
    text.chars()
        .any(|c| (c.is_alphabetic() && !is_combining_mark(c)) || c.is_numeric())
}

pub(super) fn clean_line(raw: &str) -> String {
    let composed: String = raw.nfc().collect();
    composed
        .split(is_space)
        .filter(|piece| !piece.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
}

pub(super) fn clean_body(raw: &str) -> String {
    let composed: String = raw.nfc().collect();
    composed.replace("\r\n", "\n").replace('\r', "\n")
}

/// The key two strings are compared by.
pub(super) fn key(text: &str) -> String {
    text.to_lowercase().replace('\u{3C2}', "\u{3C3}")
}

pub(super) fn length(text: &str) -> usize {
    text.chars().count()
}

/// A short single-line string: cleaned, then checked, in the spec's order.
pub(super) fn line(raw: &str, max: usize, need_letter: bool) -> Result<String, Skip> {
    let text = clean_line(raw);
    if text.chars().any(|c| is_hidden(c, false)) {
        return Err(Skip::HiddenCharacters);
    }
    if text.is_empty() || (need_letter && !has_letter_or_digit(&text)) {
        return Err(Skip::NoLetters);
    }
    if length(&text) > max {
        return Err(Skip::TooLong);
    }
    Ok(text)
}

/// A body string: line breaks normalized, never trimmed or collapsed.
pub(super) fn body(raw: &str, max: usize) -> Result<String, Skip> {
    let text = clean_body(raw);
    if text.chars().any(|c| is_hidden(c, true)) {
        return Err(Skip::HiddenCharacters);
    }
    if !has_letter_or_digit(&text) {
        return Err(Skip::NoLetters);
    }
    if length(&text) > max {
        return Err(Skip::TooLong);
    }
    Ok(text)
}

/// A whole, non-negative number; `1.0` counts.
pub(super) fn whole(value: &Value) -> Option<u64> {
    if let Some(number) = value.as_u64() {
        return Some(number);
    }
    let number = value.as_f64()?;
    (number.fract() == 0.0 && (0.0..=9_007_199_254_740_991.0).contains(&number))
        .then_some(number as u64)
}

/// A whole number of either sign.
pub(super) fn integer(value: &Value) -> Option<i64> {
    if let Some(number) = value.as_i64() {
        return Some(number);
    }
    let number = value.as_f64()?;
    (number.fract() == 0.0 && number.abs() <= 9_007_199_254_740_991.0).then_some(number as i64)
}
