/// Typed flight recorder (ADR 0006). What is here after PR 0.3:
/// `RecordedEvent` + `EventKind` (the migration case `.raw(String)` first;
/// typed kinds are added one log family per PR), `TraceSink` with
/// `LegacyProseSink` (renders today's exact `"%8.2f <text>"` lines so the
/// verify scripts stay green), `JSONLSink` (one object per line, opt-in),
/// `InMemorySink`, `MultiSink`, and `FlightRecorder`. Still to come per the
/// verification design §2: per-session `JSONLFileSink` with retention, the
/// `Transcript` wrapper with a sha for `RedactingSink`, and `TraceInvariants`.
/// Depends on Support and Protocol only; reads no environment — paths come
/// from `NatterSupport.TraceConfig`.
public enum NatterTraceModule {
    public static let version = 1
}
