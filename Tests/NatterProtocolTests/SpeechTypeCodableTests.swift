import Foundation
import NatterProtocol
import Testing

struct SpeechTypeCodableTests {
    @Test("every case round-trips through JSON", arguments: SpeechType.allCases)
    func roundTrips(type: SpeechType) throws {
        let data = try JSONEncoder().encode(type)
        #expect(try JSONDecoder().decode(SpeechType.self, from: data) == type)
    }

    @Test("raw values are unchanged", arguments: [
        (SpeechType.reply, "reply"), (.announcement, "announcement"),
    ])
    func rawValuesPinned(type: SpeechType, expected: String) {
        #expect(type.rawValue == expected)
    }
}
