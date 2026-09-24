//! The chat view in a headless window: frames go in as `HostEvent`s, real
//! clicks and keys are dispatched, and the `HostCommand`s it sends are read off
//! the link. No `NatterHost` process is involved.

use std::sync::mpsc::Receiver;

use futures::channel::mpsc::{UnboundedSender, unbounded};
use gpui_kit::component::Root;
use gpui_kit::test::TestWindowExt;
use gpui_kit::{AppContext as _, InputEvent as _, KeyUpEvent, Keystroke, TestAppContext, WindowHandle, px, size};
use natter_gpui::chat::ChatView;
use natter_gpui::host::{HostEvent, HostLink};
use natter_host_proto::{
    ApprovalCard, BargeInMode, ChatStatus, ChatTurn, ConversationSummary, HostCommand, HostMessage, MicMode,
    PermissionDecision, Role, Sidebar, TranscriptPatch, ViewFrame,
};

struct Harness {
    window: WindowHandle<Root>,
    events: UnboundedSender<HostEvent>,
    commands: Receiver<Option<HostCommand>>,
}

impl Harness {
    fn open(cx: &mut TestAppContext) -> Harness {
        cx.update(gpui_kit::init);
        cx.update(natter_gpui::bind_keys);
        let (link, commands) = HostLink::new();
        let (events, received) = unbounded();
        let window = cx.open_window(size(px(900.), px(640.)), |window, cx| {
            let view = cx.new(|cx| ChatView::new(link, received, window, cx));
            Root::new(view, window, cx)
        });
        Harness {
            window,
            events,
            commands,
        }
    }

    /// Delivers `frame` and lets the view apply and draw it.
    fn show(&self, frame: ViewFrame, cx: &mut TestAppContext) {
        self.events
            .unbounded_send(HostEvent::Message(HostMessage::View { frame }))
            .unwrap();
        cx.run_until_parked();
        cx.update_window(self.window.into(), |_, window, cx| window.render_frame(cx))
            .unwrap();
    }

    fn show_sidebar(&self, sidebar: Sidebar, cx: &mut TestAppContext) {
        self.events
            .unbounded_send(HostEvent::Message(HostMessage::Sidebar { sidebar }))
            .unwrap();
        cx.run_until_parked();
        cx.update_window(self.window.into(), |_, window, cx| window.render_frame(cx))
            .unwrap();
    }

    fn sent(&self) -> Vec<HostCommand> {
        self.commands.try_iter().flatten().collect()
    }
}

fn frame(seq: u64, status: ChatStatus, mic_mode: MicMode) -> ViewFrame {
    ViewFrame {
        engine_gen: 1,
        seq,
        emitted_at: 0.0,
        status,
        partial_text: String::new(),
        mic_open: false,
        mic_mode,
        barge_in: BargeInMode::Full,
        active_model: None,
        claude_session_id: None,
        approvals: vec![],
        transcript: None,
        conversation_id: None,
    }
}

fn card(id: &str, summary: &str) -> ApprovalCard {
    ApprovalCard {
        request_id: id.into(),
        title: "Bash".into(),
        summary: summary.into(),
    }
}

#[gpui_kit::test]
fn start_sends_start_and_nothing_else(cx: &mut TestAppContext) {
    let ui = Harness::open(cx);
    ui.show(frame(1, ChatStatus::Idle {}, MicMode::Open), cx);
    cx.update_window(ui.window.into(), |_, window, cx| window.click("start-stop", cx))
        .unwrap();
    assert_eq!(ui.sent(), vec![HostCommand::Start {}]);
}

/// Security checklist Q11: a click answers the ask that was ON SCREEN. With
/// two parked, the card shows the oldest, and every button names it.
#[gpui_kit::test]
fn the_card_answers_the_ask_it_shows(cx: &mut TestAppContext) {
    let ui = Harness::open(cx);
    let mut parked = frame(1, ChatStatus::Thinking {}, MicMode::Open);
    parked.approvals = vec![card("req-7", "rm -rf build"), card("req-8", "git push")];
    ui.show(parked, cx);
    cx.update_window(ui.window.into(), |_, window, cx| {
        window.click("allow-once", cx);
        window.click("deny", cx);
        window.click("allow-always", cx);
    })
    .unwrap();
    let decisions: Vec<_> = ui
        .sent()
        .into_iter()
        .map(|command| match command {
            HostCommand::Decide { request_id, decision } => (request_id, decision),
            other => panic!("unexpected {other:?}"),
        })
        .collect();
    assert_eq!(
        decisions,
        vec![
            ("req-7".into(), PermissionDecision::AllowOnce),
            ("req-7".into(), PermissionDecision::Deny),
            ("req-7".into(), PermissionDecision::AllowAlways),
        ]
    );
}

#[gpui_kit::test]
fn no_key_answers_an_approval(cx: &mut TestAppContext) {
    let ui = Harness::open(cx);
    let mut parked = frame(1, ChatStatus::Thinking {}, MicMode::Open);
    parked.approvals = vec![card("req-7", "rm -rf build")];
    ui.show(parked, cx);
    cx.update_window(ui.window.into(), |_, window, cx| {
        for key in ["enter", "y", "a", "cmd-enter", "space"] {
            window.press(key, cx);
        }
    })
    .unwrap();
    assert!(
        !ui.sent()
            .iter()
            .any(|command| matches!(command, HostCommand::Decide { .. })),
        "an approval is only ever a click on the card"
    );
}

#[gpui_kit::test]
fn space_holds_the_mic_open_in_push_to_talk(cx: &mut TestAppContext) {
    let ui = Harness::open(cx);
    ui.show(frame(1, ChatStatus::Listening {}, MicMode::PushToTalk), cx);
    cx.update_window(ui.window.into(), |_, window, cx| {
        window.press("space", cx);
        let release = KeyUpEvent {
            keystroke: Keystroke::parse("space").unwrap(),
        };
        window.dispatch_event(release.to_platform_input(), cx);
    })
    .unwrap();
    assert_eq!(ui.sent(), vec![HostCommand::MicPress {}, HostCommand::MicRelease {}]);
}

#[gpui_kit::test]
fn space_while_typing_is_a_space_not_the_mic(cx: &mut TestAppContext) {
    let ui = Harness::open(cx);
    ui.show(frame(1, ChatStatus::Listening {}, MicMode::PushToTalk), cx);
    cx.update_window(ui.window.into(), |_, window, cx| {
        window.click("message", cx);
        window.input("hi there", cx);
    })
    .unwrap();
    assert!(ui.sent().is_empty(), "typing must not reach the mic");
    cx.update_window(ui.window.into(), |_, window, cx| {
        assert_eq!(window.find("message").value(), Some("hi there"));
        window.click("send", cx);
    })
    .unwrap();
    assert_eq!(
        ui.sent(),
        vec![HostCommand::SendText {
            text: "hi there".into()
        }]
    );
}

#[gpui_kit::test]
fn a_patch_with_no_base_asks_for_a_resync(cx: &mut TestAppContext) {
    let ui = Harness::open(cx);
    let mut torn = frame(1, ChatStatus::Listening {}, MicMode::Open);
    torn.transcript = Some(TranscriptPatch {
        from: 3,
        rows: vec![ChatTurn {
            id: "X".into(),
            role: Role::User,
            text: "late".into(),
            is_complete: true,
        }],
    });
    ui.show(torn, cx);
    assert_eq!(ui.sent(), vec![HostCommand::Resync {}]);
}

#[gpui_kit::test]
fn interrupt_is_only_offered_while_there_is_something_to_interrupt(cx: &mut TestAppContext) {
    let ui = Harness::open(cx);
    ui.show(frame(1, ChatStatus::Listening {}, MicMode::Open), cx);
    cx.update_window(ui.window.into(), |_, window, cx| window.click("interrupt", cx))
        .unwrap();
    assert!(ui.sent().is_empty(), "a disabled Interrupt sends nothing");
    ui.show(frame(2, ChatStatus::Speaking {}, MicMode::Open), cx);
    cx.update_window(ui.window.into(), |_, window, cx| window.click("interrupt", cx))
        .unwrap();
    assert_eq!(ui.sent(), vec![HostCommand::Interrupt {}]);
}

const CHAT_A: &str = "D1D1D1D1-2222-4333-8444-555555555555";
const CHAT_B: &str = "E2E2E2E2-6666-4777-8888-999999999999";

fn sidebar(selected: &str) -> Sidebar {
    let row = |id: &str, title: &str| ConversationSummary {
        id: id.into(),
        title: title.into(),
        updated_at: 0.0,
        titling: false,
    };
    Sidebar {
        conversations: vec![row(CHAT_A, "Build folder"), row(CHAT_B, "New Chat")],
        selected_id: Some(selected.into()),
    }
}

fn frame_of(conversation: &str, engine_gen: u64) -> ViewFrame {
    let mut f = frame(1, ChatStatus::Idle {}, MicMode::Open);
    f.engine_gen = engine_gen;
    f.conversation_id = Some(conversation.into());
    f
}

#[gpui_kit::test]
fn new_chat_asks_the_host_for_one(cx: &mut TestAppContext) {
    let ui = Harness::open(cx);
    ui.show_sidebar(sidebar(CHAT_A), cx);
    ui.show(frame_of(CHAT_A, 1), cx);
    cx.update_window(ui.window.into(), |_, window, cx| window.click("new-chat", cx))
        .unwrap();
    assert_eq!(ui.sent(), vec![HostCommand::NewConversation {}]);
}

#[gpui_kit::test]
fn clicking_a_conversation_selects_it(cx: &mut TestAppContext) {
    let ui = Harness::open(cx);
    ui.show_sidebar(sidebar(CHAT_A), cx);
    ui.show(frame_of(CHAT_A, 1), cx);
    cx.update_window(ui.window.into(), |_, window, cx| {
        window.click(gpui_kit::SharedString::from(format!("conversation-{CHAT_B}")), cx)
    })
    .unwrap();
    assert_eq!(ui.sent(), vec![HostCommand::Select { id: CHAT_B.into() }]);
}

/// The selection moves before the new engine's first frame: until it arrives,
/// the detail pane must not show the old conversation under the new name.
#[gpui_kit::test]
fn a_swap_in_flight_shows_opening_until_the_new_view_arrives(cx: &mut TestAppContext) {
    let ui = Harness::open(cx);
    ui.show_sidebar(sidebar(CHAT_A), cx);
    ui.show(frame_of(CHAT_A, 1), cx);
    cx.update_window(ui.window.into(), |_, window, _| {
        assert!(window.try_find("opening").is_none());
    })
    .unwrap();
    ui.show_sidebar(sidebar(CHAT_B), cx);
    cx.update_window(ui.window.into(), |_, window, _| {
        assert!(window.try_find("opening").is_some(), "old view under the new selection");
        assert!(
            window.try_find("start-stop").is_none(),
            "no controls for a conversation not yet built"
        );
    })
    .unwrap();
    ui.show(frame_of(CHAT_B, 2), cx);
    cx.update_window(ui.window.into(), |_, window, _| {
        assert!(window.try_find("opening").is_none());
        assert!(window.try_find("start-stop").is_some());
    })
    .unwrap();
}
