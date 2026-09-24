//! The `NatterHost` child process: finding it, starting it, and the two
//! threads that move lines over its pipes (ADR 0015).
//!
//! Anonymous pipes only: the child's stdin and stdout, which nothing but this
//! process holds. Never a named socket or FIFO, which any process of this
//! user could open, including the gated agent's own Bash.

use std::{
    env,
    io::{BufRead, BufReader, Write},
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::mpsc,
    thread,
};

use futures::channel::mpsc::{UnboundedReceiver, unbounded};
use natter_host_proto::{HostCommand, HostMessage};

pub enum HostEvent {
    Message(HostMessage),
    /// A line that is not a host message. The host keeps its stdout clean,
    /// so this is a bug to report, not a frame to guess at.
    Unreadable(String),
    /// The host closed its output: it has exited or is about to.
    Closed,
}

/// The command half of the connection: all the view ever does is send. The
/// receiving end is the writer thread in production and the test itself in
/// `tests/ui.rs`.
pub struct HostLink {
    commands: mpsc::Sender<Option<HostCommand>>,
}

impl HostLink {
    /// A link and what it delivers: `Some(command)` per send, `None` when the
    /// pipe should close.
    pub fn new() -> (HostLink, mpsc::Receiver<Option<HostCommand>>) {
        let (commands, queued) = mpsc::channel();
        (HostLink { commands }, queued)
    }

    pub fn send(&self, command: HostCommand) {
        let _ = self.commands.send(Some(command));
    }

    /// Asks the host to stop the engine and exit, then closes the pipe. The
    /// host owns the shutdown sequence (it refuses every parked ask and exits
    /// within 3 s); nothing here waits for it.
    pub fn shut_down(&self) {
        self.send(HostCommand::Shutdown {});
        let _ = self.commands.send(None);
    }
}

/// The running `NatterHost`, for the log line.
pub struct HostProcess {
    pub pid: u32,
    pub binary: PathBuf,
    pub data_dir: PathBuf,
}

impl HostProcess {
    /// Starts the host with `args` (`NatterHost`'s own flags) and returns the
    /// link to it and the stream of what it says.
    pub fn spawn(args: Vec<String>) -> Result<(HostLink, HostProcess, UnboundedReceiver<HostEvent>), String> {
        let repo =
            repo_root().ok_or("not inside a natter checkout (no Package.swift above this binary or directory)")?;
        let binary = locate_binary(&repo)?;
        let data_dir = data_dir()?;

        let mut command = Command::new(&binary);
        command.args(&args);
        if !args.iter().any(|arg| arg == "--workspace") {
            // What the SwiftUI app defaults to (`AppModel.withDefaultWorkspace`):
            // the checkout, so claude's session store is keyed the same way.
            command.arg("--workspace").arg(&repo);
        }
        // Its own stores and log: never Natter.app's `conversations.json` or
        // flight recorder (ADR 0015 §7). Inherited overrides still win.
        for (key, file) in [
            ("NATTER_CONVERSATIONS_FILE", "conversations.json"),
            ("NATTER_PREFERENCES_FILE", "preferences.json"),
            ("NATTER_PERMISSIONS_FILE", "tool-permissions.json"),
            ("NATTER_DEBUG_LOG", "engine-debug.log"),
        ] {
            if env::var_os(key).is_none() {
                command.env(key, data_dir.join(file));
            }
        }
        let mut child = command
            .current_dir(&repo)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::inherit())
            .spawn()
            .map_err(|error| format!("could not start {}: {error}", binary.display()))?;
        let pid = child.id();
        let stdin = child.stdin.take().expect("stdin is piped");
        let stdout = child.stdout.take().expect("stdout is piped");

        let (events, received) = unbounded();
        thread::Builder::new()
            .name("natter-host-reader".into())
            .spawn(move || {
                for line in BufReader::new(stdout).lines() {
                    let Ok(line) = line else { break };
                    let event = match serde_json::from_str::<HostMessage>(&line) {
                        Ok(message) => HostEvent::Message(message),
                        Err(error) => HostEvent::Unreadable(format!("{error}: {line}")),
                    };
                    if events.unbounded_send(event).is_err() {
                        return;
                    }
                }
                let _ = events.unbounded_send(HostEvent::Closed);
            })
            .map_err(|error| error.to_string())?;

        // `None` closes the pipe; so does this process exiting, which is what
        // makes a crashed frontend a clean `inputClosed` on the other side.
        let (link, queued) = HostLink::new();
        thread::Builder::new()
            .name("natter-host-writer".into())
            .spawn(move || {
                let mut stdin = Some(stdin);
                for command in queued {
                    match (command, stdin.as_mut()) {
                        (Some(command), Some(pipe)) => {
                            if pipe
                                .write_all(command.line().as_bytes())
                                .and_then(|()| pipe.flush())
                                .is_err()
                            {
                                stdin = None;
                            }
                        }
                        (None, _) => stdin = None,
                        (Some(_), None) => {}
                    }
                }
            })
            .map_err(|error| error.to_string())?;

        // Reap it, so a host that exits first does not linger as a zombie.
        thread::spawn(move || {
            let _ = child.wait();
        });

        Ok((link, HostProcess { pid, binary, data_dir }, received))
    }
}

/// The natter checkout: the first directory above this executable, or else
/// above the working directory, that holds `Package.swift` and
/// `Sources/NatterHost`.
fn repo_root() -> Option<PathBuf> {
    let starts = [env::current_exe().ok(), env::current_dir().ok()];
    starts.into_iter().flatten().find_map(|start| {
        start
            .ancestors()
            .find(|dir| dir.join("Package.swift").is_file() && dir.join("Sources/NatterHost").is_dir())
            .map(Path::to_path_buf)
    })
}

/// `NATTER_HOST_BIN`, or the newest `NatterHost` the checkout has built. Both
/// SwiftPM layouts are looked at: `.build/debug` (the native build system,
/// what CI and the probes use) and `.build/out/Products/Debug` (Swift Build,
/// the default of the Swift 6.4 toolchain).
fn locate_binary(repo: &Path) -> Result<PathBuf, String> {
    if let Some(explicit) = env::var_os("NATTER_HOST_BIN") {
        return Ok(PathBuf::from(explicit));
    }
    let candidates = [
        ".build/debug/NatterHost",
        ".build/out/Products/Debug/NatterHost",
        ".build/release/NatterHost",
        ".build/out/Products/Release/NatterHost",
    ];
    candidates
        .iter()
        .map(|relative| repo.join(relative))
        .filter_map(|path| Some((path.metadata().ok()?.modified().ok()?, path)))
        .max_by_key(|(modified, _)| *modified)
        .map(|(_, path)| path)
        .ok_or_else(|| {
            format!(
                "no NatterHost under {} — build it first: swift build --build-system native --product NatterHost",
                repo.display()
            )
        })
}

/// `~/Library/Application Support/Natter-GPUI`, or `NATTER_GPUI_DATA`.
fn data_dir() -> Result<PathBuf, String> {
    let dir = match env::var_os("NATTER_GPUI_DATA") {
        Some(dir) => PathBuf::from(dir),
        None => {
            let home = env::var_os("HOME").ok_or("HOME is not set")?;
            PathBuf::from(home).join("Library/Application Support/Natter-GPUI")
        }
    };
    std::fs::create_dir_all(&dir).map_err(|error| format!("could not create {}: {error}", dir.display()))?;
    Ok(dir)
}
