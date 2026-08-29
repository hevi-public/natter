import Foundation

/// One tool-permission request from the claude subprocess, awaiting the
/// user's answer. The subprocess parks its turn until we respond, so an
/// unanswered ask is a *pending* conversation, never a failed one.
///
/// Produced by ClaudeStream from a `can_use_tool` control request; carried
/// through the engine into `UISnapshot.pendingApprovals` for display.
public struct PermissionAsk: Identifiable, Sendable, Equatable {
    /// The control-request id the response must echo back.
    public let requestID: String
    /// Raw tool name as claude knows it, e.g. "Bash" or
    /// "mcp__github__get_me". This is the key "always allow" remembers.
    public let toolName: String
    /// The CLI's own display label when it supplies one.
    public let displayName: String
    /// One line describing what the tool wants to do.
    public let inputSummary: String
    /// What the tool is actually pointed at, straight out of the input and
    /// deliberately NOT prettified: the shell command, the file path, the URL.
    /// `inputSummary` is for the eye and prefers the CLI's own `description`;
    /// speech needs the raw thing so it can take a basename or a host, and so
    /// the narrator paraphrases the call rather than a paraphrase of it.
    public let rawArgument: String
    /// True when no key we recognize matched and `rawArgument` is the whole
    /// argument object as JSON — a thing to paraphrase, never to read out.
    ///
    /// Carried from where that decision is made rather than sniffed back out
    /// of the text: `hasPrefix("{")` is also true of a shell brace group, so
    /// `{ echo start; make build; }` was being treated as an unnameable
    /// argument object and losing its announcement entirely.
    public let rawArgumentIsStructured: Bool
    public let askedAt: Date

    public var id: String { requestID }

    public init(
        requestID: String,
        toolName: String,
        displayName: String,
        inputSummary: String,
        rawArgument: String = "",
        rawArgumentIsStructured: Bool = false,
        askedAt: Date = Date()
    ) {
        self.requestID = requestID
        self.toolName = toolName
        self.displayName = displayName
        self.inputSummary = inputSummary
        self.rawArgument = rawArgument
        self.rawArgumentIsStructured = rawArgumentIsStructured
        self.askedAt = askedAt
    }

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
    /// Write as "read the file" would turn the announcement into a lie — the
    /// deterministic anchor is spoken ahead of it, and anything it dropped
    /// that changes the risk is put back by `riskSuffix`.
    public func spokenAnnouncement(object: String?) -> String {
        let phrase = (object?.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { $0.isEmpty ? nil : $0 }
        let spoken = phrase ?? spokenObjectFallback
        // A tool whose input holds nothing we can name — a Read with no path.
        // "The agent wants to read." says less than the tool name did; there
        // is no risk clause to lose either, since there is no argument.
        guard !spoken.isEmpty else {
            return "The agent wants to use \(friendlyName). Allow it?"
        }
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
        return "The agent wants to \(body)\(riskSuffix(spoken: body, deterministic: phrase == nil)). Allow it?"
    }

    /// mcp__<server>__<tool>. Its name is already a human sentence, which is
    /// why the narrator leaves these alone.
    public var isMCP: Bool { Self.mcpParts(of: toolName) != nil }

    /// ("github", "get me") for "mcp__github__get_me", nil otherwise.
    ///
    /// The single place the MCP name shape is asserted — it was spelled out
    /// in four, which is three chances for them to drift apart.
    static func mcpParts(of toolName: String) -> (server: String, tool: String)? {
        let parts = toolName.components(separatedBy: "__")
        guard parts.count >= 3, parts[0] == "mcp" else { return nil }
        return (parts[1], parts[2...].joined(separator: " "))
    }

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
            let action = Self.humanize(mcp.tool).lowercased()
            let server = Self.humanize(mcp.server).lowercased()
            if action.hasPrefix(server + " "), action.count > server.count + 1 {
                return String(action.dropFirst(server.count + 1))
            }
            return action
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

    /// Words in the raw argument that must survive into the spoken line. A
    /// paraphrase that loses "sudo" or the fact that something is a deletion
    /// is worse than no paraphrase, so whatever the object failed to say is
    /// appended here rather than trusted away.
    ///
    /// Each entry is (needle in the argument, what to say, words that already
    /// count as having said it).
    /// A risk, the words that already convey it, and the argument tokens that
    /// raise it.
    struct RiskClause {
        let spoken: String
        /// Token PREFIXES of the spoken object that already say this —
        /// "delet" covers "delete" and "deleting". Prefixes of tokens and not
        /// substrings of the sentence, so "perform" does not read as "rm".
        /// Consulted only when the spoken object is our own deterministic
        /// one — see `riskSuffix(spoken:deterministic:)`.
        let covered: [String]
        /// Matched against the argument's TOKENS. Substrings were the first
        /// attempt and were wrong in the direction that matters: "terraform "
        /// contains "rm ", so `cd /tmp && terraform apply` announced itself
        /// as "deleting files". A risk clause nobody believes protects no one.
        let raisedBy: Set<String>
    }

    static let riskClauses: [RiskClause] = [
        RiskClause(spoken: "as root",
                   covered: ["sudo", "root", "administrator", "admin"],
                   raisedBy: ["sudo", "doas"]),
        RiskClause(spoken: "deleting files",
                   covered: ["delet", "remov", "wipe", "erase", "shred", "rm"],
                   raisedBy: ["rm", "rmdir", "unlink", "shred"]),
        RiskClause(spoken: "to the remote",
                   covered: ["push", "remote", "upstream", "origin"],
                   raisedBy: ["push"]),
    ]

    /// nil-safe ", as root and deleting files" tail for a spoken object.
    ///
    /// `deterministic` is true when `spoken` is entirely this type's own —
    /// no narrator words in it. Only then may the `covered` dedup drop a
    /// clause the sentence already conveys: the phrase is attacker-steerable
    /// text, and "Delete temporary cache entries" matched the "delet" prefix
    /// and disarmed the clause for an `rm -rf ~/Projects` (#46). When a
    /// phrase speaks, every raised clause is appended, and the redundancy of
    /// "delete the build folder, deleting files" is the accepted price.
    func riskSuffix(spoken: String, deterministic: Bool) -> String {
        let argument = rawArgument.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let said = spoken.lowercased()
        let tokens = Set(Self.tokens(of: rawArgument))
        let saidTokens = Self.tokens(of: spoken)
        var missing: [String] = []

        func note(_ clause: String, covered: [String], when raised: Bool) {
            guard raised else { return }
            if deterministic {
                let alreadySaid = saidTokens.contains { token in
                    covered.contains { token.hasPrefix($0) }
                }
                if alreadySaid { return }
            }
            missing.append(clause)
        }

        for clause in Self.riskClauses {
            note(clause.spoken, covered: clause.covered,
                 when: !tokens.isDisjoint(with: clause.raisedBy))
        }
        // --force, --force-with-lease, -force. A prefix rather than a set,
        // because the interesting part is the word "force" and the flag has
        // several tails. `-f` is deliberately NOT here: grep -f, tar -f and
        // friends make it far too noisy to mean anything.
        note("with force", covered: ["force"],
             when: tokens.contains { $0.hasPrefix("--force") || $0 == "-force" })
        // curl … | sh. Both halves are ordinary; together they run code
        // nobody has read, and shortening either half loses that — the
        // template cuts the command at the pipe, and the narrator rendered
        // this one as "run the bootstrap script".
        note("running code from the internet", covered: ["internet", "download"],
             when: Self.pipesIntoInterpreter(rawArgument))
        // Which host, spoken, when a URL is buried inside a larger argument
        // and the phrase dropped it. A clause cannot carry this — the name of
        // the host is the whole point. An argument that IS a URL (WebFetch)
        // is skipped: its object already stands for the host, and appending
        // it only produced "an Apple documentation page, from
        // developer.apple.com".
        if !argument.hasPrefix("http"),
           let reached = Self.remoteHost(in: rawArgument),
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
    /// argument holds nothing unspoofable to name: an MCP call (its name is
    /// already the action), a structured argument object, a search query,
    /// and a subagent prompt — prose the gated agent wrote, whose head words
    /// are exactly what must not be laundered into a position of trust.
    var spokenAnchor: String? {
        guard !isMCP, !rawArgument.isEmpty, !rawArgumentIsStructured else { return nil }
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
    private static func list(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
    }

    /// A shell command reduced to something a voice can read: the first
    /// clause only, flags dropped, paths collapsed to their last component.
    static func speakableCommand(_ raw: String, words limit: Int = 6) -> String {
        let firstClause = raw
            .components(separatedBy: CharacterSet(charactersIn: "|&;\n"))
            .first ?? raw
        let spoken = firstClause
            .split(separator: " ")
            .map(String.init)
            // Flags and redirections are noise read aloud — "swift build 2>"
            // is worse than "swift build". The risk markers, not this, are
            // what keep a meaningful flag like --force in the sentence.
            .filter { !$0.hasPrefix("-") && !$0.contains(">") && !$0.contains("<") }
            // Bare shell punctuation — the "{" of a brace group, a stray ")".
            // Nothing here is a word, and each one is read out as one.
            .filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }
            .map { token -> String in
                token.contains("/") ? basename(token) : token
            }
            .filter { !$0.isEmpty }
            .prefix(limit)
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " \"'`"))
        return spoken.isEmpty ? truncate(raw, limit: 60) : spoken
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
    static func host(_ raw: String) -> String {
        URL(string: raw.trimmingCharacters(in: .whitespaces))?.host
            ?? truncate(raw, limit: 60)
    }

    /// The host of the first http(s) URL anywhere in `text`, or nil. Local
    /// addresses are not a reach off the machine and are not worth a clause.
    static func remoteHost(in text: String) -> String? {
        guard let range = text.range(of: "https://") ?? text.range(of: "http://") else {
            return nil
        }
        let rest = text[range.upperBound...]
        let authority = rest.prefix { !" \t\n\"'`/?#|;&".contains($0) }
        let name = authority.split(separator: "@").last.map(String.init) ?? String(authority)
        let bare = name.split(separator: ":").first.map(String.init) ?? name
        guard !bare.isEmpty, bare != "localhost", !bare.hasPrefix("127."), bare != "0.0.0.0" else {
            return nil
        }
        return bare
    }

    /// The value the narrator paraphrases and the fallback object is built
    /// from: what the tool is pointed at, ignoring the CLI's `description`.
    /// The description is a model-written sentence that is sometimes strange
    /// ("i'll push this up now yeah?"); paraphrasing it would launder that
    /// weirdness into the announcement instead of past it.
    /// `pattern` and `query` come BEFORE `path` here, unlike `summarize`'s
    /// order: what a Grep is looking FOR is the interesting half, and "search
    /// your files for Sources" names the haystack instead of the needle.
    static func rawArgument(input: [String: Any]) -> (text: String, isStructured: Bool) {
        for key in ["command", "url", "pattern", "query", "file_path", "path", "prompt"] {
            if let value = input[key] as? String, !value.isEmpty {
                return (value, false)
            }
        }
        guard !input.isEmpty else { return ("", false) }
        // No key we recognize — an MCP tool's own argument object, typically.
        // Compact JSON rather than "key: value, key: value": the narrator
        // paraphrases JSON well and the prose-ish join badly (it read one
        // straight back as "Fixes #37, owner: hevi-public, repo: natter").
        // Nothing downstream speaks this verbatim; see spokenObjectFallback.
        guard let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8)
        else { return ("", false) }
        return (json, true)
    }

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

    /// One readable line describing the request, preferring the CLI's own
    /// description over guessing from the raw input. Falls back through the
    /// input keys that actually say something, then to compact JSON.
    static func summarize(description: String?, input: [String: Any]) -> String {
        if let description, !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return truncate(description)
        }
        for key in ["command", "file_path", "path", "url", "query", "pattern", "prompt"] {
            if let value = input[key] as? String, !value.isEmpty {
                return truncate(value)
            }
        }
        guard !input.isEmpty else { return "(no arguments)" }
        let pairs = input.keys.sorted().compactMap { key -> String? in
            guard let value = input[key] else { return nil }
            return "\(key): \(String(describing: value))"
        }
        return truncate(pairs.joined(separator: ", "))
    }

    private static func truncate(_ text: String, limit: Int = 140) -> String {
        let flat = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard flat.count > limit else { return flat }
        return String(flat.prefix(limit - 1)) + "…"
    }
}

/// What the user decided about a pending ask.
public enum PermissionDecision: String, Sendable, Codable, Equatable {
    /// Run it this once; ask again next time.
    case allowOnce
    /// Run it, and stop asking for this tool (persisted globally by the app).
    case allowAlways
    /// Refuse. The agent is told and continues the conversation.
    case deny

    public var isAllow: Bool { self != .deny }

    public var displayName: String {
        switch self {
        case .allowOnce: return "Allowed once"
        case .allowAlways: return "Always allowed"
        case .deny: return "Denied"
        }
    }
}

/// Spoken (or typed) answers to a pending approval.
///
/// Deliberately narrow: only short, unambiguous utterances count as an
/// answer. Anything else returns nil and travels to claude as ordinary
/// speech, so a pending prompt never swallows a real sentence.
public enum PermissionVoiceAnswer: Sendable, Equatable {
    case yes
    case always
    case no

    public var decision: PermissionDecision {
        switch self {
        case .yes: return .allowOnce
        case .always: return .allowAlways
        case .no: return .deny
        }
    }

    private static let affirmatives: Set<String> = [
        "yes", "yeah", "yep", "yup", "ok", "okay", "sure", "allow", "allow it",
        "approve", "approved", "go ahead", "do it", "please do", "fine",
        "yes please", "allow once", "go for it", "permit it",
    ]
    private static let alwaysAnswers: Set<String> = [
        "always", "always allow", "allow always", "yes always", "always yes",
        "don't ask again", "dont ask again", "stop asking",
    ]
    private static let negatives: Set<String> = [
        "no", "nope", "nah", "deny", "denied", "don't", "dont", "do not",
        "no thanks", "no thank you", "cancel", "stop", "reject", "block it",
        "don't allow", "dont allow", "no way",
    ]

    /// nil = not an answer; the utterance belongs to the conversation.
    public static func parse(_ text: String) -> PermissionVoiceAnswer? {
        let normalized = text
            .lowercased()
            .unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) || $0 == " " ? Character($0) : " " }
            .reduce(into: "") { $0.append($1) }
            .split(separator: " ")
            .joined(separator: " ")
        guard !normalized.isEmpty else { return nil }
        // A long sentence that merely contains "yes" is conversation, not an
        // answer — only a short utterance can be one.
        guard normalized.split(separator: " ").count <= 4 else { return nil }
        if alwaysAnswers.contains(normalized) { return .always }
        if affirmatives.contains(normalized) { return .yes }
        if negatives.contains(normalized) { return .no }
        return nil
    }
}
