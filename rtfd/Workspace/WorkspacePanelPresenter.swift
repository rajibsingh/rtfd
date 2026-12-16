import AppKit

/// Thin AppKit file-panel presenter keeping `NSOpenPanel`/`NSSavePanel` configuration out of `WorkspaceStore`.
@MainActor
enum WorkspacePanelPresenter {
    static func chooseProjectFolder(title: String, prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = prompt
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func chooseSaveDestination(suggestedName: String, directoryURL: URL?) -> URL? {
        let panel = NSSavePanel()
        panel.title = "Save As"
        panel.prompt = "Save"
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        panel.directoryURL = directoryURL
        return panel.runModal() == .OK ? panel.url : nil
    }
}
