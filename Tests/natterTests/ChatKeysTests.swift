import Foundation
import Testing
@testable import natter

/// Feeds bytes to a `ChatKeys` and collects what it does.
private struct Terminal {
    var keys = ChatKeys()
    var actions: [ChatKeyAction] = []

    mutating func type(_ text: String, approvalPending: Bool = false) {
        for byte in text.utf8 { feed(.byte(byte), approvalPending: approvalPending) }
    }

    mutating func bytes(_ bytes: [UInt8], approvalPending: Bool = false) {
        for byte in bytes { feed(.byte(byte), approvalPending: approvalPending) }
    }

    mutating func feed(_ input: ChatTerminalInput, approvalPending: Bool = false) {
        actions += keys.feed(input, approvalPending: approvalPending)
    }

    var sent: [String] {
        actions.compactMap { if case .send(let line) = $0 { line } else { nil } }
    }

    /// Every action that is not line editing: what reaches the engine or ends
    /// the session.
    var controls: [ChatKeyAction] {
        actions.filter {
            switch $0 {
            case .write, .writeOnFreshLine, .send: false
            default: true
            }
        }
    }

    static func inLineMode() -> Terminal {
        var terminal = Terminal()
        terminal.type("t")
        terminal.actions.removeAll()
        return terminal
    }
}

/// The keys, as they were before line mode existed (natter#251): each byte
/// does what the old switch in `Chat.swift` made it do, and `t` is the one
/// byte that does something new.
struct ChatKeysKeyModeTests {
    /// The old key loop, byte by byte: the y/a/n check first, then the switch.
    private static func before(_ byte: UInt8) -> [ChatKeyAction] {
        switch Character(UnicodeScalar(byte)).lowercased() {
        case "y": return [.approval(.allowOnce)]
        case "a": return [.approval(.allowAlways)]
        case "n": return [.approval(.deny)]
        default: break
        }
        switch byte {
        case 0x20: return [.micGesture]
        case UInt8(ascii: "b"): return [.cycleBargeIn]
        case 0x0A, 0x0D, UInt8(ascii: "q"): return [.quit]
        default: return []
        }
    }

    @Test("every byte but t does at the keys what it did before line mode existed")
    func everyByteAsBefore() {
        for byte in UInt8.min...UInt8.max where byte != UInt8(ascii: "t") {
            var keys = ChatKeys()
            #expect(keys.feed(.byte(byte), approvalPending: false) == Self.before(byte), "byte \(byte)")
            #expect(keys.mode == .keys, "byte \(byte)")
        }
    }

    @Test("an answer key is an approval at the keys whether or not an ask is parked, as before; the host checks")
    func approvalKeysAtTheKeys() {
        for pending in [false, true] {
            var terminal = Terminal()
            terminal.type("yYaAnN", approvalPending: pending)
            #expect(terminal.actions == [
                .approval(.allowOnce), .approval(.allowOnce), .approval(.allowAlways),
                .approval(.allowAlways), .approval(.deny), .approval(.deny),
            ])
        }
    }

    @Test("t opens line mode, with its prompt on a line of its own")
    func tOpensLineMode() {
        var keys = ChatKeys()
        #expect(keys.feed(.byte(UInt8(ascii: "t")), approvalPending: false) == [.writeOnFreshLine(ChatKeys.prompt)])
        #expect(keys.mode == .line)
    }

    @Test("the quiet after nothing changes nothing")
    func quietAtTheKeys() {
        var keys = ChatKeys()
        #expect(keys.feed(.quiet, approvalPending: true) == [])
        #expect(keys.mode == .keys)
        #expect(!keys.wantsQuiet)
    }
}

/// A line typed in line mode is a message and never an approval answer
/// (natter#251). The keys' `y`/`a`/`n` are approval input, so line mode must
/// not reach them, and a line is not sent while an ask is parked, so the engine's
/// typed channel (`VoiceClient.typed`, which takes a typed "yes" as an answer)
/// cannot take it either.
struct ChatKeysLineIsNeverAnApprovalTests {
    @Test("in line mode no byte is a control: the answer keys, q, b, Space and Return only edit or send the line",
          .tags(.security))
    func noByteIsAControl() {
        var terminal = Terminal.inLineMode()
        terminal.type("y")
        terminal.type("a n q b Yes\n", approvalPending: false)
        terminal.type("yes\r")
        #expect(terminal.controls == [])
        #expect(terminal.sent == ["ya n q b Yes", "yes"])
        #expect(terminal.keys.mode == .line)
    }

    @Test("a line is not sent while an ask is parked, whatever it says; it is kept, and sent once nothing is parked",
          .tags(.security),
          arguments: ["y", "yes", "a", "always", "n", "no", "allow it", "do it", "go ahead", "please summarise the file"])
    func notSentWhileAnAskIsParked(line: String) {
        var terminal = Terminal.inLineMode()
        terminal.type(line + "\n", approvalPending: true)
        #expect(terminal.sent == [], "\(line)")
        #expect(terminal.controls == [], "\(line)")
        #expect(terminal.actions.last == .write("\n" + ChatKeys.approvalWaiting + "\n" + ChatKeys.prompt + line))
        #expect(String(decoding: terminal.keys.line, as: UTF8.self) == line)
        terminal.type("\n", approvalPending: false)
        #expect(terminal.sent == [line])
        #expect(terminal.controls == [])
    }

    @Test("a pasted block in line mode is lines, blank lines and all, and none of it reaches the keys",
          .tags(.security))
    func pasteStaysInLineMode() {
        var terminal = Terminal.inLineMode()
        terminal.type("hello\n\nyes\n\n\nq\ny\r\na\n \n")
        #expect(terminal.sent == ["hello", "yes", "q", "y", "a"])
        #expect(terminal.controls == [])
        #expect(terminal.keys.mode == .line)
    }

    @Test("an Esc followed at once by anything, an arrow or an Alt chord, is swallowed and does not leave line mode",
          .tags(.security))
    func escapeSequencesStay() {
        var terminal = Terminal.inLineMode()
        terminal.bytes([0x1B, UInt8(ascii: "["), UInt8(ascii: "A")])  // up arrow
        terminal.bytes([0x1B, UInt8(ascii: "O"), UInt8(ascii: "B")])  // down arrow, application mode
        terminal.bytes([0x1B, UInt8(ascii: "["), UInt8(ascii: "1"), UInt8(ascii: ";"), UInt8(ascii: "5"), UInt8(ascii: "C")])
        terminal.bytes([0x1B, UInt8(ascii: "y")])  // Alt-y
        terminal.bytes([0x1B, UInt8(ascii: "q")])  // Alt-q
        #expect(terminal.keys.mode == .line)
        #expect(terminal.controls == [])
        #expect(terminal.keys.line == [])
        terminal.type("ok\n")
        #expect(terminal.sent == ["ok"])
    }

    @Test("random input in line mode, without the two ways out, never yields a control, whatever is parked",
          .tags(.security))
    func randomInputNeverAControl() {
        var generator = SeededGenerator(seed: 2026_10_11)
        let alphabet: [UInt8] = Array("yYaAnNqQbBt \n\r[O~1;".utf8) + [0x1B, 0x7F, 0x08, 0x15, 0x09, 0x00, 0x03, 0xC3, 0xA9, 0xF0, 0x9F, 0x98, 0x80, 0xFF]
        for _ in 0..<2000 {
            var terminal = Terminal.inLineMode()
            for _ in 0..<Int.random(in: 1...60, using: &generator) {
                let byte = alphabet.randomElement(using: &generator) ?? 0
                terminal.feed(.byte(byte), approvalPending: Bool.random(using: &generator))
            }
            #expect(terminal.controls == [])
            #expect(terminal.keys.mode == .line)
            #expect(String(validating: terminal.keys.line, as: UTF8.self) != nil, "the line is always whole UTF-8")
        }
    }

    @Test("line mode is left only by Esc alone or by Ctrl-D on an empty line, and then the keys are the keys again")
    func waysOut() {
        var esc = Terminal.inLineMode()
        esc.type("draft")
        esc.bytes([0x1B])
        #expect(esc.keys.wantsQuiet)
        esc.feed(.quiet)
        #expect(esc.keys.mode == .keys)
        #expect(esc.keys.line == [], "the unsent line is dropped")
        #expect(esc.actions.last == .write("\r\u{1B}[2K"))
        esc.type("y")
        #expect(esc.actions.last == .approval(.allowOnce))

        var ctrlD = Terminal.inLineMode()
        ctrlD.type("x")
        ctrlD.bytes([0x04])
        #expect(ctrlD.keys.mode == .line, "Ctrl-D with a line typed does nothing")
        ctrlD.bytes([0x7F, 0x04])
        #expect(ctrlD.keys.mode == .keys)
        #expect(ctrlD.sent == [])
    }
}

/// Editing the line.
struct ChatKeysLineEditingTests {
    @Test("what is typed is echoed after the prompt, and Return sends it trimmed")
    func echoAndSend() {
        var terminal = Terminal.inLineMode()
        terminal.type("  hi there \n")
        #expect(terminal.actions == [
            .write(" "), .write(" "), .write("h"), .write("i"), .write(" "), .write("t"), .write("h"), .write("e"),
            .write("r"), .write("e"), .write(" "), .write("\n"), .send("hi there"),
        ])
    }

    @Test("a blank line sends nothing and stays in line mode")
    func blankSendsNothing() {
        var terminal = Terminal.inLineMode()
        terminal.type("\n   \n\r")
        #expect(terminal.sent == [])
        #expect(terminal.keys.mode == .line)
    }

    @Test("after a send the prompt comes back with the next character, on a line of its own")
    func promptAfterSend() {
        var terminal = Terminal.inLineMode()
        terminal.type("one\n")
        terminal.actions.removeAll()
        terminal.type("tw")
        #expect(terminal.actions == [.writeOnFreshLine(ChatKeys.prompt + "t"), .write("w")])
    }

    @Test("Backspace takes off one whole character, however many bytes it is, and redraws the line")
    func backspace() {
        var terminal = Terminal.inLineMode()
        terminal.type("aé😀")
        terminal.bytes([0x7F])
        #expect(String(decoding: terminal.keys.line, as: UTF8.self) == "aé")
        #expect(terminal.actions.last == .write("\r\u{1B}[2K" + ChatKeys.prompt + "aé"))
        terminal.bytes([0x08, 0x7F, 0x7F])
        #expect(terminal.keys.line == [])
        #expect(terminal.keys.mode == .line, "Backspace on an empty line does not leave it")
    }

    @Test("Ctrl-U clears the line")
    func ctrlU() {
        var terminal = Terminal.inLineMode()
        terminal.type("some words")
        terminal.bytes([0x15])
        #expect(terminal.keys.line == [])
        terminal.type("\n")
        #expect(terminal.sent == [])
    }

    @Test("a character is echoed once all its bytes have come, and a byte that cannot be UTF-8 is dropped")
    func utf8() {
        var terminal = Terminal.inLineMode()
        terminal.bytes([0xF0, 0x9F, 0x98])
        #expect(terminal.actions == [])
        terminal.bytes([0x80])
        #expect(terminal.actions == [.write("😀")])
        terminal.bytes([0xFF, 0x80, 0xC3])  // not a lead, a stray continuation, a lead cut short…
        terminal.type("x")  // …by an ASCII byte, which starts again
        #expect(String(decoding: terminal.keys.line, as: UTF8.self) == "😀x")
        terminal.bytes([0xC0, 0xAF])  // an overlong '/', two bytes
        terminal.bytes([0xE0, 0x80, 0xAF])  // the same in three
        terminal.bytes([0xED, 0xA0, 0x80])  // a surrogate
        #expect(String(decoding: terminal.keys.line, as: UTF8.self) == "😀x")
        #expect(terminal.keys.line == Array("😀x".utf8))
    }

    @Test("control bytes other than the editing keys are ignored")
    func otherControls() {
        var terminal = Terminal.inLineMode()
        terminal.bytes([0x00, 0x01, 0x03, 0x07, 0x09, 0x0B, 0x0C, 0x1A, 0x1C])
        #expect(terminal.actions == [])
        #expect(terminal.keys.line == [])
    }
}
