import Foundation

/// One cached value and the moment it was read from the board.
///
/// The timestamp is the whole point: a reader that shows saved data without
/// saying when it was saved is lying to the user. Every entry carries it, and
/// the store turns it into the explicit stale state the views render.
struct RelayCacheEntry<T: Codable>: Codable {
    let schemaVersion: Int
    let fetchedAt: Date
    let value: T
}

/// How old a saved value is allowed to be before the reader stops calling it
/// current. Five minutes is short enough that a normal launch never shows a
/// stale banner, and long enough that a cold start on a train still reads.
enum RelayCachePolicy {
    static let defaultTTL: TimeInterval = 300

    static func isStale(fetchedAt: Date, now: Date = Date(), ttl: TimeInterval = defaultTTL) -> Bool {
        now.timeIntervalSince(fetchedAt) > ttl
    }

    /// The words the reader shows for a saved copy. Kept here so the list,
    /// the queue and the issue reader cannot drift into three different
    /// phrasings of the same state.
    static func staleLabel(fetchedAt: Date, now: Date = Date()) -> String {
        "Saved copy from \(Format.relative(ISO8601DateFormatter().string(from: fetchedAt)))"
    }
}

/// Durable local storage for the reader's three datasets.
///
/// This is a cache, not a database: it holds the last successful read of the
/// board list, the decision queue, the reference data and the issue contexts
/// the user has opened, so the app opens readable with no network and stays
/// readable when the network drops mid-session.
///
/// Three rules it does not break:
///
/// 1. A payload written by a different schema version is discarded, never
///    decoded. A shape change upstream must not turn a cold start into a
///    decode crash.
/// 2. A file that does not decode is deleted. One bad write must not poison
///    every later launch.
/// 3. Nothing secret is written. Credentials live in the Keychain; this
///    directory holds board content only, and the app is a board-key client
///    that already treats that content as readable by whoever holds the
///    phone.
final class RelayCache {
    /// Bump when any cached payload's shape changes. Entries written under
    /// another version are dropped on read.
    static let schemaVersion = 1

    /// How many issue contexts are kept. A reader opens a handful of issues
    /// per session; forty is generous and keeps the directory bounded.
    static let contextLimit = 40

    private let directory: URL
    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(directory: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let directory {
            self.directory = directory
        } else {
            let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            self.directory = base.appendingPathComponent("RelayCache", isDirectory: true)
        }
        encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
    }

    /// Cache keys. One namespace per dataset so pruning one cannot touch
    /// another.
    enum Key {
        static func board(_ view: ReaderBoardView) -> String { "board-\(view.rawValue)" }
        static let queue = "queue"
        static let reference = "reference"
        static func context(_ issueID: String) -> String { "context-\(issueID)" }
        static let contextPrefix = "context-"
    }

    /// The file a key lives in. Exposed for the tests that prove a corrupt
    /// or foreign-schema file is discarded rather than trusted.
    func fileURL(for key: String) -> URL {
        directory.appendingPathComponent(Self.sanitize(key) + ".json")
    }

    func read<T: Codable>(_ key: String, as type: T.Type) -> RelayCacheEntry<T>? {
        let url = fileURL(for: key)
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let entry = try? decoder.decode(RelayCacheEntry<T>.self, from: data) else {
            // Either the shape changed or the write was torn. Either way the
            // file is now noise; drop it so the next launch starts clean.
            try? fileManager.removeItem(at: url)
            return nil
        }
        guard entry.schemaVersion == Self.schemaVersion else {
            try? fileManager.removeItem(at: url)
            return nil
        }
        return entry
    }

    @discardableResult
    func write<T: Codable>(_ value: T, key: String, fetchedAt: Date = Date()) -> Bool {
        guard ensureDirectory() else { return false }
        let entry = RelayCacheEntry(schemaVersion: Self.schemaVersion, fetchedAt: fetchedAt, value: value)
        guard let data = try? encoder.encode(entry) else { return false }
        do {
            try data.write(to: fileURL(for: key), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    func remove(_ key: String) {
        try? fileManager.removeItem(at: fileURL(for: key))
    }

    func removeAll() {
        try? fileManager.removeItem(at: directory)
    }

    /// Keep the newest `keeping` issue contexts and drop the rest.
    ///
    /// A retention policy, not a prune script: the reader never has to
    /// remember to clean up after itself.
    @discardableResult
    func pruneContexts(keeping: Int = RelayCache.contextLimit) -> Int {
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return 0 }
        let contextFiles = names.filter { $0.hasPrefix(Key.contextPrefix) && $0.hasSuffix(".json") }
        guard contextFiles.count > keeping else { return 0 }

        let dated: [(name: String, fetchedAt: Date)] = contextFiles.compactMap { name in
            let key = String(name.dropLast(".json".count))
            // Read the payload type, not the envelope type: `read` wraps what
            // it is given in an envelope, so asking for the envelope decodes a
            // double-wrapped value that was never written — and `read` deletes
            // a file it cannot decode, which is how this bug silently deleted
            // the very contexts it was meant to rank.
            guard let entry = read(key, as: ReaderIssueContext.self) else { return nil }
            return (name, entry.fetchedAt)
        }
        let doomed = dated.sorted { $0.fetchedAt > $1.fetchedAt }.dropFirst(keeping)
        for item in doomed {
            try? fileManager.removeItem(at: directory.appendingPathComponent(item.name))
        }
        return doomed.count
    }

    private func ensureDirectory() -> Bool {
        if fileManager.fileExists(atPath: directory.path) { return true }
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            return true
        } catch {
            return false
        }
    }

    /// Keys become filenames, so anything that is not safe in a filename is
    /// folded to a dash. The period is deliberately not allowed: with it, a
    /// key of `context/../../etc/passwd` keeps its `..` segments and a
    /// relative path survives sanitization. Ids from the board are UUIDs and
    /// identifiers, but a key is not a place to trust input.
    private static func sanitize(_ key: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return String(key.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
    }
}
