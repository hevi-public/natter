//! The Swift-generated fixtures, decoded by the Rust mirror (ADR 0015).
//!
//! Each file in `Tests/NatterHostProtocolTests/Fixtures/host-protocol/` is one
//! `HostMessage` (`message-*.json`) or `HostCommand` (`command-*.json`) as the
//! Swift side encodes it. Every one must decode into the mirror and re-encode
//! to the same JSON value. Compared as values, not bytes: the fixtures are
//! pretty-printed with sorted keys, and `HostCodec` sorts nothing.

use std::path::PathBuf;

use natter_host_proto::{HostCommand, HostMessage};
use serde::{Serialize, de::DeserializeOwned};
use serde_json::Value;

fn fixture_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../Tests/NatterHostProtocolTests/Fixtures/host-protocol")
}

fn round_trip<T: DeserializeOwned + Serialize>(name: &str, json: &Value) -> Result<(), String> {
    let decoded: T = serde_json::from_value(json.clone()).map_err(|e| format!("{name}: does not decode: {e}"))?;
    let encoded = serde_json::to_value(&decoded).map_err(|e| format!("{name}: does not encode: {e}"))?;
    if &encoded != json {
        return Err(format!(
            "{name}: re-encodes differently\n  fixture: {json}\n  mirror:  {encoded}"
        ));
    }
    Ok(())
}

#[test]
fn every_swift_fixture_round_trips_through_the_mirror() {
    let mut entries: Vec<_> = std::fs::read_dir(fixture_dir())
        .expect("the fixture directory exists (run from a checkout)")
        .map(|entry| entry.unwrap().path())
        .filter(|path| path.extension().is_some_and(|ext| ext == "json"))
        .collect();
    entries.sort();
    assert!(!entries.is_empty(), "no fixtures found in {:?}", fixture_dir());

    let mut failures = vec![];
    let (mut messages, mut commands) = (0, 0);
    for path in &entries {
        let name = path.file_name().unwrap().to_string_lossy().to_string();
        let json: Value = serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap();
        let result = if name.starts_with("message-") {
            messages += 1;
            round_trip::<HostMessage>(&name, &json)
        } else if name.starts_with("command-") {
            commands += 1;
            round_trip::<HostCommand>(&name, &json)
        } else {
            Err(format!("{name}: neither message- nor command-"))
        };
        if let Err(failure) = result {
            failures.push(failure);
        }
    }
    assert!(failures.is_empty(), "{}", failures.join("\n"));
    assert!(messages > 0 && commands > 0, "{messages} messages, {commands} commands");
}

#[test]
fn a_command_line_decodes_as_the_swift_fixture_does() {
    let fixture: Value =
        serde_json::from_str(&std::fs::read_to_string(fixture_dir().join("command-set-barge-in.json")).unwrap())
            .unwrap();
    let line = HostCommand::SetBargeIn {
        mode: natter_host_proto::BargeInMode::SpeechOnly,
    }
    .line();
    assert!(line.ends_with('\n') && !line.trim_end().contains('\n'));
    assert_eq!(serde_json::from_str::<Value>(&line).unwrap(), fixture);
}
