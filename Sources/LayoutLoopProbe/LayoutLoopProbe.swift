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
// This mirrors ChatView's transcript against a synthetic conversation and counts
// state writes per main-runloop iteration:
//
//     healthy : a handful per iteration
//     looping : hundreds, because each write re-dirties the running pass
//
// WHY IT EXISTS RATHER THAN A UNIT TEST
//
// The bug only appears with a real AppKit window doing real layout, and it took
// ~13 minutes of live conversation to hit in the field. It also cannot be
// exercised against the user's real app without using their actual chat store
// (a fixed path, not configurable).
//
// ⚠️ THIS DUPLICATES ChatView's MODIFIER STACK AND ITS VStack SIBLINGS. That is
// the point — the bug is a property of the whole arrangement, not of any single
// modifier — but it means this file can drift from ChatView and silently stop
// testing the real thing. If you change the transcript's scroll rules, the
// animations around them, or what sits next to the transcript in that VStack,
// change this too. Two separate harnesses returned false all-clears during the
// original investigation for exactly this reason: one had a fixed-height
// container, one had no siblings.
//
// USAGE
//
//     swift run LayoutLoopProbe                  # current shape; exit 0 = clean
//     PROBE_MODE=buggy swift run LayoutLoopProbe # pre-fix shape; should loop/crash
//
//     PROBE_MODE=fixed|buggy   fixed (default) = shipped; buggy = pre-#32
//     PROBE_SECONDS=N          run length, default 20
//     PROBE_APPROVALS=0        disable approval-card churn (loop still reproduces)
//     PROBE_FORCE_USER=1       open the UNPIN rule's isPositionedByUser guard,
//                              which a harness cannot latch with a real gesture.
//                              This is how #31's SECOND crash path was found.
//
// Exit status is the verdict: 0 = no runaway, 1 = runaway detected.
//
// ⚠️ THE REPRODUCTION IS STOCHASTIC. In `buggy` mode this has produced anywhere
// from 7 to 424 writes in a single pass, and sometimes a clean run. A single
// clean run of the unfixed shape proves nothing — run it several times. An
// independent reviewer's differently-structured harness could not reproduce it
// at all.

import SwiftUI
import AppKit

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
    private var cycle = 0
    private var observer: CFRunLoopObserver?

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

    func sample(_ g: ScrollGeometry) {
        lock.lock()
        lastGeometry = (g.contentSize.height, g.containerSize.height, g.visibleRect.maxY)
        lock.unlock()
    }

    /// Worst-case writes in any single runloop iteration, per rule.
    private func peaks() -> (follow: Int, unpin: Int) {
        lock.lock(); let f = followFires, u = unpinWrites; lock.unlock()
        func peak(_ xs: [Int]) -> Int {
            var byCycle: [Int: Int] = [:]
            for c in xs { byCycle[c, default: 0] += 1 }
            return byCycle.values.max() ?? 0
        }
        return (peak(f), peak(u))
    }

    /// - Returns: the report, and whether a runaway was detected.
    func report(mode: String, turns: Int) -> (text: String, looping: Bool) {
        let p = peaks()
        lock.lock(); let total = followFires.count + unpinWrites.count; lock.unlock()
        let g = lastGeometry
        let gap = g.content - g.visibleMaxY
        let worst = max(p.follow, p.unpin)
        // 50 is far above anything a settled layout produces (measured 3-9) and
        // far below the hundreds a runaway reaches before AppKit's guard trips.
        let looping = worst >= 50

        let verdict = looping
            ? "RUNAWAY — \(worst) writes in a single layout pass"
            : (worst >= 20 ? "SUSPICIOUS — \(worst) writes in a single pass"
                           : "clean — no runaway re-entry")

        return ("""

        ── LayoutLoopProbe (mode: \(mode)) ────────────────────────────
          transcript turns .................... \(turns)
          writes recorded (total) ............. \(total)
          MAX follow writes in ONE pass ....... \(p.follow)
          MAX unpin  writes in ONE pass ....... \(p.unpin)
          following: content=\(Int(g.content)) visibleMaxY=\(Int(g.visibleMaxY)) gap=\(Int(gap))pt \
        \(gap < 60 ? "(pinned)" : "(BEHIND)")
          \(verdict)
        ───────────────────────────────────────────────────────────────

        """, looping)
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

    /// Drives the shape the crashed session had: alternating turns, a reply that
    /// streams in deltas, bursts of tool notices, and approval cards arriving and
    /// leaving — the last of which animates the transcript's viewport height.
    func drive(approvals: Bool) async {
        var round = 0
        while !Task.isCancelled {
            transcript.append(Turn(role: .user, text: userLines[round % userLines.count]))
            try? await Task.sleep(for: .milliseconds(120))

            transcript.append(Turn(role: .assistant, text: ""))
            let idx = transcript.count - 1
            var shown = ""
            for word in replyLines[round % replyLines.count].split(separator: " ") {
                shown += (shown.isEmpty ? "" : " ") + word
                transcript[idx].text = shown
                partialText = String(shown.suffix(40))
                try? await Task.sleep(for: .milliseconds(28))
            }
            partialText = ""

            for name in ["[Bash…]", "[Read…]", "[Edit…]"] {
                transcript.append(Turn(role: .notice, text: name))
                if approvals {
                    pendingApprovals = [Approval(
                        name: name.trimmingCharacters(in: CharacterSet(charactersIn: "[…]")),
                        summary: "needs your approval to run against the working tree"
                    )]
                    try? await Task.sleep(for: .milliseconds(220))
                    pendingApprovals = []
                }
                try? await Task.sleep(for: .milliseconds(60))
            }
            round += 1
        }
    }
}

// MARK: - Mirror of ChatView's transcript
// Keep in step with Sources/SpeechChatApp/ChatView.swift.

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

let env = ProcessInfo.processInfo.environment
/// `fixed` = the shape shipped in #32. `buggy` = the pre-#32 shape, kept so the
/// harness can be shown to still detect the bug it exists to catch.
let probeMode = env["PROBE_MODE"] ?? "fixed"
let approvalsEnabled = env["PROBE_APPROVALS"] != "0"
/// Stands in for `isPositionedByUser` having latched true after a real user
/// scroll. The harness process is not trusted for accessibility, so gestures
/// cannot be synthesized — but the flag a gesture would set can be forced open,
/// which exercises everything downstream of it.
let forceUserPositioned = env["PROBE_FORCE_USER"] == "1"

struct ChatProbeView: View {
    @ObservedObject var model: ProbeModel
    @State private var scrollPosition = ScrollPosition(edge: .bottom)
    @State private var isPinnedToBottom = true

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

    private var transcriptScrollView: some View {
        GeometryReader { outer in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(model.transcript) { turn in
                        row(turn, maxBubbleWidth: outer.size.width * 0.65)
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
            .animation(.snappy(duration: 0.25), value: model.transcript.map(\.id))
            .scrollPosition($scrollPosition)
            // FOLLOW rule — crash path 1.
            .onScrollGeometryChange(for: TranscriptMetrics.self) {
                TranscriptMetrics(content: $0.contentSize.height,
                                  container: $0.containerSize.height)
            } action: { _, _ in
                Probe.shared.noteFollow()
                guard isPinnedToBottom else { return }
                if probeMode == "buggy" {
                    scrollPosition.scrollTo(edge: .bottom)      // pre-#32: writes mid-layout
                } else {
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard isPinnedToBottom else { return }
                            scrollPosition.scrollTo(edge: .bottom)
                        }
                    }
                }
            }
            .onScrollPhaseChange { oldPhase, newPhase, context in
                guard newPhase.isUserDriven || (newPhase == .idle && oldPhase.isUserDriven)
                else { return }
                isPinnedToBottom = context.geometry.isAtBottom
            }
            // UNPIN rule — crash path 2, armed only once isPositionedByUser latches.
            .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { old, new in
                Probe.shared.sample(new)
                guard scrollPosition.isPositionedByUser || forceUserPositioned,
                      old.contentSize.height == new.contentSize.height,
                      old.containerSize.height == new.containerSize.height else { return }
                Probe.shared.noteUnpin()
                if probeMode == "buggy" {
                    isPinnedToBottom = new.isAtBottom            // pre-#32: writes mid-layout
                } else {
                    let atBottom = new.isAtBottom
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { isPinnedToBottom = atBottom }
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !isPinnedToBottom && !model.transcript.isEmpty {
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
                let driver = Task { await model.drive(approvals: approvalsEnabled) }
                try? await Task.sleep(for: .seconds(seconds))
                driver.cancel()
                // Long enough for the 0.25s insertion animation to settle, so
                // the follow measurement is a resting state and not a snapshot
                // taken mid-animation.
                try? await Task.sleep(for: .milliseconds(1500))
                let (text, looping) = Probe.shared.report(
                    mode: probeMode, turns: model.transcript.count)
                FileHandle.standardError.write(Data(text.utf8))
                exit(looping ? 1 : 0)
            }
        }
        .windowResizability(.contentSize)
    }
}
