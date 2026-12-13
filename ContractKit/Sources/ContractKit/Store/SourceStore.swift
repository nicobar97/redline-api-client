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

    public enum StoreError: Error, CustomStringConvertible {
        case unknownSource(String)
        case unknownSnapshot(String)
        case corruptMetadata(String)

        public var description: String {
            switch self {
            case .unknownSource(let id): return "Unknown source '\(id)'"
            case .unknownSnapshot(let h): return "Unknown snapshot '\(h)'"
            case .corruptMetadata(let m): return "Corrupt store metadata: \(m)"
            }
        }
    }

    // MARK: Sources

    public func listSources() throws -> [SourceRecord] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        var records: [SourceRecord] = []
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let metaURL = entry.appendingPathComponent("source.json")
            guard fm.fileExists(atPath: metaURL.path) else { continue }
            records.append(try readRecord(at: metaURL))
        }
        return records
    }

    /// Import raw document bytes as a new source with its first immutable snapshot.
    @discardableResult
    public func addSource(displayName: String, data: Data, remoteURL: String? = nil,
                          etag: String? = nil, lastModified: String? = nil,
                          origin: SnapshotInfo.Origin = .imported) throws -> SourceRecord {
        let id = UUID().uuidString
        let sourceDir = directory.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir.appendingPathComponent("snapshots"), withIntermediateDirectories: true)

        let snapshot = try writeSnapshot(data: data, to: sourceDir, etag: etag, lastModified: lastModified, origin: origin)
        let record = SourceRecord(
            id: id, displayName: displayName, remoteURL: remoteURL,
            currentSnapshot: snapshot.hash, createdAt: Date(), snapshots: [snapshot]
        )
        try writeRecord(record)
        return record
    }

    /// Store a new snapshot for an existing source. Deduplicates by content hash:
    /// identical content returns the existing snapshot and does not touch history.
    @discardableResult
    public func addSnapshot(sourceId: String, data: Data, etag: String? = nil,
                            lastModified: String? = nil, origin: SnapshotInfo.Origin = .remote) throws -> (snapshot: SnapshotInfo, isNew: Bool) {
        var record = try self.record(sourceId)
        let sourceDir = directory.appendingPathComponent(record.id, isDirectory: true)
        let hash = Self.contentHash(data)
        if let existing = record.snapshots.first(where: { $0.hash == hash }) {
            // Refresh fetch metadata on the existing snapshot entry only.
            if let i = record.snapshots.firstIndex(where: { $0.hash == hash }) {
                record.snapshots[i].etag = etag ?? record.snapshots[i].etag
                record.snapshots[i].lastModified = lastModified ?? record.snapshots[i].lastModified
            }
            record.currentSnapshot = existing.hash
            try writeRecord(record)
            return (existing, false)
        }
        let snapshot = try writeSnapshot(data: data, to: sourceDir, etag: etag, lastModified: lastModified, origin: origin)
        record.snapshots.append(snapshot)
        record.currentSnapshot = snapshot.hash
        try writeRecord(record)
        return (snapshot, true)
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
        let data = try rawSnapshot(sourceId: sourceId, hash: hash)
        switch info.format {
        case .json: return try JSONValue.parse(data)
        case .yaml: return try YAMLBridge.parse(String(decoding: data, as: UTF8.self))
        }
    }

    // MARK: Internals

    public static func contentHash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func snapshotURL(sourceDir: URL, hash: String, format: Format) -> URL {
        sourceDir.appendingPathComponent("snapshots").appendingPathComponent("\(hash).\(format.fileExtension)")
    }

    func writeSnapshot(data: Data, to sourceDir: URL, etag: String?, lastModified: String?, origin: SnapshotInfo.Origin) throws -> SnapshotInfo {
        let format = Format.detect(from: data)
        let hash = Self.contentHash(data)
        let value: JSONValue
        switch format {
        case .json: value = try JSONValue.parse(data)
        case .yaml: value = try YAMLBridge.parse(String(decoding: data, as: UTF8.self))
        }
        let version = value["openapi"]?.stringValue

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