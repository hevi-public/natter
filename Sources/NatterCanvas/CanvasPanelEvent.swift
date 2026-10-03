import Foundation

/// What a panel reports. NatterCanvas may not import NatterTrace (its edges
/// are NatterProtocol and NatterSupport only), so the host that owns a panel
/// turns these into typed trace events. Nothing here carries page-chosen
/// text except `CanvasStatus.message`, which is never spoken (ADR 0019 item 2(h)).
public enum CanvasPanelEvent: Sendable, Equatable {
    case loadFinished
    case loadFailed
    case status(CanvasStatus)
    case statusDropped(CanvasStatusDrop)
    /// A navigation other than the panel's own load was cancelled (item 2(e)).
    /// Only the scheme is kept: the URL is page-chosen.
    case navigationCancelled(scheme: String?)
    case windowOpenDenied
    case mediaCaptureDenied
    case filePickerDenied
    case downloadCancelled
    case authenticationChallengeCancelled
    case heartbeatMissed
    case processKilled(CanvasKillMethod)
    case processTerminated
    case recovered
    case recoveryFailed
}
