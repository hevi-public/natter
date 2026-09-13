import Foundation

/// Orchestrates first-time local-voice (kokoro/qwen) provisioning: resolves
/// what's on disk, decides whether anything needs building, and if so drives
/// `VenvSetup.provision()` through to a verified-ready venv.
///
/// Moved from `ChatEngine.ensureLocalVoicesInstalled` in PR 4.5 (plan §3
/// Phase 4). `ChatEngine` keeps the parts only the actor can own — the
/// `checkStillStarting(gen)` abort check between progress frames (a stop()
/// racing an in-flight start), the flight-recorder `log(...)` lines,
/// `appendNotice` (the transcript), and `status = .installing(...)` (a typed
/// status payload is PR 7.5) — by consuming this stream and mapping each
/// `InstallProgress` to those effects itself; see `ensureLocalVoicesInstalled`.
/// Never called for the `.apple` engine — the caller checks
/// `config.ttsEngine` first, as it always has.
public enum LocalVoiceProvisioner {
    /// One frame of provisioning progress.
    public enum InstallProgress: Sendable {
        /// A complete venv already existed — nothing was done. Always the
        /// only element the stream produces when it appears.
        case alreadyInstalled
        /// About to provision: a one-time, roughly gigabyte download.
        case starting
        /// One line of progress from the underlying uv/pip/spacy invocation.
        case step(String)
        /// Provisioning finished; the venv is verified ready. Always the
        /// last element before the stream finishes successfully.
        case finished
    }

    /// Thrown instead of finishing the stream when provisioning cannot
    /// proceed, or did not succeed. `notice` is text worth putting in the
    /// transcript (the manual-install command, or toolchain guidance) — nil
    /// when there is nothing to say beyond `message` itself.
    public struct InstallFailure: Error, Sendable {
        public let notice: String?
        public let message: String
    }

    /// Resolves the venv, and if it needs building, drives
    /// `VenvSetup.provision()` to completion, then re-verifies `.ready` from
    /// disk rather than trusting that the loop finishing means the install
    /// did (cancelling the *consumer* ends `provision()`'s loop normally,
    /// not by throwing — and an aborted install has just deleted its own
    /// half-built venv; see `VenvSetup.provision`'s doc).
    public static func ensureInstalled() -> AsyncThrowingStream<InstallProgress, Error> {
        AsyncThrowingStream { continuation in
            let work = Task.detached {
                do {
                    switch VenvSetup.resolve() {
                    case .ready:
                        continuation.yield(.alreadyInstalled)
                        continuation.finish()
                        return
                    case .incomplete(let python, isManaged: false):
                        // Someone else's venv (a checkout's, or
                        // SPEECHCHAT_VENV): say what is wrong with it, never
                        // write to it.
                        continuation.finish(throwing: InstallFailure(
                            notice: "The venv at \(python) is missing voice packages:\n"
                                + VenvSetup.manualInstall(python: python),
                            message: "the venv at \(python) is missing voice packages — see the note above"
                        ))
                        return
                    case .incomplete, .missing:
                        break
                    }
                    // Checked before `.starting` promises a download: with
                    // nothing to build a venv with, "setting up…" followed by
                    // a failure is a worse story than the instructions alone.
                    guard VenvSetup.findToolchain() != nil else {
                        continuation.finish(throwing: InstallFailure(
                            notice: VenvSetup.toolchainGuidance,
                            message: "local voices cannot be set up on this Mac — see the note above"
                        ))
                        return
                    }
                    continuation.yield(.starting)
                    for try await line in VenvSetup.provision() {
                        continuation.yield(.step(line))
                    }
                    guard case .ready = VenvSetup.resolve() else {
                        continuation.finish(throwing: InstallFailure(
                            notice: nil,
                            message: "local voice setup did not finish"
                        ))
                        return
                    }
                    continuation.yield(.finished)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }
}
