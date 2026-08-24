import Foundation

let voiceSystemPrompt = """
You are in a spoken voice conversation. Reply in one to three short sentences \
of plain conversational text. No markdown, no lists, no code blocks, no emoji.
"""

/// A persistent `claude -p` process speaking stream-json over stdin/stdout.
/// One instance = one conversation; context carries across turns.
final class ClaudeStream {
    enum StreamEvent {
        case ready(session: String)
        case delta(String)
        case blockDone
        case toolUse(name: String)
        case turnDone(isError: Bool, message: String?)
        case died(String)
    }

    let events: AsyncStream<StreamEvent>
    private let eventsBuilder: AsyncStream<StreamEvent>.Continuation
    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()

    init(resumeSessionID: String? = nil) throws {
        (events, eventsBuilder) = AsyncStream<StreamEvent>.makeStream()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        var arguments = ["claude", "-p"]
        if let resumeSessionID {
            arguments += ["--resume", resumeSessionID]
        }
        arguments += [
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--include-partial-messages",
            "--verbose",
            "--append-system-prompt", voiceSystemPrompt,
        ]
        process.arguments = arguments
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice

        var buffer = Data()
        let builder = eventsBuilder
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer = Data(buffer[buffer.index(after: newline)...])
                ClaudeStream.parse(line: line, into: builder)
            }
        }
        process.terminationHandler = { process in
            builder.yield(.died("exit status \(process.terminationStatus)"))
        }
        try process.run()
    }

    private static func parse(line: Data, into builder: AsyncStream<StreamEvent>.Continuation) {
        guard !line.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = json["type"] as? String
        else { return }
        switch type {
        case "system":
            if json["subtype"] as? String == "init", let session = json["session_id"] as? String {
                builder.yield(.ready(session: session))
            }
        case "stream_event":
            guard let event = json["event"] as? [String: Any] else { break }
            switch event["type"] as? String {
            case "content_block_delta":
                if let delta = event["delta"] as? [String: Any],
                   delta["type"] as? String == "text_delta",
                   let text = delta["text"] as? String {
                    builder.yield(.delta(text))
                }
            case "content_block_stop":
                // A text block can end mid-turn (e.g. before tool use); flush
                // so its trailing sentence gets spoken without waiting for
                // the whole turn.
                builder.yield(.blockDone)
            case "content_block_start":
                if let block = event["content_block"] as? [String: Any],
                   block["type"] as? String == "tool_use",
                   let name = block["name"] as? String {
                    builder.yield(.toolUse(name: name))
                }
            default:
                break
            }
        case "result":
            builder.yield(.turnDone(
                isError: json["is_error"] as? Bool ?? false,
                message: json["result"] as? String
            ))
        default:
            break
        }
    }

    func send(_ text: String) {
        write([
            "type": "user",
            "message": ["role": "user", "content": [["type": "text", "text": text]]],
        ])
    }

    /// Asks Claude to stop generating the current turn (used on barge-in).
    func interrupt() {
        write([
            "type": "control_request",
            "request_id": UUID().uuidString,
            "request": ["subtype": "interrupt"],
        ])
    }

    private func write(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        stdinPipe.fileHandleForWriting.write(data)
        stdinPipe.fileHandleForWriting.write(Data([0x0A]))
    }

    func shutdown() {
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        try? stdinPipe.fileHandleForWriting.close()
        process.terminate()
    }
}
