import Foundation
import NatterProtocol

// StructuredOperand — what an MCP call acts on, named from its argument
// object (natter#136).
//
// Natter is not an MCP client: it reads Claude Code's control protocol, and a
// real `can_use_tool` request for an MCP tool carries only `tool_name`,
// `display_name` (the title-cased tool name, not the server's title), `input`
// and `permission_suggestions` — no `readOnlyHint`, no `destructiveHint`, no
// server title (captured from the installed CLI, 2026-09-19). So the argument
// object is the only thing that says what the call is pointed at, and until
// this type existed nothing said it: every MCP approval announced "use GitHub
// to issue write", which is true of a label edit and of closing the issue.
//
// The trust rule is NOT authorship — the Bash anchor is agent-written too —
// but whether what is spoken is what will execute:
//
//   * A VALUE is acted on. The agent cannot say `issue_number: 126` and have
//     127 updated; the server receives the number the listener heard. Typed
//     values are the trustworthy half, so they are spoken.
//   * A FIELD NAME is steerable. Natter never sees the server's `inputSchema`,
//     so the agent can add a key the server ignores —
//     `{"only_a_harmless_label_change": true}` — purely to put words in the
//     sentence. Bounded here (at most three, snake_case only, humanized) and
//     never able to remove anything: `riskSuffix` has no dedup at all since
//     2026-09-19 (natter#154), so a field named `remove_stale` cannot drop
//     "deleting files" (INV-S46-clause-undisarmable). Until then the refusal
//     was MCP-specific (`trusted = deterministic && !isMCP`); now there is
//     nothing to refuse.
//
// A free-form value is never spoken. Prose, arrays, objects and booleans
// contribute their field NAME and nothing else, which is what keeps a commit
// message or a file body out of an eyes-free announcement.
//
// Depth 1 only, and the object is re-parsed from `PermissionAsk.rawArgument`
// rather than threaded through `NatterProtocol` as a typed JSON value: the
// text is already sorted-keys compact JSON, and a new wire type with no
// reader is a wire change nobody asked for.
enum StructuredOperand {
    /// The spoken operand, or nil when the object holds nothing nameable.
    /// The announcement falls back to naming the tool alone, as it always did.
    static func spoken(json: String) -> String? {
        guard let object = object(json) else { return nil }
        return spoken(fields: object)
    }

    /// The values a shell risk clause may be computed over: an MCP argument is
    /// mostly the server's own data, and `riskSuffix` tokenising all of it let
    /// agent prose raise clauses that were simply false — `push_files` with
    /// `message: "rm -rf the old build dir with sudo"` announced itself "as
    /// root and deleting files" (verified by `natter narrate`, 2026-09-19).
    /// A clause nobody believes protects no one (#46), so the shell clauses
    /// see only the fields that really are a command. `remoteHost` is not
    /// restricted this way — a URL anywhere in an MCP argument is a real reach
    /// off the machine — and neither is any non-MCP tool, whose `rawArgument`
    /// IS the command.
    static func commandText(json: String) -> String {
        text(json: json, where: isCommandShaped)
    }

    /// Every string value in the object, decoded. `JSONSerialization` writes
    /// `https:\/\/host` (verified 2026-09-19), so a URL buried in an MCP
    /// argument is invisible to `remoteHost(in:)` while the text is still
    /// JSON — the clause that names which host is being reached would simply
    /// never fire for an MCP call. It is not narrowed to command-shaped keys:
    /// a URL in any field is a real reach off the machine.
    static func valueText(json: String) -> String {
        text(json: json, where: { _ in true })
    }

    private static func text(json: String, where include: (String) -> Bool) -> String {
        guard let object = object(json) else { return "" }
        return object.keys.sorted().filter(include).compactMap { key -> String? in
            switch object[key] {
            case let text as String: return text
            case let list as [Any]: return list.compactMap { $0 as? String }.joined(separator: " ")
            default: return nil
            }
        }.joined(separator: " ")
    }

    // MARK: shapes

    /// `command`, `cmd`, `script`, `shell`, `args` — the keys of the MCP tools
    /// that really execute something. Matched on the last underscore-separated
    /// component too, so `shell_command` counts: the direction of error there
    /// is a clause raised that need not have been, which is the side #46 says
    /// to err on.
    private static let commandKeys: Set<String> = ["command", "cmd", "script", "shell", "args"]

    private static func isCommandShaped(_ key: String) -> Bool {
        let key = key.lowercased()
        guard let last = key.split(separator: "_").last else { return false }
        return commandKeys.contains(key) || commandKeys.contains(String(last))
    }

    /// The keys whose value is a filesystem path, spoken as a basename for the
    /// same reason a `Write`'s is: a read-aloud absolute path is the thing the
    /// announcement exists to stop being.
    private static func isPathShaped(_ key: String) -> Bool {
        let key = key.lowercased()
        guard let last = key.split(separator: "_").last else { return false }
        return ["path", "file", "filename", "dir", "directory", "folder"].contains(String(last))
    }

    /// `method`, `action`, `operation`, `op` — a single MCP tool commonly
    /// carries several operations behind one name (`issue_write` both updates
    /// and closes), and which one it is belongs at the front of the sentence.
    private static func isVerbShaped(_ key: String) -> Bool {
        ["method", "action", "operation", "op"].contains(key.lowercased())
    }

    /// `id`, `number`, `issue_id`, `pull_request_number` — the noun is the key
    /// with that suffix removed, so 136 is spoken as "issue 136" rather than
    /// as a bare integer nobody can place.
    private static func nounForInteger(_ key: String) -> String? {
        if key == "id" || key == "number" { return PermissionAsk.humanize(key).lowercased() }
        for suffix in ["_id", "_number"] where key.hasSuffix(suffix) {
            let noun = String(key.dropLast(suffix.count))
            guard !noun.isEmpty else { return nil }
            return PermissionAsk.humanize(noun).lowercased()
        }
        return nil
    }

    // MARK: composition

    /// Caps, all three of them deliberately small: an announcement is answered
    /// eyes-free, at speech rate, and a listener who hears ten fields has
    /// stopped listening before the question arrives.
    private static let valuedLimit = 3
    private static let namedLimit = 3
    private static let wordLimit = 12

    static func spoken(fields object: [String: Any]) -> String? {
        var verb: String?
        var valued: [String] = []
        var named: [String] = []
        var unspeakable = 0

        for key in object.keys.sorted() {
            guard let value = object[key] else { continue }
            // A field name is spoken, so it is held to the shape of a name:
            // lower snake_case, nothing else. `humanize` then turns it into
            // words. A key that fails this is dropped whole — its value would
            // have been introduced by it — and counted into "and N more" so
            // the listener still hears that something was left out.
            guard isNameShaped(key), let name = speakable(PermissionAsk.humanize(key).lowercased())
            else {
                unspeakable += 1
                continue
            }

            if verb == nil, isVerbShaped(key), let text = value as? String, isShortToken(text),
               let spokenVerb = speakable(PermissionAsk.humanize(text).lowercased()) {
                verb = spokenVerb
                continue
            }
            if let phrase = valuedPhrase(key: key, name: name, value: value) {
                valued.append(phrase)
                continue
            }
            // Prose, an array, an object, a boolean, a value whose shape is not
            // safe to say: the field is named and its value is not.
            named.append(name)
        }

        // Everything past the caps is counted, never silently dropped.
        var overflow = unspeakable
            + max(0, valued.count - valuedLimit)
            + max(0, named.count - namedLimit)
        valued = Array(valued.prefix(valuedLimit))
        named = Array(named.prefix(namedLimit))

        // The verb leads and takes the first valued field with it, so the
        // sentence opens "update issue 136" rather than "update, issue 136".
        let head = [verb, valued.first].compactMap { $0 }.joined(separator: " ")
        guard !head.isEmpty || !named.isEmpty else { return nil }
        var tailValued = Array(valued.dropFirst())
        var tailNamed = named

        func compose() -> String {
            var parts = head.isEmpty ? [] : [head]
            parts += tailValued
            if !tailNamed.isEmpty { parts.append("with " + PermissionAsk.list(tailNamed)) }
            var text = parts.joined(separator: ", ")
            if overflow > 0 { text += "\(text.isEmpty ? "" : ", ")and \(overflow) more" }
            return text
        }

        // The word cap is the binding one when a call carries several long
        // field names. Trim from the end, where the least-trusted material is
        // (a name the agent chose before a value it must act on), and move
        // what was trimmed into the count rather than dropping it silently.
        // The head is irreducible and bounded at eight words by `speakable`,
        // so the cap holds whatever the object contains.
        while words(compose()) > wordLimit, !tailNamed.isEmpty || !tailValued.isEmpty {
            if !tailNamed.isEmpty { tailNamed.removeLast() } else { tailValued.removeLast() }
            overflow += 1
        }
        return compose()
    }

    /// The field as `<name> <value>`, or nil when the value is not one this
    /// type will say out loud.
    private static func valuedPhrase(key: String, name: String, value: Any) -> String? {
        if let number = integer(value), let noun = nounForInteger(key) {
            return speakable("\(noun) \(number)")
        }
        guard let text = value as? String, !text.isEmpty else { return nil }
        if isPathShaped(key) { return speakable("\(name) \(PermissionAsk.basename(text))") }
        if text.hasPrefix("https://") || text.hasPrefix("http://") {
            return speakable("\(name) \(PermissionAsk.host(text))")
        }
        guard isSlug(text) else { return nil }
        return speakable("\(name) \(text)")
    }

    // MARK: speakability

    /// nil unless every word is one a voice can read: begins with a letter or
    /// a digit and holds nothing else structural. This is the last gate before
    /// a value reaches the announcement, and it repeats the constraints
    /// `NarrationTests.nothingUnspeakableIsSpoken` asserts — no `/`, `{`, `|`,
    /// `$`, `<`, `>`, no dash-led word — rather than trusting the shape tests
    /// above to have caught everything. `basename` and `host` both fall back to
    /// the raw text when they cannot parse it, so they can hand back anything.
    private static func speakable(_ text: String) -> String? {
        let words = text.split(separator: " ")
        // Four words is a field, not a field name. A key may hold thirty
        // characters of underscores, and `humanize` turns every one of them
        // into a word the listener has to sit through; capping here is what
        // makes the twelve-word cap below hold no matter what the object is.
        guard (1...4).contains(words.count), !heardAsAnswer(words) else { return nil }
        for word in words {
            guard let first = word.first, first.isLetter || first.isNumber else { return nil }
            guard word.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" })
            else { return nil }
        }
        return text
    }

    /// True when some window of this field would be heard as an answer to the
    /// very question it is part of. `{"allow_it": true}` humanizes to "allow
    /// it" and a repo named `yes` speaks as "owner yes" — both are on
    /// `ApprovalVoiceAnswer`'s tables, and both are text the agent chose. The
    /// field is dropped (and counted) rather than spoken.
    ///
    /// Not a claim that no window of the whole announcement can parse as one:
    /// the line has always ended in "Allow it?", and the guard for a fragment
    /// of our own speech coming back through the microphone is the echo window
    /// (`AnnouncementEcho.contains`, swept on the live path by
    /// `NatterCompositionTests/AnnouncementEchoNeverAnswersTests`). This only
    /// refuses to hand the gated agent its own way into that position.
    private static func heardAsAnswer(_ words: [Substring]) -> Bool {
        for start in words.indices {
            for end in (start + 1)...min(start + 4, words.count)
            where ApprovalVoiceAnswer.parse(words[start..<end].joined(separator: " ")) != nil {
                return true
            }
        }
        return false
    }

    /// `^[a-z][a-z0-9_]{0,30}$` — a field name the agent chose is spoken, so
    /// it may be a name and nothing more. A key of another shape (`Owner`,
    /// `a/b`, a sentence) is not humanized into speech; it is counted out.
    private static func isNameShaped(_ key: String) -> Bool {
        guard let first = key.first, first.isLowercase, first.isLetter, key.count <= 31 else {
            return false
        }
        return key.allSatisfy { ($0.isLowercase && $0.isLetter) || $0.isNumber || $0 == "_" }
    }

    /// `^[A-Za-z0-9._-]{1,40}$` — an owner, a repo, a branch, a ref: one token
    /// that is plainly an identifier rather than a sentence. Length-capped
    /// because a 300-character identifier is not one.
    private static func isSlug(_ text: String) -> Bool {
        guard (1...40).contains(text.count) else { return false }
        return text.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-" }
    }

    /// A single short word: what a `method` field holds when it really is a
    /// method ("update", "create_branch"), and not when it holds a sentence.
    private static func isShortToken(_ text: String) -> Bool {
        (1...24).contains(text.count) && isSlug(text)
    }

    // MARK: parsing

    private static func object(_ json: String) -> [String: Any]? {
        guard !json.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              !object.isEmpty
        else { return nil }
        return object
    }

    /// The integer in a JSON number, or nil for a boolean or a fraction.
    /// `NSNumber(value: 1) as? Bool` is `true` in Swift, so the boolean check
    /// has to go through CoreFoundation's type id — otherwise a flag named
    /// `dry_run_id` would announce itself as "dry run 1".
    private static func integer(_ value: Any) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              Double(number.intValue) == number.doubleValue
        else { return nil }
        return number.intValue
    }

    private static func words(_ text: String) -> Int {
        text.split(separator: " ").count
    }
}
