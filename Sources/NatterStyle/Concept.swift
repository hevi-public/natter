// Concept: the symbol registry. One concept has one glyph, everywhere (ADR 0022).

/// A thing the interface says with a symbol. A view asks for the concept, never for a
/// symbol name: `Image(concept: .stop)`, not `Image(systemName: "stop.fill")`. That is
/// what stops one idea being drawn two ways (the UI audit found a half-filled shield and
/// a clocked lock both standing for "permission", and `mic`, `mic.fill` and `mic.slash`
/// used in three places with different on/off conventions).
///
/// The registry holds the glyphs the reference surfaces draw TODAY (`ControlsBar`,
/// `QuickConfigBar`, `StatusCapsule`, `ApprovalCardView`, read 2026-10-10 at 72a1d02), and
/// three concepts decided on 2026-10-10 (ADR 0022, "Decided") and registered ahead of any
/// view that draws them: `notYetDrawn`. Other suggestions from the UI audit are not in it;
/// they join with the change that adopts them.
///
/// **Fill and outline.** A `command` is something pressing acts on right now: it is drawn
/// FILLED when its symbol has a filled form. A `state` and a `setting` are drawn as an
/// OUTLINE. `ConceptRegistryTests` checks both halves against the symbols the OS actually
/// ships, so a new concept cannot pick the wrong form by accident, and a glyph that is not
/// a real SF Symbol (which draws as nothing, silently) cannot be registered at all.
/// The rule decided on 2026-10-10 is wider (commands AND live states are filled, only
/// settings and idle states are outlines) and is NOT implemented yet: iteration 2 moves
/// `micOpen`, `statusSpeaking` and `statusFailed` off `formDeviations` and puts
/// `approvalPending` on it, together with the views that draw them.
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
    /// A request was allowed: an outcome, not a command. The shield family means level and
    /// outcome (ADR 0022, Decided 3). Not drawn by any view yet.
    case approvalAllowed
    /// A request was denied: an outcome. Not drawn by any view yet.
    case approvalDenied

    // Settings: a value the person can change.
    case micMode
    case bargeIn
    /// Barge-in is off. `ear.slash` and `ear.badge.xmark` are not SF Symbols and nothing else
    /// in the OS's ear family means "off", so this is `ear` with a slash laid over it
    /// (ADR 0022, Decided 4): `overlay` says so, and `Image(concept:)` does not draw it yet
    /// (iteration 2, with ControlsBar). Not drawn by any view yet.
    case bargeInOff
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
             .statusFailed, .approvalPending, .approvalAllowed, .approvalDenied:
            .state
        case .micMode, .bargeIn, .bargeInOff, .model, .capability, .workspaceFolder:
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
        // failed). Decided 2026-10-10 (ADR 0022, Decided 1): a live state IS filled, so these
        // three are right and leave `formDeviations` when the wider rule is implemented in
        // iteration 2; until then they are pinned there.
        case .micOpen: "mic.fill"
        case .micMuted: "mic.slash"
        case .statusIdle: "moon.zzz"
        case .statusListening: "waveform"
        case .statusSpeaking: "waveform.circle.fill"
        case .statusFailed: "exclamationmark.triangle.fill"
        // TODO(style-roles): a waiting approval is a live state, so by the decided rule it is
        // filled (`lock.badge.clock.fill` exists); it stays outline until iteration 2, with the
        // views that draw it, so the migration changes nothing visible.
        case .approvalPending: "lock.badge.clock"
        case .approvalAllowed: "checkmark.shield"
        case .approvalDenied: "xmark.shield"
        case .micMode: "mic"
        case .bargeIn: "ear"
        case .bargeInOff: "ear"
        case .model: "cpu"
        case .capability: "shield.lefthalf.filled"
        case .workspaceFolder: "folder"
        }
    }

    /// A drawing laid over a glyph, for an idea no single symbol says.
    public enum Overlay: Sendable {
        case slash
    }

    /// What is laid over `glyph`: only `bargeInOff` has one. Two concepts may share a glyph
    /// only if their overlays differ.
    public var overlay: Overlay? {
        self == .bargeInOff ? .slash : nil
    }

    /// The concepts registered ahead of any view that draws them (ADR 0022, Decided 2026-10-10).
    /// `ConceptRegistryTests` keeps their glyphs in a table of their own, apart from the
    /// glyphs the reference surfaces draw today, so neither claim is made for the other.
    public static let notYetDrawn: Set<Concept> = [.approvalAllowed, .approvalDenied, .bargeInOff]

    /// The concepts whose glyph breaks the fill/outline rule today. Exactly these: the
    /// registry test fails for a concept that breaks the rule and is not listed, and for a
    /// listed one that no longer breaks it, so the list can only shrink by a deliberate edit.
    public static let formDeviations: Set<Concept> = [.sendNow, .micOpen, .statusSpeaking, .statusFailed]
}
