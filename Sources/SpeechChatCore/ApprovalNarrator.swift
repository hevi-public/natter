import Foundation
import FoundationModels

/// Turns a tool-permission argument into a phrase a voice can read.
///
/// Deliberately narrow. The announcement's VERB comes from
/// `PermissionAsk.spokenLeadIn` and never from here: asked to describe a whole
/// call, the on-device model will happily render a `Write` as "read the content
/// of the file", and an announcement that misstates the direction of a file
/// operation is worse than one that only names the tool. So the model is given
/// one job — rewrite `rawArgument` as speakable words — and every answer is
/// checked before it is used.
///
/// Everything degrades to nil, which the caller reads as "use the deterministic
/// object". Apple Intelligence being off is a normal state, not an error.
///
/// `LanguageModelSession` is a non-Sendable class, so it lives behind this
/// actor rather than on the engine.
actor ApprovalNarrator {
    /// Few-shot, because instructions alone did not work: told only to shorten
    /// the argument, the model echoed it back verbatim — path, flags and all.
    /// The examples are what taught it to actually rewrite.
    private static let instructions = """
    Rewrite a tool argument as a short SPOKEN phrase for a text-to-speech prompt.
    Rules: 3-10 words. Say it the way a person would read it aloud - no file \
    paths, no shell flags, no URLs, no punctuation. Keep anything that changes \
    the risk: deleting, force, overwriting, a remote host, sudo.

    Argument: rm -rf ~/Projects/natter/.build
    Phrase: delete the build folder in natter

    Argument: /Users/hevi/Projects/natter/Sources/SpeechChatCore/ToolPermission.swift
    Phrase: the tool permission file in natter

    Argument: git push --force origin main
    Phrase: force push to main

    Argument: https://developer.apple.com/documentation/foundationmodels
    Phrase: an Apple developer documentation page
    """

    @Generable
    struct Narration {
        @Guide(description: "Spoken phrase, 3 to 10 words, plain English words only, no paths, no flags, no punctuation")
        var phrase: String
    }

    /// Built on first use and kept: a session carries the instructions'
    /// prewarmed state, and rebuilding per ask would pay the cold cost every
    /// time (~1.5s measured, versus ~350ms warm).
    private var session: LanguageModelSession?
    /// `deviceNotEligible` never changes for the life of the machine, so it
    /// latches. `appleIntelligenceNotEnabled` and `modelNotReady` do change —
    /// the user can switch it on, and the model finishes downloading — so
    /// those are re-checked on every ask.
    private var ineligible = false
    private var loggedUnavailable = false
    private let log: @Sendable (String) -> Void

    init(log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.log = log
    }

    /// Builds the session and warms it, so the first approval of a run does
    /// not pay the cold path while the user waits on the question.
    func prewarm() {
        guard let session = ensureSession() else { return }
        session.prewarm()
    }

    /// The spoken object for this ask, or nil to use the deterministic one.
    ///
    /// The caller bounds the wait; this never blocks the announcement by
    /// itself. Cancellation returns nil like any other failure.
    func phrase(for ask: PermissionAsk) async -> String? {
        // An MCP tool's own name IS the action — "GitHub create pull request".
        // Paraphrasing its arguments replaces that action with a detail from
        // inside them ("use GitHub to fixes #37"), which is both less useful
        // and less true. Nothing to add, so nothing to wait for either.
        guard !ask.isMCP else { return nil }
        let argument = ask.rawArgument.trimmingCharacters(in: .whitespacesAndNewlines)
        // Nothing to paraphrase — the fallback already says all there is.
        guard argument.count >= 4 else { return nil }
        // Same reasoning as MCP, for an unknown tool whose input matches no
        // key we understand: a paraphrase of a raw argument object invents
        // meaning it cannot have ({"foo":"bar"} came back as "foo is bar").
        // The tool's own name is the only honest thing left to say.
        guard !argument.hasPrefix("{") else { return nil }
        guard let session = ensureSession() else { return nil }
        // A Write's `content` can be a whole file. The prompt is capped well
        // before that: what makes a phrase is the head of the argument.
        let prompt = String(argument.prefix(400))
        do {
            let answer = try await session.respond(
                to: "Argument: \(prompt)\nPhrase:",
                generating: Narration.self,
                options: GenerationOptions(temperature: 0.1)
            )
            return validated(answer.content.phrase, against: ask)
        } catch {
            log("narrate failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// nil unless the phrase is actually an improvement on the template.
    private func validated(_ raw: String, against ask: PermissionAsk) -> String? {
        let phrase = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".\"'`"))
        guard !phrase.isEmpty else { return nil }
        // Long enough to be a sentence is long enough to be a monologue: the
        // announcement has to stay one breath.
        guard phrase.split(separator: " ").count <= 14 else {
            log("narrate rejected (too long): \(phrase.prefix(60))")
            return nil
        }
        // The failure mode seen in probing is the model echoing the argument
        // instead of rewriting it. Anything unspeakable still in there means
        // it did not do the job, and the template's own collapsing is better.
        // ": " catches the other half of the same failure — an argument object
        // read back as "owner: hevi-public, repo: natter" rather than
        // paraphrased.
        if phrase.contains("/") || phrase.contains("--") || phrase.contains("{")
            || phrase.contains("|") || phrase.contains("$") || phrase.contains(": ") {
            log("narrate rejected (unspoken syntax): \(phrase.prefix(60))")
            return nil
        }
        // A phrase that just repeats the tool name says nothing the lead-in
        // has not already said.
        if phrase.lowercased() == ask.friendlyName.lowercased() { return nil }
        return phrase
    }

    /// nil when there is no usable model right now.
    private func ensureSession() -> LanguageModelSession? {
        // The template line is what plays on every Mac without Apple
        // Intelligence, so it has to be verifiable on a Mac that has it
        // (parity with SPEECHCHAT_HOLD as a probe seam — see
        // scripts/verify-permission.sh).
        if ProcessInfo.processInfo.environment["SPEECHCHAT_NO_NARRATOR"] != nil {
            if !loggedUnavailable {
                loggedUnavailable = true
                log("narrate off (SPEECHCHAT_NO_NARRATOR)")
            }
            return nil
        }
        guard !ineligible else { return nil }
        switch SystemLanguageModel.default.availability {
        case .available:
            if let session { return session }
            let built = LanguageModelSession(instructions: Self.instructions)
            session = built
            return built
        case .unavailable(let reason):
            if reason == .deviceNotEligible { ineligible = true }
            if !loggedUnavailable {
                loggedUnavailable = true
                log("narrate unavailable: \(reason)")
            }
            // A transient reason may clear; drop the stale session either way.
            session = nil
            return nil
        @unknown default:
            return nil
        }
    }
}

/// Debug surface behind `speechtest narrate`: runs one made-up ask through
/// both layers and reports what each produced.
///
/// This repo verifies by script rather than unit test, and the phrasing is the
/// part that needs the most eyeballing — being able to sweep a fixture list
/// without driving a whole voice session is what makes it tunable.
public enum ApprovalNarrationPreview {
    public struct Result: Sendable {
        /// What plays with no model: `PermissionAsk.spokenAnnouncement`.
        public let template: String
        /// What plays with the narrator's phrase, when it had a usable one.
        public let narrated: String
        /// The phrase itself, nil if the narrator declined or was unavailable.
        public let phrase: String?
        public let milliseconds: Int
    }

    /// `input` is the tool's raw input object as JSON, exactly as it arrives
    /// in a `can_use_tool` request.
    public static func run(toolName: String, inputJSON: String) async throws -> Result {
        let data = Data(inputJSON.utf8)
        guard let input = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CLIError("input must be a JSON object, e.g. '{\"command\":\"ls\"}'")
        }
        let ask = PermissionAsk(
            requestID: "preview",
            toolName: toolName,
            displayName: toolName,
            inputSummary: PermissionAsk.summarize(description: input["description"] as? String, input: input),
            rawArgument: PermissionAsk.rawArgument(input: input)
        )
        let narrator = ApprovalNarrator(log: { fputs("  [\($0)]\n", stderr) })
        await narrator.prewarm()
        let started = Date()
        let phrase = await narrator.phrase(for: ask)
        return Result(
            template: ask.spokenAnnouncement,
            narrated: ask.spokenAnnouncement(object: phrase),
            phrase: phrase,
            milliseconds: Int(Date().timeIntervalSince(started) * 1000)
        )
    }
}
