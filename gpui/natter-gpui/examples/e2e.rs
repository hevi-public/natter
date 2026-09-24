//! End to end, headless: the real chat view driving a real `NatterHost`
//! (`--headless`: null audio, real `claude`), by clicking its own buttons.
//! The GPUI twin of `scripts/verify-host.sh`, and like it, needs `claude` to
//! be installed and signed in.
//!
//!     cargo run -p natter-gpui --example e2e -- <screenshot-dir>
//!
//! 1. Start; wait for Listening.
//! 2. Type a question, click Send; wait for a completed assistant row.
//! 3. Ask for a file write; wait for the approval card; click Deny; wait for
//!    the turn to finish; check the file does not exist.
//! 4. New Chat; wait for the new, empty conversation's view. Click the first
//!    conversation in the sidebar; wait for its transcript to come back.
//! 5. Shut down; check the host process exits.
//!
//! Screenshots of each step go to <screenshot-dir>. Exit status 0 = all held.

use std::{
    cell::RefCell,
    path::{Path, PathBuf},
    rc::Rc,
    sync::Arc,
    time::{Duration, Instant},
};

use gpui_kit::assets::Assets;
use gpui_kit::component::Root;
use gpui_kit::test::TestWindowExt;
use gpui_kit::{AnyWindowHandle, AppContext as _, Entity, HeadlessAppContext, px, size};
use natter_gpui::chat::ChatView;
use natter_gpui::host::HostProcess;
use natter_host_proto::{ChatStatus, Role};

struct Run {
    // Declared (so dropped) before `cx`: gpui's leak check fails the run if an
    // entity handle outlives its app.
    view: Entity<ChatView>,
    cx: HeadlessAppContext,
    window: AnyWindowHandle,
    shots: PathBuf,
    started: Instant,
}

impl Run {
    fn say(&self, text: &str) {
        println!("[e2e] t+{:5.1}s {text}", self.started.elapsed().as_secs_f64());
    }

    /// Pumps the app until `done` holds for the view, or fails after `timeout`.
    fn wait(&mut self, what: &str, timeout: Duration, done: impl Fn(&ChatView) -> bool) {
        let deadline = Instant::now() + timeout;
        loop {
            self.cx.run_until_parked();
            let (ok, gone) = self.cx.update(|cx| {
                let view = self.view.read(cx);
                (done(view), view.engine_gone().map(str::to_string))
            });
            if ok {
                self.say(what);
                return;
            }
            if let Some(reason) = gone {
                self.fail(&format!("waiting for {what}: {reason}"));
            }
            if Instant::now() > deadline {
                self.fail(&format!("no {what} within {}s", timeout.as_secs()));
            }
            std::thread::sleep(Duration::from_millis(50));
        }
    }

    fn act(&mut self, action: impl FnOnce(&mut gpui_kit::Window, &mut gpui_kit::App)) {
        self.cx
            .update_window(self.window, |_, window, cx| {
                window.render_frame(cx);
                action(window, cx);
            })
            .unwrap();
        self.cx.run_until_parked();
    }

    fn shoot(&mut self, name: &str) {
        self.cx
            .update_window(self.window, |_, window, _| window.refresh())
            .unwrap();
        self.cx.run_until_parked();
        let path = self.shots.join(format!("e2e-{name}.png"));
        self.cx
            .capture_screenshot(self.window)
            .expect("Metal rendering")
            .save(&path)
            .expect("write png");
        self.say(&format!("screenshot {}", path.display()));
    }

    fn fail(&self, text: &str) -> ! {
        println!("[e2e] FAIL: {text}");
        std::process::exit(1);
    }
}

fn status(view: &ChatView) -> Option<&ChatStatus> {
    view.frame().map(|frame| &frame.status)
}

fn main() {
    let shots = PathBuf::from(std::env::args().nth(1).unwrap_or_else(|| "e2e".into()));
    std::fs::create_dir_all(&shots).unwrap();
    let workspace = std::env::temp_dir().join(format!("natter-gpui-e2e-{}", std::process::id()));
    std::fs::create_dir_all(&workspace).unwrap();
    // Private stores, so no standing rule on this Mac can auto-allow the ask.
    let data = workspace.join("data");
    // SAFETY: single-threaded here, before the host or any thread is started.
    unsafe { std::env::set_var("NATTER_GPUI_DATA", &data) };

    let args = [
        "--headless",
        "--capability",
        "read-only",
        "--cues",
        "off",
        "--mic",
        "toggle",
        "--barge-in",
        "off",
    ]
    .into_iter()
    .map(String::from)
    .chain(["--workspace".into(), workspace.display().to_string()])
    .collect();
    let (link, host, events) = HostProcess::spawn(args).unwrap_or_else(|error| {
        println!("[e2e] FAIL: {error}");
        std::process::exit(1)
    });
    println!("[e2e] engine {} pid {}", host.binary.display(), host.pid);

    let mut cx = HeadlessAppContext::with_platform(
        gpui_kit::platform::current_platform(true).text_system(),
        Arc::new(Assets),
        gpui_kit::platform::current_headless_renderer,
    );
    cx.update(gpui_kit::init);
    cx.update(natter_gpui::bind_keys);
    let slot: Rc<RefCell<Option<Entity<ChatView>>>> = Rc::default();
    let handle = {
        let slot = slot.clone();
        cx.open_window(size(px(900.), px(640.)), move |window, cx| {
            let view = cx.new(|cx| ChatView::new(link, events, window, cx));
            *slot.borrow_mut() = Some(view.clone());
            cx.new(|cx| Root::new(view, window, cx))
        })
        .expect("a headless window")
    };
    let view = slot.borrow_mut().take().unwrap();
    let mut run = Run {
        view,
        cx,
        window: handle.into(),
        shots,
        started: Instant::now(),
    };

    // 1. Start.
    run.wait("seed frame", Duration::from_secs(10), |v| v.frame().is_some());
    run.act(|window, cx| window.click("start-stop", cx));
    run.wait("listening", Duration::from_secs(60), |v| {
        matches!(status(v), Some(ChatStatus::Listening {}))
    });
    run.shoot("1-listening");

    // 2. A typed turn.
    run.act(|window, cx| {
        window.click("message", cx);
        window.input("What is the capital of France? One short sentence.", cx);
        window.click("send", cx);
    });
    run.wait("completed reply", Duration::from_secs(90), |v| {
        matches!(status(v), Some(ChatStatus::Listening {}))
            && v.rows()
                .iter()
                .any(|r| r.role == Role::Assistant && r.is_complete && !r.text.trim().is_empty())
    });
    let reply = run.cx.update(|cx| {
        run.view
            .read(cx)
            .rows()
            .iter()
            .rev()
            .find(|r| r.role == Role::Assistant)
            .map(|r| r.text.clone())
    });
    run.say(&format!("reply: {reply:?}"));
    run.shoot("2-reply");

    // 3. An approval, denied by clicking the card.
    run.act(|window, cx| {
        window.click("message", cx);
        window.input("Use the Bash tool to run exactly: touch permission-probe.tmp", cx);
        window.click("send", cx);
    });
    run.wait("approval card", Duration::from_secs(90), |v| {
        v.frame().is_some_and(|f| !f.approvals.is_empty())
    });
    run.shoot("3-approval");
    run.act(|window, cx| window.click("deny", cx));
    run.wait("turn finished after deny", Duration::from_secs(90), |v| {
        v.frame()
            .is_some_and(|f| f.approvals.is_empty() && matches!(f.status, ChatStatus::Listening {}))
    });
    run.shoot("4-denied");
    if Path::new(&workspace).join("permission-probe.tmp").exists() {
        run.fail("the denied command ran");
    }
    run.say("denied command did not run");

    // 4. The sidebar: a new conversation, then back to the first.
    let first = run
        .cx
        .update(|cx| run.view.read(cx).sidebar().and_then(|s| s.selected_id.clone()));
    let Some(first) = first else {
        run.fail("no conversation selected")
    };
    run.act(|window, cx| window.click("new-chat", cx));
    run.wait("new conversation shown", Duration::from_secs(20), |v| {
        v.sidebar()
            .is_some_and(|s| s.conversations.len() == 2 && s.selected_id.as_deref() != Some(first.as_str()))
            && !v.swapping()
            && v.rows().is_empty()
    });
    run.shoot("5-new-chat");
    let first_row = gpui_kit::SharedString::from(format!("conversation-{first}"));
    run.act(|window, cx| window.click(first_row, cx));
    run.wait("first conversation back", Duration::from_secs(20), |v| {
        v.frame().and_then(|f| f.conversation_id.as_deref()) == Some(first.as_str())
            && v.rows().iter().any(|r| r.text.contains("Paris"))
    });
    run.shoot("6-switched-back");

    // 5. Quit: the host owns the shutdown and must be gone within its 3 s.
    run.cx
        .update(|cx| run.view.update(cx, |view, _| view.shut_down_engine()));
    run.wait("engine exited", Duration::from_secs(5), |v| v.engine_gone().is_some());
    let running = || {
        std::process::Command::new("kill")
            .args(["-0", &host.pid.to_string()])
            .stderr(std::process::Stdio::null())
            .status()
            .is_ok_and(|status| status.success())
    };
    let deadline = Instant::now() + Duration::from_secs(3);
    while running() && Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(100));
    }
    if running() {
        run.fail("NatterHost still running 3 s after it said it exited");
    }
    run.say("host process gone");
    run.say("PASS");
}
