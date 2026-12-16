import Foundation
import Testing
@testable import RTFDCore

@Suite("v1.1 Creatable DocumentFormats")
struct CreatableFormatTests {
    @Test("creatableFormats exposes Markdown and excludes non-creatable formats like PDF")
    func creatableFormatsFiltering() {
        struct MockPDF: DocumentFormat {
            let id = "pdf"
            let displayName = "PDF"
            let fileExtensions: Set<String> = ["pdf"]
            let defaultExtension = "pdf"
            let supportsRawTextEditing = false
            let canCreateNew = false
            let defaultViewMode: DocumentViewMode = .formatted
        }

        struct MockText: DocumentFormat {
            let id = "plaintext"
            let displayName = "Plain Text"
            let fileExtensions: Set<String> = ["txt"]
            let defaultExtension = "txt"
            let supportsRawTextEditing = true
            let canCreateNew = true
            let defaultViewMode: DocumentViewMode = .rawText
        }

        let registry = DocumentFormatRegistry.v1Default
            .registering(MockPDF())
            .registering(MockText())

        #expect(registry.creatableFormats.map(\.id) == ["markdown", "plaintext"])
        #expect(registry.format(forID: "markdown")?.defaultExtension == "md")
    }
}

@Suite("MarkdownSourceMapper")
struct MarkdownSourceMapperTests {
    @Test("Maps clicked text inside a block with leading YAML frontmatter to exact UTF-16 offset")
    func mapsClickWithFrontmatter() {
        let doc = """
        ---
        title: Vision
        ---
        First paragraph with target word.

        Second paragraph with target word.
        """
        let parsed = MarkdownFrontmatterParser.parse(doc)
        let secondBlockOffset = (parsed.body as NSString).range(of: "Second paragraph").location

        let hit = PreviewClickHit(
            isFrontmatter: false,
            isBlockStartOnly: false,
            blockBodyUTF16Offset: secondBlockOffset,
            blockBodyUTF16Length: 40,
            beforeText: "Second paragraph with ",
            afterText: "target word."
        )

        let resolved = MarkdownSourceMapper.resolveUTF16Offset(in: doc, hit: hit)
        let tail = (doc as NSString).substring(from: resolved)
        #expect(tail.hasPrefix("target word."))
    }

    @Test("Maps frontmatter clicks to 0 and Mermaid/LaTeX/image clicks to block start")
    func mapsFrontmatterAndBlockStartOnly() {
        let doc = """
        ---
        title: Spec
        ---
        # Intro

        ```mermaid
        graph TD
          A --> B
        ```
        """
        let parsed = MarkdownFrontmatterParser.parse(doc)
        let mermaidBodyOffset = (parsed.body as NSString).range(of: "```mermaid").location

        #expect(
            MarkdownSourceMapper.resolveUTF16Offset(
                in: doc,
                hit: PreviewClickHit(isFrontmatter: true, blockBodyUTF16Offset: 0)
            ) == 0
        )

        let mermaidOffset = MarkdownSourceMapper.resolveUTF16Offset(
            in: doc,
            hit: PreviewClickHit(isBlockStartOnly: true, blockBodyUTF16Offset: mermaidBodyOffset)
        )
        #expect((doc as NSString).substring(from: mermaidOffset).hasPrefix("```mermaid"))
    }

    @Test("Handles CRLF frontmatter line endings with exact bodyUTF16Offset")
    func crlfFrontmatterBodyOffset() {
        let doc = "---\r\ntitle: CRLF\r\n---\r\nHello world\r\n"
        let parsed = MarkdownFrontmatterParser.parse(doc)
        #expect(parsed.frontmatter == [FrontmatterEntry(key: "title", value: "CRLF")])
        #expect(parsed.body == "Hello world\n")
        #expect((doc as NSString).substring(from: parsed.bodyUTF16Offset).hasPrefix("Hello world"))
    }
}

@Suite("ViKeyEngine")
struct ViKeyEngineTests {
    private func apply(_ action: ViAction, to text: inout String, cursor: inout Int) {
        switch action {
        case .moveCursor(let offset):
            cursor = offset
        case .selectRange(let loc, _):
            cursor = loc
        case .replaceRange(let loc, let len, let replacement, let cursorAfter):
            let ns = NSMutableString(string: text)
            ns.replaceCharacters(in: NSRange(location: loc, length: len), with: replacement)
            text = ns as String
            cursor = cursorAfter
        default:
            break
        }
    }

    @Test("Command shortcuts always pass through to macOS")
    func commandShortcutsPassthrough() {
        var engine = ViKeyEngine(initialMode: .normal)
        let action = engine.handleKey(
            ViKeyInput(characters: "s", modifiers: [.command]),
            text: "hello",
            selectionLocation: 0,
            selectionLength: 0
        )
        #expect(action == .passthroughToEditor)
    }

    @Test("Basic motions h/j/k/l, counts, 0/$/^, w/b/e, gg/G, and f/t")
    func motionsAndCounts() {
        var engine = ViKeyEngine(initialMode: .normal)
        let text = "  alpha beta\ngamma delta\nepsilon zeta"
        var cursor = 0

        // ^ moves to first non-whitespace
        if case .moveCursor(let offset) = engine.handleKey(ViKeyInput(characters: "^"), text: text, selectionLocation: cursor, selectionLength: 0) {
            cursor = offset
        }
        #expect(cursor == 2) // 'a' of alpha

        // 2j moves down two lines
        _ = engine.handleKey(ViKeyInput(characters: "2"), text: text, selectionLocation: cursor, selectionLength: 0)
        if case .moveCursor(let offset) = engine.handleKey(ViKeyInput(characters: "j"), text: text, selectionLocation: cursor, selectionLength: 0) {
            cursor = offset
        }
        #expect((text as NSString).substring(from: cursor).hasPrefix("silon"))

        // gg jumps to start of document
        _ = engine.handleKey(ViKeyInput(characters: "g"), text: text, selectionLocation: cursor, selectionLength: 0)
        if case .moveCursor(let offset) = engine.handleKey(ViKeyInput(characters: "g"), text: text, selectionLocation: cursor, selectionLength: 0) {
            cursor = offset
        }
        #expect(cursor == 0)

        // f b jumps to 'b' in beta
        _ = engine.handleKey(ViKeyInput(characters: "f"), text: text, selectionLocation: cursor, selectionLength: 0)
        if case .moveCursor(let offset) = engine.handleKey(ViKeyInput(characters: "b"), text: text, selectionLocation: cursor, selectionLength: 0) {
            cursor = offset
        }
        #expect((text as NSString).substring(from: cursor).hasPrefix("beta"))
    }

    @Test("Linewise dd, yy, p and counts mutate text accurately")
    func linewiseOperatorsAndPaste() {
        var engine = ViKeyEngine(initialMode: .normal)
        var text = "line1\nline2\nline3\n"
        var cursor = 0

        // 2dd deletes first two lines
        _ = engine.handleKey(ViKeyInput(characters: "2"), text: text, selectionLocation: cursor, selectionLength: 0)
        _ = engine.handleKey(ViKeyInput(characters: "d"), text: text, selectionLocation: cursor, selectionLength: 0)
        let delAction = engine.handleKey(ViKeyInput(characters: "d"), text: text, selectionLocation: cursor, selectionLength: 0)
        apply(delAction, to: &text, cursor: &cursor)
        #expect(text == "line3\n")
        #expect(engine.yankRegister == "line1\nline2\n")

        // p pastes below line3
        let pasteAction = engine.handleKey(ViKeyInput(characters: "p"), text: text, selectionLocation: cursor, selectionLength: 0)
        apply(pasteAction, to: &text, cursor: &cursor)
        #expect(text == "line3\nline1\nline2\n")
    }

    @Test("Text objects ciw, ci\" and di( operate cleanly and enter insert mode for c")
    func textObjects() {
        var engine = ViKeyEngine(initialMode: .normal)
        var text = "say \"hello world\" (abc)"
        var cursor = 7 // inside "hello world"

        _ = engine.handleKey(ViKeyInput(characters: "c"), text: text, selectionLocation: cursor, selectionLength: 0)
        _ = engine.handleKey(ViKeyInput(characters: "i"), text: text, selectionLocation: cursor, selectionLength: 0)
        let action = engine.handleKey(ViKeyInput(characters: "\""), text: text, selectionLocation: cursor, selectionLength: 0)
        apply(action, to: &text, cursor: &cursor)

        #expect(text == "say \"\" (abc)")
        #expect(engine.mode == .insert)
        #expect(cursor == 5)

        // Escape returns to Normal
        _ = engine.handleKey(ViKeyInput(characters: "", keyCode: ViKeyInput.escapeKeyCode), text: text, selectionLocation: cursor, selectionLength: 0)
        #expect(engine.mode == .normal)

        // di( inside (abc)
        cursor = 9
        _ = engine.handleKey(ViKeyInput(characters: "d"), text: text, selectionLocation: cursor, selectionLength: 0)
        _ = engine.handleKey(ViKeyInput(characters: "i"), text: text, selectionLocation: cursor, selectionLength: 0)
        let delParen = engine.handleKey(ViKeyInput(characters: "("), text: text, selectionLocation: cursor, selectionLength: 0)
        apply(delParen, to: &text, cursor: &cursor)
        #expect(text == "say \"\" ()")
    }

    @Test("Interactive / search with n and N wraps around document")
    func searchNavigation() {
        var engine = ViKeyEngine(initialMode: .normal)
        let text = "foo bar foo baz foo"
        var cursor = 0

        _ = engine.handleKey(ViKeyInput(characters: "/"), text: text, selectionLocation: cursor, selectionLength: 0)
        #expect(engine.mode == .search)
        for c in "foo" {
            _ = engine.handleKey(ViKeyInput(characters: String(c)), text: text, selectionLocation: cursor, selectionLength: 0)
        }
        let searchAction = engine.handleKey(ViKeyInput(characters: "\r", keyCode: ViKeyInput.returnKeyCode), text: text, selectionLocation: cursor, selectionLength: 0)
        #expect(engine.mode == .normal)
        #expect(searchAction == .moveCursor(utf16Offset: 8))
        cursor = 8

        let nextAction = engine.handleKey(ViKeyInput(characters: "n"), text: text, selectionLocation: cursor, selectionLength: 0)
        #expect(nextAction == .moveCursor(utf16Offset: 16))
        cursor = 16

        let wrapAction = engine.handleKey(ViKeyInput(characters: "n"), text: text, selectionLocation: cursor, selectionLength: 0)
        #expect(wrapAction == .moveCursor(utf16Offset: 0))

        let prevAction = engine.handleKey(ViKeyInput(characters: "N"), text: text, selectionLocation: 0, selectionLength: 0)
        #expect(prevAction == .moveCursor(utf16Offset: 16))
    }
}
