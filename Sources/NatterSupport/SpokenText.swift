import Foundation

/// Text comparison for things that were, or are about to be, spoken.
///
/// One function, and it lives in the shared leaf for a reason that is
/// architectural rather than tidy: both sides need it and neither may import the
/// other. `NatterUtterance` (client) compares recognizer finals against each
/// other to spot re-delivered audio; `NatterApprovals` (server) compares a
/// recognizer final against the announcement we just spoke, so our own voice
/// coming back through the mic cannot answer our own question. Plan §1.2 lets a
/// client module and a server module share only NatterSupport, NatterProtocol
/// and NatterTrace — so the alternative to this file was a second copy of the
/// normaliser, one on each side, drifting apart. A normaliser that the
/// own-announcement echo window depends on is the last thing that should exist
/// twice.
///
/// Moved here in PR 5.2 (plan §3 Phase 5) from
/// `UtteranceAssembler.dedupNormalize`, which is now a one-line forward to it so
/// no call site or test in NatterUtterance changed.
public enum SpokenText {
    /// Lowercased alphanumerics only, so "Hello.text," and "hello text" compare
    /// equal. Punctuation, spacing and case are all things a recognizer invents
    /// or drops freely, so none of them may carry meaning in a comparison.
    public static func normalizedForComparison(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
}
