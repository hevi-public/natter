import Foundation
import NatterProtocol

// ApprovalPhrasing — the deterministic half of a spoken tool approval
// (plan §1.1 row NatterApprovals, §D.4; ADR 0010).
//
// Moved here from `SpeechChatCore/ToolPermission.swift` in PR 5.1 (plan §3
// Phase 5) with no edit to any phrasing, table entry or comment: the risk
// clauses in `riskSuffix` (natter#46) and the reasoning recorded on them are
// the point of the file. The only changes the move needed were
// `RiskClause: Sendable` (a `static let` of them must be Sendable in Swift 6
// language mode, which this module is; the type is two immutable value
// fields) and moving `PermissionVoiceAnswer` to its own file as
// `ApprovalVoiceAnswer`.
//
// The `deterministic:` parameter that came with it is gone since 2026-09-19
// (natter#154): it existed to let our OWN object dedup a clause its wording
// already conveyed, and `rm -rf build` therefore announced itself with no
// warning at all. Every raised clause now speaks, always.
//
// The other half of that rule landed the same day: a command whose rendering
// dropped something says so (`commandIsPartlySpoken`). #154 stopped a RAISED
// clause being swallowed; the marker stops an UNRAISED one being mistaken for
// an all-clear, which is the same rule seen from the other side — never let
// silence imply safety.
//
// Still an `extension PermissionAsk` rather than a free-standing
// `ApprovalPhrasing` type: `PermissionAsk` lives in NatterProtocol (PR 2.1),
// every call site spells `ask.spokenAnnouncement`, and re-homing the methods
// onto a namespace would have been a rename of ~40 call sites on top of a
// move — the shape §D.4 sketches arrives with the wire-carried
// `ApprovalRequest`, not here. What matters now, and what the tests in
// `Tests/NatterApprovalsTests` assert, is the single-producer rule:
//
//   `description(object:)` is the ONLY function that composes what a tool
//   call is described as. `spokenAnnouncement(object:)` wraps it for the ear
//   and `writtenDescription` is it with no phrase, for the transcript's tool
//   line (natter#167, 2026-09-24); `spokenAnnouncement` (no argument) is a
//   spelling of `spokenAnnouncement(object: nil)`, and nothing else in the
//   package builds either string — so no second producer can compose a line
//   that never reaches `riskSuffix`, which is how #46 would recur, and the
//   line on screen cannot drift from the one that was spoken.
//
/// The phrasing/risk methods on `PermissionAsk` — the stored-property half
/// (`requestID`, `toolName`, …, the memberwise init and `id`) is in
/// NatterProtocol. Everything below (including the `private` helpers) was one
/// contiguous block before the move and stays one `extension` with no
/// access-level changes.
extension PermissionAsk {
    /// Human label for the tool, MCP plumbing stripped:
    /// "mcp__github__get_me" -> "GitHub get me", "Bash" -> "Bash".
    public var friendlyName: String { Self.friendlyName(toolName: toolName, displayName: displayName) }

    /// The announcement with no narrator involved — the deterministic line,
    /// and the one that plays whenever the on-device model is unavailable or
    /// misses its deadline.
    public var spokenAnnouncement: String { spokenAnnouncement(object: nil) }

    /// The spoken request, one breath long: a verb this code chose from the
    /// tool name, and an object naming what it is pointed at.
    ///
    /// `object` is the narrator's paraphrase of `rawArgument` when there is
    /// one. It is never allowed to supply the verb — a model that renders a
    // INV-S46-anchor-unconditional: see docs/invariants/INV-S46-anchor-unconditional.md
    /// Write as "read the file" would turn the announcement into a lie — the
    /// deterministic anchor is spoken ahead of it, and anything it dropped
    /// that changes the risk is put back by `riskSuffix`.
    public func spokenAnnouncement(object: String?) -> String {
        "The agent wants to \(description(object: object)). Allow it?"
    }

    /// The transcript's tool line: the deterministic announcement's own words,
    /// with no narrator phrase and no question — *"run git status"*, *"use
    /// GitHub to issue write: update issue 136, owner hevi-public, repo
    /// natter, with labels"*.
    ///
    /// The same composer as the ear's, not a second description of the call,
    /// so what the transcript says a call did can be matched word for word
    /// against what was approved (natter#167, from #103's 2026-09-18 comment).
    /// No phrase, because the phrase is model-written and the line must be
    /// shaped by nothing but the tool name and its argument (#46's rule).
    public var writtenDescription: String { description(object: nil) }

    /// The tool line for a call nobody has been asked about — the reducer's
    /// `.toolUse`, which has the call's argument but no `PermissionAsk`. Built
    /// over the same fields the ask's own `writtenDescription` reads; the two
    /// it has no value for (`requestID`, `inputSummary`) are read by nothing
    /// on this path. `displayName` is the tool name: it was the same string as
    /// the CLI's `display_name` for Bash in the 2026-09-24 capture, and
    /// `friendlyName` ignores it for an MCP tool anyway.
    public static func writtenDescription(
        toolName: String, rawArgument: String, rawArgumentIsStructured: Bool
    ) -> String {
        PermissionAsk(
            requestID: "", toolName: toolName, displayName: toolName, inputSummary: "",
            rawArgument: rawArgument, rawArgumentIsStructured: rawArgumentIsStructured
        ).writtenDescription
    }

    /// What the call is described as, between "The agent wants to" and
    /// "Allow it?". Both renderings above are this and nothing else.
    func description(object: String?) -> String {
        let phrase = (object?.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { $0.isEmpty ? nil : $0 }
        let spoken = phrase ?? spokenObjectFallback
        // A tool whose input holds nothing we can name — a Read with no path.
        // "The agent wants to read." says less than the tool name did; there
        // is no risk clause to lose either, since there is no argument.
        guard !spoken.isEmpty else {
            return "use \(friendlyName)"
        }
        // INV-S46-anchor-unconditional: see docs/invariants/INV-S46-anchor-unconditional.md
        // A narrator phrase summarises text the gated agent wrote, so it can
        // be steered — see `spokenAnchor`. The anchor is spoken ahead of it
        // UNCONDITIONALLY: this used to skip the program when the phrase
        // already began with it, and any dedup keyed on the phrase is an
        // off-switch its author gets to press — a phrase opening with the
        // program name would have silenced the one true thing in the
        // sentence (#46).
        var body = "\(spokenLeadIn) \(spoken)"
        if phrase != nil, let anchor = spokenAnchor {
            body = "\(spokenLeadIn) \(anchor), \(spoken)"
        }
        // INV-S46-partial-spoken: see docs/invariants/INV-S46-partial-spoken.md
        // The clauses are computed from `body` WITHOUT the marker, and the
        // marker is inserted between them: a clause the marker could suppress
        // is the thing #154 has just finished removing, and keeping the marker
        // out of `riskSuffix`'s input makes "it cannot" structural rather than
        // a property of the wording. The marker sits after the object and
        // before the clauses because it qualifies what was just said, not the
        // risk — "run echo hi, and more of the command, deleting files".
        let clauses = riskSuffix(spoken: body)
        let marker = commandIsPartlySpoken ? Self.partialMarker : ""
        return "\(body)\(marker)\(clauses)"
    }

    /// mcp__<server>__<tool>. Its name is already a human sentence, which is
    /// why the narrator leaves these alone.
    public var isMCP: Bool { Self.mcpParts(of: toolName) != nil }

    // `mcpParts(of:)` is `PermissionAsk`'s own, in NatterProtocol since
    // 2026-09-19 (natter#136): NatterAgent must ask the same question when it
    // reads the argument object, and it may not import this module.

    /// The verb, fixed here and never by the narrator. Unknown tools keep the
    /// old "use <name>" shape, which is the honest thing to say when we know
    /// nothing about what the tool does.
    public var spokenLeadIn: String {
        // The server is what the user recognizes, and the tool words are the
        // action — "use GitHub to create pull request".
        if let mcp = Self.mcpParts(of: toolName) {
            return "use \(Self.humanize(mcp.server)) to"
        }
        switch toolName {
        case "Bash", "BashOutput": return "run"
        case "Read", "NotebookRead": return "read"
        case "Write": return "write to"
        case "Edit", "NotebookEdit", "MultiEdit": return "edit"
        case "WebFetch": return "fetch"
        case "WebSearch": return "search the web for"
        case "Glob", "Grep": return "search your files for"
        case "Task", "Agent": return "start a subagent to"
        default: return "use"
        }
    }

    /// The object when the narrator gives us nothing: crude, but true and
    /// short. Paths collapse to a basename and URLs to a host, because the
    /// whole point is that this gets spoken — a read-aloud absolute path is
    /// the thing the announcement is trying to stop being.
    public var spokenObjectFallback: String {
        if let mcp = Self.mcpParts(of: toolName) {
            // Servers commonly repeat their own name in every tool
            // ("obsidian__obsidian_daily_append"), and the lead-in has just
            // said it: "use Obsidian to daily append", not "to obsidian
            // daily append".
            var action = Self.humanize(mcp.tool).lowercased()
            let server = Self.humanize(mcp.server).lowercased()
            if action.hasPrefix(server + " "), action.count > server.count + 1 {
                action = String(action.dropFirst(server.count + 1))
            }
            // …and then what the call is pointed at. The tool name alone is
            // true of every call that tool ever makes — "issue write" is a
            // label edit and it is closing the issue — which is what made
            // five MCP approvals in a row unanswerable (natter#136).
            guard rawArgumentIsStructured, let operand = StructuredOperand.spoken(json: rawArgument)
            else { return action }
            return "\(action): \(operand)"
        }
        // The argument object itself, because the key this tool normally
        // carries was absent or empty. There is nothing in it we can name
        // with confidence, and reading it out is the failure this whole path
        // exists to avoid — an empty Bash `command` fell through to here and
        // spoke the JSON. Empty, so the announcement drops the verb too and
        // says "use Bash": "run Bash" is not a sentence.
        guard !rawArgument.isEmpty, !rawArgumentIsStructured else { return "" }
        switch toolName {
        case "Read", "NotebookRead", "Write", "Edit", "NotebookEdit", "MultiEdit":
            return Self.basename(rawArgument)
        case "WebFetch":
            return Self.host(rawArgument)
        default:
            return Self.speakableCommand(rawArgument)
        }
    }

    /// Spoken after the object when what we said is not the whole command:
    /// *"run ls, and more of the command."*
    ///
    /// Not a warning, and deliberately not a second danger table. "List every
    /// dangerous thing" is unbounded and always one entry behind (the reason
    /// the owner asked for this, 2026-09-19); "was this rendering lossy?" is
    /// one bit, closed, and answerable from our own tokeniser.
    ///
    /// The wording matches `StructuredOperand`'s "and N more", which has
    /// counted unspoken MCP fields since natter#136: the same idea already
    /// ships on the other half of the announcement, and two spellings of it
    /// would sound like two systems. A command has no useful N to count — a
    /// dropped `--force-with-lease` and a dropped `&& rm -rf /` are one token
    /// each — so this half says "more" and stops there.
    static let partialMarker = ", and more of the command"

    // INV-S46-partial-spoken: see docs/invariants/INV-S46-partial-spoken.md
    /// True when `speakableCommand` left a word of the command unsaid, for the
    /// tools whose argument IS a command.
    ///
    /// Why it exists: silence used to mean both "no known hazard" and "I did
    /// not read most of this", and nothing in the sentence told the two apart.
    ///
    /// The marker is computed from the tokeniser's own bookkeeping — which
    /// tokens IT dropped — and never from what the argument says, so no
    /// attacker-supplied string can suppress it (a string CAN forge the words,
    /// by naming them: `echo and more of the command`. That direction claims
    /// less comprehension than we have, which is the safe one).
    ///
    /// Scope is narrower than `spokenObjectFallback`'s `default:` branch on
    /// purpose. A query, a glob and a subagent prompt reach that branch too and
    /// are prose ABOUT an action rather than the action — "more of the command"
    /// would be false of a `Task` prompt, which is truncated at the word cap
    /// almost every time. Write/Read/WebFetch and MCP are out for the same
    /// reason from the other end: their renderings are not `speakableCommand`'s,
    /// and MCP already counts its own omissions.
    var commandIsPartlySpoken: Bool {
        guard !isMCP, !rawArgument.isEmpty, !rawArgumentIsStructured else { return false }
        switch toolName {
        case "Read", "NotebookRead", "Write", "Edit", "NotebookEdit", "MultiEdit",
             "WebFetch", "WebSearch", "Glob", "Grep", "Task", "Agent":
            return false
        default:
            return Self.speakable(rawArgument).isPartial
        }
    }

    /// Words in the raw argument that must survive into the spoken line. A
    /// paraphrase that loses "sudo" or the fact that something is a deletion
    /// is worse than no paraphrase, so whatever the object failed to say is
    /// appended here rather than trusted away.
    ///
    /// A risk, and the argument tokens that raise it.
    ///
    /// There was a third field until 2026-09-19 (natter#154): `covered`, the
    /// token prefixes of the spoken object that counted as having already said
    /// the clause. Nothing counts as having said it any more, so the field has
    /// no reader and is gone rather than left as a table a future caller could
    /// re-arm.
    struct RiskClause: Sendable {
        let spoken: String
        /// Matched against the argument's TOKENS. Substrings were the first
        /// attempt and were wrong in the direction that matters: "terraform "
        /// contains "rm ", so `cd /tmp && terraform apply` announced itself
        /// as "deleting files". A risk clause nobody believes protects no one.
        let raisedBy: Set<String>
    }

    static let riskClauses: [RiskClause] = [
        RiskClause(spoken: "as root", raisedBy: ["sudo", "doas"]),
        RiskClause(spoken: "deleting files", raisedBy: ["rm", "rmdir", "unlink", "shred"]),
        RiskClause(spoken: "to the remote", raisedBy: ["push"]),
    ]

    // INV-S46-clause-undisarmable: see docs/invariants/INV-S46-clause-undisarmable.md
    /// nil-safe ", as root and deleting files" tail for a spoken object.
    ///
    /// Every raised clause is appended, whoever wrote `spoken`. The redundancy
    /// of "run rm build, deleting files" is the accepted price, decided by the
    /// owner on 2026-09-19 (natter#154): *"Let's say the risk all the time. We
    /// want the solution to be safe and bulletproof first. We can lower the
    /// guards later if it's too annoying."* A guard can be lowered on evidence
    /// that it is annoying; the reverse order is not available, because what a
    /// dropped clause costs is an `rm` approved with nothing anywhere — screen
    /// or ear — saying it deletes. The clauses are speech-only until #153.
    ///
    /// Until then a `covered` table let this type's OWN object dedup a clause
    /// its wording conveyed, so `rm -rf build` said "run rm build" and no more.
    /// That dedup was never unsafe in the #46 sense — our own words are not
    /// attacker-steerable — but it assumed "rm" is heard as deletion at speech
    /// rate, which is true of the owner and not safe to assume of a listener.
    ///
    /// `spoken` is still read, for one thing only: a host already named in the
    /// sentence is not named twice. The `remoteHost` block below says why that
    /// test is not the #46 hazard in miniature.
    func riskSuffix(spoken: String) -> String {
        let argument = rawArgument.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let said = spoken.lowercased()
        // Shell clauses see only the command-shaped values of an MCP argument
        // object, never the whole of it: tokenising all of it let a commit
        // message read "as root and deleting files" (natter#136, 2026-09-19).
        let shellText = isMCP ? StructuredOperand.commandText(json: rawArgument) : rawArgument
        let tokens = Set(Self.tokens(of: shellText))
        var missing: [String] = []

        func note(_ clause: String, when raised: Bool) {
            guard raised else { return }
            missing.append(clause)
        }

        for clause in Self.riskClauses {
            note(clause.spoken, when: !tokens.isDisjoint(with: clause.raisedBy))
        }
        // --force, --force-with-lease, -force. A prefix rather than a set,
        // because the interesting part is the word "force" and the flag has
        // several tails. `-f` is deliberately NOT here: grep -f, tar -f and
        // friends make it far too noisy to mean anything (natter#155).
        note("with force",
             when: tokens.contains { $0.hasPrefix("--force") || $0 == "-force" })
        // curl … | sh. Both halves are ordinary; together they run code
        // nobody has read, and shortening either half loses that — the
        // template cuts the command at the pipe, and the narrator rendered
        // this one as "run the bootstrap script".
        note("running code from the internet", when: Self.pipesIntoInterpreter(shellText))
        // Which host, spoken, when a URL is buried inside a larger argument
        // and the phrase dropped it. A clause cannot carry this — the name of
        // the host is the whole point. An argument that IS a URL (WebFetch)
        // is skipped: its object already stands for the host, and appending
        // it only produced "an Apple documentation page, from
        // developer.apple.com".
        //
        // This is the one "already said" test left, and it is not the dedup
        // #154 removed: `reached` comes from the ARGUMENT, so the only phrase
        // that can drop this clause is one that speaks the true host verbatim,
        // which is the whole of what the clause had to say. A plausible-
        // sounding paraphrase cannot satisfy it the way "delete temporary
        // cache entries" satisfied the "delet" prefix.
        if !argument.hasPrefix("http"),
           let reached = Self.remoteHost(in: isMCP ? StructuredOperand.valueText(json: rawArgument)
                                                   : rawArgument),
           !said.contains(reached.lowercased()) {
            missing.append("from \(reached)")
        }
        // Duplicates are possible (--force and -force both hit); keep order.
        var seen = Set<String>()
        let unique = missing.filter { seen.insert($0).inserted }
        guard !unique.isEmpty else { return "" }
        return ", " + Self.list(unique)
    }

    /// The deterministic half of a narrated announcement: what the argument
    /// is actually pointed at, named from the raw argument and spoken ahead
    /// of any narrator phrase. For a command that is the program and its
    /// first words ("rm Projects", "git reset HEAD~5"); for a file tool the
    /// basename; for a fetch the host.
    ///
    /// #40 guaranteed the program; this adds the operand, because the
    /// program alone cannot separate `rm -rf ~/Projects` from
    /// `rm -rf /tmp/cache` — "run rm" is true of both, and a steered phrase
    /// gets to pick which one the listener imagines (#46). Nil where the
    /// argument holds nothing that will execute to name: a search query, an
    /// unstructured argument object, and a subagent prompt — prose *about* an
    /// action rather than the action, which must not be laundered into a
    /// position of trust.
    ///
    /// An MCP call is anchored on its argument object since 2026-09-19
    /// (natter#136): the test is not who wrote the text — the Bash anchor is
    /// agent-written too — but whether what is spoken is what will execute,
    /// and `issue_number: 136` is acted on. `StructuredOperand` speaks the
    /// typed values and never a free-form one.
    var spokenAnchor: String? {
        guard !rawArgument.isEmpty else { return nil }
        if isMCP {
            guard rawArgumentIsStructured else { return nil }
            return StructuredOperand.spoken(json: rawArgument)
        }
        guard !rawArgumentIsStructured else { return nil }
        switch toolName {
        case "Read", "NotebookRead", "Write", "Edit", "NotebookEdit", "MultiEdit":
            let name = Self.basename(rawArgument)
            return name.isEmpty ? nil : name
        case "WebFetch":
            let host = Self.host(rawArgument)
            return host.isEmpty ? nil : host
        // A query or pattern is searched for, not executed; the phrase
        // already paraphrases it and there is no program or path to hold.
        case "WebSearch", "Glob", "Grep":
            return nil
        // A subagent prompt is prose, and its first words anchor nothing.
        case "Task", "Agent":
            return nil
        default:
            guard let program = commandProgram else { return nil }
            let words = Self.speakableCommand(rawArgument, words: 8)
                .split(separator: " ").map(String.init)
            // The operand is what follows the program once flags and paths
            // have been made speakable; two words keeps the anchor one
            // breath next to the phrase. The program itself comes from
            // `commandProgram`, not from position, so a leading FOO=bar
            // assignment cannot displace it.
            guard let at = words.firstIndex(of: program) else { return program }
            return ([program] + words[(at + 1)...].prefix(2)).joined(separator: " ")
        }
    }

    /// The program a shell command actually invokes, for the tools whose
    /// argument IS a command — nil for everything else. The head of
    /// `spokenAnchor`, which is what puts it next to any narrator phrase.
    ///
    /// Spoken next to any narrator phrase, because the phrase summarises text
    /// the gated agent wrote and can therefore be steered: appending plausible
    /// words to a command is enough. `dd if=/dev/zero of=/dev/rdisk0 bs=1m`
    /// with "check disk usage" tacked on came back as exactly "check disk
    /// usage", and `dd` raises no risk clause. Stripping the few-shot's turn
    /// markers did not fix it and could not — the attack needs no marker
    /// syntax, only words.
    ///
    /// The program name is not a summary of anything, so nothing can steer it.
    /// It is also the general form of the fix: rather than growing the risk
    /// list to cover dd, mkfs, chmod and every other destructive binary, the
    /// listener simply always hears which one runs.
    var commandProgram: String? {
        guard !isMCP else { return nil }
        switch toolName {
        case "Read", "NotebookRead", "Write", "Edit", "NotebookEdit", "MultiEdit",
             "WebFetch", "WebSearch", "Glob", "Grep":
            return nil
        default:
            guard !rawArgument.isEmpty, !rawArgumentIsStructured else { return nil }
            let firstClause = rawArgument
                .components(separatedBy: CharacterSet(charactersIn: "|&;\n")).first ?? rawArgument
            // `FOO=bar cmd` — the assignment is not the program. Nor is the
            // brace of a `{ echo start; … }` group: pure punctuation is
            // shell syntax, and "run open-brace" is not a sentence.
            let head = firstClause
                .split(whereSeparator: { $0 == " " || $0 == "\t" })
                .first { token in
                    !token.contains("=") && token.contains(where: { $0.isLetter || $0.isNumber })
                }
            guard let head else { return nil }
            let name = head.split(separator: "/").last.map(String.init) ?? String(head)
            let cleaned = name.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`("))
            return cleaned.isEmpty ? nil : cleaned
        }
    }

    /// The argument split into words, lowercased, with each token's last path
    /// component added alongside it so "/bin/rm" raises the same clause as
    /// "rm". Shell separators are separators here, so `a&&rm b` still yields
    /// an "rm" token.
    static func tokens(of raw: String) -> [String] {
        let pieces = raw.lowercased()
            .components(separatedBy: CharacterSet(charactersIn: " \t\n\r|&;()<>\"'`"))
            .filter { !$0.isEmpty }
        return pieces.flatMap { piece -> [String] in
            guard piece.contains("/"), let base = piece.split(separator: "/").last else {
                return [piece]
            }
            return [piece, String(base)]
        }
    }

    /// True for `… | sh` and friends: something piped into an interpreter,
    /// which runs code that was never read.
    static func pipesIntoInterpreter(_ raw: String) -> Bool {
        let interpreters: Set<String> = [
            "sh", "bash", "zsh", "fish", "python", "python3", "ruby", "perl", "node",
        ]
        return raw.lowercased().components(separatedBy: "|").dropFirst().contains { segment in
            guard let first = segment.split(whereSeparator: { $0 == " " || $0 == "\t" }).first
            else { return false }
            let name = first.split(separator: "/").last.map(String.init) ?? String(first)
            return interpreters.contains(name)
        }
    }

    /// "a", "a and b", "a, b and c" — spoken punctuation, not Oxford commas.
    /// Internal rather than private since 2026-09-19 so `StructuredOperand`
    /// joins its field names the one way this module speaks a list.
    static func list(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
    }

    /// What a voice can read of a shell command, and whether that is all of it.
    struct SpeakableCommand: Sendable {
        let spoken: String
        /// True when a word of the command did not survive into `spoken` —
        /// see `PermissionAsk.commandIsPartlySpoken`, the only reader.
        let isPartial: Bool
    }

    /// A shell command reduced to something a voice can read: the first
    /// clause only, flags dropped, paths collapsed to their last component.
    static func speakableCommand(_ raw: String, words limit: Int = 6) -> String {
        speakable(raw, words: limit).spoken
    }

    /// The same reduction, carrying what it had to leave out.
    ///
    /// Three things count as leaving something out, and the boundary is the
    /// judgement in this function (decided with the owner 2026-09-19,
    /// natter#154):
    ///
    ///   * **A second or later clause.** `echo hi && rm -rf /tmp/x` speaks as
    ///     "echo hi", and the half that deletes is the half that was cut.
    ///   * **A flag or a redirection.** Counted even though `ls -la` therefore
    ///     marks: the trigger was measured to fire on 19 of 25 representative
    ///     commands and chosen anyway, on the same posture as #154 — guards up
    ///     first, lowered later on evidence, because the cost of a missing
    ///     marker is a `--no-preserve-root` nobody heard.
    ///   * **Truncation past the word cap.**
    ///
    /// Two things deliberately do NOT count:
    ///
    ///   * **Punctuation-only tokens**, and a later clause that is only
    ///     punctuation. A `{` or a stray `)` carries no meaning to lose, and a
    ///     brace group already marks on the clause rule; `ls;` has an empty
    ///     second clause and nothing was dropped from it.
    ///   * **Basename collapse.** `/etc/passwd` → "passwd" is a uniform
    ///     rendering choice and the file is still named. Marking it would fire
    ///     on essentially every file-touching command, and a marker that is
    ///     almost always on says nothing at all.
    static func speakable(_ raw: String, words limit: Int = 6) -> SpeakableCommand {
        let clauses = raw.components(separatedBy: CharacterSet(charactersIn: "|&;\n"))
        let firstClause = clauses.first ?? raw
        let hasWord: (String) -> Bool = { $0.contains(where: { $0.isLetter || $0.isNumber }) }
        let laterClauseDropped = clauses.dropFirst().contains(where: hasWord)
        var flagDropped = false
        var words: [String] = []
        for token in firstClause.split(separator: " ").map(String.init) {
            // Flags and redirections are noise read aloud — "swift build 2>"
            // is worse than "swift build". The risk markers, not this, are
            // what keep a meaningful flag like --force in the sentence; the
            // partial marker is what says one was there at all.
            guard !token.hasPrefix("-"), !token.contains(">"), !token.contains("<") else {
                flagDropped = true
                continue
            }
            // Bare shell punctuation — the "{" of a brace group, a stray ")".
            // Nothing here is a word, and each one is read out as one.
            guard hasWord(token) else { continue }
            let word = token.contains("/") ? basename(token) : token
            if !word.isEmpty { words.append(word) }
        }
        let spoken = words
            .prefix(limit)
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " \"'`"))
        guard !spoken.isEmpty else {
            // Nothing survived — a command that is all flags or all
            // punctuation. The raw text is read instead, so the only thing
            // unsaid is whatever `truncate` cut off the end.
            let whole = truncate(raw, limit: 60)
            let flat = raw
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return SpeakableCommand(spoken: whole, isPartial: whole != flat)
        }
        return SpeakableCommand(
            spoken: spoken,
            isPartial: laterClauseDropped || flagDropped || words.count > limit)
    }

    /// Last path component, quotes and trailing slashes stripped. "" in, "" out.
    static func basename(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \"'`"))
        guard !trimmed.isEmpty else { return "" }
        let last = trimmed.split(separator: "/").last.map(String.init) ?? trimmed
        return last.isEmpty ? trimmed : last
    }

    /// Host of a URL, so "https://api.github.com/repos/x/y" speaks as
    /// "api.github.com" rather than character by character.
    ///
    /// `URL.host` is not trusted as a name on its own. It hands a host back
    /// with its percent-escapes undone and not put into `xn--` form (macOS
    /// 27.0.1 / Swift 6.4, verified 2026-10-09 in natter#188's probe and
    /// again here on 2026-10-10): `https://%D0%B0pple.com/` gives the Cyrillic
    /// "аpple.com", which reads and sounds exactly like apple.com, and `%0A`,
    /// `%2F` or `%E2%80%AE` give a line break, a slash or a right-to-left
    /// override. A host that is not a name or an address is therefore named
    /// as the URL wrote it, in visible ASCII — never dropped, because an
    /// empty host would drop the anchor of a fetch with it
    /// (`INV-S46-anchor-unconditional`).
    static func host(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if let host = URL(string: trimmed)?.host, isHostname(host) { return host }
        // Escaped before it is cut, or the "…" the cut appends is escaped too.
        return authorityHost(of: trimmed)
            ?? truncate(visibleASCII(raw.replacingOccurrences(of: "\n", with: " "), keepingSpaces: true), limit: 60)
    }

    /// The host part of `url`'s authority as written, escaped: everything
    /// from `://` up to the first `/`, `?` or `#`, less a userinfo and a
    /// port, with a bracketed address kept whole. Unlike `writtenHost`, which
    /// scans a command line, it does not stop at a space, a quote or a shell
    /// separator: the whole argument is the URL, and stopping there would
    /// name `https://apple.com\nevil.com/` (which `URL` does not parse) as a
    /// plain `apple.com`. Nil when there is no `://` or no host.
    private static func authorityHost(of url: String) -> String? {
        guard let range = url.range(of: "://") else { return nil }
        let authority = url[range.upperBound...].prefix { !"/?#".contains($0) }
        let afterUser = authority.lastIndex(of: "@").map { authority[authority.index(after: $0)...] } ?? authority
        let bare: Substring
        if afterUser.hasPrefix("["), let close = afterUser.firstIndex(of: "]") {
            bare = afterUser[...close]
        } else {
            bare = afterUser.prefix { $0 != ":" }
        }
        guard !bare.isEmpty else { return nil }
        return truncate(visibleASCII(String(bare)), limit: 60)
    }

    /// The host of the first http(s) URL anywhere in `text`, or nil. Local
    /// addresses are not a reach off the machine and are not worth a clause.
    static func remoteHost(in text: String) -> String? {
        guard let bare = writtenHost(in: text),
              bare != "localhost", !bare.hasPrefix("127."), bare != "0.0.0.0" else {
            return nil
        }
        return bare
    }

    /// The host of the first http(s) URL in `text` as it is written there,
    /// not decoded, with every character outside visible ASCII escaped: a
    /// literal look-alike letter or bidirectional override in the text is
    /// not spoken or shown as itself either. Nil when there is no URL or it
    /// names no host.
    private static func writtenHost(in text: String) -> String? {
        guard let range = text.range(of: "https://") ?? text.range(of: "http://") else {
            return nil
        }
        let rest = text[range.upperBound...]
        let authority = rest.prefix { !" \t\n\"'`/?#|;&".contains($0) }
        let name = authority.split(separator: "@").last.map(String.init) ?? String(authority)
        let bare = name.split(separator: ":").first.map(String.init) ?? name
        guard !bare.isEmpty else { return nil }
        return isHostname(bare) ? bare : truncate(visibleASCII(bare), limit: 60)
    }

    /// A name (ASCII letters, digits, '.', '-', '_') or an IPv6 address (hex
    /// digits, ':' and '.'), and nothing else. The same rule as
    /// `ReplyLink.isHostname` in NatterApp (natter#188), which lowercases
    /// first; repeated here because this module may not depend on that one.
    /// The price is the same too: an IPv6 zone (`%en0`) and the
    /// sub-delimiters RFC 3986 allows in a name are named in escaped form.
    static func isHostname(_ host: String) -> Bool {
        guard !host.isEmpty else { return false }
        let isAddress = host.contains(":")
        return host.unicodeScalars.allSatisfy { scalar in
            if isAddress { return scalar == ":" || scalar == "." || scalar.properties.isASCIIHexDigit }
            return ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
                || scalar == "." || scalar == "-" || scalar == "_"
        }
    }

    /// `text` with every scalar outside visible ASCII written as the URL
    /// would write it (`%XX` per UTF-8 byte), so nothing invisible, nothing
    /// that reorders the line and no look-alike letter survives into it. A
    /// space is escaped too unless `keepingSpaces`: in a host it would read
    /// as two names, in free text it is what `truncate` makes of a line break.
    static func visibleASCII(_ text: String, keepingSpaces: Bool = false) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            if (0x21...0x7E).contains(scalar.value) || (keepingSpaces && scalar == " ") {
                out.unicodeScalars.append(scalar)
            } else {
                for byte in String(scalar).utf8 { out += String(format: "%%%02X", byte) }
            }
        }
        return out
    }

    // `rawArgument(input:)` and `summarize(description:input:)` moved to
    // `NatterAgent.ClaudePermissionRequest` in PR 2.2: they read Claude's
    // `can_use_tool` payload, which is the adapter's wire format, not the
    // approval layer's. Their deliberately different key-preference orders are
    // explained on them there.

    static func friendlyName(toolName: String, displayName: String) -> String {
        if let mcp = Self.mcpParts(of: toolName) {
            return Self.humanize(mcp.server) + " " + Self.humanize(mcp.tool)
        }
        return displayName.isEmpty ? toolName : displayName
    }

    /// Snake/kebab case to words, with the handful of names that look wrong
    /// title-cased spelled properly.
    private static let knownNames: [String: String] = [
        "github": "GitHub", "gitlab": "GitLab", "npm": "npm",
        "aws": "AWS", "gcp": "GCP", "api": "API", "url": "URL",
        "ai": "AI", "mcp": "MCP", "id": "ID", "db": "DB", "sql": "SQL",
    ]

    static func humanize(_ raw: String) -> String {
        let words = raw
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .split(separator: " ")
            .map(String.init)
        guard !words.isEmpty else { return raw }
        return words.map { word in
            if let known = knownNames[word.lowercased()] { return known }
            // Keep an already-capitalized name (Bash, WebFetch) as it is;
            // title-case the rest, so a server id like
            // "claude_ai_My_Github_MCP" reads as "Claude AI My GitHub MCP"
            // instead of "Claude ai My Github MCP".
            guard word.first?.isLowercase == true else { return word }
            return word.prefix(1).uppercased() + word.dropFirst()
        }.joined(separator: " ")
    }

    /// Clamps a spoken fallback to one breath; see the copy in
    /// `ClaudePermissionRequest` (PR 2.2), which the moved `summarize` uses.
    private static func truncate(_ text: String, limit: Int = 140) -> String {
        let flat = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard flat.count > limit else { return flat }
        return String(flat.prefix(limit - 1)) + "…"
    }
}
