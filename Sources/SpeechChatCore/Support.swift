import Foundation
import NatterSupport

/// Error type shared by the core pipeline and the CLI. Moved to NatterSupport
/// in PR 1.1 (plan §3 Phase 1); kept as a typealias here because it is part
/// of the public surface used by speechtest and SpeechChatApp.
public typealias CLIError = NatterSupport.CLIError

// `extractSentences`/`cleanForSpeech` moved to NatterSpeech as
// `SentenceChunker.extractSentences`/`SentenceChunker.cleanForSpeech` in PR
// 4.1 (plan §3 Phase 4); ChatEngine.swift's call sites updated, no re-export
// needed since both callers are inside this module.
