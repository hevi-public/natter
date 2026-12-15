// Concept: the symbol registry. One concept has one glyph, everywhere (ADR 0022).

/// A thing the interface says with a symbol. A view asks for the concept, never for a
/// symbol name: `Image(concept: .stop)`, not `Image(systemName: "stop.fill")`. That is
/// what stops one idea being drawn two ways (the UI audit found a half-filled shield and
/// a clocked lock both standing for "permission", and `mic`, `mic.fill` and `mic.slash`
/// used in three places with different on/off conventions).
///
/// The registry holds the glyphs the reference surfaces draw (`ControlsBar`, `QuickConfigBar`,
/// `StatusCapsule`, `ApprovalCardView`, read 2026-10-10 at 72a1d02, and changed since only where
/// a decision in ADR 0022 says so), the section headers of `SettingsSheet` and the context menu of
/// `ConversationSidebarView` (since iteration 2b, 2026-10-11), and the concepts registered ahead of
/// any view that draws them: `notYetDrawn`. Other suggestions from the UI audit are not in it; they
/// join with the change that adopts them (`display` and `newChat` did, on 2026-10-11: the audit's F4
/// and F11).
///
/// **Fill and outline: filled means acting now** (ADR 0022, Decided 1, implemented 2026-10-10).
/// A `command` is something pressing acts on right now, and a `liveState` is something going on
/// right now (a hot mic, a status that is listening or speaking, a failed turn, an approval
/// waiting): both are drawn FILLED when their symbol has a filled form. An `idleState` (nothing
/// going on, or an outcome already decided) and a `setting` are drawn as an OUTLINE.
/// `ConceptRegistryTests` checks both halves against the symbols the OS actually ships, so a
/// new concept cannot pick the wrong form by accident, and a glyph that is not a real SF
/// Symbol (which draws as nothing, silently) cannot be registered at all.
public enum Concept: String, CaseIterable, Sendable {
    // Commands: pressing it acts now.
    case start
    case stop
    case interrupt
    /// ControlsBar still draws its own `arrow.up.circle` literal until it migrates to the
    /// registry, so this glyph is not on screen yet: `notYetDrawn`.
    case sendNow
    /// The arrow inside the circular send button (the button supplies the circle).
    case send
    /// Allow this one request: the approval card's Allow once. `checkmark` has no filled form,
    /// so the fill rule has nothing to say about it.
    case allowOnce

    // Live states: going on right now.
    case micOpen
    case statusListening
    case statusSpeaking
    case statusFailed
    /// A turn is parked on a person's answer: the approval card's header and its status.
    case approvalPending

    // Idle states: nothing going on, or already decided.
    case micMuted
    case statusIdle
    /// A request was allowed: an outcome, not a command. The shield family means level and
    /// outcome (ADR 0022, Decided 3), so it is drawn on the approval card's Always allow, a
    /// standing level of reach. Being an outcome it is an outline, even on a button.
    case approvalAllowed
    /// A request was denied: an outcome, drawn on the approval card's Deny.
    case approvalDenied

    // Settings: a value the person can change.
    case micMode
    case bargeIn
    /// Barge-in is off. `ear.slash` and `ear.badge.xmark` are not SF Symbols and nothing else
    /// in the OS's ear family means "off", so this is `ear` with a slash laid over it
    /// (ADR 0022, Decided 4): `overlay` says so, and `ConceptIcon` and `Label(_:concept:)`
    /// draw it (an `Image` cannot). QuickConfigBar's barge-in picker draws it since iteration 2.
    case bargeInOff
    case model
    case capability
    case workspaceFolder

    // Added with iteration 2b (2026-10-11), appended here and not filed into the groups above: the
    // settings sheet's section headers (all settings) and the sidebar's context menu (all commands).
    // Each one's kind is in `kind`, in an arm of its own at the end of that switch. The headers that
    // name an idea the quick-config row already draws reuse its concept (Microphone is `micMode`,
    // Barge-in is `bargeIn`, Model is `model`) and are not repeated below.

    /// The Voice section: the TTS engine and the voice. `waveform` is the listening status's glyph and
    /// two concepts may not share one drawing, so this is the circled form, the outline of
    /// `statusSpeaking`'s `waveform.circle.fill`: filled while a reply is being spoken, an outline
    /// where it is only a setting, which is the fill rule.
    case voice
    /// The Timing section: the pause before a send and the new-thought window.
    case timing
    /// The Feedback section: the short sounds for session state, each turn and tool approvals.
    case auditoryCues
    /// The Claude's reach section: the workspace folder, the capability level and the private folders.
    /// Its own concept and not `capability` (a level of reach, the shield) or `workspaceFolder` (the
    /// folder alone), because the section holds both and the private folders besides: a folder that
    /// is configured.
    case reach
    /// The Tool permissions section: the standing allowances that Always allow creates, and the recent
    /// decisions, allowed and denied. Its own concept and not `approvalAllowed`: that is an outcome (an
    /// idle state, `checkmark.shield`), a header names a category of settings, and a header that shared
    /// the outcome shield would turn filled with it if the approval buttons ever do (ADR 0022, Open
    /// hazards). The lock and shield say permission without saying allowed.
    case toolPermissions
    /// The sidebar's context menu: begin renaming this chat. `pencil` has no filled form.
    case rename
    /// The sidebar's context menu: have the chat named automatically. `sparkles` is what the chat's
    /// title header already draws for the same thing, and has no filled form either.
    case nameAutomatically
    /// The sidebar's context menu: delete this chat. Filled (`trash.fill`) because a command is
    /// filled where a filled form exists, and this one has it; `pencil` and `sparkles`, beside it,
    /// do not. (The audit and the brief wrote `trash`; the fill rule decides, not the suggestion.)
    case delete

    // Commands added 2026-10-11 (the UI audit's F4 and F11), appended so that parallel branches merge cleanly.
    /// The Display toolbar item in ChatView, which opens the Display window.
    case display
    /// New Chat on the empty state: the same `AppModel.newConversation()` as the sidebar's button.
    case newChat

    // Added 2026-12-15, appended like the two above.
    /// The Session notes section: the folder Claude Code sessions are logged to as notes. A page
    /// with lines, an outline because it is a setting; no other concept draws a note.
    case sessionNotes

    /// What the concept is, which decides whether it is filled (ADR 0022, Decided 1).
    public enum Kind: Sendable {
        /// Pressing it acts now. Filled where a filled form exists.
        case command
        /// Going on right now: a hot mic, listening, speaking, a failed turn, an approval
        /// waiting. Filled where a filled form exists.
        case liveState
        /// Nothing going on, or already decided (idle, muted, an outcome). An outline.
        case idleState
        /// A value the person can change. An outline.
        case setting
    }

    public var kind: Kind {
        switch self {
        case .start, .stop, .interrupt, .sendNow, .send, .allowOnce:
            .command
        case .micOpen, .statusListening, .statusSpeaking, .statusFailed, .approvalPending:
            .liveState
        case .micMuted, .statusIdle, .approvalAllowed, .approvalDenied:
            .idleState
        case .micMode, .bargeIn, .bargeInOff, .model, .capability, .workspaceFolder:
            .setting
        // Iteration 2b: an arm of its own, appended.
        case .voice, .timing, .auditoryCues, .reach, .toolPermissions:
            .setting
        case .rename, .nameAutomatically, .delete:
            .command
        case .display:
            .command
        case .newChat:
            .command
        case .sessionNotes:
            .setting
        }
    }

    /// The SF Symbol name. Checked against the OS by `ConceptRegistryTests`.
    public var glyph: String {
        switch self {
        case .start: "play.fill"
        case .stop: "stop.fill"
        case .interrupt: "hand.raised.fill"
        case .sendNow: "arrow.up.circle.fill"
        case .send: "arrow.up"
        case .allowOnce: "checkmark"
        case .micOpen: "mic.fill"
        case .micMuted: "mic.slash"
        case .statusIdle: "moon.zzz"
        // A live state, but `waveform` has no filled form, so there is nothing to fill.
        case .statusListening: "waveform"
        case .statusSpeaking: "waveform.circle.fill"
        case .statusFailed: "exclamationmark.triangle.fill"
        case .approvalPending: "lock.badge.clock.fill"
        case .approvalAllowed: "checkmark.shield"
        case .approvalDenied: "xmark.shield"
        case .micMode: "mic"
        case .bargeIn: "ear"
        case .bargeInOff: "ear"
        case .model: "cpu"
        case .capability: "shield.lefthalf.filled"
        case .workspaceFolder: "folder"
        // Iteration 2b, appended.
        case .voice: "waveform.circle"
        case .timing: "timer"
        case .auditoryCues: "speaker.wave.2"
        case .reach: "folder.badge.gearshape"
        case .toolPermissions: "lock.shield"
        case .rename: "pencil"
        case .nameAutomatically: "sparkles"
        case .delete: "trash.fill"
        // A command, and the filled form exists: the fill rule asks for `.fill` (ADR 0022, Decided 1).
        case .display: "rectangle.on.rectangle.angled.fill"
        // A command with no filled form (`square.and.pencil.fill` does not exist), so an outline.
        case .newChat: "square.and.pencil"
        case .sessionNotes: "note.text"
        }
    }

    /// A drawing laid over a glyph, for an idea no single symbol says. It is geometry the adapter
    /// draws (`ConceptIcon`), not a second symbol: there is no name here to misspell.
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
    /// glyphs views draw, so neither claim is made for the other.
    public static let notYetDrawn: Set<Concept> = [.sendNow]

    /// The concepts whose glyph breaks the fill/outline rule: none since 2026-10-10 (filled
    /// means acting now, ADR 0022, Decided 1). The registry test still fails for a concept
    /// that breaks the rule and is not listed, and for a listed one that no longer breaks it,
    /// so an exception can only be added by a deliberate edit that says why.
    public static let formDeviations: Set<Concept> = []
}
