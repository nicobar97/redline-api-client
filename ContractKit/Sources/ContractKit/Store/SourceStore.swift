import Foundation
import CryptoKit

/// Immutable source snapshots on disk (brief §3.1, §9).
///
/// Layout:
/// ```
/// sources/<sourceId>/source.json              — metadata + snapshot history + current pointer
/// sources/<sourceId>/snapshots/<sha256>.json  — raw imported bytes, never modified
/// sources/<sourceId>/snapshots/<sha256>.yaml
/// sources/<sourceId>/snapshots/<sha256>.meta.json
/// ```
/// A remote update writes a NEW snapshot file and moves the current pointer; history
/// is never rewritten or deleted by sync.
public final class SourceStore {
    public let directory: URL

    public init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    // MARK: Models

    public enum Format: String, Codable, Sendable {
        case json, yaml

        public var fileExtension: String { rawValue }

        public static func detect(from data: Data) -> Format {
            // Leading '{' or '[' (after whitespace/BOM) → JSON, else YAML.
            for byte in data {
                switch byte {
                case 0x20, 0x09, 0x0A, 0x0D, 0xEF, 0xBB, 0xBF: continue
                case 0x7B, 0x5B: return .json
                default: return .yaml
                }
            }
            return .json
        }
    }

    public struct SnapshotInfo: Codable, Equatable, Sendable {
        public var hash: String
        public var format: Format
        public var byteCount: Int
        public var openapiVersion: String?
        public var fetchedAt: Date
        public var etag: String?
        public var lastModified: String?
        public var origin: Origin

        public enum Origin: String, Codable, Sendable { case imported, remote }
    }

    public struct SourceRecord: Codable, Equatable, Sendable {
        public var id: String
        public var displayName: String
        public var remoteURL: String?
        public var currentSnapshot: String
        public var createdAt: Date
        public var snapshots: [SnapshotInfo]
    }

    public enum StoreError: LocalizedError, CustomStringConvertible {
        case unknownSource(String)
        case unknownSnapshot(String)
        case corruptMetadata(String)
        /// The content parsed, but isn't an OpenAPI 3.x document (says what it is instead).
        case notOpenAPI(String)

        public var description: String {
            switch self {
            case .unknownSource(let id): return "Unknown source '\(id)'"
            case .unknownSnapshot(let h): return "Unknown snapshot '\(h)'"
            case .corruptMetadata(let m): return "Corrupt store metadata: \(m)"
            case .notOpenAPI(let found): return "This isn't an OpenAPI 3.x document: \(found)."
            }
        }

        public var errorDescription: String? { description }
    }

    // MARK: Sources

    /// Every readable source. One corrupt `source.json` doesn't hide the others: it is
    /// left on disk and listed by `unreadableSources()`.
    public func listSources() throws -> [SourceRecord] {
        scan().compactMap { try? $0.record.get() }
    }

    /// A source whose metadata can't be read.
    public struct UnreadableSource: Equatable, Sendable {
        public var id: String
        /// Its `source.json`.
        public var url: URL
        public var reason: String
    }

    public func unreadableSources() -> [UnreadableSource] {
        scan().compactMap { entry in
            guard case .failure(let error) = entry.record else { return nil }
            return UnreadableSource(id: entry.url.deletingLastPathComponent().lastPathComponent, url: entry.url,
                                    reason: String(describing: error))
        }
    }

    private func scan() -> [(url: URL, record: Result<SourceRecord, Error>)] {
        let entries = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return entries.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { entry in
            let url = entry.appendingPathComponent("source.json")
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return (url, Result { try readRecord(at: url) })
        }
    }

    /// Import raw document bytes as a new source with its first immutable snapshot.
    @discardableResult
    public func addSource(displayName: String, data: Data, remoteURL: String? = nil,
                          etag: String? = nil, lastModified: String? = nil,
                          origin: SnapshotInfo.Origin = .imported) throws -> SourceRecord {
        let version = try Self.openAPIVersion(of: data)
        let id = UUID().uuidString
        let sourceDir = directory.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir.appendingPathComponent("snapshots"), withIntermediateDirectories: true)

        let snapshot = try writeSnapshot(data: data, version: version, to: sourceDir, etag: etag, lastModified: lastModified, origin: origin)
        let record = SourceRecord(
            id: id, displayName: displayName, remoteURL: remoteURL,
            currentSnapshot: snapshot.hash, createdAt: Date(), snapshots: [snapshot]
        )
        try writeRecord(record)
        return record
    }

    /// What storing fetched content did.
    public struct SnapshotUpdate: Equatable, Sendable {
        public var snapshot: SnapshotInfo
        /// False when this content was already in the source's history.
        public var isNew: Bool
        /// Whether the current snapshot is now a different one. Also true when the
        /// provider went back to an earlier version, which isn't new content.
        public var changedCurrent: Bool
    }

    /// `storeSnapshot` without `changedCurrent`.
    @discardableResult
    public func addSnapshot(sourceId: String, data: Data, etag: String? = nil,
                            lastModified: String? = nil, origin: SnapshotInfo.Origin = .remote) throws -> (snapshot: SnapshotInfo, isNew: Bool) {
        let update = try storeSnapshot(sourceId: sourceId, data: data, etag: etag, lastModified: lastModified, origin: origin)
        return (update.snapshot, update.isNew)
    }

    /// Makes `data` the source's current snapshot, adding it to the history unless
    /// identical content is already there. Content that isn't an OpenAPI 3.x document (an
    /// error body or a sign-in page served with a 200) is refused, changing nothing.
    @discardableResult
    public func storeSnapshot(sourceId: String, data: Data, etag: String? = nil, lastModified: String? = nil,
                              origin: SnapshotInfo.Origin = .remote) throws -> SnapshotUpdate {
        var record = try self.record(sourceId)
        let previous = record.currentSnapshot
        let hash = Self.contentHash(data)
        // Checked again unless known good: older versions stored any content.
        let known = record.snapshots.firstIndex { $0.hash == hash && $0.openapiVersion?.hasPrefix("3.") == true }
        let version = known == nil ? try Self.openAPIVersion(of: data) : ""
        if let known {
            // Refresh fetch metadata on the existing snapshot entry only.
            record.snapshots[known].etag = etag ?? record.snapshots[known].etag
            record.snapshots[known].lastModified = lastModified ?? record.snapshots[known].lastModified
        } else {
            let sourceDir = directory.appendingPathComponent(record.id, isDirectory: true)
            record.snapshots.append(try writeSnapshot(data: data, version: version, to: sourceDir, etag: etag,
                                                      lastModified: lastModified, origin: origin))
        }
        record.currentSnapshot = hash
        try writeRecord(record)
        return SnapshotUpdate(snapshot: record.snapshots[known ?? record.snapshots.count - 1], isNew: known == nil,
                              changedCurrent: hash != previous)
    }

    public func setCurrentSnapshot(sourceId: String, hash: String) throws {
        var record = try self.record(sourceId)
        guard record.snapshots.contains(where: { $0.hash == hash }) else { throw StoreError.unknownSnapshot(hash) }
        record.currentSnapshot = hash
        try writeRecord(record)
    }

    public func updateRemoteURL(sourceId: String, url: String?) throws {
        var record = try self.record(sourceId)
        record.remoteURL = url
        try writeRecord(record)
    }

    /// Explicit user-initiated deletion (deleting a collection deletes its source).
    /// Snapshot immutability governs sync, not deliberate deletion by the owner.
    public func deleteSource(_ sourceId: String) throws {
        let dir = directory.appendingPathComponent(sourceId, isDirectory: true)
        guard FileManager.default.fileExists(atPath: dir.path) else { throw StoreError.unknownSource(sourceId) }
        try FileManager.default.removeItem(at: dir)
    }

    public func record(_ sourceId: String) throws -> SourceRecord {
        let url = directory.appendingPathComponent(sourceId).appendingPathComponent("source.json")
        guard FileManager.default.fileExists(atPath: url.path) else { throw StoreError.unknownSource(sourceId) }
        return try readRecord(at: url)
    }

    /// Raw, unmodified snapshot bytes — the original-export path (brief §4).
    public func rawSnapshot(sourceId: String, hash: String) throws -> Data {
        let record = try self.record(sourceId)
        guard let info = record.snapshots.first(where: { $0.hash == hash }) else { throw StoreError.unknownSnapshot(hash) }
        let url = snapshotURL(sourceDir: directory.appendingPathComponent(record.id), hash: hash, format: info.format)
        return try Data(contentsOf: url)
    }

    public func currentSnapshotInfo(_ sourceId: String) throws -> SnapshotInfo {
        let record = try self.record(sourceId)
        guard let info = record.snapshots.first(where: { $0.hash == record.currentSnapshot }) else {
            throw StoreError.corruptMetadata("current snapshot missing from history")
        }
        return info
    }

    /// Parse a snapshot into the lossless tree.
    public func snapshotValue(sourceId: String, hash: String) throws -> JSONValue {
        let record = try self.record(sourceId)
        guard let info = record.snapshots.first(where: { $0.hash == hash }) else { throw StoreError.unknownSnapshot(hash) }
        return try Self.parse(rawSnapshot(sourceId: sourceId, hash: hash), format: info.format)
    }

    // MARK: Internals

    private static func parse(_ data: Data, format: Format) throws -> JSONValue {
        switch format {
        case .json: return try JSONValue.parse(data)
        case .yaml: return try YAMLBridge.parse(String(decoding: data, as: UTF8.self))
        }
    }

    /// The document's `openapi` version. Throws when `data` isn't OpenAPI 3.x.
    private static func openAPIVersion(of data: Data) throws -> String {
        let document = try parse(data, format: Format.detect(from: data))
        guard document.objectValue != nil else { throw StoreError.notOpenAPI("it isn't an object, but plain text or a list") }
        switch document["openapi"] {
        case .string(let version)? where version.hasPrefix("3."): return version
        case .string(let version)?: throw StoreError.notOpenAPI("its 'openapi' version is '\(version)'")
        case .some(let other):
            throw StoreError.notOpenAPI("its 'openapi' version must be text like \"3.1.0\", not \(other.serialized(pretty: false))")
        case nil:
            if let swagger = document["swagger"]?.stringValue { throw StoreError.notOpenAPI("it is Swagger \(swagger)") }
            throw StoreError.notOpenAPI("it has no 'openapi' version field")
        }
    }

    public static func contentHash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func snapshotURL(sourceDir: URL, hash: String, format: Format) -> URL {
        sourceDir.appendingPathComponent("snapshots").appendingPathComponent("\(hash).\(format.fileExtension)")
    }

    private func writeSnapshot(data: Data, version: String, to sourceDir: URL, etag: String?, lastModified: String?, origin: SnapshotInfo.Origin) throws -> SnapshotInfo {
        let format = Format.detect(from: data)
        let hash = Self.contentHash(data)
        let fileURL = snapshotURL(sourceDir: sourceDir, hash: hash, format: format)
        // Immutable: write once. If the file exists its bytes are identical by hash.
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            try data.write(to: fileURL, options: .atomic)
        }
        let info = SnapshotInfo(
            hash: hash, format: format, byteCount: data.count, openapiVersion: version,
            fetchedAt: Date(), etag: etag, lastModified: lastModified, origin: origin
        )
        let metaURL = sourceDir.appendingPathComponent("snapshots").appendingPathComponent("\(hash).meta.json")
        try JSONEncoder.contractEncoder.encode(info).write(to: metaURL, options: .atomic)
        return info
    }

    func readRecord(at url: URL) throws -> SourceRecord {
        do { return try JSONDecoder.contractDecoder.decode(SourceRecord.self, from: Data(contentsOf: url)) }
        catch { throw StoreError.corruptMetadata("\(url.lastPathComponent): \(error)") }
    }

    func writeRecord(_ record: SourceRecord) throws {
        let url = directory.appendingPathComponent(record.id).appendingPathComponent("source.json")
        try JSONEncoder.contractEncoder.encode(record).write(to: url, options: .atomic)
    }
}

extension JSONEncoder {
    static var contractEncoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }
}

extension JSONDecoder {
    static var contractDecoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}