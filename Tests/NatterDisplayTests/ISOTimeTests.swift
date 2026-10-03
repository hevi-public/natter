import Foundation
import Testing
@testable import NatterDisplay

/// The ISO-8601 reader the timeline's shape check uses (natter#215): the same
/// strings the page accepts, the same milliseconds. The values were computed
/// independently of both readers (Python's proleptic Gregorian arithmetic,
/// 2026-10-03); `CanvasShapeAgreementTests` (NatterCompositionTests) compares
/// this reader with the page's on random strings and on every pair of times.
struct ISOTimeTests {
    static let valid: [(String, Double)] = [
        ("1970-01-01", 0),
        ("1970-01-01T00:00:00Z", 0),
        ("2026-10-03", 1790985600000),
        ("2026-10-03T09:30:00Z", 1791019800000),
        ("2026-10-03T09:30", 1791019800000),
        ("2026-10-03T09:30:15.5Z", 1791019815500),
        ("2026-10-03T09:30:15.123456789Z", 1791019815123),
        ("2026-10-03T09:30:00+02:00", 1791012600000),
        ("2026-10-03T09:30:00-05:30", 1791039600000),
        ("2026-10-03T09:30+02:00", 1791012600000),
        ("2024-02-29", 1709164800000),
        ("2000-02-29", 951782400000),
        ("0001-01-01", -62135596800000),
        ("9999-12-31T23:59:59.999Z", 253402300799999),
        ("1969-12-31T23:59:59.999Z", -1),
        ("2026-03-29T01:30:00", 1774747800000),
    ]

    @Test("an ISO-8601 time in the accepted forms is the right number of milliseconds, a time with no offset is UTC", arguments: valid)
    func parsesValidTimes(_ text: String, _ milliseconds: Double) {
        #expect(ISOTime.parse(text) == milliseconds, "\(text)")
    }

    static let invalid = [
        "", "2026", "2026-10", "2026-10-3", "2026-1-03", "26-10-03", "2026-10-03T9:30", "2026-10-03T09", "2026-10-03T09:30:",
        "2026-10-03T24:00", "2026-10-03T23:60", "2026-10-03T23:59:60", "2026-13-01", "2026-00-10", "2026-10-00",
        "2026-04-31", "2025-02-29", "1900-02-29", "2026-10-03 09:30", "2026-10-03t09:30", "2026-10-03T09:30z",
        "2026-10-03T09:30:00+0200", "2026-10-03T09:30:00+2:00", "2026-10-03T09:30:00+24:00", "2026-10-03T09:30:00+02:60",
        "2026-10-03T09:30:00.Z", "2026-10-03T09:30:00.1234567890Z", "2026-10-03T09:30.5Z", "2026-10-03Z",
        " 2026-10-03", "2026-10-03 ", "2026-10-03\n", "+2026-10-03", "2026-10-03T09:30:00Z+01:00",
        "\u{FF12}\u{FF10}\u{FF12}\u{FF16}-10-03", "\u{0662}\u{0660}\u{0662}\u{0666}-10-03", "Oct 3 2026", "yesterday",
    ]

    @Test("anything else is nil: other forms, a date that does not exist, Unicode digits, text around it", arguments: invalid)
    func refusesEverythingElse(_ text: String) {
        #expect(ISOTime.parse(text) == nil, "\(text.debugDescription)")
    }
}
