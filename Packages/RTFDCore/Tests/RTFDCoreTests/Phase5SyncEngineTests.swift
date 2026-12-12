import Foundation
import Testing
@testable import RTFDCore

@Suite("DocumentSyncEngine")
struct Phase5SyncEngineTests {
    private func makeTempFile(initialContent: String) throws -> (dir: URL, file: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rtfd-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("DOC.md")
        try initialContent.write(to: file, atomically: true, encoding: .utf8)
        return (dir, file)
    }

    @Test("Safe save succeeds when disk still matches last-synced snapshot")
    func safeSaveWhenUnchanged() throws {
        let (dir, file) = try makeTempFile(initialContent: "# Initial\n")
        defer { try? FileManager.default.removeItem(at: dir) }

        let loaded = try DocumentSyncEngine.load(at: file)
        #expect(loaded.text == "# Initial\n")

        let outcome = try DocumentSyncEngine.saveIfUnchanged(
            text: "# Updated by user\n",
            to: file,
            lastSynced: loaded.snapshot
        )

        guard case .saved(let newSnapshot) = outcome else {
            Issue.record("Expected .saved outcome, got \(outcome)")
            return
        }
        #expect(newSnapshot.sha256Hex != loaded.snapshot.sha256Hex)
        #expect(try String(contentsOf: file, encoding: .utf8) == "# Updated by user\n")
    }

    @Test("Safe save aborts with conflict if an agent modified disk before flush")
    func safeSaveDetectsExternalEditRace() throws {
        let (dir, file) = try makeTempFile(initialContent: "# v1\n")
        defer { try? FileManager.default.removeItem(at: dir) }

        let loaded = try DocumentSyncEngine.load(at: file)

        // Agent modifies file on disk while user has unsaved edits
        try "# v2 from agent\n".write(to: file, atomically: true, encoding: .utf8)

        let outcome = try DocumentSyncEngine.saveIfUnchanged(
            text: "# v2 from user\n",
            to: file,
            lastSynced: loaded.snapshot
        )

        guard case .conflictModifiedOnDisk(let diskText, _) = outcome else {
            Issue.record("Expected .conflictModifiedOnDisk, got \(outcome)")
            return
        }
        #expect(diskText == "# v2 from agent\n")
        // Verify agent's file on disk was NOT overwritten
        #expect(try String(contentsOf: file, encoding: .utf8) == "# v2 from agent\n")
    }

    @Test("External edit triggers auto-reload when clean and conflict when dirty")
    func externalChangeCleanVsDirty() throws {
        let (dir, file) = try makeTempFile(initialContent: "hello")
        defer { try? FileManager.default.removeItem(at: dir) }

        let loaded = try DocumentSyncEngine.load(at: file)

        // Same content on disk → noContentChange (prevents self-write reload loops)
        let noop = try DocumentSyncEngine.evaluateExternalChange(
            at: file,
            isDirty: false,
            lastSynced: loaded.snapshot
        )
        #expect(noop == .noContentChange)

        // Agent updates file on disk
        try "hello from agent".write(to: file, atomically: true, encoding: .utf8)

        let cleanOutcome = try DocumentSyncEngine.evaluateExternalChange(
            at: file,
            isDirty: false,
            lastSynced: loaded.snapshot
        )
        guard case .autoReload(let reloadedText, _) = cleanOutcome else {
            Issue.record("Expected .autoReload when clean, got \(cleanOutcome)")
            return
        }
        #expect(reloadedText == "hello from agent")

        let dirtyOutcome = try DocumentSyncEngine.evaluateExternalChange(
            at: file,
            isDirty: true,
            lastSynced: loaded.snapshot
        )
        guard case .conflictModifiedOnDisk(let conflictDiskText, _) = dirtyOutcome else {
            Issue.record("Expected .conflictModifiedOnDisk when dirty, got \(dirtyOutcome)")
            return
        }
        #expect(conflictDiskText == "hello from agent")
    }

    @Test("External deletion reports deletedClean when clean and conflictDeletedOnDisk when dirty, and forceSave restores")
    func externalDeletionAndForceSave() throws {
        let (dir, file) = try makeTempFile(initialContent: "original")
        defer { try? FileManager.default.removeItem(at: dir) }

        let loaded = try DocumentSyncEngine.load(at: file)
        try FileManager.default.removeItem(at: file)

        #expect(
            try DocumentSyncEngine.evaluateExternalChange(
                at: file,
                isDirty: false,
                lastSynced: loaded.snapshot
            ) == .deletedClean
        )
        #expect(
            try DocumentSyncEngine.evaluateExternalChange(
                at: file,
                isDirty: true,
                lastSynced: loaded.snapshot
            ) == .conflictDeletedOnDisk
        )
        #expect(
            try DocumentSyncEngine.saveIfUnchanged(
                text: "user edits",
                to: file,
                lastSynced: loaded.snapshot
            ) == .conflictDeletedOnDisk
        )

        // User chooses "Keep Local Changes"
        let restoredSnapshot = try DocumentSyncEngine.forceSave(text: "user edits", to: file)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try String(contentsOf: file, encoding: .utf8) == "user edits")
        #expect(
            try DocumentSyncEngine.evaluateExternalChange(
                at: file,
                isDirty: false,
                lastSynced: restoredSnapshot
            ) == .noContentChange
        )
    }
}
