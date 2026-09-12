---
status: accepted
date: 2026-09-12
deciders: Hevi, with Claude
---
# 0006. Typed flight recorder with per-session JSONL files; a legacy prose sink kept byte-identical until the probes read JSONL

## Context

Today `ChatEngine.log(_:)` writes `"%8.2f <prose>"` lines to one file, `~/Library/Application Support/SpeechChat/engine-debug.log`, shared by every engine in every process (the GUI app and the CLI append to the same file) and deleted at 2 MB on engine start. The verify scripts isolate their verdict by byte offset into that file, so they return confident wrong answers while the app is running (`scripts/dev-loop-prompt.md` forbids trusting `verify-typed.sh`/`verify-session.sh` for exactly this reason; the engine's own comments record two false regressions caused by it). The line formats are an implicit API: every grep pattern in `scripts/verify-*.sh` is a contract nobody checks. The prose also writes what the user said to disk unconditionally.

The principle from the verification design: nothing shared, nothing global — the single log, the static `Earcons`, the scattered `ProcessInfo` reads and the raw `Date()` calls are all the same bug.

## Decision

A `NatterTrace` module with a typed `NatterEvent` (`seq`, `t`, optional `wall`, `session`, `src`, and a `Kind` enum with one case per current prose line, plus a `Transcript` wrapper carrying a sha so redacted traces still support timing and echo analysis). Sinks: `JSONLFileSink` writing **one file per session** under `…/traces/<date>/<session>.jsonl` (retention prunes *other* files; a live file is never deleted), `InMemorySink` for tests, `RedactingSink`, and a `LegacyProseSink` that renders today's exact lines.

The legacy sink stays **byte-identical** to today's output, round-trip tested against `docs/traces/*.log`, until Phase 8 converts the probes to read JSONL. `scripts/check-log-vocabulary.sh` asserts that every grep pattern in the verify scripts appears in a fixture the formatter test asserts against, so the implicit API becomes an explicit one for the duration.

Migration is mechanical: `log()` becomes `recorder.record(.raw(line))` in one PR, then one log family per PR converts `.raw` to typed kinds with a golden test per rendered line. `.note(String)` is the escape hatch and is counted as debt that must only fall.

## Alternatives rejected

- **Keep the prose log and add structured fields to it.** Rejected: it keeps the shared file, the rotation-deletes-evidence behaviour and the grep contract; it fixes nothing that causes false verdicts.
- **Switch the probes to JSONL at the same time as the recorder.** Rejected because the probes are the safety net for the whole migration; changing the net and the code it protects in the same phase leaves no fixed point. The byte-identical sink is the fixed point.
- **Use `os_log`/unified logging.** Rejected: not trivially readable by a shell probe or a test, not per-session, and not attachable to a bug report as a file.
- **Put the recorder in `NatterSupport`.** Considered (the target-architecture doc originally did so); separated into `NatterTrace` because it depends on protocol types (IDs, `DecisionVia`) that `NatterSupport`, a Foundation-only leaf, must not import.

## Consequences

- Tests pass an `InMemorySink` in; no env, no files. Sinks are parameters to every actor, never a global.
- Trace invariants (every ask resolved exactly once, no think cue after turn done, play start/end alternate, no stalls) run in tests, in `natter trace check`, and over field traces.
- The GUI defaults to redacting transcripts unless a settings toggle is on — the privacy fix.
- `verify-typed.sh`/`verify-session.sh` remain untrustworthy while the GUI app runs until Phase 8; `CONVENTIONS.md` §4 carries that rule with a pointer here so it is retired deliberately.
