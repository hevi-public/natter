# NatterStyle

> Verified against source: 2026-10-10, over base 72a1d02, by Claude (interim: the full module notes and the stamp for this change's own commits arrive with the ADR, in the last commit of the same change)

## Purpose

The style-role token system of ADR 0022: a style is a role plus modifiers on two independent axes (intent and emphasis), resolved by one pure function to plain data, with a symbol registry that gives each concept one glyph. A single SwiftUI adapter turns the resolved data into modifiers.
