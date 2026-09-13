import Foundation

/// Why a load returned nothing. `nil` after a `load()` means the load worked.
///
/// `.missing` is deliberately a case and not an error: a first launch has no
/// file, and the three stores' "tolerate a missing or corrupt file" policy
/// treats that as "take the defaults", never as a fault worth logging. The
/// other two ARE worth logging — before PR 7.4 a `conversations.json` that
/// failed to decode silently became an empty chat list with nothing on stdout.
public enum JSONFileLoadDiagnostic: Sendable, Equatable {
    /// No file at that path yet. Expected on a first launch.
    case missing(String)
    /// A file is there but could not be read (permissions, a directory, …).
    case unreadable(String)
    /// Bytes were read and are not a `Value`.
    case undecodable(String)

    /// True for everything except a first launch — the cases a caller should
    /// actually put on stdout.
    public var isFault: Bool {
        if case .missing = self { return false }
        return true
    }

    /// A line a caller can print. Carries the store's label and the file name,
    /// because the caller that logs it usually knows neither by then.
    public var message: String {
        switch self {
        case .missing(let text): return text
        case .unreadable(let text): return text
        case .undecodable(let text): return text
        }
    }
}

/// One `Codable` value in one JSON file, with the load/debounce/atomic-write
/// behaviour all three of this app's stores had written out separately
/// (plan §1.1: "`JSONFileStore<T>` shared helper").
///
/// ## Why a `@MainActor final class` and not an `actor`
///
/// Every call site is `@MainActor` and calls these methods synchronously inside
/// a single MainActor stretch where the ORDER matters:
///
///  - `PermissionRuleStore.init` loads before it returns, so a caller reading
///    `alwaysAllowed` on the next line sees the rules on disk. An `actor` makes
///    that an `await` in an `init`, which is not expressible, and hoisting it to
///    an async `load()` the caller must remember is exactly the kind of seam
///    that is forgotten once.
///  - `AppModel.init` calls `store.load()` and uses the result to pick the
///    selected conversation and build the first engine, all before `init`
///    returns.
///  - `AppModel.applyToSelectedChat` documents a "SYNCHRONOUS PHASE (one
///    MainActor stretch, before any await)" and writes the store inside it; an
///    actor hop there would let the dying engine's mirror updates interleave,
///    which is the race that phase exists to prevent.
///  - `saveNow` is the before-quit flush. An `await` in `shutdownForTermination`
///    is a suspension the app may not come back from.
///
/// So the isolation is the call sites' own, and `Value: Sendable` is what makes
/// the debounce task safe to hand a value. When `ConversationStore` moves to the
/// server side (plan §3 Phase 8) its host is an actor and this class is the
/// thing it owns, not the thing it is.
@MainActor
public final class JSONFileStore<Value: Codable & Sendable> {
    /// The file this store reads and writes. Always explicit — this type never
    /// reads the environment and never derives a path. `AppSupportLocator` is
    /// the only thing allowed to decide where a file lives.
    public let fileURL: URL
    /// Names this store in a diagnostic, so a line on stdout says which file
    /// went wrong ("ChatStore", "PreferencesStore", …).
    public let label: String
    /// The debounce window. `ChatStore`'s ~1 s, so a streaming reply does not
    /// hit disk on every delta; injectable so a test does not wait a second per
    /// assertion.
    public let debounceNanoseconds: UInt64

    private var saveTask: Task<Void, Never>?

    /// Why the last `load()` returned nil, or nil when it returned a value.
    public private(set) var lastLoadDiagnostic: JSONFileLoadDiagnostic?
    /// How many times this store has actually written the file. The debounce's
    /// whole purpose is to keep this far below the number of `scheduleSave`
    /// calls, which is a property worth asserting rather than assuming.
    public private(set) var writesPerformed = 0

    public init(fileURL: URL, label: String, debounceNanoseconds: UInt64 = 1_000_000_000) {
        self.fileURL = fileURL
        self.label = label
        self.debounceNanoseconds = debounceNanoseconds
    }

    // MARK: - the pinned codec

    /// ISO-8601 dates, `[.prettyPrinted, .sortedKeys]`.
    ///
    /// These are not a preference: `conversations.json`, `preferences.json` and
    /// `tool-permissions.json` on the owner's machine are already in this shape,
    /// and a change here rewrites all three on the next save. Pinned by a
    /// byte-level golden in `JSONFileStoreTests` so the rewrite cannot happen by
    /// accident.
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    /// The decoder matching `makeEncoder()`.
    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    // MARK: - load

    /// Reads the file, tolerating a missing or corrupt one: nil plus a
    /// `lastLoadDiagnostic` the caller can log, never a throw and never a crash.
    /// A broken file means "take the defaults" at every call site.
    public func load() -> Value? {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                lastLoadDiagnostic = .missing("\(label): no file at \(fileURL.path) yet")
            } else {
                lastLoadDiagnostic = .unreadable(
                    "\(label): cannot read \(fileURL.lastPathComponent): \(error)")
            }
            return nil
        }
        do {
            let value = try Self.makeDecoder().decode(Value.self, from: data)
            lastLoadDiagnostic = nil
            return value
        } catch {
            lastLoadDiagnostic = .undecodable(
                "\(label): \(fileURL.lastPathComponent) does not decode as \(Value.self), "
                + "ignoring it: \(error)")
            return nil
        }
    }

    // MARK: - save

    /// Schedules a debounced write; a new call within the window resets the
    /// timer and supersedes the value, so N saves inside one window cost one
    /// write of the LAST value. Moved verbatim from `ChatStore.scheduleSave`.
    public func scheduleSave(_ value: Value) {
        saveTask?.cancel()
        saveTask = Task { [weak self, debounceNanoseconds] in
            try? await Task.sleep(nanoseconds: debounceNanoseconds)
            guard !Task.isCancelled else { return }
            self?.saveNow(value)
        }
    }

    /// Writes immediately, bypassing (and cancelling) the debounce.
    ///
    /// `.atomic` is the whole point: the write goes to a sibling temp file and is
    /// renamed into place, so a crash or a concurrent reader never sees half a
    /// conversation list. The directory is created first, because a first launch
    /// has none.
    public func saveNow(_ value: Value) {
        saveTask?.cancel()
        saveTask = nil
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try Self.makeEncoder().encode(value)
            try data.write(to: fileURL, options: .atomic)
            writesPerformed += 1
        } catch {
            print("\(label): failed to save \(fileURL.lastPathComponent): \(error)")
        }
    }

    /// Drops a pending debounced write without performing it. For a store whose
    /// value is being discarded (a test tearing down, a record deleted).
    public func cancelPendingSave() {
        saveTask?.cancel()
        saveTask = nil
    }

    /// True while a debounced write is still waiting for its window to close.
    public var hasPendingSave: Bool { saveTask != nil && !(saveTask?.isCancelled ?? true) }
}
