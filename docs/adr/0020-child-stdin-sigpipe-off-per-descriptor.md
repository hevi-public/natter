---
status: proposed
date: 2026-09-28
deciders: Hevi (to accept), drafted by Claude
---
# 0020. A child's stdin has SIGPIPE turned off on its own descriptor and is written with a throwing call; no process-wide SIGPIPE ignore

## Context

natter#208 (open on 2026-09-28) stopped the trace sinks from raising on a failed write. It switched them from `FileHandle.write(_:)`, the Objective-C API, to `try? write(contentsOf:)`. Its PR body listed three more call sites with the same pattern, all writing to a child process's stdin: `ClaudeOneShot.run` (the prompt), `ClaudeCLIHarness.write` (every `send`, `respond(permission:)` and `interrupt`), and `TTSWorker.generate` (each synthesis request). If the child has died, those writes get EPIPE. The same PR noted that nothing in `Sources` ignores SIGPIPE. It left open whether Foundation's `Pipe` sets `F_SETNOSIGPIPE`, and so whether SIGPIPE would kill the process before the exception could.

That question decides the fix, so it was measured first. Measured on 2026-09-28 (macOS 27, Swift 6.4, the owner's Mac), with scratch programs. Each one spawned `/usr/bin/true` with a `Pipe` as its stdin, waited for it to exit, and then wrote:

| setup | `write(_:)` | `try write(contentsOf:)` |
|---|---|---|
| plain `Pipe`, default SIGPIPE | killed by SIGPIPE (exit 141) | killed by SIGPIPE (exit 141) |
| plain `Pipe`, SIGPIPE ignored process-wide | `NSFileHandleOperationException … Broken pipe` (exit 134) | throws `NSCocoaErrorDomain 512`, underlying EPIPE |
| `F_SETNOSIGPIPE` on the write descriptor | exception (exit 134) | throws, underlying EPIPE |
| write after our own `close()` | exception, "Operation not permitted" (exit 134) | throws "Can not write to FileHandle after it's closed" |

The same programs established four more facts:
- `Pipe` leaves `F_GETNOSIGPIPE` at 0, both before and after `Process.run()`.
- `Process` closes this side's copy of the read end at launch, so once the child exits nothing can read the pipe.
- A bare `NSApplication` leaves SIGPIPE at `SIG_DFL`.
- `Process` resets an ignored SIGPIPE to the default in the child.

In a scratch SwiftPM package, SIGPIPE was also `SIG_DFL` in the swift-testing runner and in its exit-test children.

So on this platform, SIGPIPE is what kills the app. A dead `claude` or TTS worker, followed by one more write, ends the Natter process. `NSApplication` does not intercept SIGPIPE, which is why the app is not protected. Switching to `write(contentsOf:)` alone, the fix #208 used, changes nothing here. Both halves are needed: SIGPIPE off, and a write that throws.

## Decision

Every write to a child process's stdin goes through `NatterSupport.ChildStdin`. It creates the `Pipe`, sets `F_SETNOSIGPIPE` on that pipe's write descriptor, and writes with `write(contentsOf:)`, which throws. A dead reader becomes a Swift error. What that error means is decided by each caller, next to the code that knows:

- **`ClaudeCLIHarness`: dropped.** `AgentHarness` already makes every control write fire-and-forget, and says failure comes back as `.died` (`AgentHarness.swift`). EPIPE means the child's end is closed. For `claude`, that means it has exited, and the termination handler yields `.died`, which the reducer turns into `conversationFailed`. This rests on reasoning, not a test: nothing tested a child that closes its stdin and keeps running. A write after `shutdown()` is dropped too, because the session is over.
- **`ClaudeOneShot`: dropped.** The status and output checks after the write report how the child ended, for example `Failure.exited(3)`. The write error cannot say that.
- **`TTSWorker`: surfaced.** A failed request write calls `fail(_:)`, which throws to every pending waiter. Dropping it would hang in one order: if the worker died before the call, the termination handler has already drained the queue, and nothing ever resumes the new waiter. `SpeechPipeline`'s synthesis stage is serial and awaits `generate`, so that one lost waiter would silence every later sentence. EPIPE also means the worker cannot read the requests queued ahead, so failing all of them is correct and not collateral.

## Alternatives rejected

- **`try? write(contentsOf:)` alone, as in #208.** It fixes the exception but not the signal, as the first row of the table shows. #208 was right for its own case: a full disk fails with ENOSPC, which does not raise SIGPIPE.
- **`signal(SIGPIPE, SIG_IGN)` once, process-wide.** It works. Because `Process` resets the disposition, it would not leak into `claude` or the Python worker. It lost for three reasons:
  1. It would have to be done in every entry point: `NatterApp`, `natter`, the test runners, and any future host. `NatterAgent` and `NatterSpeech` are libraries and cannot assume their host did it. A new executable that forgot would bring the crash back without a sound.
  2. It changes every other write in the process. This part is reasoning and was not measured. When the reader of a pipe goes away, for example `head` in `natter … | head`, a process with SIGPIPE ignored does not die. Its writes fail with EPIPE instead, and output that ignores those errors, such as `print`, keeps running into nothing.
  3. It still needs the throwing write at each call site, as the second row shows. So it replaces a local, per-descriptor fix with a global one that covers only half the problem.
- **Our own `pipe(2)` pair and raw `write(2)`.** This has the same effect as `ChildStdin` with more code, and it would give up `FileHandle`'s full-write loop.
- **`SO_NOSIGPIPE` or `MSG_NOSIGNAL`.** These work for sockets only, not for pipes.

## Consequences

- `F_SETNOSIGPIPE` is Darwin-only. The package targets macOS only (`platforms: [.macOS(.v26)]`). A Linux port would need `ChildStdin` to use another mechanism there, and the ADR records why one is needed.
- Nothing mechanical stops a new child-stdin writer from using a plain `Pipe`. On 2026-09-28, a grep of `Sources` on `main` (for `fileHandleForWriting`, `Darwin.write`, `socket(` and `FileHandle(fileDescriptor`) found no writer other than these three. A check-architecture rule that bans `fileHandleForWriting.write(` is possible, and has not been written.
- Each caller now carries its own decision, drop or surface, in its doc comment, and an exit test pins it: `HarnessLifecycleTests`, `ClaudeOneShotDeadChildTests`, `TTSWorkerDeadWorkerTests`, with `ChildStdinDeadReaderTests` for the helper itself.
