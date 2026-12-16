import Foundation
import Testing
@testable import RTFDCore

@Suite("Performance & Large Repo Pruning")
struct Phase6PerformanceTests {
    @Test("FilteredTreeBuilder prunes large dependency trees quickly without descending into ignored subtrees")
    func largeIgnoredDependencyTreePerformance() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("rtfd-perf-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fm = FileManager.default
        // Create 50 valid doc files across 5 folders
        for folder in 0..<5 {
            let dir = root.appendingPathComponent("docs/section-\(folder)", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for idx in 0..<10 {
                let file = dir.appendingPathComponent("doc-\(idx).md")
                try "# Doc \(folder)-\(idx)\n".write(to: file, atomically: true, encoding: .utf8)
            }
        }

        // Create 300 Markdown files inside node_modules that must be skipped without scanning
        let nodeModules = root.appendingPathComponent("node_modules", isDirectory: true)
        for pkg in 0..<30 {
            let pkgDir = nodeModules.appendingPathComponent("pkg-\(pkg)", isDirectory: true)
            try fm.createDirectory(at: pkgDir, withIntermediateDirectories: true)
            for idx in 0..<10 {
                let file = pkgDir.appendingPathComponent("README-\(idx).md")
                try "# Ignored".write(to: file, atomically: true, encoding: .utf8)
            }
        }

        let start = ContinuousClock.now
        let builder = FilteredTreeBuilder(formatRegistry: .v1Default)
        let tree = try builder.buildTree(rootURL: root)
        let elapsed = ContinuousClock.now - start

        #expect(tree.map(\.relativePath) == ["docs"])
        let totalDocs = tree.first?.children.reduce(0) { $0 + $1.children.count } ?? 0
        #expect(totalDocs == 50)
        // Scanning 50 docs while pruning node_modules should complete well under 1 second
        #expect(elapsed < .seconds(1))
    }

    @Test("RelativePathUtilities validates names, builds ancestor paths, and rebases prefixes cleanly")
    func relativePathUtilities() {
        #expect(RelativePathUtilities.isValidEntryName("ARCHITECTURE.md"))
        #expect(!RelativePathUtilities.isValidEntryName(""))
        #expect(!RelativePathUtilities.isValidEntryName(".."))
        #expect(!RelativePathUtilities.isValidEntryName("a/b.md"))
        #expect(!RelativePathUtilities.isValidEntryName("a:b.md"))

        #expect(RelativePathUtilities.ancestorPaths(of: "README.md") == [])
        #expect(RelativePathUtilities.ancestorPaths(of: "doc/guides/deep/setup.md") == [
            "doc",
            "doc/guides",
            "doc/guides/deep"
        ])

        #expect(
            RelativePathUtilities.rebase("doc/old/guide.md", oldPrefix: "doc/old", newPrefix: "doc/new", isDirectory: true)
            == "doc/new/guide.md"
        )
        #expect(
            RelativePathUtilities.rebase("doc/old-other/guide.md", oldPrefix: "doc/old", newPrefix: "doc/new", isDirectory: true)
            == "doc/old-other/guide.md"
        )
        #expect(RelativePathUtilities.basename(of: "doc/guides/setup.md") == "setup.md")
        #expect(RelativePathUtilities.basename(of: "README.md") == "README.md")
        #expect(RelativePathUtilities.parentDirectory(of: "doc/guides/setup.md") == "doc/guides")
        #expect(RelativePathUtilities.parentDirectory(of: "README.md") == "")
    }
}
