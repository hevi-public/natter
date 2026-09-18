import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// `natter trace query --kind <glob> [--grep <substring>] <file>` — filters
/// events, one predicate per flag, both optional (no flags prints everything).
public enum TraceQuery {
    /// Shell-style glob (`perm.*`, `engine.start`) against `EventKind.name`.
    public static func matchesKind(_ event: RecordedEvent, glob: String) -> Bool {
        fnmatch(glob, event.kind.name, 0) == 0
    }

    /// Substring search over what a human would read: the `.raw` text itself,
    /// or the kind name for a typed event (there is no free-text field yet to
    /// search there).
    public static func matchesGrep(_ event: RecordedEvent, substring: String) -> Bool {
        let haystack: String
        if case .raw(let text) = event.kind {
            haystack = text
        } else {
            haystack = event.kind.name
        }
        return haystack.contains(substring)
    }

    public static func matches(_ event: RecordedEvent, kindGlob: String?, grep: String?) -> Bool {
        if let kindGlob, !matchesKind(event, glob: kindGlob) { return false }
        if let grep, !matchesGrep(event, substring: grep) { return false }
        return true
    }
}
