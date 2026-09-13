import Foundation
import NatterSupport
import NatterTrace

/// `natter trace <subcommand>` (verification design §2.5, plan §3 PR 8.5).
/// Every subcommand here is a thin wrapper over pure functions in
/// `NatterTrace` (`TraceFile`, `TraceValidation`, `TraceStats`, `TraceQuery`,
/// `LegacyConverter`) — the logic worth testing lives there, under
/// `Tests/NatterTraceTests`, so this file only parses arguments and does I/O.
func runTrace(_ args: [String]) async throws {
    var args = args
    guard !args.isEmpty else {
        throw CLIError(
            "trace: missing subcommand (validate|query|timeline|stats|kinds|convert-legacy)")
    }
    let sub = args.removeFirst()
    switch sub {
    case "validate": try runTraceValidate(args)
    case "query": try runTraceQuery(args)
    case "timeline": try runTraceTimeline(args)
    case "stats": try runTraceStats(args)
    case "kinds": runTraceKinds()
    case "convert-legacy": try runTraceConvertLegacy(args)
    case "help", "-h", "--help": printTraceUsage()
    default:
        throw CLIError("trace: unknown subcommand '\(sub)' (see natter trace help)")
    }
}

func printTraceUsage() {
    print("""
    natter trace <subcommand> — inspect a JSONL flight-recorder trace

      natter trace validate <file.jsonl>
          Schema, `t` monotonic, header (first event is engine.start)
          present. Exits 1 and lists every violation on failure.

      natter trace query [--kind <glob>] [--grep <substring>] <file>
          Prints matching lines, verbatim, from the trace.

      natter trace timeline <file>
          Renders every event through the legacy prose formatter — the same
          bytes LegacyProseSink would have written.

      natter trace stats <file>
          Counts of events per kind, including `.raw` (migration debt;
          CONVENTIONS.md §5).

      natter trace kinds
          Lists every EventKind discriminator this build knows.

      natter trace convert-legacy [--report <unparsed.txt>] <in.log> <out.jsonl>
          Converts a legacy prose trace into JSONL: engine start/stop become
          typed events, everything else becomes `.raw`, lossless by
          construction. Lines with no stamp column are reported, not dropped.
    """)
}

private func loadTrace(_ path: String) throws -> [(line: String, event: RecordedEvent)] {
    let url = URL(fileURLWithPath: path)
    guard FileManager.default.fileExists(atPath: url.path) else {
        throw CLIError("trace: no such file: \(path)")
    }
    do {
        return try TraceFile.readEventsWithLines(from: url)
    } catch {
        throw CLIError("trace: \(path): \(error)")
    }
}

func runTraceValidate(_ args: [String]) throws {
    guard let path = args.first else { throw CLIError("trace validate: missing <file.jsonl>") }
    let rows = try loadTrace(path)
    let violations = TraceValidation.validate(rows.map(\.event))
    guard violations.isEmpty else {
        for violation in violations { fputs("FAIL: \(violation.description)\n", stderr) }
        throw ExitCode(1)
    }
    print("OK: \(rows.count) events, schema valid, t monotonic, header present")
}

func runTraceQuery(_ args: [String]) throws {
    let opts = Options(args)
    guard let path = opts.positional.first else { throw CLIError("trace query: missing <file>") }
    let rows = try loadTrace(path)
    let kindGlob = opts.named["kind"]
    let grep = opts.named["grep"]
    for row in rows where TraceQuery.matches(row.event, kindGlob: kindGlob, grep: grep) {
        print(row.line)
    }
}

func runTraceTimeline(_ args: [String]) throws {
    guard let path = args.first else { throw CLIError("trace timeline: missing <file>") }
    let rows = try loadTrace(path)
    for row in rows {
        print(FlightRecorder.legacyLine(for: row.event), terminator: "")
    }
}

func runTraceStats(_ args: [String]) throws {
    guard let path = args.first else { throw CLIError("trace stats: missing <file>") }
    let rows = try loadTrace(path)
    let summary = TraceStats.compute(rows.map(\.event))
    print("events: \(summary.total)  (.raw: \(summary.rawCount))")
    for entry in summary.perKind {
        print("  \(entry.name): \(entry.count)")
    }
}

func runTraceKinds() {
    for name in EventKind.allKindNames { print(name) }
}

func runTraceConvertLegacy(_ args: [String]) throws {
    let opts = Options(args)
    guard opts.positional.count >= 2 else {
        throw CLIError("trace convert-legacy: needs <in.log> <out.jsonl>")
    }
    let inURL = URL(fileURLWithPath: opts.positional[0])
    let outURL = URL(fileURLWithPath: opts.positional[1])
    guard let text = try? String(contentsOf: inURL, encoding: .utf8) else {
        throw CLIError("trace convert-legacy: cannot read \(inURL.path)")
    }
    let result = LegacyConverter.convert(text)
    try TraceFile.write(result.events, to: outURL)
    print("converted: \(result.report)")
    if let reportPath = opts.named["report"] {
        let body = result.skippedLines.isEmpty
            ? "" : result.skippedLines.joined(separator: "\n") + "\n"
        try body.write(toFile: reportPath, atomically: true, encoding: .utf8)
    } else if !result.skippedLines.isEmpty {
        for line in result.skippedLines { fputs("unparsed: \(line)\n", stderr) }
    }
}

/// `main`'s catch clause prints `error.localizedDescription` and exits 1 for
/// anything thrown — fine for `CLIError`, but `validate`'s "list every
/// violation, still exit 1" shape needs the listing to happen here, before
/// unwinding. This just carries the exit code back to `main` without
/// spilling a second, redundant message.
struct ExitCode: Error {
    let code: Int32
    init(_ code: Int32) { self.code = code }
}
