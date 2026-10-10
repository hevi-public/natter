// Concept: the symbol registry. One concept has one glyph, everywhere (ADR 0022).

/// A thing the interface says with a symbol. A view asks for the concept, never for a
/// symbol name: `Image(concept: .stop)`, not `Image(systemName: "stop.fill")`. That is
/// what stops one idea being drawn two ways (the UI audit found a half-filled shield and
/// a clocked lock both standing for "permission", and `mic`, `mic.fill` and `mic.slash`
/// used in three places with different on/off conventions).
///
/// The registry holds the glyphs the reference surfaces draw TODAY (`ControlsBar`,
/// `QuickConfigBar`, `StatusCapsule`, `ApprovalCardView`, read 2026-10-10 at 72a1d02).
/// Suggested replacements from the UI audit are not in it: they are owner decisions and
/// live in ADR 0022 until one is made.
///
/// **Fill and outline.** A `command` is something pressing acts on right now: it is drawn
/// FILLED when its symbol has a filled form. A `state` and a `setting` are drawn as an
/// OUTLINE. `ConceptRegistryTests` checks both halves against the symbols the OS actually
/// ships, so a new concept cannot pick the wrong form by accident, and a glyph that is not
/// a real SF Symbol (which draws as nothing, silently) cannot be registered at all.
public enum Concept: String, CaseIterable, Sendable {
    // Commands: pressing it acts now.
    case start
    case stop
    case interrupt
    case sendNow
    /// The arrow inside the circular send button (the button supplies the circle).
    case send

    // States: what is going on.
    case micOpen
    case micMuted
    case statusIdle
    case statusListening
    case statusSpeaking
    case statusFailed
    /// A turn is parked on a person's answer: the approval card's header and its status.
    case approvalPending

    // Settings: a value the person can change.
    case micMode
    case bargeIn
    case model
    case capability
    case workspaceFolder

    public enum Kind: Sendable {
        case command
        case state
        case setting
    }

    public var kind: Kind {
        switch self {
        case .start, .stop, .interrupt, .sendNow, .send:
            .command
        case .micOpen, .micMuted, .statusIdle, .statusListening, .statusSpeaking,
             .statusFailed, .approvalPending:
            .state
        case .micMode, .bargeIn, .model, .capability, .workspaceFolder:
            .setting
        }
    }

    /// The SF Symbol name. Checked against the OS by `ConceptRegistryTests`.
    public var glyph: String {
        switch self {
        case .start: "play.fill"
        case .stop: "stop.fill"
        case .interrupt: "hand.raised.fill"
        // TODO(style-roles): `arrow.up.circle` is the outline of a symbol that has a filled
        // form, drawn as it is in ControlsBar today; a command is filled by the rule, so
        // iteration 2 changes this to `arrow.up.circle.fill` together with ControlsBar.
        case .sendNow: "arrow.up.circle"
        case .send: "arrow.up"
        // TODO(style-roles): three STATES are drawn filled today (an open mic, speaking,
        // failed). Whether a live state should be filled is an open question for the owner
        // (ADR 0022, "Questions"); until it is answered they are pinned in `formDeviations`.
        case .micOpen: "mic.fill"
        case .micMuted: "mic.slash"
        case .statusIdle: "moon.zzz"
        case .statusListening: "waveform"
        case .statusSpeaking: "waveform.circle.fill"
        case .statusFailed: "exclamationmark.triangle.fill"
        case .approvalPending: "lock.badge.clock"
        case .micMode: "mic"
        case .bargeIn: "ear"
        case .model: "cpu"
        case .capability: "shield.lefthalf.filled"
        case .workspaceFolder: "folder"
        }
    }

    /// The concepts whose glyph breaks the fill/outline rule today. Exactly these: the
    /// registry test fails for a concept that breaks the rule and is not listed, and for a
    /// listed one that no longer breaks it, so the list can only shrink by a deliberate edit.
    public static let formDeviations: Set<Concept> = [.sendNow, .micOpen, .statusSpeaking, .statusFailed]
}
