import Foundation
import NatterCues
import Testing

/// `scripts/verify-thinking.sh` re-declares the ladder's constants in bash,
/// because until PR 1.3 they were `private static` members of `ChatEngine` and
/// nothing could read them. The script says so itself: "Mirrors
/// ChatEngine.swift. Named here so each tolerance below says WHICH constant it
/// is checking, and a retune is an edit in one place."
///
/// That comment described an intention, not a mechanism — a retune in Swift
/// would have left the probe measuring the old numbers and reporting a
/// confident, wrong PASS. This suite is the mechanism: it parses the script's
/// own assignments and compares them with `CueTimings.production`. The script
/// now carries a header pointing here.
///
/// Phase 8 (plan §3, 8.5) moved the probe's VERDICT off prose and onto typed
/// JSONL (`scripts/lib/trace.sh`), but the script itself stays: it is the one
/// check that drives a live `claude` process end to end, which this suite's
/// `ManualClock`-driven Swift twin (NatterCuesTests) cannot do. The
/// constants therefore still need mirroring, and this suite still does it.
@Suite("verify-thinking.sh mirror")
struct VerifyThinkingMirrorTests {
    /// The repository's `scripts/verify-thinking.sh`, found relative to this
    /// source file rather than through a bundle resource: the file under test is
    /// the one a developer edits and the gate runs, and a copied resource would
    /// be exactly the drift this suite exists to catch.
    static var scriptURL: URL {
        URL(fileURLWithPath: #filePath)        // Tests/NatterCuesTests/<this>.swift
            .deletingLastPathComponent()       // Tests/NatterCuesTests
            .deletingLastPathComponent()       // Tests
            .deletingLastPathComponent()       // repository root
            .appendingPathComponent("scripts/verify-thinking.sh")
    }

    /// `NAME=<number>` at the start of a line, which is how the script declares
    /// all six. Anything fancier in the script should fail loudly here rather
    /// than be half-understood.
    static func assignments(in script: String) -> [String: Double] {
        var found: [String: Double] = [:]
        for line in script.split(separator: "\n", omittingEmptySubsequences: false) {
            guard let equals = line.firstIndex(of: "="), line.first?.isUppercase == true else { continue }
            let name = String(line[line.startIndex ..< equals])
            let rawValue = String(line[line.index(after: equals)...])
            guard name.allSatisfy({ $0.isUppercase || $0 == "_" }), let value = Double(rawValue)
            else { continue }
            found[name] = value
        }
        return found
    }

    /// The bash name paired with the value `CueTimings.production` gives it, so
    /// the Swift side of the comparison is read off the source of truth and not
    /// re-typed here either.
    static let expected: [(name: String, want: Double)] = [
        ("FIRST_PING", CueTimings.production.thinkingCueFirstPing),
        ("FIRST_REPEAT_AT", CueTimings.production.thinkingCueFirstRepeatAt),
        ("INTERVAL", CueTimings.production.thinkingCueInterval),
        ("LATE_AFTER", CueTimings.production.thinkingCueLateAfter),
        ("LATE_INTERVAL", CueTimings.production.thinkingCueLateInterval),
    ]

    @Test("the probe's re-declared constants equal CueTimings.production",
          arguments: expected)
    func constantsMatch(_ row: (name: String, want: Double)) throws {
        let script = try String(contentsOf: Self.scriptURL, encoding: .utf8)
        let declared = Self.assignments(in: script)
        let value = try #require(declared[row.name],
                                 "\(row.name) is no longer declared in verify-thinking.sh")
        #expect(value == row.want,
                "verify-thinking.sh has \(row.name)=\(value); CueTimings.production says \(row.want)")
    }

    @Test("the probe's compression factor is a factor, and one that reaches the escalation")
    func scaleIsUsable() throws {
        let script = try String(contentsOf: Self.scriptURL, encoding: .utf8)
        let scale = try #require(Self.assignments(in: script)["SCALE"])
        #expect(scale > 0, "a non-positive scale is ignored by the engine's env read")
        #expect(scale <= 1.0, "the probe compresses the ladder; it never stretches it")
        // The script's own reasoning for 0.1: the escalation has to be REACHED
        // inside one unbroken pre-speech think, and those measure ~7 s on that
        // machine. At x0.2 it wanted 9 s and reported INCONCLUSIVE every run.
        let scaled = CueTimings.production.scaled(by: scale)
        #expect(scaled.thinkingCueLateAfter <= 7.0,
                "at x\(scale) the escalation needs \(scaled.thinkingCueLateAfter)s of unbroken think, which the shortest observed one does not clear — the probe will skip")
    }
}
