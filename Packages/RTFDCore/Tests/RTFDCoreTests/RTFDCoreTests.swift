import Foundation
import Testing
@testable import RTFDCore

@Suite("DocumentFormatRegistry")
struct DocumentFormatTests {
    @Test("v1 default registry supports Markdown extensions case-insensitively")
    func v1DefaultMarkdownExtensions() {
        let registry = DocumentFormatRegistry.v1Default

        #expect(registry.isSupported(URL(fileURLWithPath: "/tmp/README.md")))
        #expect(registry.isSupported(URL(fileURLWithPath: "/tmp/GUIDE.MD")))
        #expect(registry.isSupported(URL(fileURLWithPath: "/tmp/notes.markdown")))
        #expect(registry.isSupported(extension: ".Md"))

        let format = registry.format(for: URL(fileURLWithPath: "/tmp/doc.md"))
        #expect(format?.id == "markdown")
        #expect(format?.defaultViewMode == .formatted)
        #expect(format?.supportsRawTextEditing == true)
    }

    @Test("v1 default registry rejects unsupported extensions")
    func v1DefaultRejectsUnsupportedExtensions() {
        let registry = DocumentFormatRegistry.v1Default

        #expect(!registry.isSupported(URL(fileURLWithPath: "/tmp/manual.pdf")))
        #expect(!registry.isSupported(URL(fileURLWithPath: "/tmp/notes.txt")))
        #expect(!registry.isSupported(URL(fileURLWithPath: "/tmp/Makefile")))
        #expect(registry.format(forExtension: "") == nil)
    }

    @Test("Registry supports adding future formats cleanly")
    func futureFormatExtensibility() {
        struct MockPDFFormat: DocumentFormat {
            let id = "pdf"
            let displayName = "PDF"
            let fileExtensions: Set<String> = ["pdf"]
            let supportsRawTextEditing = false
            let defaultViewMode: DocumentViewMode = .formatted
        }

        let extended = DocumentFormatRegistry.v1Default.registering(MockPDFFormat())

        #expect(extended.isSupported(URL(fileURLWithPath: "/tmp/README.md")))
        #expect(extended.isSupported(URL(fileURLWithPath: "/tmp/spec.pdf")))
        #expect(extended.format(forExtension: "pdf")?.supportsRawTextEditing == false)
    }
}

@Suite("TabSession")
struct TabSessionTests {
    @Test("Opening a new file creates and activates a tab in formatted mode by default")
    func openNewTab() {
        var session = TabSession()
        let tab = session.openOrFocus(relativePath: "doc/ARCHITECTURE.md")

        #expect(session.openTabs.count == 1)
        #expect(session.activeTabID == tab.id)
        #expect(tab.viewMode == .formatted)
        #expect(tab.title == "ARCHITECTURE.md")
    }

    @Test("Opening an already-open file refocuses the existing tab without duplicating")
    func refocusExistingTab() {
        var session = TabSession()
        let first = session.openOrFocus(relativePath: "README.md")
        let second = session.openOrFocus(relativePath: "doc/PROJECT_VISION.md")
        #expect(session.activeTabID == second.id)

        let refocused = session.openOrFocus(relativePath: "README.md")
        #expect(session.openTabs.count == 2)
        #expect(refocused.id == first.id)
        #expect(session.activeTabID == first.id)
    }

    @Test("Closing the active tab selects an adjacent tab or clears selection when empty")
    func closeTabs() {
        var session = TabSession()
        let first = session.openOrFocus(relativePath: "a.md")
        let second = session.openOrFocus(relativePath: "b.md")
        let third = session.openOrFocus(relativePath: "c.md")

        session.closeTab(id: third.id)
        #expect(session.activeTabID == second.id)

        session.closeTab(id: second.id)
        #expect(session.activeTabID == first.id)

        session.closeTab(id: first.id)
        #expect(session.openTabs.isEmpty)
        #expect(session.activeTabID == nil)
    }

    @Test("Toggling active tab view mode switches between formatted and rawText")
    func toggleViewMode() {
        var session = TabSession()
        session.openOrFocus(relativePath: "README.md")

        #expect(session.toggleActiveTabViewMode() == .rawText)
        #expect(session.activeTab?.viewMode == .rawText)
        #expect(session.toggleActiveTabViewMode() == .formatted)
        #expect(session.activeTab?.viewMode == .formatted)
    }
}
