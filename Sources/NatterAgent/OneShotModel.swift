/// One question to a model, with no session, no transcript and no tools: ask,
/// get a string, done.
///
/// Separate from `AgentHarness` on purpose (plan §1.1). A harness is a live
/// conversation whose every word reaches the user; a one-shot is a side
/// question Natter asks on the user's behalf — naming a chat today, and the
/// delayed-reply back-reference and the summariser the vault wants next.
/// Answering a side question through the conversation's own session would put
/// a question the user never asked in the visible transcript and spend session
/// context on it (see `ChatTitler`).
///
/// `user` carries untrusted text — a transcript slice can quote file contents —
/// so an implementation must hand it to the model as data, never as argv or as
/// something the model may act on: `ClaudeOneShot` writes it to stdin and
/// launches with every tool denied.
public protocol OneShotModel: Sendable {
    /// Throws rather than returning nil: a caller that does not care which way
    /// it failed writes `try?`, and one that does keeps the reason.
    func complete(system: String, user: String) async throws -> String
}
