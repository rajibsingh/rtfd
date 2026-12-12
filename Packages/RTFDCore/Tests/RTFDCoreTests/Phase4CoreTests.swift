import Foundation
import Testing
@testable import RTFDCore

@Suite("MarkdownFrontmatterParser")
struct MarkdownFrontmatterParserTests {
    @Test("Extracts YAML frontmatter key-values, inline arrays, and list items")
    func parsesFrontmatterAndBody() {
        let source = """
        ---
        title: "Architecture Spec"
        status: draft
        tags: [swift, macos, markdown]
        authors:
          - Alice
          - Bob
        ---
        # Heading

        Body text.
        """

        let parsed = MarkdownFrontmatterParser.parse(source)
        #expect(parsed.frontmatter == [
            FrontmatterEntry(key: "title", value: "Architecture Spec"),
            FrontmatterEntry(key: "status", value: "draft"),
            FrontmatterEntry(key: "tags", value: "swift, macos, markdown"),
            FrontmatterEntry(key: "authors", value: "Alice, Bob")
        ])
        #expect(parsed.body == "# Heading\n\nBody text.")
    }

    @Test("Leaves Markdown without leading frontmatter untouched")
    func ignoresHorizontalRuleInBody() {
        let source = """
        # Title

        ---

        Paragraph
        """

        let parsed = MarkdownFrontmatterParser.parse(source)
        #expect(parsed.frontmatter.isEmpty)
        #expect(parsed.body == source)
    }
}

@Suite("MarkdownPathResolver")
struct MarkdownPathResolverTests {
    @Test("Resolves sibling, parent, and root-relative links with fragments")
    func resolvesRelativePaths() {
        let sibling = MarkdownPathResolver.resolveRelativeReference(
            "./ARCHITECTURE.md#storage",
            fromDocumentRelativePath: "doc/PROJECT_VISION.md"
        )
        #expect(sibling == .init(relativePath: "doc/ARCHITECTURE.md", fragment: "storage"))

        let parent = MarkdownPathResolver.resolveRelativeReference(
            "../README.md",
            fromDocumentRelativePath: "doc/PROJECT_VISION.md"
        )
        #expect(parent == .init(relativePath: "README.md", fragment: nil))

        let rootRel = MarkdownPathResolver.resolveRelativeReference(
            "/doc/guides/setup.md",
            fromDocumentRelativePath: "README.md"
        )
        #expect(rootRel == .init(relativePath: "doc/guides/setup.md", fragment: nil))

        let anchorOnly = MarkdownPathResolver.resolveRelativeReference(
            "#overview",
            fromDocumentRelativePath: "doc/PROJECT_VISION.md"
        )
        #expect(anchorOnly == .init(relativePath: "doc/PROJECT_VISION.md", fragment: "overview"))
    }

    @Test("Blocks path traversal escaping the project root and ignores external URLs")
    func blocksTraversalAndExternalURLs() {
        #expect(
            MarkdownPathResolver.resolveRelativeReference(
                "../../etc/passwd",
                fromDocumentRelativePath: "doc/PROJECT_VISION.md"
            ) == nil
        )
        #expect(
            MarkdownPathResolver.resolveRelativeReference(
                "https://example.com/image.png",
                fromDocumentRelativePath: "README.md"
            ) == nil
        )
        #expect(
            MarkdownPathResolver.safeFileURL(
                relativePath: "../secret.txt",
                within: URL(fileURLWithPath: "/tmp/project", isDirectory: true)
            ) == nil
        )
    }
}
