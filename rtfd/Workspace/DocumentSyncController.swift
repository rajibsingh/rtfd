import Foundation
import Observation
import RTFDCore

/// Manages in-memory document buffers, lazy loading, conflict-safe debounced auto-save,
/// off-main-actor external-change verification, conflict resolution, and clean-buffer memory eviction.
@MainActor
@Observable
final class DocumentSyncController {
    /// Observable per-tab buffer metadata (`isLoaded`, `isDirty`, `externalRevision`, `conflict`).
    /// Mutated only on state transitions — not on every keystroke — to avoid whole-window SwiftUI redraws.
    var buffers: [UUID: DocumentBuffer] = [:]

    /// Non-observed live text and last-synced text storage (CoW-shared when clean).
    @ObservationIgnored private var liveTexts: [UUID: String] = [:]
    @ObservationIgnored private var lastSyncedTexts: [UUID: String] = [:]

    @ObservationIgnored private var bufferLoadTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var autoSaveTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var externalCheckTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var recentSelfWrites: [String: Date] = [:]

    private static let autoSaveDebounceNanoseconds: UInt64 = 1_500_000_000
    private static let selfWriteGuardInterval: TimeInterval = 1.5

    /// True when any loaded document buffer has unsaved edits or an unresolved external conflict.
    var hasAnyUnsavedBuffer: Bool {
        buffers.values.contains { $0.hasUnsavedChanges }
    }

    /// Returns the latest in-memory text for `tabID` without registering an unnecessary observation dependency.
    func text(for tabID: UUID) -> String {
        liveTexts[tabID] ?? ""
    }

    // MARK: - Loading

    func ensureLoaded(tab: DocumentTab, rootURL: URL) {
        if let existing = buffers[tab.id], existing.isLoaded {
            return
        }
        if bufferLoadTasks[tab.id] != nil {
            return
        }

        let fileURL = rootURL.appendingPathComponent(tab.relativePath)
        let tabID = tab.id
        let title = tab.title
        buffers[tabID] = DocumentBuffer(isLoaded: false)

        bufferLoadTasks[tabID] = Task { [weak self] in
            let result: Result<(text: String, snapshot: FileSnapshot), Error> = await Task.detached(priority: .userInitiated) {
                do {
                    return .success(try DocumentSyncEngine.load(at: fileURL))
                } catch {
                    return .failure(error)
                }
            }.value

            guard let self else { return }
            self.bufferLoadTasks.removeValue(forKey: tabID)
            guard !Task.isCancelled else { return }

            switch result {
            case .success(let loaded):
                let nextRev = (self.buffers[tabID]?.externalRevision ?? 0) + 1
                self.liveTexts[tabID] = loaded.text
                self.lastSyncedTexts[tabID] = loaded.text
                self.buffers[tabID] = DocumentBuffer(
                    isDirty: false,
                    isLoaded: true,
                    loadError: nil,
                    externalRevision: nextRev,
                    lastSyncedSnapshot: loaded.snapshot,
                    conflict: nil
                )
            case .failure(let error):
                self.liveTexts.removeValue(forKey: tabID)
                self.lastSyncedTexts.removeValue(forKey: tabID)
                self.buffers[tabID] = DocumentBuffer(
                    isDirty: false,
                    isLoaded: true,
                    loadError: "Could not read \"\(title)\": \(error.localizedDescription)",
                    externalRevision: 0,
                    lastSyncedSnapshot: nil,
                    conflict: nil
                )
            }
        }
    }

    // MARK: - Editing & Debounced Auto-Save

    func updateText(
        _ newText: String,
        for tabID: UUID,
        resolveTarget: @escaping @MainActor () -> (fileURL: URL, title: String)?,
        onError: @escaping @MainActor (String) -> Void
    ) {
        guard var buffer = buffers[tabID], buffer.isLoaded else { return }
        guard liveTexts[tabID] != newText else { return }
        liveTexts[tabID] = newText

        if !buffer.hasConflict, let syncedText = lastSyncedTexts[tabID], newText == syncedText {
            if buffer.isDirty {
                buffer.isDirty = false
                buffers[tabID] = buffer
            }
            cancelAutoSave(for: tabID)
            return
        }

        // Only write back to observed `buffers` on the clean -> dirty state transition
        if !buffer.isDirty {
            buffer.isDirty = true
            buffers[tabID] = buffer
        }

        if !buffer.hasConflict {
            scheduleDebouncedAutoSave(for: tabID, resolveTarget: resolveTarget, onError: onError)
        }
    }

    private func scheduleDebouncedAutoSave(
        for tabID: UUID,
        resolveTarget: @escaping @MainActor () -> (fileURL: URL, title: String)?,
        onError: @escaping @MainActor (String) -> Void
    ) {
        cancelAutoSave(for: tabID)
        autoSaveTasks[tabID] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.autoSaveDebounceNanoseconds)
            guard !Task.isCancelled, let self else { return }
            self.autoSaveTasks.removeValue(forKey: tabID)
            guard let target = resolveTarget() else { return }
            await self.saveIfDirtyAsync(tabID: tabID, fileURL: target.fileURL, title: target.title, onError: onError)
        }
    }

    func cancelAutoSave(for tabID: UUID) {
        autoSaveTasks[tabID]?.cancel()
        autoSaveTasks.removeValue(forKey: tabID)
    }

    /// Off-main-actor conflict-checked auto-save used by the debounce timer.
    func saveIfDirtyAsync(
        tabID: UUID,
        fileURL: URL,
        title: String,
        onError: @escaping @MainActor (String) -> Void
    ) async {
        guard let job = prepareSaveJob(tabID: tabID, fileURL: fileURL) else { return }

        let result = await Task.detached(priority: .utility) {
            Self.performSave(text: job.text, url: job.standardizedURL, lastSynced: job.lastSynced)
        }.value

        applySaveResult(
            result,
            tabID: tabID,
            savedText: job.text,
            standardizedPath: job.standardizedURL.path,
            title: title,
            onError: onError
        )
    }

    /// Synchronous conflict-checked flush used on tab/project switches, close, and app resign/terminate.
    func saveIfDirtySync(
        tabID: UUID,
        fileURL: URL,
        title: String,
        onError: (String) -> Void
    ) {
        guard let job = prepareSaveJob(tabID: tabID, fileURL: fileURL) else { return }

        let result = Self.performSave(text: job.text, url: job.standardizedURL, lastSynced: job.lastSynced)
        applySaveResult(
            result,
            tabID: tabID,
            savedText: job.text,
            standardizedPath: job.standardizedURL.path,
            title: title,
            onError: onError
        )
    }

    private func prepareSaveJob(
        tabID: UUID,
        fileURL: URL
    ) -> (text: String, standardizedURL: URL, lastSynced: FileSnapshot?)? {
        cancelAutoSave(for: tabID)
        guard let buffer = buffers[tabID],
              buffer.isLoaded,
              buffer.isDirty,
              !buffer.hasConflict
        else { return nil }
        return (liveTexts[tabID] ?? "", fileURL.standardizedFileURL, buffer.lastSyncedSnapshot)
    }

    private nonisolated static func performSave(
        text: String,
        url: URL,
        lastSynced: FileSnapshot?
    ) -> Result<SafeSaveOutcome, Error> {
        do {
            if let lastSynced {
                return .success(try DocumentSyncEngine.saveIfUnchanged(text: text, to: url, lastSynced: lastSynced))
            } else {
                let snapshot = try DocumentSyncEngine.forceSave(text: text, to: url)
                return .success(.saved(snapshot))
            }
        } catch {
            return .failure(error)
        }
    }

    private func applySaveResult(
        _ result: Result<SafeSaveOutcome, Error>,
        tabID: UUID,
        savedText: String,
        standardizedPath: String,
        title: String,
        onError: (String) -> Void
    ) {
        guard var buffer = buffers[tabID] else { return }

        switch result {
        case .success(.saved(let newSnapshot)):
            recordSelfWrite(path: standardizedPath)
            buffer.lastSyncedSnapshot = newSnapshot
            lastSyncedTexts[tabID] = savedText
            buffer.conflict = nil
            // Keep dirty true only if the user typed additional edits while the async save was in flight
            if liveTexts[tabID] == savedText {
                buffer.isDirty = false
            }
            buffers[tabID] = buffer

        case .success(.conflictModifiedOnDisk(let diskText, let diskSnapshot)):
            buffer.conflict = .modifiedOnDisk(diskText: diskText, diskSnapshot: diskSnapshot)
            buffers[tabID] = buffer

        case .success(.conflictDeletedOnDisk):
            buffer.conflict = .deletedOnDisk
            buffers[tabID] = buffer

        case .failure(let error):
            onError("Could not save \"\(title)\": \(error.localizedDescription)")
        }
    }

    // MARK: - External Filesystem Change Evaluation (Off Main Actor)

    func handleExternalEvents(
        batch: ProjectFileEventBatch,
        openTabs: [DocumentTab],
        rootURL: URL,
        onDeletedClean: @escaping @MainActor (UUID) -> Void
    ) {
        pruneExpiredSelfWrites()

        for tab in openTabs {
            guard let buffer = buffers[tab.id],
                  buffer.isLoaded,
                  buffer.loadError == nil,
                  let lastSynced = buffer.lastSyncedSnapshot
            else { continue }

            let fileURL = rootURL.appendingPathComponent(tab.relativePath).standardizedFileURL
            let standardizedPath = fileURL.path

            if isRecentSelfWrite(path: standardizedPath) {
                continue
            }

            let explicitlyMentioned = batch.changedPaths.contains(standardizedPath)
            guard explicitlyMentioned || batch.hasStructuralChange else { continue }

            scheduleExternalCheck(
                tabID: tab.id,
                fileURL: fileURL,
                isDirty: buffer.isDirty,
                lastSynced: lastSynced,
                explicitlyMentioned: explicitlyMentioned,
                onDeletedClean: onDeletedClean
            )
        }
    }

    private func scheduleExternalCheck(
        tabID: UUID,
        fileURL: URL,
        isDirty: Bool,
        lastSynced: FileSnapshot,
        explicitlyMentioned: Bool,
        onDeletedClean: @escaping @MainActor (UUID) -> Void
    ) {
        externalCheckTasks[tabID]?.cancel()
        externalCheckTasks[tabID] = Task { [weak self] in
            let outcome: ExternalChangeOutcome? = await Task.detached(priority: .utility) {
                if !explicitlyMentioned,
                   FileManager.default.fileExists(atPath: fileURL.path),
                   let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                   let size = values.fileSize,
                   UInt64(size) == lastSynced.fileSize,
                   values.contentModificationDate == lastSynced.modificationDate
                {
                    return .noContentChange
                }
                return try? DocumentSyncEngine.evaluateExternalChange(
                    at: fileURL,
                    isDirty: isDirty,
                    lastSynced: lastSynced
                )
            }.value

            guard let self else { return }
            self.externalCheckTasks.removeValue(forKey: tabID)
            guard !Task.isCancelled, let outcome else { return }

            guard var buffer = self.buffers[tabID] else { return }
            switch outcome {
            case .noContentChange:
                break

            case .autoReload(let text, let snapshot):
                if buffer.isDirty {
                    self.cancelAutoSave(for: tabID)
                    buffer.conflict = .modifiedOnDisk(diskText: text, diskSnapshot: snapshot)
                } else {
                    self.liveTexts[tabID] = text
                    self.lastSyncedTexts[tabID] = text
                    buffer.isDirty = false
                    buffer.lastSyncedSnapshot = snapshot
                    buffer.conflict = nil
                    buffer.externalRevision += 1
                }
                self.buffers[tabID] = buffer

            case .conflictModifiedOnDisk(let diskText, let diskSnapshot):
                self.cancelAutoSave(for: tabID)
                buffer.conflict = .modifiedOnDisk(diskText: diskText, diskSnapshot: diskSnapshot)
                self.buffers[tabID] = buffer

            case .conflictDeletedOnDisk:
                self.cancelAutoSave(for: tabID)
                buffer.conflict = .deletedOnDisk
                self.buffers[tabID] = buffer

            case .deletedClean:
                if buffer.isDirty {
                    self.cancelAutoSave(for: tabID)
                    buffer.conflict = .deletedOnDisk
                    self.buffers[tabID] = buffer
                } else {
                    onDeletedClean(tabID)
                }
            }
        }
    }

    // MARK: - Conflict Resolution

    func resolveConflictByReloading(
        tabID: UUID,
        fileURL: URL,
        onDeletedDiscard: () -> Void
    ) {
        guard var buffer = buffers[tabID], let conflict = buffer.conflict else { return }
        cancelAutoSave(for: tabID)

        switch conflict {
        case .modifiedOnDisk(let cachedDiskText, let cachedSnapshot):
            if let fresh = try? DocumentSyncEngine.load(at: fileURL) {
                liveTexts[tabID] = fresh.text
                lastSyncedTexts[tabID] = fresh.text
                buffer.lastSyncedSnapshot = fresh.snapshot
            } else {
                liveTexts[tabID] = cachedDiskText
                lastSyncedTexts[tabID] = cachedDiskText
                buffer.lastSyncedSnapshot = cachedSnapshot
            }
            buffer.isDirty = false
            buffer.conflict = nil
            buffer.externalRevision += 1
            buffers[tabID] = buffer

        case .deletedOnDisk:
            discardBuffer(for: tabID)
            onDeletedDiscard()
        }
    }

    func resolveConflictByKeepingLocal(
        tabID: UUID,
        fileURL: URL,
        title: String,
        onRecreated: () -> Void,
        onError: (String) -> Void
    ) {
        guard var buffer = buffers[tabID] else { return }
        cancelAutoSave(for: tabID)
        let wasDeleted = (buffer.conflict == .deletedOnDisk)
        let standardizedURL = fileURL.standardizedFileURL
        let localText = liveTexts[tabID] ?? ""

        do {
            let newSnapshot = try DocumentSyncEngine.forceSave(text: localText, to: standardizedURL)
            recordSelfWrite(path: standardizedURL.path)
            buffer.isDirty = false
            buffer.lastSyncedSnapshot = newSnapshot
            lastSyncedTexts[tabID] = localText
            buffer.conflict = nil
            buffers[tabID] = buffer

            if wasDeleted {
                onRecreated()
            }
        } catch {
            onError("Could not save \"\(title)\": \(error.localizedDescription)")
        }
    }

    // MARK: - Lifecycle & Memory Eviction

    func discardBuffer(for tabID: UUID) {
        cancelAutoSave(for: tabID)
        bufferLoadTasks[tabID]?.cancel()
        bufferLoadTasks.removeValue(forKey: tabID)
        externalCheckTasks[tabID]?.cancel()
        externalCheckTasks.removeValue(forKey: tabID)
        buffers.removeValue(forKey: tabID)
        liveTexts.removeValue(forKey: tabID)
        lastSyncedTexts.removeValue(forKey: tabID)
    }

    /// Evicts clean buffers not belonging to `keepTabIDs` (e.g., when switching projects)
    /// to keep memory usage bounded while preserving any dirty or conflicted buffers.
    func evictCleanBuffers(keepingTabIDs keepTabIDs: Set<UUID>) {
        let candidates = buffers.compactMap { id, buffer -> UUID? in
            guard !keepTabIDs.contains(id),
                  buffer.isLoaded,
                  !buffer.isDirty,
                  !buffer.hasConflict
            else { return nil }
            return id
        }
        for id in candidates {
            discardBuffer(for: id)
        }
    }

    func recordSelfWrite(path: String) {
        recentSelfWrites[path] = Date()
    }

    private func isRecentSelfWrite(path: String) -> Bool {
        guard let timestamp = recentSelfWrites[path] else { return false }
        return Date().timeIntervalSince(timestamp) < Self.selfWriteGuardInterval
    }

    private func pruneExpiredSelfWrites() {
        let now = Date()
        recentSelfWrites = recentSelfWrites.filter {
            now.timeIntervalSince($0.value) < Self.selfWriteGuardInterval
        }
    }
}
