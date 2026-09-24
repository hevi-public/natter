//! natter-gpui: a Rust/GPUI window over the Swift engine (ADR 0015).
//!
//! The engine runs in a `NatterHost` child process, which keeps everything
//! audio-, agent- and approval-shaped in Swift. This process only draws, and
//! turns clicks and keys into `HostCommand`s. Any arguments are passed to
//! `NatterHost` unchanged (`--mic ptt`, `--resume <id>`, `--engine apple`, …).

use gpui_kit::component::Root;
use gpui_kit::*;
use natter_gpui::{Quit, chat::ChatView, host::HostProcess};

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let (link, host, events) = match HostProcess::spawn(args) {
        Ok(started) => started,
        Err(error) => {
            eprintln!("natter-gpui: {error}");
            std::process::exit(1);
        }
    };
    eprintln!(
        "natter-gpui: engine {} (pid {}), data in {}",
        host.binary.display(),
        host.pid,
        host.data_dir.display()
    );

    gpui_kit::application().run(move |cx| {
        gpui_kit::init(cx);
        natter_gpui::bind_keys(cx);
        cx.on_action(|_: &Quit, cx| cx.quit());
        cx.on_window_closed(|cx, _| cx.quit()).detach();
        cx.spawn(async move |cx| {
            let options = WindowOptions {
                window_bounds: Some(WindowBounds::Windowed(Bounds {
                    origin: point(px(120.), px(120.)),
                    size: size(px(900.), px(640.)),
                })),
                titlebar: Some(TitlebarOptions {
                    title: Some("natter — GPUI".into()),
                    ..Default::default()
                }),
                ..Default::default()
            };
            cx.open_window(options, |window, cx| {
                let view = cx.new(|cx| ChatView::new(link, events, window, cx));
                cx.new(|cx| Root::new(view, window, cx))
            })
            .expect("failed to open the window");
        })
        .detach();
    });
}
