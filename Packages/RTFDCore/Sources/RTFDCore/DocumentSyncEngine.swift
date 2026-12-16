import CryptoKit
import Foundation

/// Immutable metadata & content hash representing a document's state on disk at a point in time.
public struct FileSnapshot: Equatable, Hashable, Sendable {
    public let modificationDate: Date?
    public let fileSize: UInt64
    public let sha256Hex: String

    public init(modificationDate: Date?, fileSize: UInt64, sha256Hex: String) {
        self.modificationDate = modificationDate
        self.fileSize = fileSize
        self.sha256Hex = sha256Hex
    }

    private static let hexASCII: [UInt8] = Array("0123456789abcdef".utf8)

    public static func capture(from data: Data, modificationDate: Date?) -> FileSnapshot {
        let digest = SHA256.hash(data: data)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(64)
        for byte in digest {
            bytes.append(hexASCII[Int(byte >> 4)])
            bytes.append(hexASCII[Int(byte & 0x0F)])
        }
        let hex = String(decoding: bytes, as: UTF8.self)
        return FileSnapshot(
            modificationDate: modificationDate,
            fileSize: UInt64(data.count),
            sha256Hex: hex
        )
    }
}

/// Outcome of a conflict-checked save attempt.
public enum SafeSaveOutcome: Equatable, Sendable {
    /// Disk matched last-synced snapshot; write succeeded and returned the new synced snapshot.
    case saved(FileSnapshot)
    /// Disk was modified externally before write; write was aborted to avoid overwriting external edits.
    case conflictModifiedOnDisk(diskText: String, diskSnapshot: FileSnapshot)
    /// File was deleted externally before write; write was aborted so user can decide whether to restore it.
    case conflictDeletedOnDisk
}

/// Outcome of inspecting a file on disk after an external filesystem notification.
public enum ExternalChangeOutcome: Equatable, Sendable {
    /// Disk content matches the last-synced snapshot (e.g., self-write or metadata-only touch).
    case noContentChange
    /// Buffer is clean and disk has newer content; safe to reload automatically.
    case autoReload(text: String, snapshot: FileSnapshot)
    /// Buffer has unsaved local edits and disk has newer content; pause auto-save and prompt user.
    case conflictModifiedOnDisk(diskText: String, diskSnapshot: FileSnapshot)
    /// File was deleted on disk while buffer had no unsaved local edits.
    case deletedClean
    /// File was deleted on disk while buffer had unsaved local edits.
    case conflictDeletedOnDisk
}

/// Pure, testable synchronization engine implementing `rtfd`'s auto-save and agentic conflict-safety protocol.
public enum DocumentSyncEngine {
    /// Loads a UTF-8 Markdown document and captures its initial `FileSnapshot`.
    public static func load(at url: URL) throws -> (text: String, snapshot: FileSnapshot) {
        let (data, snapshot) = try readRawSnapshot(at: url)
        return (try decodeUTF8(data), snapshot)
    }

    /// Saves `text` atomically only if the file on disk still matches `lastSynced`.
    /// Never silently overwrites external edits from agentic tools.
    public static func saveIfUnchanged(
        text: String,
        to url: URL,
        lastSynced: FileSnapshot
    ) throws -> SafeSaveOutcome {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            return .conflictDeletedOnDisk
        }

        let (diskData, diskSnapshot) = try readRawSnapshot(at: url)
        if diskSnapshot.sha256Hex != lastSynced.sha256Hex {
            let diskText = try decodeUTF8(diskData)
            return .conflictModifiedOnDisk(
                diskText: diskText,
                diskSnapshot: diskSnapshot
            )
        }

        let newSnapshot = try forceSave(text: text, to: url)
        return .saved(newSnapshot)
    }

    /// Atomically writes `text` to disk (used after user explicitly chooses "Keep Local Changes"
    /// or after `saveIfUnchanged` verified disk matches `lastSynced`).
    public static func forceSave(text: String, to url: URL) throws -> FileSnapshot {
        let data = Data(text.utf8)
        let parent = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parent.path) {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        try data.write(to: url, options: [.atomic])
        let mtime = modificationDate(at: url)
        return FileSnapshot.capture(from: data, modificationDate: mtime)
    }

    /// Evaluates an external filesystem event against the buffer's dirty flag and last-synced snapshot.
    public static func evaluateExternalChange(
        at url: URL,
        isDirty: Bool,
        lastSynced: FileSnapshot
    ) throws -> ExternalChangeOutcome {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return isDirty ? .conflictDeletedOnDisk : .deletedClean
        }

        let (diskData, diskSnapshot) = try readRawSnapshot(at: url)
        if diskSnapshot.sha256Hex == lastSynced.sha256Hex {
            return .noContentChange
        }

        let diskText = try decodeUTF8(diskData)
        if isDirty {
            return .conflictModifiedOnDisk(diskText: diskText, diskSnapshot: diskSnapshot)
        } else {
            return .autoReload(text: diskText, snapshot: diskSnapshot)
        }
    }

    private static func readRawSnapshot(at url: URL) throws -> (data: Data, snapshot: FileSnapshot) {
        let data = try Data(contentsOf: url)
        let mtime = modificationDate(at: url)
        return (data, FileSnapshot.capture(from: data, modificationDate: mtime))
    }

    private static func decodeUTF8(_ data: Data) throws -> String {
        guard let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        return text
    }

    private static func modificationDate(at url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}
