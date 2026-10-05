import Foundation
import NatterDisplay
import NatterProtocol

// The stateless MCP subprocess `claude` launches over `--mcp-config`
// (ADR 0018 decision 1: "a stateless `natter display-mcp` subcommand" — this
// phase ships it as its own executable, `natter-display-mcp`, rather than a
// subcommand of `natter`, because the launch flags need a fixed path they
// can hand `--mcp-config` without depending on NatterComposition; see
// `NatterAgent/ClaudeCLIHarness.swift` and this module's README).
//
// Reads `NATTER_DISPLAY_SOCKET`/`NATTER_DISPLAY_TOKEN` from the process
// environment — the one place in this executable that is allowed to, since
// a spawned subprocess's env is how the app hands it the one-time token
// (`scripts/check-architecture.py` rule 6 confines
// `ProcessInfo.processInfo.environment` to `NatterSupport` and "an
// executable's main"; this target's lowercase name keeps it outside the
// rule's `Sources/Natter*` walk the same way `natter`'s own main is).
//
// Stateless and reconnects per call (ADR 0018 consequences): missing env
// still answers `initialize`/`tools/list` so the CLI's startup handshake
// never fails on a misconfigured launch, and only `tools/call` reports
// "display unavailable: not configured".

let socketPath = ProcessInfo.processInfo.environment["NATTER_DISPLAY_SOCKET"]
let token = ProcessInfo.processInfo.environment["NATTER_DISPLAY_TOKEN"]
let wireLogPath = ProcessInfo.processInfo.environment["NATTER_DISPLAY_WIRE_LOG"]

let wireLog: FileHandle? = wireLogPath.flatMap { path in
    if !FileManager.default.fileExists(atPath: path) {
        FileManager.default.createFile(atPath: path, contents: nil)
    }
    return FileHandle(forWritingAtPath: path)
}

func logWireLine(_ prefix: String, _ data: Data) {
    guard let wireLog, let text = String(data: data, encoding: .utf8) else { return }
    wireLog.write(Data("\(prefix) \(text)\n".utf8))
}

let sender: DisplayMCPServer.Sender
let presenter: DisplayMCPServer.Presenter
let shower: DisplayMCPServer.Shower
if let socketPath, let token {
    let client = DisplaySocketClient(socketPath: socketPath, token: token)
    sender = { command in client.send(command) }
    // A presentation is answered when its narration ends, so its socket read
    // waits far longer than show_diff's (natter#204).
    presenter = { script in
        client.present(script, timeout: PresentationLimits.helperSocketTimeout)
    }
    // A canvas show (natter#206 phase B) is answered at once, like show_diff.
    shower = { command, panel in client.send(command, panel: panel) }
} else {
    sender = { _ in .error("display unavailable: not configured") }
    presenter = { _ in .error("display unavailable: not configured") }
    shower = { _, _ in .error("display unavailable: not configured") }
}

let server = DisplayMCPServer(sender: sender, presenter: presenter, shower: shower)

// A blocking read loop over stdin, one line at a time — the same shape as
// every other line-oriented stdio protocol in this codebase
// (`NatterAgent/LineSplitter.swift`), except this process has nothing else
// to do while it waits, so there is no reason to hop onto Dispatch for it.
//
// Sequential, so while a `present` call waits (up to the app's 120 s cap)
// nothing else on stdin is read. Checked against CLI 2.1.274 on 2026-09-28:
// during a 150 s call the CLI sent nothing at all, no ping; after an
// interrupt it sends `notifications/cancelled` (no reply needed) and can send
// the next `tools/call` at once. That next call waits here until the app has
// answered the cancelled one, which the app does at the barge-in itself,
// before it interrupts the agent (`VoiceSession.bargeIn`).
while let line = readLine(strippingNewline: true) {
    guard let lineData = line.data(using: .utf8) else { continue }
    logWireLine("<", lineData)
    guard let responseData = await server.handle(line: lineData) else { continue }
    logWireLine(">", responseData)
    FileHandle.standardOutput.write(responseData)
    FileHandle.standardOutput.write(Data([0x0A]))
}
