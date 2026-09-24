//! The Rust side of `NatterHostProtocol` (ADR 0015): what `NatterHost` writes
//! to its stdout and reads from its stdin, one JSON value per line.
//!
//! The Swift types are the source of truth. This is a mirror of them, and the
//! contract between the two is the fixture directory
//! `Tests/NatterHostProtocolTests/Fixtures/host-protocol/`: Swift generates one
//! file per case, and `tests/fixtures.rs` decodes and re-encodes every one.
//! A shape change on the Swift side fails here until the mirror follows.
//!
//! The JSON is Swift's synthesized `Codable`, which is not serde's default
//! shape, so every enum below spells it out:
//! - a case with a payload nests it under the case name, and an unlabelled
//!   payload is keyed `_0`: `{"view":{"_0":{…}}}`;
//! - a case with no payload is an empty object, `{"idle":{}}`, which is why
//!   those variants are written `Idle {}` rather than as unit variants;
//! - raw-value enums are bare strings whose spelling is Swift's raw value
//!   (`"ptt"`, `"harness_died"`), renamed variant by variant where needed;
//! - dates are seconds since 1970 as a float; a nil optional is absent.
//!
//! UUIDs stay `String`s: Foundation writes them uppercase and a UUID type would
//! lowercase them on the way back out.

use serde::{Deserialize, Serialize};

/// `HostProtocolVersion.current` on the Swift side.
pub const PROTOCOL_VERSION: i64 = 2;

// MARK: host → frontend

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum HostMessage {
    Hello {
        #[serde(rename = "_0")]
        hello: HostHello,
    },
    View {
        #[serde(rename = "_0")]
        frame: ViewFrame,
    },
    Sidebar {
        #[serde(rename = "_0")]
        sidebar: Sidebar,
    },
    Exited {
        #[serde(rename = "_0")]
        exit: HostExit,
    },
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct HostHello {
    #[serde(rename = "protocolVersion")]
    pub protocol_version: i64,
    #[serde(rename = "hostPID")]
    pub host_pid: i32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ViewFrame {
    pub engine_gen: u64,
    pub seq: u64,
    pub emitted_at: f64,
    pub status: ChatStatus,
    pub partial_text: String,
    pub mic_open: bool,
    pub mic_mode: MicMode,
    pub barge_in: BargeInMode,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub active_model: Option<String>,
    #[serde(rename = "claudeSessionID", skip_serializing_if = "Option::is_none")]
    pub claude_session_id: Option<String>,
    pub approvals: Vec<ApprovalCard>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub transcript: Option<TranscriptPatch>,
    /// Which conversation this view is of; a sidebar already showing another
    /// selection means the swap to it is still in flight.
    #[serde(rename = "conversationID", default, skip_serializing_if = "Option::is_none")]
    pub conversation_id: Option<String>,
}

/// The conversation list, most recently updated first, and the selection.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Sidebar {
    pub conversations: Vec<ConversationSummary>,
    #[serde(rename = "selectedID", default, skip_serializing_if = "Option::is_none")]
    pub selected_id: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ConversationSummary {
    pub id: String,
    pub title: String,
    #[serde(rename = "updatedAt")]
    pub updated_at: f64,
    /// A title is being generated ("Naming…").
    pub titling: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ChatStatus {
    Idle {},
    Starting {},
    Installing {
        #[serde(rename = "_0")]
        progress: InstallProgress,
    },
    Listening {},
    Thinking {},
    Speaking {},
    Failed {
        #[serde(rename = "_0")]
        failure: EngineFailure,
    },
}

impl ChatStatus {
    /// `ChatStatus.isRunning`: is there a session to stop?
    pub fn is_running(&self) -> bool {
        match self {
            Self::Starting {}
            | Self::Installing { .. }
            | Self::Listening {}
            | Self::Thinking {}
            | Self::Speaking {} => true,
            Self::Idle {} | Self::Failed { .. } => false,
        }
    }

    /// `ChatStatus.canInterrupt`: is there something in flight to cancel?
    pub fn can_interrupt(&self) -> bool {
        matches!(self, Self::Thinking {} | Self::Speaking {})
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct InstallProgress {
    pub stage: InstallStage,
    pub message: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum InstallStage {
    Starting,
    Step,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct EngineFailure {
    pub kind: FailureKind,
    pub message: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FailureKind {
    Audio,
    Stt,
    HarnessDied,
    Tts,
    Venv,
    WorkspaceUnreadable,
    Other,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum MicMode {
    #[serde(rename = "open")]
    Open,
    #[serde(rename = "ptt")]
    PushToTalk,
    #[serde(rename = "toggle")]
    Toggle,
}

impl MicMode {
    /// `MicMode.isGated`: the user opens the mic, endpointing does not.
    pub fn is_gated(self) -> bool {
        self != Self::Open
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum BargeInMode {
    #[serde(rename = "full")]
    Full,
    #[serde(rename = "speech")]
    SpeechOnly,
    #[serde(rename = "off")]
    Off,
}

impl BargeInMode {
    /// `BargeInMode.displayName`.
    pub fn display_name(self) -> &'static str {
        match self {
            Self::Full => "On",
            Self::SpeechOnly => "Speech only",
            Self::Off => "Off",
        }
    }

    /// The order the app's ⌘B cycles through (`BargeInMode.allCases`).
    pub fn next(self) -> Self {
        match self {
            Self::Full => Self::SpeechOnly,
            Self::SpeechOnly => Self::Off,
            Self::Off => Self::Full,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ChatTurn {
    pub id: String,
    pub role: Role,
    pub text: String,
    pub is_complete: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Role {
    User,
    Assistant,
    Notice,
}

/// A parked ask as the card shows it. The wording is the host's; a frontend
/// displays it and never phrases an approval itself.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ApprovalCard {
    #[serde(rename = "requestID")]
    pub request_id: String,
    pub title: String,
    pub summary: String,
}

/// Replace rows `from..` with `rows`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct TranscriptPatch {
    pub from: usize,
    pub rows: Vec<ChatTurn>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct HostExit {
    pub reason: ExitReason,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ExitReason {
    Shutdown,
    InputClosed,
    OutputClosed,
}

// MARK: frontend → host

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum HostCommand {
    Start {},
    Stop {},
    SendText {
        text: String,
    },
    SendNow {},
    MicPress {},
    MicRelease {},
    MicToggle {},
    Interrupt {},
    SetBargeIn {
        mode: BargeInMode,
    },
    /// Must echo the `request_id` of the card that was on screen.
    Decide {
        #[serde(rename = "requestID")]
        request_id: String,
        decision: PermissionDecision,
    },
    Resync {},
    NewConversation {},
    Select {
        id: String,
    },
    Shutdown {},
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum PermissionDecision {
    AllowOnce,
    AllowAlways,
    Deny,
}

impl HostCommand {
    /// One line for the host's stdin, newline included.
    pub fn line(&self) -> String {
        let mut line = serde_json::to_string(self).expect("a HostCommand always encodes");
        line.push('\n');
        line
    }
}

// MARK: the frontend's copy of the view

/// What a frontend keeps: the newest frame's fields and the transcript built
/// from its patches. Frames are ordered by `(engine_gen, seq)`, never `seq`
/// alone, because `seq` restarts for every engine.
#[derive(Debug, Default)]
pub struct ViewMirror {
    last: Option<(u64, u64)>,
    frame: Option<ViewFrame>,
    rows: Vec<ChatTurn>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Applied {
    /// The frame is now the view. `from` is where the transcript changed,
    /// if it did.
    Accepted { transcript_from: Option<usize> },
    /// Older than what is shown; ignored.
    Stale,
    /// The transcript patch starts past the rows held: nothing was applied,
    /// and the host must be asked for a `resync`.
    NeedsResync,
}

impl ViewMirror {
    pub fn apply(&mut self, frame: ViewFrame) -> Applied {
        let key = (frame.engine_gen, frame.seq);
        if let Some(last) = self.last {
            // Equal is accepted: the host re-sends the last frame on `resync`.
            if key < last {
                return Applied::Stale;
            }
        }
        let mut transcript_from = None;
        if let Some(patch) = &frame.transcript {
            if patch.from > self.rows.len() {
                return Applied::NeedsResync;
            }
            self.rows.truncate(patch.from);
            self.rows.extend(patch.rows.iter().cloned());
            transcript_from = Some(patch.from);
        }
        self.last = Some(key);
        self.frame = Some(frame);
        Applied::Accepted { transcript_from }
    }

    pub fn frame(&self) -> Option<&ViewFrame> {
        self.frame.as_ref()
    }

    pub fn rows(&self) -> &[ChatTurn] {
        &self.rows
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn turn(n: u32, text: &str) -> ChatTurn {
        ChatTurn {
            id: format!("ID-{n}"),
            role: Role::User,
            text: text.into(),
            is_complete: true,
        }
    }

    fn frame(engine_gen: u64, seq: u64, patch: Option<TranscriptPatch>) -> ViewFrame {
        ViewFrame {
            engine_gen,
            seq,
            emitted_at: 0.0,
            status: ChatStatus::Listening {},
            partial_text: String::new(),
            mic_open: true,
            mic_mode: MicMode::Open,
            barge_in: BargeInMode::Full,
            active_model: None,
            claude_session_id: None,
            approvals: vec![],
            transcript: patch,
            conversation_id: None,
        }
    }

    #[test]
    fn patches_build_the_transcript() {
        let mut mirror = ViewMirror::default();
        mirror.apply(frame(
            1,
            1,
            Some(TranscriptPatch {
                from: 0,
                rows: vec![turn(1, "a"), turn(2, "b")],
            }),
        ));
        let applied = mirror.apply(frame(
            1,
            2,
            Some(TranscriptPatch {
                from: 1,
                rows: vec![turn(2, "bc")],
            }),
        ));
        assert_eq!(
            applied,
            Applied::Accepted {
                transcript_from: Some(1)
            }
        );
        assert_eq!(mirror.rows(), &[turn(1, "a"), turn(2, "bc")]);
    }

    #[test]
    fn a_frame_without_a_patch_keeps_the_transcript() {
        let mut mirror = ViewMirror::default();
        mirror.apply(frame(
            1,
            1,
            Some(TranscriptPatch {
                from: 0,
                rows: vec![turn(1, "a")],
            }),
        ));
        assert_eq!(
            mirror.apply(frame(1, 2, None)),
            Applied::Accepted { transcript_from: None }
        );
        assert_eq!(mirror.rows(), &[turn(1, "a")]);
    }

    #[test]
    fn an_older_frame_is_stale() {
        let mut mirror = ViewMirror::default();
        mirror.apply(frame(1, 5, None));
        assert_eq!(mirror.apply(frame(1, 4, None)), Applied::Stale);
    }

    #[test]
    fn a_new_engine_is_newer_even_with_a_lower_seq() {
        let mut mirror = ViewMirror::default();
        mirror.apply(frame(
            1,
            40,
            Some(TranscriptPatch {
                from: 0,
                rows: vec![turn(1, "a")],
            }),
        ));
        let applied = mirror.apply(frame(2, 1, Some(TranscriptPatch { from: 0, rows: vec![] })));
        assert_eq!(
            applied,
            Applied::Accepted {
                transcript_from: Some(0)
            }
        );
        assert!(mirror.rows().is_empty());
    }

    #[test]
    fn a_patch_with_no_base_asks_for_a_resync_and_changes_nothing() {
        let mut mirror = ViewMirror::default();
        mirror.apply(frame(
            1,
            1,
            Some(TranscriptPatch {
                from: 0,
                rows: vec![turn(1, "a")],
            }),
        ));
        assert_eq!(
            mirror.apply(frame(1, 2, Some(TranscriptPatch { from: 3, rows: vec![] }))),
            Applied::NeedsResync
        );
        assert_eq!(mirror.rows(), &[turn(1, "a")]);
        assert_eq!(mirror.frame().map(|f| f.seq), Some(1));
    }

    #[test]
    fn a_command_is_one_line() {
        let line = HostCommand::Decide {
            request_id: "req-1".into(),
            decision: PermissionDecision::Deny,
        }
        .line();
        assert_eq!(line, "{\"decide\":{\"requestID\":\"req-1\",\"decision\":\"deny\"}}\n");
    }
}
