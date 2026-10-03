import Foundation

/// The ISO-8601 times a timeline's data may use, read exactly as the page
/// reads them (`parseTime` in `DisplayKit/templates/timeline/timeline-logic.js`,
/// natter#215, 2026-10-03): the show tool must refuse a time the page would
/// refuse, and see the same order the page sees.
///
/// The forms, and only these:
///
///     YYYY-MM-DD
///     YYYY-MM-DDTHH:MM[:SS[.f to fffffffff]][Z | +HH:MM | -HH:MM]
///
/// A time with no offset is UTC, never local time: a layout that depended on
/// the machine's time zone would not be one. Digits are ASCII only, nothing
/// may surround the text, and a date that does not exist (30 February) is not
/// a time. Fractions are cut to milliseconds. This is a byte-level reader
/// rather than a regular expression or `ISO8601DateFormatter` on purpose:
/// those accept more (Unicode digits, a trailing newline), and the two sides
/// must agree on exactly which strings parse.
enum ISOTime {
    /// Milliseconds since 1970-01-01T00:00:00Z, or nil when `text` is not one of the forms.
    static func parse(_ text: String) -> Double? {
        var reader = Reader(bytes: Array(text.utf8))
        guard let year = reader.digits(4), reader.expect("-"), let month = reader.digits(2), reader.expect("-"),
              let day = reader.digits(2)
        else { return nil }
        var hour = 0, minute = 0, second = 0, millis = 0, offset = 0
        if !reader.atEnd {
            guard reader.expect("T"), let parsedHour = reader.digits(2), reader.expect(":"),
                  let parsedMinute = reader.digits(2)
            else { return nil }
            hour = parsedHour
            minute = parsedMinute
            if reader.expect(":") {
                guard let parsedSecond = reader.digits(2) else { return nil }
                second = parsedSecond
                if reader.expect(".") {
                    guard let parsedMillis = reader.fraction() else { return nil }
                    millis = parsedMillis
                }
            }
            guard let parsedOffset = reader.zone() else { return nil }
            offset = parsedOffset
        }
        guard reader.atEnd, (1...12).contains(month), hour <= 23, minute <= 59, second <= 59,
              day >= 1, day <= daysIn(month: month, year: year)
        else { return nil }
        let days = daysFromCivil(year: year, month: month, day: day)
        let seconds = days * 86_400 + hour * 3_600 + minute * 60 + second
        return Double(seconds) * 1_000 + Double(millis) - Double(offset) * 60_000
    }

    private static func isLeap(_ year: Int) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
    }

    private static func daysIn(month: Int, year: Int) -> Int {
        [31, isLeap(year) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
    }

    /// Days from 1970-01-01 to the given proleptic Gregorian date (Howard Hinnant's algorithm).
    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let shifted = (month + 9) % 12
        let dayOfYear = (153 * shifted + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    /// A cursor over the UTF-8 bytes of the text.
    private struct Reader {
        let bytes: [UInt8]
        var at = 0

        init(bytes: [UInt8]) {
            self.bytes = bytes
        }

        var atEnd: Bool { at == bytes.count }

        /// Consumes `character` (ASCII) if it is next.
        mutating func expect(_ character: Character) -> Bool {
            guard at < bytes.count, bytes[at] == character.asciiValue else { return false }
            at += 1
            return true
        }

        /// Exactly `count` ASCII digits, as a number.
        mutating func digits(_ count: Int) -> Int? {
            guard at + count <= bytes.count else { return nil }
            var value = 0
            for offset in 0..<count {
                let byte = bytes[at + offset]
                guard byte >= 48, byte <= 57 else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            at += count
            return value
        }

        /// One to nine ASCII digits after a ".", as milliseconds (the first three digits, padded with zeros).
        mutating func fraction() -> Int? {
            var digits: [Int] = []
            while at < bytes.count, bytes[at] >= 48, bytes[at] <= 57, digits.count < 9 {
                digits.append(Int(bytes[at] - 48))
                at += 1
            }
            guard !digits.isEmpty else { return nil }
            let firstThree = digits.prefix(3) + Array(repeating: 0, count: max(0, 3 - digits.count))
            return firstThree.reduce(0) { $0 * 10 + $1 }
        }

        /// The zone, if any, as minutes east of UTC: nothing (UTC), `Z`, or `+HH:MM` and `-HH:MM`. Nil for anything else.
        mutating func zone() -> Int? {
            if atEnd { return 0 }
            if expect("Z") { return 0 }
            let sign: Int
            if expect("+") { sign = 1 } else if expect("-") { sign = -1 } else { return nil }
            guard let hours = digits(2), expect(":"), let minutes = digits(2), hours <= 23, minutes <= 59 else { return nil }
            return sign * (hours * 60 + minutes)
        }
    }
}
