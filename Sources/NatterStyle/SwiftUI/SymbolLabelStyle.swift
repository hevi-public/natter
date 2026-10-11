import SwiftUI

// The SwiftUI half of a role that styles the SYMBOL of a label and leaves its title alone: the section
// header (ADR 0022, iteration 2b). `NatterStyleModifier` applies it, and only for a role whose resolved
// `symbolRendering` is not `.inherited`, so no other role's modifier chain gains anything.

/// A label whose symbol is drawn hierarchically and, where the role says so, in a colour of its own and
/// centred in a slot of a fixed width, and whose title is whatever the system draws.
///
/// The layout is the system's, not ours: the title and the symbol are laid out by a `Label`, not by a stack
/// of our own, so the spacing between them is the system's. That label is given `.titleAndIcon` so it can
/// never pick THIS style up again. On macOS 27.0.1 it does not recurse without the line, and a render of
/// the header without it is byte-identical (checked 2026-10-11): the line is insurance for a SwiftUI that
/// would, not a fix for one that does.
struct NatterSymbolLabelStyle: LabelStyle {
    /// The symbol's colour; `nil` leaves it to the surrounding foreground style. Fixed by the role,
    /// never by a value that changes while the app runs.
    let color: Color?
    /// The width of the slot the symbol is centred in; `nil` leaves it its own width. Fixed by the role.
    let slot: CGFloat?

    func makeBody(configuration: Configuration) -> some View {
        Label {
            configuration.title
        } icon: {
            slotted(coloured(configuration.icon.symbolRenderingMode(.hierarchical)))
        }
        .labelStyle(.titleAndIcon)
    }

    @ViewBuilder
    private func coloured<V: View>(_ symbol: V) -> some View {
        if let color {
            symbol.foregroundStyle(color)
        } else {
            symbol
        }
    }

    @ViewBuilder
    private func slotted<V: View>(_ symbol: V) -> some View {
        if let slot {
            symbol.frame(width: slot)
        } else {
            symbol
        }
    }
}
