//! The one window: the conversation list and the selected conversation,
//! driven through `NatterHost`.
//!
//! It holds no conversation state of its own. Everything drawn comes from the
//! newest `Sidebar`, the newest `ViewFrame` and the transcript its patches
//! built (`ViewMirror`), and every button sends a `HostCommand`. Layout
//! follows the SwiftUI app: the sidebar on the left; on the right, top to
//! bottom, transcript, approval card, partial speech, status, controls.

use std::time::{SystemTime, UNIX_EPOCH};

use futures::{StreamExt as _, channel::mpsc::UnboundedReceiver};
use gpui_kit::component::{
    ActiveTheme as _, Disableable as _,
    button::{Button, ButtonVariants as _},
    h_flex,
    input::{Input, InputEvent, InputState},
    message_scroller::{MessageScroller, MessageScrollerState},
    v_flex,
};
use gpui_kit::prelude::FluentBuilder as _;
use gpui_kit::*;
use natter_host_proto::{
    Applied, ApprovalCard, ChatTurn, HostCommand, HostMessage, PROTOCOL_VERSION, PermissionDecision, Role, Sidebar,
    ViewFrame, ViewMirror,
};

use crate::ToggleBargeIn;
use crate::host::{HostEvent, HostLink};
use crate::presentation::{self, SpaceAction, Tone};

/// Apply lag worth a line on stderr: a frame that took this long from the
/// engine to this window. The SwiftUI app's freeze family starved its
/// MainActor for 12–54 s; this is how that would show here (ADR 0015).
const LAG_REPORT_SECONDS: f64 = 0.25;

enum Connection {
    Starting,
    Ready { pid: i32 },
    Gone(String),
}

#[derive(Default)]
struct LagStats {
    frames: u64,
    slow: u64,
    worst: f64,
    /// The newest (engine, seq) measured. A frame is measured once: the host
    /// re-sends the current view, same seq and same emit time, whenever the
    /// sidebar changes, and that re-send is not a late frame.
    measured: Option<(u64, u64)>,
    reported: bool,
}

pub struct ChatView {
    host: HostLink,
    mirror: ViewMirror,
    sidebar: Option<Sidebar>,
    connection: Connection,
    scroller: Entity<MessageScrollerState>,
    input: Entity<InputState>,
    focus: FocusHandle,
    /// A push-to-talk press is in flight (Space or the talk button), so the
    /// matching release is sent exactly once.
    talk_pressed: bool,
    /// What the message field's placeholder says now. `set_placeholder`
    /// notifies unconditionally, so it is only called when this changes —
    /// calling it on every render would redraw forever.
    placeholder: &'static str,
    lag: LagStats,
    _subscriptions: Vec<Subscription>,
    _pump: Task<()>,
}

impl ChatView {
    pub fn new(
        host: HostLink,
        mut events: UnboundedReceiver<HostEvent>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let input = cx.new(|cx| InputState::new(window, cx).placeholder("Type a message…"));
        let scroller = cx.new(|cx| MessageScrollerState::new(0, cx));
        let focus = cx.focus_handle();
        window.focus(&focus, cx);

        let subscriptions = vec![
            cx.subscribe_in(&input, window, |this, _, event: &InputEvent, window, cx| {
                if let InputEvent::PressEnter { .. } = event {
                    this.send_typed(window, cx);
                }
            }),
            // The host owns the shutdown: it refuses every parked ask and exits
            // on its own. Nothing here waits for it.
            cx.on_app_quit(|this, _| {
                this.report_lag();
                this.shut_down_engine();
                async {}
            }),
        ];

        let pump = cx.spawn(async move |this, cx| {
            while let Some(event) = events.next().await {
                if this.update(cx, |view, cx| view.on_host_event(event, cx)).is_err() {
                    break;
                }
            }
        });

        Self {
            host,
            mirror: ViewMirror::default(),
            sidebar: None,
            connection: Connection::Starting,
            scroller,
            input,
            focus,
            talk_pressed: false,
            placeholder: "Type a message…",
            lag: LagStats::default(),
            _subscriptions: subscriptions,
            _pump: pump,
        }
    }

    /// What is on screen: the newest frame and the transcript its patches
    /// built. Read by the end-to-end example; nothing here mutates.
    pub fn frame(&self) -> Option<&ViewFrame> {
        self.mirror.frame()
    }

    pub fn rows(&self) -> &[ChatTurn] {
        self.mirror.rows()
    }

    pub fn sidebar(&self) -> Option<&Sidebar> {
        self.sidebar.as_ref()
    }

    /// The sidebar has moved to a conversation whose view has not arrived yet:
    /// its engine is being built (`AppModel.select`). The SwiftUI app shows a
    /// spinner in the detail pane for the same stretch.
    pub fn swapping(&self) -> bool {
        let Some(selected) = self.sidebar.as_ref().and_then(|s| s.selected_id.as_ref()) else {
            return false;
        };
        self.mirror.frame().and_then(|f| f.conversation_id.as_ref()) != Some(selected)
    }

    /// What quitting does: ask the host to stop and close its pipe.
    pub fn shut_down_engine(&self) {
        self.host.shut_down();
    }

    /// Whether the engine process is still there to talk to.
    pub fn engine_gone(&self) -> Option<&str> {
        match &self.connection {
            Connection::Gone(reason) => Some(reason),
            _ => None,
        }
    }

    fn on_host_event(&mut self, event: HostEvent, cx: &mut Context<Self>) {
        match event {
            HostEvent::Message(HostMessage::Hello { hello }) => {
                self.connection = if hello.protocol_version == PROTOCOL_VERSION {
                    Connection::Ready { pid: hello.host_pid }
                } else {
                    Connection::Gone(format!(
                        "the engine speaks host protocol {}, this window speaks {PROTOCOL_VERSION}",
                        hello.protocol_version
                    ))
                };
            }
            HostEvent::Message(HostMessage::View { frame }) => self.apply(frame, cx),
            HostEvent::Message(HostMessage::Sidebar { sidebar }) => self.sidebar = Some(sidebar),
            HostEvent::Message(HostMessage::Exited { exit }) => {
                self.connection = Connection::Gone(format!("the engine process exited ({:?})", exit.reason));
            }
            HostEvent::Unreadable(line) => eprintln!("natter-gpui: unreadable line from the host: {line}"),
            HostEvent::Closed => {
                if !matches!(self.connection, Connection::Gone(_)) {
                    self.connection = Connection::Gone("the engine process closed its output".into());
                }
                self.report_lag();
            }
        }
        cx.notify();
    }

    fn apply(&mut self, frame: ViewFrame, cx: &mut Context<Self>) {
        self.note_lag(&frame);
        let old_len = self.mirror.rows().len();
        match self.mirror.apply(frame) {
            Applied::Accepted {
                transcript_from: Some(from),
            } => {
                let new_len = self.mirror.rows().len();
                self.scroller.update(cx, |scroller, cx| {
                    // `splice`, not `reset`: a reset would throw away the
                    // user's scroll position on every streamed word.
                    if !scroller.splice(from..old_len, new_len - from, cx) {
                        scroller.reset(new_len, cx);
                    }
                });
            }
            Applied::Accepted { transcript_from: None } | Applied::Stale => {}
            Applied::NeedsResync => self.host.send(HostCommand::Resync {}),
        }
    }

    /// Emit-to-apply lag, for engine frames only: `seq` 0 is the seed, whose
    /// emit time is when the view model was built, not when anything was sent.
    fn note_lag(&mut self, frame: &ViewFrame) {
        let key = (frame.engine_gen, frame.seq);
        if frame.seq == 0 || self.lag.measured.is_some_and(|last| key <= last) {
            return;
        }
        self.lag.measured = Some(key);
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_secs_f64())
            .unwrap_or(0.0);
        let lag = now - frame.emitted_at;
        self.lag.frames += 1;
        self.lag.worst = self.lag.worst.max(lag);
        if lag > LAG_REPORT_SECONDS {
            self.lag.slow += 1;
            eprintln!(
                "natter-gpui: apply lag {lag:.3}s (engine {} seq {})",
                frame.engine_gen, frame.seq
            );
        }
    }

    /// Once, at whichever comes first: quitting the window, or the host
    /// closing its output.
    fn report_lag(&mut self) {
        if std::mem::replace(&mut self.lag.reported, true) {
            return;
        }
        eprintln!(
            "natter-gpui: {} frames applied, {} slower than {LAG_REPORT_SECONDS}s, worst {:.3}s",
            self.lag.frames, self.lag.slow, self.lag.worst
        );
    }

    fn send_typed(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let text = self.input.read(cx).value().trim().to_string();
        if text.is_empty() {
            return;
        }
        self.host.send(HostCommand::SendText { text });
        self.input.update(cx, |input, cx| input.clean(window, cx));
    }

    fn typing(&self, window: &Window, cx: &App) -> bool {
        self.input.read(cx).focus_handle(cx).is_focused(window)
    }

    fn on_key_down(&mut self, event: &KeyDownEvent, window: &mut Window, cx: &mut Context<Self>) {
        let keystroke = &event.keystroke;
        let modified = keystroke.modifiers.control || keystroke.modifiers.alt || keystroke.modifiers.platform;
        if keystroke.key != "space" || modified {
            return;
        }
        let Some(frame) = self.mirror.frame() else { return };
        let command = match presentation::space_down(frame, self.typing(window, cx), event.is_held) {
            SpaceAction::Ignore => return,
            SpaceAction::MicPress => {
                self.talk_pressed = true;
                HostCommand::MicPress {}
            }
            SpaceAction::MicToggle => HostCommand::MicToggle {},
            SpaceAction::SendNow => HostCommand::SendNow {},
        };
        self.host.send(command);
        cx.stop_propagation();
    }

    fn on_key_up(&mut self, event: &KeyUpEvent, _: &mut Window, cx: &mut Context<Self>) {
        if event.keystroke.key != "space" {
            return;
        }
        let Some(frame) = self.mirror.frame() else { return };
        if presentation::space_up(frame, self.talk_pressed) {
            self.talk_pressed = false;
            self.host.send(HostCommand::MicRelease {});
            cx.stop_propagation();
        }
    }

    fn toggle_barge_in(&mut self, _: &ToggleBargeIn, _: &mut Window, _: &mut Context<Self>) {
        if let Some(frame) = self.mirror.frame() {
            self.host.send(HostCommand::SetBargeIn {
                mode: frame.barge_in.next(),
            });
        }
    }

    fn talk_down(&mut self) {
        let running = self.mirror.frame().is_some_and(|f| f.status.is_running());
        if running && !self.talk_pressed {
            self.talk_pressed = true;
            self.host.send(HostCommand::MicPress {});
        }
    }

    fn talk_up(&mut self) {
        if self.talk_pressed {
            self.talk_pressed = false;
            self.host.send(HostCommand::MicRelease {});
        }
    }

    // MARK: rendering

    fn render_header(&self, cx: &App) -> impl IntoElement {
        let theme = cx.theme();
        let model = self.mirror.frame().and_then(|f| f.active_model.clone());
        let connection = match &self.connection {
            Connection::Starting => "starting the engine…".to_string(),
            Connection::Ready { pid } => format!("engine pid {pid}"),
            Connection::Gone(_) => "engine gone".to_string(),
        };
        h_flex()
            .px_4()
            .py_2()
            .gap_3()
            .border_b_1()
            .border_color(theme.border)
            .child(div().font_weight(FontWeight::SEMIBOLD).child("natter"))
            .child(
                div()
                    .text_xs()
                    .text_color(theme.muted_foreground)
                    .child("GPUI frontend"),
            )
            .child(div().flex_1())
            .children(model.map(|m| div().text_xs().text_color(theme.muted_foreground).child(m)))
            .child(div().text_xs().text_color(theme.muted_foreground).child(connection))
    }

    fn render_transcript(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let view = cx.entity().downgrade();
        // The scroller's own gap between rows is 32 px, sized for message
        // cards; chat bubbles read as one conversation at a few pixels.
        let mut row_style = StyleRefinement::default();
        row_style.padding.bottom = Some(px(4.).into());
        let scroller = MessageScroller::new("transcript", self.scroller.clone(), move |index, _, cx| {
            let row = view
                .upgrade()
                .and_then(|view| view.read(cx).mirror.rows().get(index).cloned());
            match row {
                Some(turn) => render_row(turn, cx).into_any_element(),
                None => div().into_any_element(),
            }
        });
        div()
            .id("transcript-area")
            .test_support()
            .flex_1()
            .min_h_0()
            // Clicking the conversation takes focus off the message field, so
            // Space talks again.
            .on_mouse_down(
                MouseButton::Left,
                cx.listener(|this, _, window, cx| {
                    window.focus(&this.focus, cx);
                }),
            )
            .child(scroller.with_row_style(row_style).size_full())
    }

    fn render_approval(&self, card: &ApprovalCard, queued: usize, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = cx.theme();
        let decide = |decision: PermissionDecision, request_id: String| {
            cx.listener(move |this, _, _, _| {
                // The id of the card that was on screen, and only that one.
                this.host.send(HostCommand::Decide {
                    request_id: request_id.clone(),
                    decision,
                });
            })
        };
        v_flex()
            .mx_4()
            .p_3()
            .gap_2()
            .rounded_lg()
            .border_1()
            .border_color(theme.warning)
            .bg(theme.warning.opacity(0.08))
            .child(
                h_flex()
                    .gap_2()
                    .child(
                        div()
                            .font_weight(FontWeight::SEMIBOLD)
                            .child(format!("{} needs your approval", card.title)),
                    )
                    .when(queued > 0, |row| {
                        row.child(
                            div()
                                .text_xs()
                                .text_color(theme.muted_foreground)
                                .child(format!("+{queued} more")),
                        )
                    }),
            )
            .child(div().text_sm().line_clamp(3).child(card.summary.clone()))
            .child(
                // No keyboard shortcut for any of these, deliberately: an
                // approval is always a pointed-at choice (ADR 0015).
                h_flex()
                    .gap_2()
                    .child(
                        Button::new("allow-once")
                            .primary()
                            .label("Allow once")
                            .on_click(decide(PermissionDecision::AllowOnce, card.request_id.clone())),
                    )
                    .child(
                        Button::new("allow-always")
                            .label("Always allow")
                            .on_click(decide(PermissionDecision::AllowAlways, card.request_id.clone())),
                    )
                    .child(
                        Button::new("deny")
                            .danger()
                            .label("Deny")
                            .on_click(decide(PermissionDecision::Deny, card.request_id.clone())),
                    )
                    .child(
                        div()
                            .text_xs()
                            .text_color(theme.muted_foreground)
                            .child("or say yes / no"),
                    ),
            )
    }

    fn render_status(&self, frame: &ViewFrame, cx: &mut Context<Self>) -> impl IntoElement {
        let theme = cx.theme();
        let (label, tone) = presentation::status(frame);
        let tint = match tone {
            Tone::Neutral => theme.muted,
            Tone::Approval => theme.warning.opacity(0.35),
            Tone::Listening => theme.success.opacity(0.25),
            Tone::Speaking => theme.info.opacity(0.25),
            Tone::Failed => theme.danger.opacity(0.35),
        };
        h_flex()
            .px_4()
            .child(div().px_3().py_1().rounded_full().bg(tint).text_sm().child(label))
            .child(div().flex_1())
            .child(
                Button::new("barge-in")
                    .ghost()
                    .label(format!("Barge-in: {} (⌘B)", frame.barge_in.display_name()))
                    .on_click(cx.listener(|this, _, window, cx| this.toggle_barge_in(&ToggleBargeIn, window, cx))),
            )
    }

    fn render_controls(&self, frame: &ViewFrame, cx: &mut Context<Self>) -> impl IntoElement {
        let running = frame.status.is_running();
        let draft_empty = self.input.read(cx).value().trim().is_empty();
        let start_stop = if running {
            Button::new("start-stop")
                .danger()
                .label("Stop")
                .on_click(cx.listener(|this, _, _, _| this.host.send(HostCommand::Stop {})))
        } else {
            Button::new("start-stop")
                .primary()
                .label("Start")
                .on_click(cx.listener(|this, _, _, _| this.host.send(HostCommand::Start {})))
        };
        v_flex()
            .px_4()
            .pb_3()
            .gap_2()
            .child(
                h_flex()
                    .gap_2()
                    .child(start_stop)
                    .when(frame.mic_mode.is_gated(), |row| row.child(self.render_talk(frame, cx)))
                    .child(
                        Button::new("send-now")
                            .label("Send Now")
                            .disabled(!running)
                            .on_click(cx.listener(|this, _, _, _| this.host.send(HostCommand::SendNow {}))),
                    )
                    .child(
                        Button::new("interrupt")
                            .warning()
                            .label("Interrupt")
                            .disabled(!frame.status.can_interrupt())
                            .on_click(cx.listener(|this, _, _, _| this.host.send(HostCommand::Interrupt {}))),
                    ),
            )
            .child(
                h_flex()
                    .gap_2()
                    .child(div().flex_1().child(Input::new(&self.input).id("message")))
                    .child(
                        Button::new("send")
                            .primary()
                            .label("Send")
                            .disabled(draft_empty)
                            .on_click(cx.listener(|this, _, window, cx| this.send_typed(window, cx))),
                    ),
            )
    }

    fn render_talk(&self, frame: &ViewFrame, cx: &mut Context<Self>) -> AnyElement {
        let label = presentation::talk_label(frame.mic_mode, frame.mic_open);
        let running = frame.status.is_running();
        if frame.mic_mode == natter_host_proto::MicMode::PushToTalk {
            // Held, not clicked: press opens the mic, release (anywhere) sends.
            let theme = cx.theme();
            div()
                .id("talk")
                .test_support()
                .px_3()
                .py_1()
                .rounded_md()
                .border_1()
                .border_color(if frame.mic_open { theme.danger } else { theme.border })
                .text_color(if frame.mic_open { theme.danger } else { theme.foreground })
                .when(!running, |d| d.opacity(0.5))
                .child(label)
                .on_mouse_down(MouseButton::Left, cx.listener(|this, _, _, _| this.talk_down()))
                .on_mouse_up(MouseButton::Left, cx.listener(|this, _, _, _| this.talk_up()))
                .on_mouse_up_out(MouseButton::Left, cx.listener(|this, _, _, _| this.talk_up()))
                .into_any_element()
        } else {
            let button = Button::new("talk")
                .label(label)
                .disabled(!running)
                .on_click(cx.listener(|this, _, _, _| this.host.send(HostCommand::MicToggle {})));
            if frame.mic_open {
                button.danger().into_any_element()
            } else {
                button.into_any_element()
            }
        }
    }
}

impl ChatView {
    fn render_sidebar(&self, sidebar: &Sidebar, cx: &mut Context<Self>) -> AnyElement {
        let theme = cx.theme();
        let (panel, border, accent, accent_text, muted) = (
            theme.sidebar,
            theme.sidebar_border,
            theme.sidebar_accent,
            theme.sidebar_accent_foreground,
            theme.muted_foreground,
        );
        let rows: Vec<_> = sidebar
            .conversations
            .iter()
            .map(|conversation| {
                let selected = sidebar.selected_id.as_deref() == Some(conversation.id.as_str());
                let id = conversation.id.clone();
                div()
                    .id(SharedString::from(format!("conversation-{}", conversation.id)))
                    .test_support()
                    .mx_2()
                    .px_2()
                    .py_1()
                    .rounded_md()
                    .cursor_pointer()
                    .text_sm()
                    .overflow_hidden()
                    .whitespace_nowrap()
                    .text_ellipsis()
                    .when(selected, |row| row.bg(accent).text_color(accent_text))
                    .when(!selected, |row| row.hover(|style| style.bg(accent.opacity(0.5))))
                    .when(conversation.titling, |row| row.text_color(muted))
                    .child(if conversation.titling {
                        "Naming…".to_string()
                    } else {
                        conversation.title.clone()
                    })
                    .on_click(cx.listener(move |this, _, _, _| this.host.send(HostCommand::Select { id: id.clone() })))
            })
            .collect();
        v_flex()
            .w(px(220.))
            .h_full()
            .flex_none()
            .bg(panel)
            .border_r_1()
            .border_color(border)
            .child(
                h_flex().px_3().py_2().child(
                    Button::new("new-chat")
                        .label("New Chat")
                        .on_click(cx.listener(|this, _, _, _| this.host.send(HostCommand::NewConversation {}))),
                ),
            )
            .child(
                v_flex()
                    .id("conversations")
                    .flex_1()
                    .gap_1()
                    .overflow_y_scroll()
                    .children(rows),
            )
            .into_any_element()
    }
}

fn render_row(turn: ChatTurn, cx: &App) -> impl IntoElement {
    let theme = cx.theme();
    let text = if turn.role == Role::Assistant && !turn.is_complete {
        format!("{}▍", turn.text)
    } else {
        turn.text
    };
    let row = h_flex().w_full().px_4().py_1();
    match turn.role {
        Role::User => row.justify_end().child(
            div()
                .max_w(relative(0.65))
                .px_3()
                .py_2()
                .rounded_lg()
                .bg(theme.primary)
                .text_color(theme.primary_foreground)
                .child(text),
        ),
        Role::Assistant => row.justify_start().child(
            div()
                .max_w(relative(0.65))
                .px_3()
                .py_2()
                .rounded_lg()
                .bg(theme.secondary)
                .text_color(theme.secondary_foreground)
                .child(text),
        ),
        Role::Notice => row.justify_center().child(
            div()
                .px_2()
                .rounded_full()
                .bg(theme.muted)
                .text_xs()
                .text_color(theme.muted_foreground)
                .child(text),
        ),
    }
}

impl Render for ChatView {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let frame = self.mirror.frame().cloned();
        let placeholder = frame
            .as_ref()
            .map_or("Type a message…", |f| presentation::input_placeholder(&f.status));
        if placeholder != self.placeholder {
            self.placeholder = placeholder;
            self.input
                .update(cx, |input, cx| input.set_placeholder(placeholder, window, cx));
        }
        let theme = cx.theme();
        let (background, foreground, danger) = (theme.background, theme.foreground, theme.danger);

        let sidebar = self.sidebar.clone().map(|sidebar| self.render_sidebar(&sidebar, cx));
        let mut root = v_flex().flex_1().h_full().min_w_0().child(self.render_header(cx));
        if self.swapping() {
            // No frame of the old conversation under the new selection: the
            // detail pane waits for the new engine's first frame.
            let muted = cx.theme().muted_foreground;
            root = root.child(
                div()
                    .id("opening")
                    .test_support()
                    .flex_1()
                    .flex()
                    .items_center()
                    .justify_center()
                    .text_color(muted)
                    .child("Opening…"),
            );
            return h_flex()
                .size_full()
                .bg(background)
                .text_color(foreground)
                .track_focus(&self.focus)
                .key_context("NatterChat")
                .children(sidebar)
                .child(root);
        }
        root = root.child(self.render_transcript(cx));

        if let Connection::Gone(reason) = &self.connection {
            root = root.child(
                div()
                    .mx_4()
                    .my_2()
                    .px_3()
                    .py_2()
                    .rounded_md()
                    .bg(danger.opacity(0.15))
                    .child(format!("{reason} — quit and relaunch natter-gpui to start a new one")),
            );
        }
        if let Some(frame) = frame {
            if let Some(card) = frame.approvals.first() {
                root = root.child(self.render_approval(card, frame.approvals.len() - 1, cx));
            }
            let muted = cx.theme().muted_foreground;
            root = root
                .child(
                    div()
                        .px_4()
                        .h(px(22.))
                        .text_sm()
                        .text_color(muted)
                        .overflow_hidden()
                        .whitespace_nowrap()
                        .text_ellipsis()
                        .child(frame.partial_text.clone()),
                )
                .child(self.render_status(&frame, cx))
                .child(self.render_controls(&frame, cx));
        }
        h_flex()
            .size_full()
            .bg(background)
            .text_color(foreground)
            .track_focus(&self.focus)
            .key_context("NatterChat")
            .on_key_down(cx.listener(Self::on_key_down))
            .on_key_up(cx.listener(Self::on_key_up))
            .on_action(cx.listener(Self::toggle_barge_in))
            .children(sidebar)
            .child(root)
    }
}
