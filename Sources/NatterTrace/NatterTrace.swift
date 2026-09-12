/// Typed flight recorder: `NatterEvent` (a kind enum with one case per current
/// prose log line, `Transcript` wrapper with a sha for redaction), `TraceSink`
/// with `JSONLFileSink` (per-session files), `LegacyProseSink` (renders today's
/// exact lines so the verify scripts stay green), `InMemorySink`,
/// `RedactingSink`; `TraceInvariants` (session/approval/cue rules). Depends on
/// Support and Protocol only.
///
/// Empty on purpose: the target exists so the dependency graph is enforced
/// before any code moves in (plan Phase 0.2).
public enum NatterTraceModule {
    public static let version = 1
}
