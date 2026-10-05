import Foundation

/// What a panel's host shows for it, derived from the panel's events and
/// nothing else (ADR 0019 item 2(h), natter#206 phase B, 2026-10-03).
///
/// INV-CANVAS-status-never-speaks-or-approves: see docs/invariants/INV-CANVAS-status-never-speaks-or-approves.md.
/// A page's status picks one of these fixed states; its message is never
/// kept, so there is nothing page-written for native UI to show or speak.
public enum CanvasPanelPhase: Sendable, Equatable {
    case loading
    case rendered
    case failed

    /// The only thing native UI says about a failed panel, whatever the page reported.
    public static let failedText = "This panel couldn't be rendered."

    public var nativeText: String? { self == .failed ? Self.failedText : nil }

    public func applying(_ event: CanvasPanelEvent) -> CanvasPanelPhase {
        switch event {
        case .status(let status):
            switch status.kind {
            case .ready: return self
            case .rendered: return .rendered
            case .error: return .failed
            }
        case .loadFailed, .recoveryFailed:
            return .failed
        case .recovered:
            // The page came back blank; the host renders its data again.
            return .loading
        case .loadFinished, .statusDropped, .navigationCancelled, .windowOpenDenied, .mediaCaptureDenied,
             .filePickerDenied, .downloadCancelled, .authenticationChallengeCancelled, .heartbeatMissed,
             .processKilled, .processTerminated:
            return self
        }
    }
}
