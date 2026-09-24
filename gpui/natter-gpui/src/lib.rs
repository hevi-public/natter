//! natter-gpui as a library, so the headless UI tests (`tests/ui.rs`) and the
//! screenshot tool (`examples/snapshots.rs`) drive the same view the binary
//! shows.

pub mod chat;
pub mod host;
pub mod presentation;

use gpui_kit::*;

actions!(natter, [ToggleBargeIn, Quit]);

/// The app's key bindings. None of them answers an approval: that is always
/// a pointed-at choice on the card (ADR 0015).
pub fn bind_keys(cx: &mut App) {
    cx.bind_keys([
        KeyBinding::new("cmd-b", ToggleBargeIn, None),
        KeyBinding::new("cmd-q", Quit, None),
    ]);
}
