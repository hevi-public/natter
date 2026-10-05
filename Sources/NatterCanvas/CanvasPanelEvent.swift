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

extension CanvasPanelEvent {
    /// A fixed name for logging (natter#206 phase B): the case and, for a
    /// status, its kind. Never the status message, which is page-written.
    public var traceName: String {
        switch self {
        case .loadFinished: return "loadFinished"
        case .loadFailed: return "loadFailed"
        case .status(let status): return "status." + status.kind.rawValue
        case .statusDropped(let reason): return "statusDropped." + reason.rawValue
        case .navigationCancelled: return "navigationCancelled"
        case .windowOpenDenied: return "windowOpenDenied"
        case .mediaCaptureDenied: return "mediaCaptureDenied"
        case .filePickerDenied: return "filePickerDenied"
        case .downloadCancelled: return "downloadCancelled"
        case .authenticationChallengeCancelled: return "authenticationChallengeCancelled"
        case .heartbeatMissed: return "heartbeatMissed"
        case .processKilled: return "processKilled"
        case .processTerminated: return "processTerminated"
        case .recovered: return "recovered"
        case .recoveryFailed: return "recoveryFailed"
        }
    }
}
