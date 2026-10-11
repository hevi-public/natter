import Foundation
import NatterProtocol

/// What arrives at `natter chat`'s interactive terminal: a byte, or the quiet
/// after an escape. A terminal sends Esc alone for the Esc key and Esc followed
/// at once by more for an arrow or an Alt chord, so only the quiet that follows
/// tells them apart; the host waits `ChatKeys.escapeQuiet` for it.
enum ChatTerminalInput: Equatable {
    case byte(UInt8)
    case quiet
}

/// What one input does. The host performs these and nothing else.
enum ChatKeyAction: Equatable {
    /// Space: the mic toggle in a gated mode, send-now in open mode.
    case micGesture
    /// `b`: the next barge-in mode.
    case cycleBargeIn
    /// `y`, `a` or `n` at the keys: answers the oldest parked ask, if there is
    /// one (the host checks, as before).
    case approval(PermissionDecision)
    case quit
    /// A line typed in line mode, trimmed. Never produced at the keys.
    case send(String)
    /// Terminal output: an echo, a redraw, a notice.
    case write(String)
    /// The same, on a line of its own: the host ends any line in progress
    /// (a streaming reply) first.
    case writeOnFreshLine(String)
}

/// The interactive terminal's input, as a pure state machine (natter#251), so
/// that what a key does can be tested without a terminal.
///
/// Two modes. At the **keys**, which is where it starts, a byte is a control,
/// exactly as before line mode existed: Space, `b`, `y`/`a`/`n`, and Return or
/// `q` to quit. `t` opens **line mode**: bytes are text, echoed at a `> `
/// prompt; Return sends the line and leaves the prompt open for the next one,
/// Backspace takes off a character, Ctrl-U clears the line, and Esc or Ctrl-D
/// on an empty line goes back to the keys. A blank Return sends nothing.
///
/// A line is never an approval. In line mode no byte reaches the keys' `y`/`a`/`n`,
/// and a line is not sent while an ask is parked: Return then keeps the line and
/// says how to answer. Line mode stays open after a send, so the rest of a
/// pasted block is more lines and never keys. Only Esc and Ctrl-D leave it, and
/// an Esc that is followed at once by anything (an arrow, an Alt chord) does
/// not.
struct ChatKeys {
    enum Mode: Equatable {
        case keys
        case line
    }

    private enum Escape: Equatable {
        case none
        /// An Esc, and nothing yet after it.
        case started
        /// Inside `Esc [ …` or `Esc O …`, up to its final byte.
        case sequence
    }

    static let prompt = "> "
    /// How long the host waits after an Esc before it is taken to be the Esc key.
    static let escapeQuiet: Int32 = 50  // milliseconds
    static let approvalWaiting =
        "[an approval is waiting: Esc closes the line, then y, a or n answers it; this line was not sent]"

    private(set) var mode: Mode = .keys
    /// The line so far, as UTF-8; whole characters only.
    private(set) var line: [UInt8] = []
    /// A character that has begun to arrive and is not complete yet.
    private var partial: [UInt8] = []
    private var escape: Escape = .none
    /// Whether the prompt and the line are on screen as the last thing written.
    private var promptShown = false

    /// The host waits for `escapeQuiet` and feeds `.quiet` if nothing came.
    var wantsQuiet: Bool { escape == .started }

    /// `approvalPending` says whether an ask is parked now. Only line mode's
    /// Return reads it.
    mutating func feed(_ input: ChatTerminalInput, approvalPending: Bool) -> [ChatKeyAction] {
        switch mode {
        case .keys:
            guard case .byte(let byte) = input else { return [] }
            return key(byte)
        case .line:
            return lineInput(input, approvalPending: approvalPending)
        }
    }

    // MARK: Keys

    private mutating func key(_ byte: UInt8) -> [ChatKeyAction] {
        if let decision = approvalDecision(forKey: String(UnicodeScalar(byte))) {
            return [.approval(decision)]
        }
        switch byte {
        case 0x20:
            return [.micGesture]
        case UInt8(ascii: "b"):
            return [.cycleBargeIn]
        case 0x0A, 0x0D, UInt8(ascii: "q"):
            return [.quit]
        case UInt8(ascii: "t"):
            mode = .line
            promptShown = true
            return [.writeOnFreshLine(Self.prompt)]
        default:
            return []
        }
    }

    // MARK: Line mode

    private mutating func lineInput(_ input: ChatTerminalInput, approvalPending: Bool) -> [ChatKeyAction] {
        guard case .byte(let byte) = input else {
            // The quiet after an Esc: it was the Esc key.
            return escape == .started ? leaveLine() : []
        }
        switch escape {
        case .started:
            // Esc and then at once `[` or `O` is an arrow or another key's sequence;
            // Esc and anything else is an Alt chord. Neither leaves the line.
            escape = byte == UInt8(ascii: "[") || byte == UInt8(ascii: "O") ? .sequence : .none
            return []
        case .sequence:
            if (0x40...0x7E).contains(byte) { escape = .none }
            return []
        case .none:
            break
        }
        switch byte {
        case 0x1B:
            escape = .started
            return []
        case 0x0A, 0x0D:
            return submit(approvalPending: approvalPending)
        case 0x7F, 0x08:
            guard !line.isEmpty || !partial.isEmpty else { return [] }
            partial.removeAll()
            removeLastCharacter()
            return redraw()
        case 0x15:  // Ctrl-U
            line.removeAll()
            partial.removeAll()
            return redraw()
        case 0x04:  // Ctrl-D
            return line.isEmpty && partial.isEmpty ? leaveLine() : []
        case 0x00..<0x20:
            return []
        default:
            return text(byte)
        }
    }

    private mutating func submit(approvalPending: Bool) -> [ChatKeyAction] {
        let typed = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return [] }
        if approvalPending {
            promptShown = true
            return [.write("\n" + Self.approvalWaiting + "\n" + Self.prompt + String(decoding: line, as: UTF8.self))]
        }
        line.removeAll()
        partial.removeAll()
        // The prompt comes back with the next character typed, so the reply is
        // printed on a line of its own.
        promptShown = false
        return [.write("\n"), .send(typed)]
    }

    private mutating func text(_ byte: UInt8) -> [ChatKeyAction] {
        partial.append(byte)
        guard let complete = takeCompleteCharacter() else { return [] }
        line.append(contentsOf: complete)
        let echo = String(decoding: complete, as: UTF8.self)
        if promptShown { return [.write(echo)] }
        promptShown = true
        return [.writeOnFreshLine(Self.prompt + String(decoding: line, as: UTF8.self))]
    }

    /// The bytes of `partial` once they are one whole UTF-8 scalar; a byte that
    /// cannot start one, or a scalar cut short by one that cannot continue it, is
    /// dropped.
    private mutating func takeCompleteCharacter() -> [UInt8]? {
        let lead = partial[0]
        let length: Int
        switch lead {
        case 0x00..<0x80: length = 1
        case 0xC2..<0xE0: length = 2
        case 0xE0..<0xF0: length = 3
        case 0xF0..<0xF5: length = 4
        default:
            partial.removeAll()
            return nil
        }
        if partial.count > 1, partial.last! & 0xC0 != 0x80 {
            // Not a continuation byte: what came before is dropped, and this byte
            // starts again.
            let restart = partial.last!
            partial.removeAll()
            return text(restartWith: restart)
        }
        guard partial.count == length else { return nil }
        defer { partial.removeAll() }
        // Overlong forms and surrogates do not decode to the bytes given.
        let scalar = String(decoding: partial, as: UTF8.self)
        return Array(scalar.utf8) == partial ? partial : nil
    }

    private mutating func text(restartWith byte: UInt8) -> [UInt8]? {
        partial = [byte]
        return takeCompleteCharacter()
    }

    private mutating func removeLastCharacter() {
        while let last = line.last, last & 0xC0 == 0x80 { line.removeLast() }
        if !line.isEmpty { line.removeLast() }
    }

    /// The prompt line written again, the old one erased first.
    private mutating func redraw() -> [ChatKeyAction] {
        let current = Self.prompt + String(decoding: line, as: UTF8.self)
        if promptShown { return [.write("\r\u{1B}[2K" + current)] }
        promptShown = true
        return [.writeOnFreshLine(current)]
    }

    private mutating func leaveLine() -> [ChatKeyAction] {
        let erase = promptShown
        self = ChatKeys()
        return erase ? [.write("\r\u{1B}[2K")] : []
    }
}

/// y = allow once, a = always allow, n = deny. nil for anything else.
/// Moved here from `Chat.swift` unchanged (natter#251): the keys and the piped
/// path's bare `y`/`a`/`n` line both read it.
func approvalDecision(forKey key: String) -> PermissionDecision? {
    switch key.lowercased() {
    case "y": return .allowOnce
    case "a": return .allowAlways
    case "n": return .deny
    default: return nil
    }
}
