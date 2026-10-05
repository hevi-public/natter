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
if let socketPath, let token {
    let client = DisplaySocketClient(socketPath: socketPath, token: token)
    sender = { command in client.send(command) }
} else {
    sender = { _ in .error("display unavailable: not configured") }
}

let server = DisplayMCPServer(sender: sender)

// A blocking read loop over stdin, one line at a time — the same shape as
// every other line-oriented stdio protocol in this codebase
// (`NatterAgent/LineSplitter.swift`), except this process has nothing else
// to do while it waits, so there is no reason to hop onto Dispatch for it.
while let line = readLine(strippingNewline: true) {
    guard let lineData = line.data(using: .utf8) else { continue }
    logWireLine("<", lineData)
    guard let responseData = await server.handle(line: lineData) else { continue }
    logWireLine(">", responseData)
    FileHandle.standardOutput.write(responseData)
    FileHandle.standardOutput.write(Data([0x0A]))
}
