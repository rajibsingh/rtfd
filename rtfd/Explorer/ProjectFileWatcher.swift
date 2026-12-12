import CoreServices
import Foundation
import RTFDCore

/// Coalesced filesystem change batch emitted by `ProjectFileWatcher`.
struct ProjectFileEventBatch: Sendable {
    let changedPaths: Set<String>
    let hasStructuralChange: Bool
}

/// Top-level nonisolated callback state for `FSEventStream` (kept outside `@MainActor`
/// so Swift 6 never synthesizes a main-queue assertion on the background FSEvents queue).
private final class FSEventCallbackBox: @unchecked Sendable {
    let rootPath: String
    let excludedDirs: Set<String>
    let onEvents: @MainActor @Sendable (ProjectFileEventBatch) -> Void

    init(
        rootPath: String,
        excludedDirs: Set<String>,
        onEvents: @escaping @MainActor @Sendable (ProjectFileEventBatch) -> Void
    ) {
        self.rootPath = rootPath
        self.excludedDirs = excludedDirs
        self.onEvents = onEvents
    }

    func shouldIgnorePath(_ rawPath: String) -> Bool {
        let standardized = (rawPath as NSString).standardizingPath
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard standardized.hasPrefix(prefix) else { return false }
        let relative = String(standardized.dropFirst(prefix.count))
        for component in relative.split(separator: "/") {
            let name = String(component)
            if name.hasPrefix(".") || excludedDirs.contains(name) {
                return true
            }
        }
        return false
    }

    func dispatch(_ batch: ProjectFileEventBatch) {
        let handler = onEvents
        Task { @MainActor in
            handler(batch)
        }
    }
}

private func rtfdFSEventRetain(_ info: UnsafeRawPointer?) -> UnsafeRawPointer? {
    guard let info else { return nil }
    _ = Unmanaged<FSEventCallbackBox>.fromOpaque(info).retain()
    return info
}

private func rtfdFSEventRelease(_ info: UnsafeRawPointer?) {
    guard let info else { return }
    Unmanaged<FSEventCallbackBox>.fromOpaque(info).release()
}

/// Top-level C callback for `FSEventStreamCreate` executing on the background utility queue.
private func rtfdFSEventStreamCallback(
    streamRef: ConstFSEventStreamRef,
    clientCallBackInfo: UnsafeMutableRawPointer?,
    numEvents: Int,
    eventPaths: UnsafeMutableRawPointer,
    eventFlags: UnsafePointer<FSEventStreamEventFlags>,
    eventIds: UnsafePointer<FSEventStreamEventId>
) {
    guard let clientCallBackInfo, numEvents > 0 else { return }
    let box = Unmanaged<FSEventCallbackBox>.fromOpaque(clientCallBackInfo).takeUnretainedValue()
    guard let cfPaths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] else { return }

    var relevantPaths: Set<String> = []
    var hasStructural = false
    let structuralMask = FSEventStreamEventFlags(
        kFSEventStreamEventFlagItemCreated |
        kFSEventStreamEventFlagItemRemoved |
        kFSEventStreamEventFlagItemRenamed |
        kFSEventStreamEventFlagMustScanSubDirs |
        kFSEventStreamEventFlagRootChanged
    )

    for i in 0..<min(numEvents, cfPaths.count) {
        let path = cfPaths[i]
        if box.shouldIgnorePath(path) { continue }
        relevantPaths.insert((path as NSString).standardizingPath)
        if (eventFlags[i] & structuralMask) != 0 {
            hasStructural = true
        }
    }

    guard !relevantPaths.isEmpty || hasStructural else { return }
    box.dispatch(ProjectFileEventBatch(changedPaths: relevantPaths, hasStructuralChange: hasStructural))
}

/// Lightweight macOS `FSEvents` watcher for the currently active project root.
/// Uses coalesced kernel event delivery on a utility queue with zero polling and filters noisy
/// hidden/dependency subtrees off the main actor.
@MainActor
final class ProjectFileWatcher {
    private let queue = DispatchQueue(label: "com.rtfd.fsevents", qos: .utility)
    private var streamRef: FSEventStreamRef?
    private(set) var watchedRootURL: URL?

    func watch(
        rootURL: URL,
        onEvents: @escaping @MainActor @Sendable (ProjectFileEventBatch) -> Void
    ) {
        let standardized = rootURL.standardizedFileURL
        if watchedRootURL == standardized, streamRef != nil {
            return
        }

        stop()

        let box = FSEventCallbackBox(
            rootPath: standardized.path,
            excludedDirs: FilteredTreeBuilder.defaultExcludedDirectoryNames,
            onEvents: onEvents
        )

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(box).toOpaque(),
            retain: rtfdFSEventRetain,
            release: rtfdFSEventRelease,
            copyDescription: nil
        )

        let pathsToWatch = [standardized.path] as CFArray
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes |
            kFSEventStreamCreateFlagFileEvents |
            kFSEventStreamCreateFlagNoDefer
        )

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            rtfdFSEventStreamCallback,
            &context,
            pathsToWatch,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.25,
            flags
        ) else {
            return
        }

        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)

        self.streamRef = stream
        self.watchedRootURL = standardized
    }

    func stop() {
        if let stream = streamRef {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            streamRef = nil
        }
        watchedRootURL = nil
    }
}
