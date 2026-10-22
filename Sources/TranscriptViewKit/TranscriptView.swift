import SwiftUI

// TranscriptView — the scrolling transcript, its FOLLOW/UNPIN rules, and the
// jump-to-bottom overlay (plan §3 PR 7.3).
//
// Generic over the row model so this one view can be shared between
// NatterApp's `ChatView` (rows are `ChatTurn`) and `LayoutLoopProbe`
// (issue #31's regression harness, rows are its own synthetic `Turn`) instead
// of the harness keeping a hand-maintained, drift-prone copy of the whole
// modifier stack. Everything below is moved verbatim from `ChatView.swift`
// (comments included) with `viewModel.transcript`/`viewModel.noteRenderPass()`
// generalized to `transcript`/`onRenderPass` — no rule, no ordering, and no
// comment changed.
//
// `Row` needs only `Identifiable` (for `ForEach`/`.id`) and `Equatable` (for
// the `.animation`/`.onChange` triggers below); `RowContent` is whatever the
// caller's row rendering produces. Neither constraint reaches into a
// specific app's model, which is what makes sharing this safe: the bug this
// view exists to avoid reproducing (issue #31) is a property of the
// modifier arrangement, not of what a row looks like.
//
// Amended 2026-10-09 (natter#244): "no rule changed" above describes the move
// from ChatView and still holds for the FOLLOW and UNPIN rules. One input and
// one rule were ADDED, both marked JUMP: a caller can ask for a row to be
// scrolled into view (`TranscriptScrollRequest`), which also unpins the
// follow. `Row.ID` is now `Sendable`, because `ScrollPosition.scrollTo(id:)`
// takes `Hashable & Sendable`; both callers' ids are `UUID`s.
public struct TranscriptView<Row: Identifiable & Equatable, RowContent: View>: View where Row.ID: Sendable {
    private let transcript: [Row]
    private let rowContent: (Row, CGFloat) -> RowContent
    private let onRenderPass: () -> Void
    private let diagnostics: TranscriptDiagnostics
    private let forceUnpinGuard: Bool
    private let scrollRequest: TranscriptScrollRequest<Row.ID>?

    @State private var scrollPosition = ScrollPosition(edge: .bottom)
    @State private var isPinnedToBottom = true

    /// - Parameters:
    ///   - transcript: the ordered rows to render, oldest first.
    ///   - onRenderPass: called once per render-transaction that actually
    ///     applies a new `transcript` value — the render-leg confirmation
    ///     `ChatView` uses to prove the view graph consumed an applied
    ///     transcript (see the `.onChange` below). Defaults to a no-op for a
    ///     caller with nothing to confirm.
    ///   - diagnostics: observation-only hooks into the two rules below —
    ///     `LayoutLoopProbe` is the one caller that supplies these, to count
    ///     writes attempted from inside a layout pass without keeping its own
    ///     copy of the modifier stack to instrument. Every hook defaults to a
    ///     no-op, so a caller with nothing to observe (`ChatView`) pays for
    ///     nothing and changes nothing.
    ///   - forceUnpinGuard: ORs into the UNPIN rule's real guard
    ///     (`scrollPosition.isPositionedByUser`). Exists ONLY so
    ///     `PROBE_SCROLL=force` can exercise the UNPIN path without a real
    ///     user gesture — SwiftUI's own latch does not reliably arm from a
    ///     synthetic scroll-wheel event. `false` (the default) makes this
    ///     term vacuous — `x || false` is `x` — so `ChatView`, which never
    ///     passes it, sees the exact guard it always had.
    ///   - scrollRequest: asks for one row to be scrolled into view, and
    ///     unpins the follow as a user's scroll does (the JUMP rule below). It
    ///     acts when the value CHANGES — hence the request's `token` — and not
    ///     on first appearance. `nil`, the default, asks for nothing, so a
    ///     caller with no use for it (`LayoutLoopProbe`) is unchanged.
    ///   - rowContent: builds one row's view, given the row and the max
    ///     bubble width available (the container's width times 0.65, the
    ///     same fraction `ChatView` always used).
    public init(
        transcript: [Row],
        onRenderPass: @escaping () -> Void = {},
        diagnostics: TranscriptDiagnostics = TranscriptDiagnostics(),
        forceUnpinGuard: Bool = false,
        scrollRequest: TranscriptScrollRequest<Row.ID>? = nil,
        @ViewBuilder rowContent: @escaping (Row, CGFloat) -> RowContent
    ) {
        self.transcript = transcript
        self.onRenderPass = onRenderPass
        self.diagnostics = diagnostics
        self.forceUnpinGuard = forceUnpinGuard
        self.scrollRequest = scrollRequest
        self.rowContent = rowContent
    }

    public var body: some View {
        GeometryReader { outer in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(transcript) { row in
                        rowContent(row, outer.size.width * 0.65)
                            .id(row.id)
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
            // Animate only structural changes (turns added/removed), not
            // every streamed text delta — keying on the full transcript
            // restarted a 0.25s layout animation on each delta while a
            // reply streamed, which is visible jank.
            .animation(.snappy(duration: 0.25), value: transcript.map(\.id))
            .scrollPosition($scrollPosition)
            // FOLLOW. Keyed on the layout SETTLING AT A NEW SIZE rather than on
            // the transcript value: that single rule covers streamed deltas, new
            // turns, window resizes and the partial/approval slots resizing the
            // viewport — and it runs after layout, so the bottom it scrolls to is
            // the real one (scrolling from onChange(of: transcript) targeted the
            // pre-growth geometry and always landed short).
            // Observing only the two heights — never the offset — keeps the rule
            // from re-triggering on the scroll it just performed. That is
            // necessary but NOT sufficient, hence the hop below.
            .onScrollGeometryChange(for: TranscriptMetrics.self) {
                TranscriptMetrics(content: $0.contentSize.height, container: $0.containerSize.height)
            } action: { _, _ in
                diagnostics.onFollowGeometryChange()
                guard isPinnedToBottom else { return }
                // OUT OF THE LAYOUT PASS (issue #31). This action runs inside
                // NSHostingView.layout() — confirmed by dumping the stack from
                // in here. Writing `scrollPosition` at this point dirties the
                // pass that is currently running, so AppKit lays out again; the
                // re-run observes a height that has changed underneath it
                // (measured: the container alternating between two values 30pt
                // apart while an insertion animates), so this fires again, and
                // again. Measured in a harness: 94 re-entries in a single pass
                // driven by the transcript's own insertion animation, 267 once
                // approval cards are also animating the viewport. That trips
                // AppKit's runaway-layout guard, which throws an NSException
                // that AppKit's own handler turns into a deliberate trap —
                // recorded as EXC_BREAKPOINT / SIGTRAP, roughly 13 minutes into
                // a chat. Note the harness reproduction is stochastic and
                // sensitive to the surrounding view structure: an independent
                // reviewer's harness could not reproduce it at all, so treat
                // those two figures as this harness's, not as constants.
                //
                // Deferring the write is the whole fix. The choice of
                // `DispatchQueue.main.async` over `Task { @MainActor }` is NOT
                // load-bearing: measured, the two drain on the same runloop
                // turns, interleaved. (An earlier revision claimed runloop
                // dispatch survives the freeze family where MainActor jobs
                // starve. That was not established, and the freeze evidence in
                // EventLoopWaker concerns the VM pump — a task suspended on an
                // AsyncStream — which is not the same thing as a one-shot
                // main-queue enqueue. Do not rely on a difference here.)
                //
                // THE TRADE, since deferring is not free: before this, the
                // scroll happened synchronously inside the layout pass that
                // EventLoopWaker forces from event dispatch, so it kept up even
                // while the main queue was starved. Now it rides the main queue,
                // which the waker drains at ~4Hz during a freeze. Following is
                // therefore degraded rather than stalled in that regime — an
                // acceptable price for not crashing, but it IS a change.
                //
                // Not coalesced behind an "already queued" flag. To be clear
                // about why, since an earlier revision gave a wrong reason: a
                // latch cleared first thing inside the hop self-heals as soon
                // as the queue drains, so it does NOT risk disabling the follow
                // for good — a permanent wedge would need a main queue that
                // never drains, under which this version is equally dead. The
                // latch is simply not worth its own explanation: it cuts hops
                // ~7x (measured 549-576 down to 79-90) with layout work
                // indistinguishable either way (~1000 entries in both). Same
                // outcome, fewer moving parts.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        // Re-read rather than trusted from queue time — a user
                        // scroll landing in between must not be yanked back to
                        // the bottom.
                        guard isPinnedToBottom else { return }
                        scrollPosition.scrollTo(edge: .bottom)
                    }
                }
            }
            // UNPIN, signal 1 of 2: the scroll phase. Only a person's scroll may
            // move the pin. Geometry alone CANNOT be used here — measured: while
            // a reply streams, the offset lags the content it is chasing and the
            // turn-insertion animation briefly walks it backwards, so "not at the
            // bottom with the heights holding still" describes an ordinary
            // mid-follow frame just as well as a user scroll. That is the old
            // code's bug: it unpinned itself ~2s into the first reply and the
            // follow never came back.
            .onScrollPhaseChange { oldPhase, newPhase, context in
                guard newPhase.isUserDriven || (newPhase == .idle && oldPhase.isUserDriven) else { return }
                isPinnedToBottom = context.geometry.isAtBottom
            }
            // UNPIN, signal 2 of 2: SwiftUI's own "the user took the wheel" flag,
            // in case AppKit reports no user-driven phase for some input device.
            // Safe to add precisely because it is inert while the app scrolls —
            // measured at zero of every geometry frame across a streamed
            // conversation — so it cannot reintroduce the self-unpin above.
            .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { old, new in
                diagnostics.onUnpinGeometryChange(old, new, scrollPosition.isPositionedByUser)
                guard scrollPosition.isPositionedByUser || forceUnpinGuard,
                      old.contentSize.height == new.contentSize.height,
                      old.containerSize.height == new.containerSize.height else { return }
                diagnostics.onUnpinWillApply()
                // Same layout-pass hazard as the FOLLOW rule above: this action
                // also runs inside NSHostingView.layout(), and `isPinnedToBottom`
                // drives both an overlay and an animation, so writing it from
                // here dirties the pass that is running. It does not run away
                // today — the observed value is the whole geometry, so a
                // re-layout that changes nothing does not re-fire it — but
                // depending on that is precisely the reasoning that produced
                // #31. Hopped for the same reason, so this file does not
                // contradict itself sixty lines apart.
                //
                // `isAtBottom` is read now rather than inside the hop: the
                // question this rule answers is where the user left the scroll
                // at the moment they stopped, not where it happens to be a
                // runloop turn later.
                let atBottom = new.isAtBottom
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { isPinnedToBottom = atBottom }
                }
            }
            .onChange(of: transcript) { _, _ in
                // Render-leg confirmation: this closure runs inside a SwiftUI
                // update transaction, so reaching it proves the view graph
                // consumed the applied transcript. Unconditional — and no longer
                // shared with the scroll, which the FOLLOW rule above owns.
                onRenderPass()
            }
            // JUMP (natter#244). A caller asked for a row to be shown — a search
            // match — and a jump is a scroll the user chose, so it unpins the
            // follow exactly as a user's scroll does: otherwise the next streamed
            // delta runs the FOLLOW rule and puts the transcript back at the
            // bottom. The jump-to-bottom button re-pins, as after any unpin.
            //
            // Why this is not #31 again. FOLLOW and UNPIN looped because they
            // wrote from an `onScrollGeometryChange` action, which runs inside
            // NSHostingView.layout(), and what they wrote moved the geometry they
            // were observing. This rule does neither:
            //  - It writes from the action of `onChange(of: scrollRequest)`.
            //    Measured 2026-10-09 by dumping the stack from inside it (a
            //    scratch harness, four jumps): it runs from SwiftUI's own run-loop
            //    observer (UpdateGroup.end -> dispatchActions), with no
            //    NSHostingView.layout() frame above it. There is no layout pass
            //    for the write to dirty, so no hop — and none is wanted: a hop
            //    would leave a turn in which a FOLLOW hop already queued still
            //    sees the pin and scrolls to the bottom first.
            //  - The value it observes is the caller's request, which changes when
            //    the caller asks and never because of a scroll. The scroll it
            //    performs moves the offset; FOLLOW does not observe the offset
            //    (`TranscriptMetrics` holds the two heights only), and UNPIN, when
            //    its guard is open, answers with the write any user scroll gets:
            //    pinned if the jump ended within a bubble of the bottom, unpinned
            //    otherwise. Neither writes anything this rule watches.
            //
            // INSTANT. The `.animation(_, value: isPinnedToBottom)` at the end of
            // this chain animates whatever else changes in the same update as the
            // pin, and the scroll is one: measured on 2026-10-10 (the same
            // scratch harness, three runs), a jump from the pinned state without
            // the transaction below walked the offset in 27-30 steps and was
            // still moving 460 ms later; with it, the offset is at its target
            // inside one frame. Only the scroll is taken out of the animation:
            // the pin is written outside the transaction, so the jump-to-bottom
            // overlay keeps the animation its own modifier gives it (not
            // observed, unlike the scroll). An animated scroll is also the kind
            // this file keeps clear of; see the jump-to-bottom button.
            //
            // A row that is not in the transcript is ignored. Without the guard,
            // asking for an absent id while pinned unpinned the follow for a
            // scroll that never happened: five rows appended after it left the
            // transcript 238-243 pt behind, against 35-44 pt, the ordinary lag,
            // with it (the same harness, 2026-10-10).
            .onChange(of: scrollRequest) { _, request in
                guard let request, transcript.contains(where: { $0.id == request.id }) else { return }
                isPinnedToBottom = false
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) {
                    scrollPosition.scrollTo(id: request.id, anchor: request.anchor)
                }
            }
            .onAppear { scrollPosition.scrollTo(edge: .bottom) }
            .overlay(alignment: .bottomTrailing) {
                if !isPinnedToBottom && !transcript.isEmpty {
                    jumpToBottomButton
                        .padding(10)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            // The overlay's transition needs a driver; nothing else animates
            // this state, so without it the button popped in and out.
            .animation(.easeOut(duration: 0.15), value: isPinnedToBottom)
        }
    }

    private var jumpToBottomButton: some View {
        Button {
            // Un-animated on purpose. Both unpin signals should filter an
            // animated jump out, but an animated one walks the offset across
            // frames that look exactly like a user scroll if either ever fails
            // to — and this is the same instant jump the streaming follow makes,
            // so the two agree rather than needing to be told apart.
            scrollPosition.scrollTo(edge: .bottom)
            isPinnedToBottom = true
        } label: {
            Image(systemName: "arrow.down")
                .font(.callout.weight(.semibold))
                .frame(width: 30, height: 30)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
    }
}

/// A request, from outside `TranscriptView`, to scroll one row into view
/// (natter#244: stepping through search matches). The view acts when the
/// request CHANGES, so `token` is what makes a second request for the same row
/// a new one: scrolling back to the only match, after scrolling away from it,
/// must scroll. A caller bumps it on every request and never reuses a value.
public struct TranscriptScrollRequest<ID: Hashable & Sendable>: Equatable, Sendable {
    public var id: ID
    /// Where in the viewport the row is put: `.center` puts its middle in the
    /// middle, `.top` its top edge at the top.
    public var anchor: UnitPoint
    public var token: Int

    public init(id: ID, anchor: UnitPoint = .center, token: Int) {
        self.id = id
        self.anchor = anchor
        self.token = token
    }
}

/// Observation-only hooks into `TranscriptView`'s FOLLOW/UNPIN rules, for a
/// caller that needs to measure the modifier stack rather than just use it —
/// today, only `LayoutLoopProbe`. Every hook is a no-op by default, so
/// `ChatView`, which constructs a bare `TranscriptView` with none of these,
/// is unaffected: the calls are still made, but into empty closures.
public struct TranscriptDiagnostics {
    /// Fires on every FOLLOW geometry observation, before its own guard —
    /// once per `onScrollGeometryChange` action call, whether or not the
    /// pinned-to-bottom guard lets it proceed.
    public var onFollowGeometryChange: () -> Void
    /// Fires on every UNPIN geometry observation, before its own guard, with
    /// the raw old/new geometry and whether SwiftUI's own user-scroll latch
    /// (`ScrollPosition.isPositionedByUser`) is set.
    public var onUnpinGeometryChange: (_ old: ScrollGeometry, _ new: ScrollGeometry, _ isPositionedByUser: Bool) -> Void
    /// Fires once the UNPIN rule's guard has actually passed, immediately
    /// before it defers its write — the moment a caller measuring #31 would
    /// count as "armed".
    public var onUnpinWillApply: () -> Void

    public init(
        onFollowGeometryChange: @escaping () -> Void = {},
        onUnpinGeometryChange: @escaping (ScrollGeometry, ScrollGeometry, Bool) -> Void = { _, _, _ in },
        onUnpinWillApply: @escaping () -> Void = {}
    ) {
        self.onFollowGeometryChange = onFollowGeometryChange
        self.onUnpinGeometryChange = onUnpinGeometryChange
        self.onUnpinWillApply = onUnpinWillApply
    }
}

// MARK: - Scroll-follow support

/// The only two numbers the transcript's follow rule reacts to. Deliberately
/// excludes `contentOffset`: including it would make every programmatic scroll
/// retrigger the scroll that caused it.
private struct TranscriptMetrics: Equatable {
    var content: CGFloat
    var container: CGFloat
}

private extension ScrollPhase {
    /// Phases a person causes. `.animating` — a programmatic scroll — is
    /// deliberately absent: the pin must never be re-derived from geometry the
    /// view itself is in the middle of changing.
    var isUserDriven: Bool {
        self == .tracking || self == .interacting || self == .decelerating
    }
}

private extension ScrollGeometry {
    /// Within a bubble's worth of the end of the content. `visibleRect` is used
    /// rather than `contentOffset` + `containerSize` because it already accounts
    /// for the scroll view's content insets.
    var isAtBottom: Bool {
        visibleRect.maxY >= contentSize.height - 40
    }
}
