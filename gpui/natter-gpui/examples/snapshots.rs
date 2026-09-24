//! Renders the chat view headless through Metal and writes one PNG per scene,
//! so the UI can be looked at without a screen and without an engine. The
//! frames are scripted, not a real session.
//!
//!     cargo run -p natter-gpui --example snapshots -- <out-dir>

use std::{path::PathBuf, sync::Arc};

use futures::channel::mpsc::unbounded;
use gpui_kit::assets::Assets;
use gpui_kit::component::Root;
use gpui_kit::{AppContext as _, HeadlessAppContext, px, size};
use natter_gpui::chat::ChatView;
use natter_gpui::host::{HostEvent, HostLink};
use natter_host_proto::{
    ApprovalCard, BargeInMode, ChatStatus, ChatTurn, ConversationSummary, EngineFailure, FailureKind, HostHello,
    HostMessage, MicMode, Role, Sidebar, TranscriptPatch, ViewFrame,
};

const SELECTED: &str = "D1D1D1D1-2222-4333-8444-555555555555";

fn sidebar() -> Sidebar {
    let row = |id: &str, title: &str, titling: bool| ConversationSummary {
        id: id.into(),
        title: title.into(),
        updated_at: now(),
        titling,
    };
    Sidebar {
        conversations: vec![
            row(SELECTED, "Build folder cleanup", false),
            row("E2E2E2E2-6666-4777-8888-999999999999", "", true),
            row("F3F3F3F3-6666-4777-8888-999999999999", "Kokoro voice settings", false),
        ],
        selected_id: Some(SELECTED.into()),
    }
}

fn turn(n: u32, role: Role, text: &str, is_complete: bool) -> ChatTurn {
    ChatTurn {
        id: format!("00000000-0000-4000-8000-{n:012}"),
        role,
        text: text.into(),
        is_complete,
    }
}

fn now() -> f64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs_f64()
}

fn frame(seq: u64, status: ChatStatus) -> ViewFrame {
    ViewFrame {
        engine_gen: 1,
        seq,
        emitted_at: now(),
        status,
        partial_text: String::new(),
        mic_open: false,
        mic_mode: MicMode::PushToTalk,
        barge_in: BargeInMode::Full,
        active_model: Some("claude-sonnet-5".into()),
        claude_session_id: Some("5f2c1e7a".into()),
        approvals: vec![],
        transcript: None,
        conversation_id: Some(SELECTED.into()),
    }
}

fn scenes() -> Vec<(&'static str, ViewFrame)> {
    let mut conversation = frame(1, ChatStatus::Speaking {});
    conversation.transcript = Some(TranscriptPatch {
        from: 0,
        rows: vec![
            turn(1, Role::User, "What's taking up space in the build folder?", true),
            turn(2, Role::Assistant, "Let me look.", true),
            turn(3, Role::Notice, "[Bash…]", true),
            turn(
                4,
                Role::Assistant,
                "Mostly the Swift build products: about 2.1 GB under .build, most of it in",
                false,
            ),
        ],
    });

    let mut asking = frame(2, ChatStatus::Thinking {});
    asking.approvals = vec![
        ApprovalCard {
            request_id: "req-7".into(),
            title: "Bash".into(),
            summary: "Remove the build folder (rm -rf .build)".into(),
        },
        ApprovalCard {
            request_id: "req-8".into(),
            title: "Bash".into(),
            summary: "git status".into(),
        },
    ];
    asking.transcript = Some(TranscriptPatch {
        from: 3,
        rows: vec![
            turn(
                4,
                Role::Assistant,
                "Mostly the Swift build products: about 2.1 GB under .build. Want me to clear it?",
                true,
            ),
            turn(5, Role::User, "Yes, clear it.", true),
        ],
    });

    let mut talking = frame(3, ChatStatus::Listening {});
    talking.mic_open = true;
    talking.partial_text = "and then rebuild the host so the".into();
    talking.transcript = Some(TranscriptPatch { from: 5, rows: vec![] });

    let failure = EngineFailure {
        kind: FailureKind::HarnessDied,
        message: "claude exited with status 1".into(),
    };
    let failed = frame(4, ChatStatus::Failed { failure });

    vec![
        ("1-conversation", conversation),
        ("2-approval", asking),
        ("3-talking", talking),
        ("4-failed", failed),
    ]
}

fn main() {
    let out = PathBuf::from(std::env::args().nth(1).unwrap_or_else(|| "snapshots".into()));
    std::fs::create_dir_all(&out).expect("output directory");
    let mut cx = HeadlessAppContext::with_platform(
        gpui_kit::platform::current_platform(true).text_system(),
        Arc::new(Assets),
        gpui_kit::platform::current_headless_renderer,
    );
    cx.update(gpui_kit::init);
    cx.update(natter_gpui::bind_keys);

    let (link, _commands) = HostLink::new();
    let (events, received) = unbounded();
    let handle = cx
        .open_window(size(px(900.), px(640.)), |window, cx| {
            let view = cx.new(|cx| ChatView::new(link, received, window, cx));
            cx.new(|cx| Root::new(view, window, cx))
        })
        .expect("a headless window");
    events
        .unbounded_send(HostEvent::Message(HostMessage::Hello {
            hello: HostHello {
                protocol_version: natter_host_proto::PROTOCOL_VERSION,
                host_pid: 4242,
            },
        }))
        .unwrap();
    events
        .unbounded_send(HostEvent::Message(HostMessage::Sidebar { sidebar: sidebar() }))
        .unwrap();

    for (name, frame) in scenes() {
        events
            .unbounded_send(HostEvent::Message(HostMessage::View { frame }))
            .unwrap();
        cx.run_until_parked();
        cx.update_window(handle.into(), |_, window, _| window.refresh())
            .unwrap();
        cx.run_until_parked();
        let image = cx.capture_screenshot(handle.into()).expect("Metal rendering");
        let path = out.join(format!("{name}.png"));
        image.save(&path).expect("write png");
        println!("wrote {}", path.display());
    }
}
