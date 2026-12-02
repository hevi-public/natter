import Combine
import Foundation
import NatterSpeech
import NatterApprovals
import NatterComposition
import NatterProtocol
import NatterSupport

/// Interruptible voice conversation with a persistent, streaming Claude
/// session. The whole pipeline lives in `NatterComposition.VoiceSession`; this
/// command is a thin terminal renderer over its published state, plus
/// raw-mode key handling (Space = send now, Return/q = quit, and since
/// natter#251 `t` = type a message; `ChatKeys`).
func runChat(_ args: [String]) async throws {
    let opts = Options(args)
    var config = ChatConfig()
    // PR 4.4: ttsEngine is now `TTSEngine`, not a bare String — mirrors the
    // --barge-in/--mic/--capability validate-or-throw shape below rather than
    // accepting anything and failing later, deep in the pipeline.
    if let engine = opts.named["engine"] {
        guard let parsed = TTSEngine(rawValue: engine) else {
            throw CLIError("unknown --engine '\(engine)' (kokoro | qwen | apple)")
        }
        config.ttsEngine = parsed
    }
    config.ttsVoice = opts.named["voice"]
    config.localeID = opts.named["locale"]
    // Short pause = eager send; a false trigger mid-thought is repaired by the
    // engine's continuation logic instead of making the user wait out a long pause.
    if let pause = opts.named["pause"].flatMap(Double.init) {
        config.pauseSeconds = pause
    }
    // Speech within this window of a send — while the reply is under two
    // sentences — is treated as a continuation of the same thought.
    if let window = opts.named["new-thought"].flatMap(Double.init) {
        config.newThoughtSeconds = window
    }
    config.echoCancellation = opts.named["aec"] != "off"
    // Whether the MIC may interrupt a reply. `--vad off` is the old name for
    // "no fast energy path", which is exactly what `speech` means now.
    if let mode = opts.named["barge-in"] {
        guard let parsed = BargeInMode(rawValue: mode) else {
            throw CLIError("unknown --barge-in '\(mode)' (full | speech | off)")
        }
        config.bargeIn = parsed
    } else if opts.named["vad"] == "off" {
        config.bargeIn = .speechOnly
    }
    // Turn-taking control: open (endpointing), ptt / toggle (user-gated mic).
    // In a terminal there are no key-up events, so both gated modes behave as
    // toggle: Space opens the mic, Space again closes it and sends.
    if let mic = opts.named["mic"] {
        guard let mode = MicMode(rawValue: mic) else {
            throw CLIError("unknown --mic '\(mic)' (open | ptt | toggle)")
        }
        config.micMode = mode
    }
    config.workspaceDirectory = opts.named["workspace"]
    config.model = opts.named["model"]  // opus | sonnet | haiku, nil = CLI default
    // Which agent runs the conversation (ADR 0023): claude (the default) or
    // copilot, GitHub Copilot CLI over ACP.
    if let harness = opts.named["harness"] {
        guard let kind = HarnessKind(argumentName: harness) else {
            throw CLIError("unknown --harness '\(harness)' (claude | copilot)")
        }
        config.harness = kind
        // Said here rather than dropped silently at launch: natter's model
        // names are Claude's (`PipelineBackends.launchModel`).
        if kind == .copilotCLI, config.model != nil {
            throw CLIError(
                "--model is not passed to Copilot: it runs the model Copilot itself is set to "
                + "(its /model command, or COPILOT_MODEL)")
        }
    }
    config.auditoryCues = opts.named["cues"] != "off"
    if let capability = opts.named["capability"] {
        guard let level = CapabilityLevel(rawValue: capability) else {
            throw CLIError("unknown --capability '\(capability)' (read-only | edit | full)")
        }
        config.capability = level
        // Said here rather than narrowed silently at launch.
        if !config.harness.capabilityLevels.contains(level) {
            throw CLIError(
                "--capability \(capability) is not offered with --harness \(config.harness.argumentName): "
                + "\(config.harness.displayName) has no sandbox to run an unasked shell in (read-only | edit)")
        }
    }
    // Comma-separated override for the never-readable folders; "none" disables.
    if let privates = opts.named["private-folders"] {
        config.privateFolders = privates == "none"
            ? []
            : privates.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }
    config.resumeSessionID = opts.named["resume"]
    // No microphone, no speakers, no local voices — the real claude over
    // null audio/STT/TTS backends, for machines without audio (CI, probes).
    // Give it LAST: the option parser takes the argument after a `--flag`
    // as its value, so `--headless --engine apple` would swallow `--engine`.
    let headless = opts.named["headless"] != nil
    try await runChatLoop(config: config, headless: headless)
}

@MainActor
private func runChatLoop(config configIn: ChatConfig, headless: Bool) async throws {
    var config = configIn
    // Same standing rules the app honors — a tool the user chose "always
    // allow" for does not re-prompt here either.
    let permissions = PermissionRuleStore()
    let harness = config.harness
    config.alwaysAllowedTools = permissions.alwaysAllowed(for: harness)
    // Every settled ask is recorded here, whichever channel answered it — a
    // spoken "always allow", a typed one, or the y/a/n keys below. Before PR
    // 5.2b only the keys recorded, so `verify-permission.sh voice` could not have
    // found the rule in the file. Same shape as AppModel.approvalRecorder().
    let (engine, viewModel) = InProcessComposition.make(
        config: config,
        backends: headless ? .headless : .live,
        onApprovalResolved: { resolved in
            Task { @MainActor in
                permissions.record(resolved.ask, decision: resolved.decision, harness: harness)
            }
        }
    )
    /// Answers the oldest pending prompt, exactly as the app's AppModel.decide
    /// does. Returns false when nothing is pending. Recording is the engine's
    /// report, not this function's (see above).
    @MainActor func answerApproval(_ decision: PermissionDecision) -> Bool {
        guard let ask = viewModel.pendingApprovals.first else { return false }
        engine.decidePermission(requestID: ask.requestID, decision)
        return true
    }
    // Cycled live by the `b` key / a bare `b` line — the headless way to
    // exercise the runtime path that the app's picker drives.
    var bargeIn = config.bargeIn
    @MainActor func cycleBargeIn() {
        let all = BargeInMode.allCases
        bargeIn = all[(all.firstIndex(of: bargeIn)! + 1) % all.count]
        engine.setBargeIn(bargeIn)
        print("\nbarge-in: \(bargeIn.rawValue)")
    }
    let renderer = TerminalChatRenderer(agent: config.harness)
    let (quitEvents, quitBuilder) = AsyncStream<Void>.makeStream()

    var cancellables: Set<AnyCancellable> = []
    viewModel.$transcript
        .sink { renderer.render($0) }
        .store(in: &cancellables)
    viewModel.$partialText
        .sink { renderer.renderPartial($0) }
        .store(in: &cancellables)
    viewModel.$pendingApprovals
        .removeDuplicates()
        .sink { renderer.renderApprovals($0) }
        .store(in: &cancellables)
    viewModel.$status
        .dropFirst()
        .sink { status in
            if case .failed = status { quitBuilder.yield(()) }
        }
        .store(in: &cancellables)

    await engine.start()
    // MUST read the actor, not the VM mirror: start()'s catch sets .failed on
    // the actor before returning, but the mirror is an async hop behind — a
    // mirror read here would print "chat ready" and exit 0 on a failed start. (H1)
    if case .failed(let failure) = await engine.status {
        throw CLIError(failure.message)
    }

    print("chat ready (tts: \(config.ttsEngine.rawValue), \(ChatAgentLines.session(config.harness)), echo cancellation: \(config.echoCancellation ? "on" : "OFF — barge-in disabled, use headphones"), barge-in: \(config.bargeIn.rawValue))"
        + (headless ? " [headless: no microphone, silent playback, typed input only]" : ""))
    if config.micMode == .open {
        print("speak when ready; pause \(String(format: "%.1f", config.pauseSeconds))s (or Space) to send — keep talking to continue your thought; talk over the bot to interrupt; Return to quit\n")
    } else if config.micMode == .toggle {
        print("mic mode toggle: Space unmutes (listens + auto-sends on pauses), Space again mutes; Return to quit\n")
    } else {
        print("mic mode ptt: Space opens the mic, Space again closes it and sends; Return to quit\n")
    }

    // Raw terminal mode so single keypresses arrive immediately. RawTerminal
    // puts the settings back on every way out, Ctrl-C included (natter#251).
    let interactiveTTY = isatty(STDIN_FILENO) == 1
    if interactiveTTY {
        RawTerminal.enter()
        print("t types a message: Return sends it, Esc goes back to these keys\n")
    }
    defer { RawTerminal.restore() }
    /// Does what one input at the terminal says (`ChatKeys`, natter#251).
    /// False once the session is to end.
    @MainActor func perform(_ action: ChatKeyAction) -> Bool {
        switch action {
        case .micGesture:
            if config.micMode.isGated {
                engine.micToggle()
            } else {
                engine.sendNow()
            }
        case .cycleBargeIn:
            cycleBargeIn()
        case .approval(let decision):
            // A parked ask claims y/a/n; with none parked the key does nothing,
            // as before.
            _ = answerApproval(decision)
        case .quit:
            quitBuilder.yield(())
            return false
        case .send(let line):
            engine.sendText(line)
        case .write(let text):
            renderer.writeTyped(text, onFreshLine: false)
        case .writeOnFreshLine(let text):
            renderer.writeTyped(text, onFreshLine: true)
        }
        return true
    }
    let keyTask = Task.detached {
        guard interactiveTTY else {
            // Piped stdin: line-oriented, so a conversation can be driven
            // without a microphone. A blank line (or "q") quits — which is
            // what the existing headless recipes send; a whitespace-only line
            // is the Space gesture; anything else is a typed message.
            var pending = [UInt8]()
            var byte: UInt8 = 0
            while true {
                let count = read(STDIN_FILENO, &byte, 1)
                guard count > 0 else {
                    quitBuilder.yield(())
                    return
                }
                guard byte == 0x0A else {
                    pending.append(byte)
                    continue
                }
                let line = String(decoding: pending, as: UTF8.self)
                pending.removeAll()
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if line.isEmpty || trimmed == "q" {
                    quitBuilder.yield(())
                    return
                }
                await MainActor.run {
                    if trimmed.isEmpty {
                        config.micMode.isGated ? engine.micToggle() : engine.sendNow()
                    } else if trimmed == "b" {
                        cycleBargeIn()
                    } else if let decision = approvalDecision(forKey: trimmed),
                              answerApproval(decision) {
                        // A parked approval owns a bare y/a/n line; anything
                        // else is a message, exactly as before.
                    } else {
                        engine.sendText(trimmed)
                    }
                }
            }
        }
        await readKeys(
            approvalPending: { !viewModel.pendingApprovals.isEmpty },
            perform: perform,
            endOfInput: { quitBuilder.yield(()) }
        )
    }

    // Runs until a quit key arrives or the engine fails.
    for await _ in quitEvents { break }

    keyTask.cancel()
    cancellables.removeAll()
    let failure: String?
    // Same H1 rule as after start(): the actor is the truth, not the mirror.
    if case .failed(let engineFailure) = await engine.status {
        failure = engineFailure.message
    } else {
        failure = nil
    }
    _ = await engine.stop()
    RawTerminal.restore()
    if let failure { printFinalSegment(failure) }
    print("\nbye")
}

/// The interactive terminal's loop (natter#251). Every byte goes through
/// `ChatKeys`, and this only does what it says. After an Esc it waits
/// `ChatKeys.escapeQuiet` to learn whether the Esc key was pressed or an arrow
/// or an Alt chord is arriving.
private func readKeys(
    approvalPending: @escaping @MainActor () -> Bool,
    perform: @escaping @MainActor (ChatKeyAction) -> Bool,
    endOfInput: @escaping () -> Void
) async {
    var keys = ChatKeys()
    var byte: UInt8 = 0
    while true {
        let input: ChatTerminalInput
        if keys.wantsQuiet, !inputArrives(within: ChatKeys.escapeQuiet) {
            input = .quiet
        } else {
            guard read(STDIN_FILENO, &byte, 1) > 0 else {
                endOfInput()
                return
            }
            input = .byte(byte)
        }
        let pending = await MainActor.run { approvalPending() }
        let actions = keys.feed(input, approvalPending: pending)
        guard await MainActor.run(body: { actions.allSatisfy(perform) }) else { return }
    }
}

/// Whether stdin has a byte to read within `milliseconds`.
private func inputArrives(within milliseconds: Int32) -> Bool {
    var descriptor = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
    return poll(&descriptor, 1, milliseconds) > 0
}

// MARK: - terminal renderer

/// Diff-renders `VoiceSession.transcript` / `partialText` into the output the
/// pre-refactor CLI produced — except that since #103 a reply split by a tool
/// call is several bubbles: a `you:` line and a streaming `claude:` line per
/// assistant bubble, `[tool…]` markers on their own line between the bubbles
/// they split, `[interrupted]`/`[continuing]` notices on their own lines, and
/// a \r-rewritten partial line while listening. Since natter#251 a reply is
/// printed as the app's bubble shows it, without its `<say>…</say>`
/// (`ShownReplyStream`).
@MainActor
private final class TerminalChatRenderer {
    private var knownTurns: Set<UUID> = []
    private var replies: [UUID: ShownReplyStream] = [:]
    private var completedTurns: Set<UUID> = []
    private var printedUserTurns: Set<UUID> = []
    /// True while the cursor sits at the end of an unterminated line
    /// (streaming reply text, or a partial transcript).
    private var midLine = false
    /// What a reply line starts with: the answering agent's `--harness` name.
    private let replyPrefix: String

    init(agent: HarnessKind) {
        replyPrefix = ChatAgentLines.replyPrefix(agent)
    }

    func render(_ turns: [ChatTurn]) {
        for (index, turn) in turns.enumerated() {
            if !knownTurns.contains(turn.id) {
                knownTurns.insert(turn.id)
                renderNew(turn, at: index, in: turns)
            } else if turn.role == .assistant {
                renderGrowth(turn)
            }
            if turn.role == .assistant, turn.isComplete, !completedTurns.contains(turn.id) {
                completedTurns.insert(turn.id)
                endLine()
            }
        }
    }

    /// Announces newly-parked approval requests. The engine holds the claude
    /// turn open until one is answered, so a silent CLI would look hung.
    private var announcedApprovals: Set<String> = []

    func renderApprovals(_ asks: [PermissionAsk]) {
        let live = Set(asks.map(\.requestID))
        announcedApprovals.formIntersection(live)
        for ask in asks where !announcedApprovals.contains(ask.requestID) {
            announcedApprovals.insert(ask.requestID)
            endLine()
            print("[approval] \(ask.friendlyName): \(ask.inputSummary)")
            print("[approval] (y)es once / (a)lways / (n)o — or say yes / no")
            // The conversation is PARKED on this answer. Through a pipe
            // stdout is block-buffered, so without an explicit flush the
            // question sits in the buffer and any script driving the CLI
            // waits for a prompt it cannot see (observed: a 60s probe
            // timeout on a prompt that had arrived at t+8s).
            fflush(stdout)
        }
    }

    func renderPartial(_ text: String) {
        // An empty partial means "cleared for send" — leave the spoken text
        // on screen until the you: line replaces it, like the CLI always did.
        guard !text.isEmpty else { return }
        printPartial(text)
        midLine = true
    }

    private func renderNew(_ turn: ChatTurn, at index: Int, in turns: [ChatTurn]) {
        switch turn.role {
        case .user:
            // Deferred: the engine may still withdraw this bubble if a
            // continuation merges more speech into it, and a terminal can't
            // unprint — so the you: line waits until the reply starts.
            break
        case .assistant:
            flushPendingUser(before: index, in: turns)
            // The prefix is printed even when nothing is shown yet (a reply that
            // opens with a `<say>`): verify-typed.sh looks for the prefix.
            print(replyPrefix, terminator: "")
            fflush(stdout)
            midLine = true
            renderGrowth(turn)
        case .notice:
            flushPendingUser(before: index, in: turns)
            endLine()
            print(turn.text)
        }
    }

    /// Prints the nearest preceding unprinted user turn — the you: line —
    /// right before its reply's first output.
    private func flushPendingUser(before index: Int, in turns: [ChatTurn]) {
        for j in stride(from: index - 1, through: 0, by: -1) {
            let turn = turns[j]
            guard turn.role == .user else { continue }
            if !printedUserTurns.contains(turn.id) {
                printedUserTurns.insert(turn.id)
                printFinalSegment("you: \(turn.text)")
                midLine = false
            }
            break
        }
    }

    private func renderGrowth(_ turn: ChatTurn) {
        var reply = replies[turn.id] ?? ShownReplyStream()
        let output = reply.update(turn.text)
        replies[turn.id] = reply
        switch output {
        case .append(let added):
            guard !added.isEmpty else { return }
            print(added, terminator: "")
        case .restart(let shown):
            endLine()
            print("\(replyPrefix)\(shown)", terminator: "")
        }
        fflush(stdout)
        midLine = true
    }

    /// What line mode writes (`ChatKeys`): its prompt, the echo and redraws.
    /// `onFreshLine` ends a line in progress first, such as a streaming reply.
    func writeTyped(_ text: String, onFreshLine: Bool) {
        if onFreshLine { endLine() }
        print(text, terminator: "")
        fflush(stdout)
        midLine = !(text.isEmpty || text.hasSuffix("\n") || text.hasSuffix("\u{1B}[2K"))
    }

    private func endLine() {
        guard midLine else { return }
        print("")
        midLine = false
    }
}
