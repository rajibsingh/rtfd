import Foundation
import Testing
@testable import RTFDCore

@Suite("WorkspacePersistence")
struct WorkspacePersistenceTests {
    @Test("Loading from a nonexistent file returns an empty snapshot")
    func loadMissingReturnsEmpty() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rtfd-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = WorkspacePersistence(fileURL: tempDir.appendingPathComponent("workspace.json"))
        let snapshot = try store.load()
        #expect(snapshot.projects.isEmpty)
        #expect(snapshot.activeProjectID == nil)
        #expect(snapshot.sessions.isEmpty)
    }

    @Test("Saving and loading preserves projects, active project, and per-project tab sessions")
    func roundTripSnapshot() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rtfd-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let projectA = ProjectRecord(displayName: "alpha", bookmarkData: Data([1, 2, 3]), lastKnownPath: "/tmp/alpha")
        let projectB = ProjectRecord(displayName: "beta", bookmarkData: Data([4, 5, 6]), lastKnownPath: "/tmp/beta")

        var sessionA = TabSession()
        sessionA.openOrFocus(relativePath: "README.md")
        sessionA.openOrFocus(relativePath: "doc/ARCH.md", defaultViewMode: .rawText)

        let original = WorkspaceSnapshot(
            projects: [projectA, projectB],
            activeProjectID: projectA.id,
            sessions: [projectA.id: sessionA, projectB.id: TabSession()]
        )

        let store = WorkspacePersistence(fileURL: tempDir.appendingPathComponent("nested/workspace.json"))
        try store.save(original)
        let loaded = try store.load()

        #expect(loaded == original)
    }

    @Test("Persists expanded folders sorted and deduplicated, omitting empty entries and removed projects")
    func expandedFoldersRoundTripAndClutterPrevention() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rtfd-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let projectA = ProjectRecord(displayName: "alpha", lastKnownPath: "/tmp/alpha")
        let projectB = ProjectRecord(displayName: "beta", lastKnownPath: "/tmp/beta")
        let removedProjectID = UUID()

        let snapshot = WorkspaceSnapshot(
            projects: [projectA, projectB],
            activeProjectID: projectA.id,
            sessions: [projectA.id: TabSession(), projectB.id: TabSession()],
            expandedFolders: [
                projectA.id: ["doc/guides", "doc", "doc/guides", ""],
                projectB.id: [],
                removedProjectID: ["stale/folder"]
            ]
        )

        let fileURL = tempDir.appendingPathComponent("workspace.json")
        let store = WorkspacePersistence(fileURL: fileURL)
        try store.save(snapshot)

        let loaded = try store.load()
        #expect(loaded.expandedFolders == [projectA.id: ["doc", "doc/guides"]])

        // When no project has expanded folders, omit the key completely to keep workspace.json clean
        let cleanSnapshot = WorkspaceSnapshot(
            projects: [projectA],
            activeProjectID: projectA.id,
            sessions: [projectA.id: TabSession()]
        )
        try store.save(cleanSnapshot)
        let rawJSON = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(!rawJSON.contains("expandedFolders"))
    }

    @Test("Decodes legacy workspace.json without expandedFolders cleanly")
    func legacySnapshotDecodesWithoutExpandedFolders() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rtfd-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let fileURL = tempDir.appendingPathComponent("workspace.json")
        let legacyJSON = """
        {
          "projects": [],
          "sessions": [],
          "version": 1
        }
        """
        try legacyJSON.write(to: fileURL, atomically: true, encoding: .utf8)

        let loaded = try WorkspacePersistence(fileURL: fileURL).load()
        #expect(loaded.version == 1)
        #expect(loaded.expandedFolders.isEmpty)
    }
}

@Suite("GitIgnoreMatcher")
struct GitIgnoreMatcherTests {
    @Test("Evaluates comments, globs, directory-only, anchored, and negation rules")
    func coreRules() {
        let rules = """
        # Comment line
        *.generated.md
        scratch/
        /root-only.md
        docs/**/draft-*.md
        !docs/keep/draft-final.md
        """
        let matcher = GitIgnoreMatcher().appending(contents: rules, baseRelativeDir: "")

        #expect(matcher.isIgnored(relativePath: "api.generated.md", isDirectory: false))
        #expect(matcher.isIgnored(relativePath: "sub/api.generated.md", isDirectory: false))
        #expect(matcher.isIgnored(relativePath: "scratch", isDirectory: true))
        #expect(!matcher.isIgnored(relativePath: "scratch", isDirectory: false))
        #expect(matcher.isIgnored(relativePath: "root-only.md", isDirectory: false))
        #expect(!matcher.isIgnored(relativePath: "nested/root-only.md", isDirectory: false))
        #expect(matcher.isIgnored(relativePath: "docs/a/b/draft-1.md", isDirectory: false))
        #expect(!matcher.isIgnored(relativePath: "docs/keep/draft-final.md", isDirectory: false))
    }

    @Test("Nested .gitignore rules apply only inside their directory subtree")
    func nestedGitIgnoreScoping() {
        let matcher = GitIgnoreMatcher()
            .appending(contents: "secret.md\n", baseRelativeDir: "docs/private")

        #expect(matcher.isIgnored(relativePath: "docs/private/secret.md", isDirectory: false))
        #expect(!matcher.isIgnored(relativePath: "docs/secret.md", isDirectory: false))
        #expect(!matcher.isIgnored(relativePath: "secret.md", isDirectory: false))
    }
}

@Suite("FilteredTreeBuilder")
struct FilteredTreeBuilderTests {
    @Test("Builds filtered tree skipping hidden, default excluded, gitignored, and empty dirs while retaining pinned empty dirs")
    func filteredTreeScanning() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("rtfd-tree-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fm = FileManager.default
        func write(_ relPath: String, content: String = "# doc\n") throws {
            let url = root.appendingPathComponent(relPath)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
        }
        func mkdir(_ relPath: String) throws {
            try fm.createDirectory(at: root.appendingPathComponent(relPath), withIntermediateDirectories: true)
        }

        try write(".gitignore", content: "ignored_docs/\n*.draft.md\n")
        try write("README.md")
        try write("Sources/main.swift", content: "print(1)")
        try write("doc/guides/deep/SETUP.md")
        try write("doc/notes.draft.md")
        try write("ignored_docs/README.md")
        try write("node_modules/pkg/README.md")
        try write(".git/info/README.md")
        try mkdir("empty_dir")
        try mkdir("doc/new_empty")

        let builder = FilteredTreeBuilder(formatRegistry: .v1Default)
        let tree = try builder.buildTree(rootURL: root, pinnedEmptyFolders: ["doc/new_empty"])

        // Root should have `doc` directory first, then `README.md`
        #expect(tree.map(\.relativePath) == ["doc", "README.md"])

        let docNode = try #require(tree.first)
        #expect(docNode.isDirectory)
        // Inside `doc`: `guides` (contains SETUP.md) and pinned `new_empty`; `notes.draft.md` excluded
        #expect(docNode.children.map(\.relativePath) == ["doc/guides", "doc/new_empty"])

        let guidesNode = try #require(docNode.children.first)
        #expect(guidesNode.children.map(\.relativePath) == ["doc/guides/deep"])
        #expect(guidesNode.children.first?.children.map(\.relativePath) == ["doc/guides/deep/SETUP.md"])
    }

    @Test("Pruning expanded folder paths keeps nested expanded descendants of collapsed parents and removes stale paths")
    func pruneExpandedFoldersMatchesLiveTree() {
        let tree: [ExplorerNode] = [
            ExplorerNode(name: "doc", relativePath: "doc", isDirectory: true, children: [
                ExplorerNode(name: "guides", relativePath: "doc/guides", isDirectory: true, children: [
                    ExplorerNode(name: "SETUP.md", relativePath: "doc/guides/SETUP.md", isDirectory: false)
                ])
            ]),
            ExplorerNode(name: "README.md", relativePath: "README.md", isDirectory: false)
        ]

        // Note: "doc" is collapsed, while "doc/guides" was previously expanded (Finder behavior)
        let saved: Set<String> = ["doc/guides", "doc/deleted", "README.md"]
        let pruned = ExplorerNode.prunedExpandedPaths(saved, in: tree)

        #expect(pruned == ["doc/guides"])
    }
}

@Suite("TabSession Path Synchronization")
struct TabSessionSyncTests {
    @Test("Renaming a file or folder updates matching open tab paths")
    func renameUpdatesTabs() {
        var session = TabSession()
        session.openOrFocus(relativePath: "README.md")
        session.openOrFocus(relativePath: "doc/old/guide.md")
        session.openOrFocus(relativePath: "doc/old/sub/api.md")

        session.updatePathsAfterRename(oldRelativePath: "README.md", newRelativePath: "INDEX.md", isDirectory: false)
        session.updatePathsAfterRename(oldRelativePath: "doc/old", newRelativePath: "doc/new", isDirectory: true)

        #expect(session.openTabs.map(\.relativePath) == [
            "INDEX.md",
            "doc/new/guide.md",
            "doc/new/sub/api.md"
        ])
    }

    @Test("Deleting a folder closes all tabs under that folder and keeps unrelated tabs")
    func deleteClosesMatchingTabs() {
        var session = TabSession()
        let keep = session.openOrFocus(relativePath: "README.md")
        session.openOrFocus(relativePath: "doc/a.md")
        session.openOrFocus(relativePath: "doc/sub/b.md")

        session.closeTabs(matching: "doc", isDirectory: true)

        #expect(session.openTabs.map(\.id) == [keep.id])
        #expect(session.activeTabID == keep.id)
    }

    @Test("Previous and next tab navigation wraps cleanly around open tabs")
    func cycleTabs() {
        var session = TabSession()
        let a = session.openOrFocus(relativePath: "a.md")
        let b = session.openOrFocus(relativePath: "b.md")
        let c = session.openOrFocus(relativePath: "c.md")

        #expect(session.activeTabID == c.id)
        session.selectNextTab()
        #expect(session.activeTabID == a.id)
        session.selectPreviousTab()
        #expect(session.activeTabID == c.id)
        session.selectPreviousTab()
        #expect(session.activeTabID == b.id)
    }

    @Test("Disambiguating subtitle is provided only when multiple tabs share a filename")
    func disambiguateDuplicateFilenames() {
        var session = TabSession()
        let rootReadme = session.openOrFocus(relativePath: "README.md")
        let subReadme = session.openOrFocus(relativePath: "Packages/Core/README.md")
        let unique = session.openOrFocus(relativePath: "doc/VISION.md")

        #expect(session.disambiguatingSubtitle(for: rootReadme) == "/")
        #expect(session.disambiguatingSubtitle(for: subReadme) == "Packages/Core")
        #expect(session.disambiguatingSubtitle(for: unique) == nil)
    }
}
