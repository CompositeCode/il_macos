import Foundation
import OSLog

private let logger = Logger(subsystem: "com.compositecode.interlinedlist", category: "DocEditor.Outbox")

/// One local Yjs update not yet acknowledged by the server, with the clock range it covers for
/// its client (`start == end` for a change that only deletes).
public struct OutboxEntry: Equatable, Sendable {
    public var client: UInt64
    public var start: UInt64
    public var end: UInt64
    public var update: Data

    public init(client: UInt64, start: UInt64, end: UInt64, update: Data) {
        self.client = client
        self.start = start
        self.end = end
        self.update = update
    }

    /// Whether a server with this state vector already has the entry ("dedupe by state vector").
    /// Inserts are known when the server's clock for the client reaches `end`. A delete-only entry
    /// is known once the server has anything later from the same client: every post carries the
    /// sender's whole delete set, so a later acknowledged post included it.
    public func isKnown(to serverVector: [UInt64: UInt64]) -> Bool {
        let has = serverVector[client] ?? 0
        return end > start ? has >= end : has > start
    }
}

/// Where unsent updates live between launches (per account and document), so edits survive
/// quit and crash and are replayed on the next open (spec 7.3, D-22 gate §9.4).
@MainActor
public protocol DocumentOutboxStorage: AnyObject {
    func load(account: String, document: String) -> [OutboxEntry]
    /// Called for every local update, before it's posted: must be durable when it returns.
    func append(_ entry: OutboxEntry, account: String, document: String)
    /// Called after an acknowledgement or a replay: the entries still unsent.
    func replace(with entries: [OutboxEntry], account: String, document: String)
}

/// Keeps entries in memory (tests, previews, a build without a container).
@MainActor
public final class InMemoryOutboxStorage: DocumentOutboxStorage {
    public private(set) var entries: [String: [OutboxEntry]] = [:]
    public init() {}
    private func key(_ account: String, _ document: String) -> String { "\(account)/\(document)" }
    public func load(account: String, document: String) -> [OutboxEntry] { entries[key(account, document)] ?? [] }
    public func append(_ entry: OutboxEntry, account: String, document: String) { entries[key(account, document), default: []].append(entry) }
    public func replace(with entries: [OutboxEntry], account: String, document: String) {
        self.entries[key(account, document)] = entries.isEmpty ? nil : entries
    }
}

/// One append-only file per account and document under the app's container
/// (`Application Support/<bundle>/DocumentOutbox/<account>/<document>.ilyjs`). Each record is
/// `client, start, end` (UInt64, little-endian), a UInt32 length and the update bytes. A record
/// cut short by a crash mid-write is ignored on load. Appends are `fsync`ed.
@MainActor
public final class FileOutboxStorage: DocumentOutboxStorage {
    static let magic = Data("ILOB1\n".utf8)
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// The app's container (sandboxed apps get their own Application Support).
    public static func appDefault() -> FileOutboxStorage {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        let bundle = Bundle.main.bundleIdentifier ?? "com.compositecode.interlinedlist"
        return FileOutboxStorage(directory: base.appendingPathComponent(bundle).appendingPathComponent("DocumentOutbox"))
    }

    static func safe(_ id: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = String(id.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        return cleaned.isEmpty ? "_" : cleaned
    }

    public func fileURL(account: String, document: String) -> URL {
        directory.appendingPathComponent(Self.safe(account)).appendingPathComponent(Self.safe(document) + ".ilyjs")
    }

    public func load(account: String, document: String) -> [OutboxEntry] {
        guard let data = try? Data(contentsOf: fileURL(account: account, document: document)) else { return [] }
        return Self.decode(data)
    }

    public func append(_ entry: OutboxEntry, account: String, document: String) {
        let url = fileURL(account: account, document: document)
        do {
            if !FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Self.magic.write(to: url, options: .atomic)
            }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Self.encode(entry))
            try handle.synchronize()
        } catch {
            logger.error("Outbox append failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    public func replace(with entries: [OutboxEntry], account: String, document: String) {
        let url = fileURL(account: account, document: document)
        do {
            if entries.isEmpty {
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                return
            }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var data = Self.magic
            for entry in entries { data.append(Self.encode(entry)) }
            try data.write(to: url, options: .atomic)
        } catch {
            logger.error("Outbox rewrite failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Format

    static func encode(_ entry: OutboxEntry) -> Data {
        var out = Data()
        for value in [entry.client, entry.start, entry.end] { withUnsafeBytes(of: value.littleEndian) { out.append(contentsOf: $0) } }
        withUnsafeBytes(of: UInt32(entry.update.count).littleEndian) { out.append(contentsOf: $0) }
        out.append(entry.update)
        return out
    }

    static func decode(_ data: Data) -> [OutboxEntry] {
        guard data.starts(with: magic) else { return [] }
        let bytes = [UInt8](data)
        var i = magic.count
        var out: [OutboxEntry] = []
        func u64(_ at: Int) -> UInt64 { (0..<8).reduce(0) { $0 | UInt64(bytes[at + $1]) << (8 * UInt64($1)) } }
        while i + 28 <= bytes.count {
            let length = Int((0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[i + 24 + $1]) << (8 * UInt32($1)) })
            guard i + 28 + length <= bytes.count else { break } // cut short by a crash
            out.append(OutboxEntry(client: u64(i), start: u64(i + 8), end: u64(i + 16), update: Data(bytes[(i + 28)..<(i + 28 + length)])))
            i += 28 + length
        }
        return out
    }
}
