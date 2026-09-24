//! What the SwiftUI app shows, as pure functions of a frame, so the two
//! frontends say the same thing in the same state. Each one names the Swift
//! code it mirrors; the strings are copied from it, not paraphrased.

use natter_host_proto::{BargeInMode, ChatStatus, MicMode, ViewFrame};

/// The status capsule's tint (`StatusCapsule.statusGlass`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Tone {
    Neutral,
    Approval,
    Listening,
    Speaking,
    Failed,
}

/// `StatusCapsule.statusLabel` and `statusGlass`.
pub fn status(frame: &ViewFrame) -> (String, Tone) {
    let failed = matches!(frame.status, ChatStatus::Failed { .. });
    // The turn is parked on the answer: say so instead of "Thinking…".
    if !frame.approvals.is_empty() && !failed {
        let count = frame.approvals.len();
        let label = if count > 1 {
            format!("Waiting for your approval ({count})")
        } else {
            "Waiting for your approval".to_string()
        };
        return (label, Tone::Approval);
    }
    match &frame.status {
        ChatStatus::Idle {} => ("Idle".into(), Tone::Neutral),
        ChatStatus::Starting {} => ("Starting…".into(), Tone::Neutral),
        ChatStatus::Installing { progress } => (progress.message.clone(), Tone::Neutral),
        ChatStatus::Listening {} => {
            let label = if frame.mic_mode.is_gated() && !frame.mic_open {
                if frame.mic_mode == MicMode::PushToTalk {
                    "Mic off — hold Space to talk"
                } else {
                    // The Swift label adds "or the stem"; this frontend has
                    // no stem control (dropped from the MVP, ADR 0015).
                    "Mic muted — press Space to talk"
                }
            } else {
                "Listening"
            };
            (label.into(), Tone::Listening)
        }
        ChatStatus::Thinking {} => {
            let label = if frame.barge_in == BargeInMode::Off {
                "Thinking… — mic ignored"
            } else {
                "Thinking…"
            };
            (label.into(), Tone::Neutral)
        }
        ChatStatus::Speaking {} => {
            let label = if frame.barge_in == BargeInMode::Off {
                "Speaking — mic paused"
            } else {
                "Speaking"
            };
            (label.into(), Tone::Speaking)
        }
        ChatStatus::Failed { failure } => (format!("Failed: {}", failure.message), Tone::Failed),
    }
}

/// `ControlsBar.inputPrompt`.
pub fn input_placeholder(status: &ChatStatus) -> &'static str {
    match status {
        ChatStatus::Listening {} => "Listening… or type a message",
        ChatStatus::Speaking {} => "Speaking… type to interrupt",
        ChatStatus::Thinking {} => "Thinking… type a message",
        _ => "Type a message…",
    }
}

/// `ControlsBar.talkButton`'s label.
pub fn talk_label(mic_mode: MicMode, mic_open: bool) -> &'static str {
    match (mic_mode, mic_open) {
        (MicMode::PushToTalk, true) => "Talking…",
        (MicMode::PushToTalk, false) => "Hold to Talk",
        (_, true) => "Tap to Mute",
        (_, false) => "Tap to Talk",
    }
}

/// What a bare Space does (`KeyMonitor.swift` plus `ControlsBar`'s Send Now
/// shortcut). `typing` is true while the message field has focus: Space then
/// belongs to the field, always. The SwiftUI app also lets Space talk from an
/// EMPTY focused field; this frontend does not, because the field would
/// insert the space as well. Click outside the field to talk.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SpaceAction {
    Ignore,
    /// Push-to-talk press; the matching release is `SpaceUp`.
    MicPress,
    MicToggle,
    SendNow,
}

pub fn space_down(frame: &ViewFrame, typing: bool, repeat: bool) -> SpaceAction {
    if typing || repeat || !frame.status.is_running() {
        return SpaceAction::Ignore;
    }
    match frame.mic_mode {
        MicMode::PushToTalk => SpaceAction::MicPress,
        MicMode::Toggle => SpaceAction::MicToggle,
        MicMode::Open => SpaceAction::SendNow,
    }
}

/// Only push-to-talk acts on release, and only if the press was taken.
pub fn space_up(frame: &ViewFrame, pressed: bool) -> bool {
    pressed && frame.mic_mode == MicMode::PushToTalk
}

#[cfg(test)]
mod tests {
    use super::*;
    use natter_host_proto::{ApprovalCard, EngineFailure, FailureKind};

    fn frame(status: ChatStatus, mic_mode: MicMode, mic_open: bool) -> ViewFrame {
        ViewFrame {
            engine_gen: 1,
            seq: 1,
            emitted_at: 0.0,
            status,
            partial_text: String::new(),
            mic_open,
            mic_mode,
            barge_in: BargeInMode::Full,
            active_model: None,
            claude_session_id: None,
            approvals: vec![],
            transcript: None,
            conversation_id: None,
        }
    }

    #[test]
    fn a_parked_ask_overrides_the_status() {
        let mut f = frame(ChatStatus::Thinking {}, MicMode::Open, true);
        let card = ApprovalCard {
            request_id: "r".into(),
            title: "Bash".into(),
            summary: "ls".into(),
        };
        f.approvals = vec![card.clone(), card];
        assert_eq!(status(&f), ("Waiting for your approval (2)".into(), Tone::Approval));
    }

    #[test]
    fn a_failure_is_not_hidden_behind_a_parked_ask() {
        let failure = EngineFailure {
            kind: FailureKind::HarnessDied,
            message: "claude exited".into(),
        };
        let mut f = frame(ChatStatus::Failed { failure }, MicMode::Open, true);
        f.approvals = vec![ApprovalCard {
            request_id: "r".into(),
            title: "Bash".into(),
            summary: "ls".into(),
        }];
        assert_eq!(status(&f), ("Failed: claude exited".into(), Tone::Failed));
    }

    #[test]
    fn a_gated_closed_mic_says_how_to_talk() {
        assert_eq!(
            status(&frame(ChatStatus::Listening {}, MicMode::PushToTalk, false)).0,
            "Mic off — hold Space to talk"
        );
        assert_eq!(
            status(&frame(ChatStatus::Listening {}, MicMode::Toggle, false)).0,
            "Mic muted — press Space to talk"
        );
        assert_eq!(
            status(&frame(ChatStatus::Listening {}, MicMode::Toggle, true)).0,
            "Listening"
        );
    }

    #[test]
    fn barge_in_off_is_named_while_thinking_and_speaking() {
        let mut f = frame(ChatStatus::Speaking {}, MicMode::Open, false);
        f.barge_in = BargeInMode::Off;
        assert_eq!(status(&f).0, "Speaking — mic paused");
        f.status = ChatStatus::Thinking {};
        assert_eq!(status(&f).0, "Thinking… — mic ignored");
    }

    #[test]
    fn space_talks_only_when_running_and_not_typing() {
        let ptt = frame(ChatStatus::Listening {}, MicMode::PushToTalk, false);
        assert_eq!(space_down(&ptt, false, false), SpaceAction::MicPress);
        assert_eq!(space_down(&ptt, true, false), SpaceAction::Ignore);
        assert_eq!(
            space_down(&ptt, false, true),
            SpaceAction::Ignore,
            "key repeat is not a second press"
        );
        assert!(space_up(&ptt, true));
        assert!(!space_up(&ptt, false));
        let idle = frame(ChatStatus::Idle {}, MicMode::PushToTalk, false);
        assert_eq!(space_down(&idle, false, false), SpaceAction::Ignore);
        let toggle = frame(ChatStatus::Speaking {}, MicMode::Toggle, false);
        assert_eq!(space_down(&toggle, false, false), SpaceAction::MicToggle);
        assert!(!space_up(&toggle, true));
        let open = frame(ChatStatus::Thinking {}, MicMode::Open, true);
        assert_eq!(space_down(&open, false, false), SpaceAction::SendNow);
    }
}
