import Foundation

/// What a page may tell natter: status, never a command (ADR 0019 item 2(h)).
public struct CanvasStatus: Sendable, Equatable {
    public enum Kind: String, Sendable, CaseIterable {
        case ready, rendered, error
    }

    public let kind: Kind
    /// Only for `.error`; never spoken and never shown verbatim (item 2(h)).
    public let message: String?

    public init(kind: Kind, message: String? = nil) {
        self.kind = kind
        self.message = message
    }
}

/// Why a page message was dropped. Counted and reported, never acted on.
public enum CanvasStatusDrop: String, Error, Sendable, Equatable {
    case notAnObject, unexpectedKey, typeNotAString, unknownType, messageNotAString, messageTooLong
    case wrongWorld, notMainFrame
}

/// The page → natter status bridge (ADR 0019 item 2(h); shape from spike
/// check 4, 2026-09-29). A template dispatches
/// `new CustomEvent("natter-canvas-status", {detail: JSON.stringify({type, message?})})`.
/// The relay user script, which runs in the named `natter` world and is the
/// only code that can see the message handler, caps the detail's length,
/// parses it, checks `type`, and posts a fresh object. Swift validates that
/// object again in `validate(_:)`. No handler exists in the page world, so
/// `window.webkit` is undefined to page script.
public enum CanvasStatusBridge {
    public static let worldName = "natter"
    public static let handlerName = "natterStatus"
    public static let eventName = "natter-canvas-status"
    /// Longest `detail` string the relay accepts, in UTF-16 code units.
    public static let maxDetailLength = 2048
    /// Longest `message` either side accepts, in UTF-16 code units.
    public static let maxMessageLength = 512

    /// Swift's own check of what the relay posted.
    public static func validate(_ body: Any) -> Result<CanvasStatus, CanvasStatusDrop> {
        guard let object = body as? [String: Any] else { return .failure(.notAnObject) }
        guard Set(object.keys).isSubset(of: ["type", "message"]) else { return .failure(.unexpectedKey) }
        guard let type = object["type"] as? String else { return .failure(.typeNotAString) }
        guard let kind = CanvasStatus.Kind(rawValue: type) else { return .failure(.unknownType) }
        guard let rawMessage = object["message"] else { return .success(CanvasStatus(kind: kind)) }
        guard let message = rawMessage as? String else { return .failure(.messageNotAString) }
        guard message.utf16.count <= maxMessageLength else { return .failure(.messageTooLong) }
        return .success(CanvasStatus(kind: kind, message: message))
    }

    /// The relay, injected at document start into the main frame only, in
    /// the `natter` world. The interpolated values are natter's own integer
    /// and string constants, never page or agent data.
    public static let relayScript = """
    (() => {
      'use strict';
      const handler = window.webkit.messageHandlers.\(handlerName);
      const kinds = ['ready', 'rendered', 'error'];
      document.addEventListener('\(eventName)', (event) => {
        const detail = event.detail;
        if (typeof detail !== 'string' || detail.length > \(maxDetailLength)) { return; }
        let parsed;
        try { parsed = JSON.parse(detail); } catch (e) { return; }
        if (parsed === null || typeof parsed !== 'object' || !kinds.includes(parsed.type)) { return; }
        const out = {type: parsed.type};
        if (typeof parsed.message === 'string') { out.message = parsed.message.slice(0, \(maxMessageLength)); }
        handler.postMessage(out);
      });
    })();
    """
}
