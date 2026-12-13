//! The `.hushrelaymeeting` reader in `src/meeting/import/meeting_file.rs`, held to
//! the shared cases in `tests/fixtures/hushrelay-meeting/`
//! (docs/specs/hushrelay-meeting.md). The binary crate has no library target, so
//! this test compiles the reader's own source file.

use std::fs;
use std::path::{Path, PathBuf};

use serde_json::{Map, Value, json};

#[allow(dead_code)]
#[path = "../src/meeting/import/meeting_file.rs"]
mod meeting_file;

/// The result shape `read.json` describes: a refusal and its reason, or what was read.
fn read_meeting(bytes: &[u8]) -> Value {
    match meeting_file::read(bytes) {
        Err(refusal) => json!({"result": "refused", "reason": refusal.name()}),
        Ok(file) => {
            let mut value = serde_json::to_value(&file).unwrap();
            value["result"] = "read".into();
            value
        }
    }
}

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
