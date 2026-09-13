// Regression harness for issue #31: a runaway SwiftUI layout loop that crashed
// the app ~13 minutes into a conversation.
//
// WHAT IT IS FOR
//
// Two `onScrollGeometryChange` actions in ChatView used to write @State from
// inside `NSHostingView.layout()`. Doing that dirties the layout pass currently
// running, so AppKit lays out again; the re-run observes a height that changed
// underneath it, so the action fires again. It does not converge, and AppKit's
// runaway-layout guard eventually throws an NSException that its own handler
// turns into a deliberate trap — EXC_BREAKPOINT / SIGTRAP.
//
// This mirrors ChatView's transcript against a synthetic conversation and
// counts state writes per main-runloop iteration:
//
//     healthy : a handful per iteration
//     looping : hundreds, because each write re-dirties the running pass
//
// IT REPORTS A COUNT, NOT A VERDICT. Exit status is 0 whenever the run
// completed, and the numbers go to stderr on a `PROBE_RESULT` line. There is
// deliberately no pass/fail threshold: #31's own record is 7, 9, 14, 21, 49,
// 94, 267, 351, 386 and 424 re-entries across runs of the SAME unfixed code,
// plus three hard crashes and one harness that never reproduced it at all. A
// boolean cut through a spread like that is a coin toss wearing a lab coat.
// Pick a threshold later, from collected numbers for the fixed shape.
//
// WHY IT EXISTS RATHER THAN A UNIT TEST
//
// The bug only appears with a real AppKit window doing real layout, and it took
// ~13 minutes of live conversation to hit in the field. That also settles where
// it belongs: it needs a window server, so it is a hand-run check and NOT part
// of the dev-loop gate (see docs/DEV-LOOP.md).
//
// ⚠️ THIS MIRRORS ChatView's VStack SIBLINGS (the approval card, the partial-text
// slot) AROUND THE TRANSCRIPT, so it can still drift from ChatView on what sits
// NEXT TO the transcript in that VStack — two separate harnesses returned false
// all-clears during the original investigation for exactly this reason: one had
// a fixed-height container, one had no siblings. The transcript's own scroll
// rules (the FOLLOW/UNPIN modifier stack the bug actually lives in) do NOT
// drift any more: since PR 7.3 they are `TranscriptViewKit.TranscriptView`,
// the same view ChatView itself composes, not a copy of it — see the MARK
// below. `PROBE_MODE=buggy` is the one shape that is still, deliberately, a
// probe-local copy (the shared view has no reason to ever reproduce it).
//
// USAGE
//
//     swift run LayoutLoopProbe                    # current shape
//     PROBE_MODE=buggy swift run LayoutLoopProbe   # pre-#32 shape, as a control
//
//     PROBE_MODE=fixed|buggy      fixed (default) = shipped; buggy = pre-#32
//     PROBE_SCENARIO=classic|blocks
//                                 classic = one bubble per reply (the shape
//                                 that crashed). blocks = one reply split
//                                 across several bubbles with tool notices
//                                 BETWEEN them (#112's shape).
//     PROBE_SECONDS=N             run length, default 20
//     PROBE_APPROVALS=0           disable approval-card churn (the loop still
//                                 reproduced without it: measured 94)
//     PROBE_SCROLL=off|gesture|force
//                                 arms the UNPIN rule, #31's SECOND crash path.
//                                 gesture = post a synthetic scroll-wheel
//                                 event, which as of 2026-09-01 does NOT latch
//                                 isPositionedByUser; force = open that guard
//                                 directly, which is what actually covers this
//                                 path. The report says which of the two armed
//                                 it, so a gesture that silently did nothing
//                                 cannot be mistaken for coverage.
//
// Run it several times. A single clean run of the unfixed shape proves nothing.

import SwiftUI
import AppKit
import TranscriptViewKit

let env = ProcessInfo.processInfo.environment
/// `fixed` = the shape shipped in #32. `buggy` = the pre-#32 shape, kept so the
/// harness can be shown to still detect the bug it exists to catch.
let probeMode = env["PROBE_MODE"] ?? "fixed"
let scenarioName = env["PROBE_SCENARIO"] ?? "classic"
let approvalsEnabled = env["PROBE_APPROVALS"] != "0"
let scrollArming = env["PROBE_SCROLL"] ?? "off"
/// Stands in for `isPositionedByUser` having latched true after a real user
/// scroll. Only consulted when the synthetic gesture did not latch the real one.
let forceUserPositioned = scrollArming == "force"

// MARK: - Instrumentation

/// Records state writes attempted from inside the layout pass, tagged with the
/// main-runloop iteration they happened in. Grouping by iteration is what makes
/// "many writes inside one layout pass" a direct measurement rather than an
/// inference from wall-clock timing.
final class Probe: @unchecked Sendable {
    static let shared = Probe()

    private let lock = NSLock()
    private var followFires: [Int] = []
    private var unpinWrites: [Int] = []
    private var renderPasses = 0
    private var cycle = 0
    private var observer: CFRunLoopObserver?

    /// Whether SwiftUI's own `isPositionedByUser` ever came back true. The
    /// synthetic gesture may or may not latch it; recording it separately is
    /// what keeps `PROBE_SCROLL=gesture` from claiming coverage it lacks.
    private var sawUserPositioned = false

    private(set) var lastGeometry: (content: CGFloat, container: CGFloat, visibleMaxY: CGFloat) = (0, 0, 0)

    /// Bumps once per completed pass through the main runloop, so everything
    /// recorded between two bumps happened inside a single pass.
    func installCycleObserver() {
        let obs = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0
        ) { [weak self] _, _ in
            guard let self else { return }
            self.lock.lock(); self.cycle += 1; self.lock.unlock()
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), obs, .commonModes)
        observer = obs
    }

    func noteFollow() { lock.lock(); followFires.append(cycle); lock.unlock() }
    func noteUnpin()  { lock.lock(); unpinWrites.append(cycle); lock.unlock() }
    func noteRenderPass() { lock.lock(); renderPasses += 1; lock.unlock() }
    func noteUserPositioned() { lock.lock(); sawUserPositioned = true; lock.unlock() }

    func sample(_ g: ScrollGeometry) {
        lock.lock()
        lastGeometry = (g.contentSize.height, g.containerSize.height, g.visibleRect.maxY)
        lock.unlock()
    }

    /// Worst-case writes in any single runloop iteration, per rule. The peak is
    /// the measurement that matters: a runaway is many writes inside ONE pass,
    /// and a total alone cannot tell that apart from a long, healthy run.
    private func peaks() -> (follow: Int, unpin: Int) {
        lock.lock(); let f = followFires, u = unpinWrites; lock.unlock()
        func peak(_ xs: [Int]) -> Int {
            var byCycle: [Int: Int] = [:]
            for c in xs { byCycle[c, default: 0] += 1 }
            return byCycle.values.max() ?? 0
        }
        return (peak(f), peak(u))
    }

    /// The report. One human block, and one `PROBE_RESULT` line that
    /// verify-layout-loop.sh parses — no verdict in either, on purpose.
    func report(turns: Int) -> String {
        let p = peaks()
        lock.lock()
        let followTotal = followFires.count
        let unpinTotal = unpinWrites.count
        let renders = renderPasses
        let userPositioned = sawUserPositioned
        let cycles = cycle
        lock.unlock()
        let g = lastGeometry
        let gap = g.content - g.visibleMaxY
        let worst = max(p.follow, p.unpin)

        // What actually armed the UNPIN rule, as opposed to what was asked for.
        let armed: String
        switch scrollArming {
        case "gesture": armed = userPositioned ? "gesture (latched)" : "gesture (DID NOT latch — unpin path untested)"
        case "force":   armed = userPositioned ? "force (+ real latch)" : "force (guard opened directly)"
        default:        armed = "off — unpin path not exercised"
        }

        let result = "PROBE_RESULT mode=\(probeMode) scenario=\(scenarioName) "
            + "approvals=\(approvalsEnabled ? 1 : 0) scroll=\(scrollArming) "
            + "armed=\(userPositioned || forceUserPositioned ? 1 : 0) latched=\(userPositioned ? 1 : 0) "
            + "turns=\(turns) cycles=\(cycles) renders=\(renders) "
            + "follow_total=\(followTotal) follow_peak=\(p.follow) "
            + "unpin_total=\(unpinTotal) unpin_peak=\(p.unpin) peak=\(worst) gap=\(Int(gap))"

        return """

        ── LayoutLoopProbe (mode: \(probeMode), scenario: \(scenarioName)) ──────
          transcript turns .................... \(turns)
          runloop iterations .................. \(cycles)
          writes recorded (total) ............. \(followTotal + unpinTotal)
          MAX follow writes in ONE pass ....... \(p.follow)
          MAX unpin  writes in ONE pass ....... \(p.unpin)
          unpin path .......................... \(armed)
          following: content=\(Int(g.content)) visibleMaxY=\(Int(g.visibleMaxY)) gap=\(Int(gap))pt \
        \(gap < 60 ? "(pinned)" : "(BEHIND)")
        ────────────────────────────────────────────────────────────────
        \(result)

        """
    }
}

// MARK: - Synthetic conversation

struct Turn: Identifiable, Equatable {
    let id = UUID()
    var role: Role
    var text: String
    enum Role { case user, assistant, notice }
}

struct Approval: Identifiable, Equatable {
    let id = UUID()
    var name: String
    var summary: String
}

@MainActor
final class ProbeModel: ObservableObject {
    @Published var transcript: [Turn] = []
    @Published var pendingApprovals: [Approval] = []
    @Published var partialText = ""

    private let userLines = [
        "Could you check the project and tell me what you find in there?",
        "Yeah, right, please. Go ahead and write that up for me.",
        "I don't know, this is something to decide later on I think.",
        "One thing that popped into my mind — has this got a board yet?",
    ]
    private let replyLines = [
        "Right — I'll park that as an open question and come back to it once the rest is settled.",
        "That fits nicely: columns like Ready, In progress and Done, with the crash work as the first card.",
        "Got it. Setting that up goes into the plan as step one, and I'll write the rest around it.",
        "Fair enough. I'll leave it as it stands and flag anything that needs your call.",
    ]
    private let toolNames = ["[Bash…]", "[Read…]", "[Edit…]"]

    func drive(scenario: String, approvals: Bool) async {
        if scenario == "blocks" {
            await driveBlocks(approvals: approvals)
        } else {
            await driveClassic(approvals: approvals)
        }
    }

    /// The shape the crashed session actually had: alternating turns, ONE
    /// assistant bubble per reply streaming in deltas, then a burst of tool
    /// notices underneath it, with approval cards arriving and leaving — the
    /// last of which animates the transcript's viewport height.
    private func driveClassic(approvals: Bool) async {
        var round = 0
        while !Task.isCancelled {
            transcript.append(Turn(role: .user, text: userLines[round % userLines.count]))
            try? await Task.sleep(for: .milliseconds(120))

            transcript.append(Turn(role: .assistant, text: ""))
            await stream(replyLines[round % replyLines.count], into: transcript.count - 1)

            for name in toolNames {
                transcript.append(Turn(role: .notice, text: name))
                await churnApproval(name, enabled: approvals)
                try? await Task.sleep(for: .milliseconds(60))
            }
            round += 1
        }
    }

    /// #112's shape: one reply becomes SEVERAL bubbles, with the tool notices
    /// sitting BETWEEN them rather than all together under the reply. Each
    /// notice seals the bubble above it and a fresh empty bubble opens below,
    /// so a single reply performs three structural insertions where `classic`
    /// performs one — and it does them while the transcript is pinned to the
    /// bottom, which is what #31 measured as the driver.
    ///
    /// This is a scenario to CHECK, not a claim: it is not established that
    /// #112 makes the crash more likely, only that it inserts more.
    private func driveBlocks(approvals: Bool) async {
        var round = 0
        while !Task.isCancelled {
            transcript.append(Turn(role: .user, text: userLines[round % userLines.count]))
            try? await Task.sleep(for: .milliseconds(120))

            // The reply OPENS with a tool call — no bubble has been shown yet.
            let opener = toolNames[round % toolNames.count]
            transcript.append(Turn(role: .notice, text: opener))
            await churnApproval(opener, enabled: approvals)

            // …then text, sealed by the next tool call, then text again, sealed
            // by the end of the reply. Splitting the same sentence keeps the
            // total streamed text comparable to `classic`, so the difference
            // between the two scenarios is the insertions, not the volume.
            let line = replyLines[round % replyLines.count]
            let words = line.split(separator: " ").map(String.init)
            let cut = max(1, words.count / 3)
            let segments = [
                words.prefix(cut).joined(separator: " "),
                words.dropFirst(cut).prefix(cut).joined(separator: " "),
                words.dropFirst(cut * 2).joined(separator: " "),
            ]

            for (i, segment) in segments.enumerated() where !segment.isEmpty {
                transcript.append(Turn(role: .assistant, text: ""))
                await stream(segment, into: transcript.count - 1)
                // Seal: the bubble stops being the open one. The last segment is
                // sealed by the reply ending, so it gets no trailing notice.
                if i < segments.count - 1 {
                    let name = toolNames[(round + i + 1) % toolNames.count]
                    transcript.append(Turn(role: .notice, text: name))
                    await churnApproval(name, enabled: approvals)
                }
                try? await Task.sleep(for: .milliseconds(60))
            }
            round += 1
        }
    }

    /// Streams `text` word by word into an existing bubble, which is the delta
    /// traffic that keeps the content height moving while insertions animate.
    private func stream(_ text: String, into index: Int) async {
        var shown = ""
        for word in text.split(separator: " ") {
            guard !Task.isCancelled, transcript.indices.contains(index) else { return }
            shown += (shown.isEmpty ? "" : " ") + word
            transcript[index].text = shown
            partialText = String(shown.suffix(40))
            try? await Task.sleep(for: .milliseconds(28))
        }
        partialText = ""
    }

    private func churnApproval(_ name: String, enabled: Bool) async {
        guard enabled else { return }
        pendingApprovals = [Approval(
            name: name.trimmingCharacters(in: CharacterSet(charactersIn: "[…]")),
            summary: "needs your approval to run against the working tree"
        )]
        try? await Task.sleep(for: .milliseconds(220))
        pendingApprovals = []
    }
}

// MARK: - Synthetic hand scroll

/// #31's second crash path only arms once `scrollPosition.isPositionedByUser`
/// latches true, which happens on the first real user scroll and stays true for
/// the session. This process is not trusted for accessibility, so a real
/// gesture cannot be driven through the HID event tap — but a scroll-wheel
/// NSEvent delivered to our own window needs no such trust, and if AppKit
/// routes it to the scroll view SwiftUI sets the flag for real.
///
/// MEASURED 2026-09-01: it does NOT latch. The event is accepted, no flag
/// comes back, and the report says so — "gesture (DID NOT latch)". Kept
/// anyway, because it is the only route to a REAL latch if a future AppKit
/// routes it, and because it fails loudly: `PROBE_SCROLL=force` is what
/// actually covers the unpin path today, and the report will not let a
/// silent no-op be mistaken for coverage.
@MainActor
func postSyntheticScroll(to window: NSWindow) {
    guard let cg = CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel,
        wheelCount: 1, wheel1: 40, wheel2: 0, wheel3: 0
    ) else { return }
    // No window-number field is set: CGEventField has no public constant for it,
    // so the event is aimed by location and `sendEvent` is left to route it.
    // Middle of the transcript, in screen coordinates flipped for CGEvent.
    let frame = window.frame
    let screenHeight = NSScreen.screens.first?.frame.height ?? frame.maxY
    cg.location = CGPoint(x: frame.midX, y: screenHeight - frame.midY)
    guard let ns = NSEvent(cgEvent: cg) else { return }
    window.sendEvent(ns)
}

// MARK: - Transcript
//
// PR 7.3: the `fixed` shape below is no longer a hand-maintained mirror of
// ChatView's modifier stack — it composes `TranscriptViewKit.TranscriptView`,
// the exact view ChatView itself now uses, wired to `Probe.shared` through
// that view's `TranscriptDiagnostics` hooks. The two cannot drift apart on
// the part of the arrangement that reproduces #31, because it is the same
// source. `PROBE_MODE=buggy` (the pre-#32 shape, kept as a control) is the
// one thing that could NOT move: the shared view only ever writes state
// through the deferred hop (that IS the fix), so the buggy shape — writing
// synchronously inside the layout pass — stays a clearly-marked, probe-local
// copy below.

struct ChatProbeView: View {
    @ObservedObject var model: ProbeModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Probe chat").font(.headline).padding(.bottom, 8)

            transcriptScrollView

            // The approval card is a sibling of the transcript, and the
            // animation below drives its insertion — so it animates the
            // transcript's container height. Load-bearing for the repro.
            if let ask = model.pendingApprovals.first {
                approvalCard(ask)
                    .padding(.top, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            Text(model.partialText.isEmpty ? " " : model.partialText)
                .font(.callout).italic().foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.head)
                .padding(.top, 6)
                .opacity(model.partialText.isEmpty ? 0 : 1)

            HStack { Text("listening…").font(.caption); Spacer() }.padding(.top, 8)
            Divider().padding(.vertical, 10)
            HStack { Button("Talk") {}; Spacer() }
        }
        .padding()
        .animation(.snappy(duration: 0.25), value: model.pendingApprovals.map(\.id))
    }

    @ViewBuilder
    private var transcriptScrollView: some View {
        if probeMode == "buggy" {
            BuggyTranscriptScrollView(transcript: model.transcript, row: row)
        } else {
            TranscriptViewKit.TranscriptView(
                transcript: model.transcript,
                onRenderPass: { Probe.shared.noteRenderPass() },
                diagnostics: TranscriptDiagnostics(
                    onFollowGeometryChange: { Probe.shared.noteFollow() },
                    onUnpinGeometryChange: { _, new, isPositionedByUser in
                        Probe.shared.sample(new)
                        if isPositionedByUser { Probe.shared.noteUserPositioned() }
                    },
                    onUnpinWillApply: { Probe.shared.noteUnpin() }
                ),
                forceUnpinGuard: forceUserPositioned,
                rowContent: row
            )
        }
    }

    private func approvalCard(_ ask: Approval) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "lock.badge.clock").foregroundStyle(.orange)
                Text("\(ask.name) needs your approval").font(.callout.weight(.semibold))
                Spacer(minLength: 8)
            }
            Text(ask.summary)
                .font(.callout).foregroundStyle(.secondary)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Button("Allow once") {}
                Button("Always allow") {}
                Button("Deny") {}
                Spacer()
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(.orange.opacity(0.22)),
                     in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private func row(_ turn: Turn, maxBubbleWidth: CGFloat) -> some View {
        switch turn.role {
        case .user:
            HStack {
                Spacer(minLength: 32)
                bubble(turn.text, user: true).frame(maxWidth: maxBubbleWidth, alignment: .trailing)
            }
        case .assistant:
            HStack {
                bubble(turn.text, user: false).frame(maxWidth: maxBubbleWidth, alignment: .leading)
                Spacer(minLength: 32)
            }
        case .notice:
            HStack { Spacer(); Text(turn.text).font(.caption).foregroundStyle(.secondary); Spacer() }
        }
    }

    private func bubble(_ text: String, user: Bool) -> some View {
        Text(text)
            .font(.body)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(user ? AnyShapeStyle(Color.accentColor.opacity(0.8))
                               : AnyShapeStyle(.regularMaterial))
            }
    }
}

// MARK: - PROBE_MODE=buggy: the pre-#32 shape, probe-local only
//
// Kept so the harness can be shown to still detect the bug it exists to
// catch (see the file header). This is NOT a mirror of a shared view — it is
// the one shape `TranscriptViewKit.TranscriptView` must never produce, so it
// has no business living there. Structurally identical to the `fixed` shape
// above it replaces (same rows, same overlay, same animations); the two
// differences are exactly the ones issue #32 fixed: the FOLLOW/UNPIN actions
// write `scrollPosition`/`isPinnedToBottom` synchronously, from inside the
// layout pass, instead of through the deferred hop.
private struct TranscriptMetrics: Equatable {
    var content: CGFloat
    var container: CGFloat
}

private extension ScrollPhase {
    var isUserDriven: Bool {
        self == .tracking || self == .interacting || self == .decelerating
    }
}

private extension ScrollGeometry {
    var isAtBottom: Bool { visibleRect.maxY >= contentSize.height - 40 }
}

private struct BuggyTranscriptScrollView<RowContent: View>: View {
    let transcript: [Turn]
    let row: (Turn, CGFloat) -> RowContent

    @State private var scrollPosition = ScrollPosition(edge: .bottom)
    @State private var isPinnedToBottom = true

    var body: some View {
        GeometryReader { outer in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(transcript) { turn in
                        row(turn, outer.size.width * 0.65)
                            .id(turn.id)
                            .transition(.asymmetric(
                                insertion: .move(edge: .bottom).combined(with: .opacity),
                                removal: .opacity
                            ))
                    }
                }
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
            .animation(.snappy(duration: 0.25), value: transcript.map(\.id))
            .scrollPosition($scrollPosition)
            // FOLLOW rule — crash path 1. Pre-#32: writes mid-layout.
            .onScrollGeometryChange(for: TranscriptMetrics.self) {
                TranscriptMetrics(content: $0.contentSize.height,
                                  container: $0.containerSize.height)
            } action: { _, _ in
                Probe.shared.noteFollow()
                guard isPinnedToBottom else { return }
                scrollPosition.scrollTo(edge: .bottom)
            }
            .onScrollPhaseChange { oldPhase, newPhase, context in
                guard newPhase.isUserDriven || (newPhase == .idle && oldPhase.isUserDriven)
                else { return }
                isPinnedToBottom = context.geometry.isAtBottom
            }
            // UNPIN rule — crash path 2, armed only once isPositionedByUser
            // latches. Pre-#32: writes mid-layout.
            .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { old, new in
                Probe.shared.sample(new)
                if scrollPosition.isPositionedByUser { Probe.shared.noteUserPositioned() }
                guard scrollPosition.isPositionedByUser || forceUserPositioned,
                      old.contentSize.height == new.contentSize.height,
                      old.containerSize.height == new.containerSize.height else { return }
                Probe.shared.noteUnpin()
                isPinnedToBottom = new.isAtBottom
            }
            .onChange(of: transcript) { _, _ in Probe.shared.noteRenderPass() }
            .onAppear { scrollPosition.scrollTo(edge: .bottom) }
            .overlay(alignment: .bottomTrailing) {
                if !isPinnedToBottom && !transcript.isEmpty {
                    Image(systemName: "arrow.down")
                        .frame(width: 30, height: 30)
                        .background(.thinMaterial, in: Circle())
                        .padding(10)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .animation(.easeOut(duration: 0.15), value: isPinnedToBottom)
        }
    }
}

// MARK: - Host

@main
struct ProbeApp: App {
    @StateObject private var model = ProbeModel()

    init() { Probe.shared.installCycleObserver() }

    var body: some Scene {
        WindowGroup {
            // A split view, because ChatView lives in one — the crash stack ran
            // through _NSConstraintBasedLayoutHostingView.
            NavigationSplitView {
                List { Text("Probe chat") }.frame(minWidth: 180)
            } detail: {
                ChatProbeView(model: model)
            }
            .frame(width: 900, height: 560)
            .task {
                let seconds = Double(env["PROBE_SECONDS"] ?? "20") ?? 20
                let driver = Task { await model.drive(scenario: scenarioName, approvals: approvalsEnabled) }

                if scrollArming == "gesture" {
                    // After the transcript has content to scroll, and once more
                    // later — the first window may not be key yet at launch.
                    try? await Task.sleep(for: .seconds(2))
                    if let window = NSApp.windows.first { postSyntheticScroll(to: window) }
                    try? await Task.sleep(for: .seconds(2))
                    if let window = NSApp.windows.first { postSyntheticScroll(to: window) }
                }

                try? await Task.sleep(for: .seconds(seconds))
                driver.cancel()
                // Long enough for the 0.25s insertion animation to settle, so
                // the follow measurement is a resting state and not a snapshot
                // taken mid-animation.
                try? await Task.sleep(for: .milliseconds(1500))
                FileHandle.standardError.write(Data(Probe.shared.report(turns: model.transcript.count).utf8))
                // Always 0 when the run completed. The numbers are the output;
                // the caller decides what they mean.
                exit(0)
            }
        }
        .windowResizability(.contentSize)
    }
}
