import RTFDCore
import SwiftUI

struct ContentView: View {
    @Bindable var store: WorkspaceStore

    var body: some View {
        NavigationSplitView {
            ExplorerPaneView(store: store)
                .navigationSplitViewColumnWidth(min: 220, ideal: 270, max: 420)
        } detail: {
            DocumentDetailPaneView(store: store)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    store.presentAddProjectPanel()
                } label: {
                    Label("Add Project", systemImage: "plus")
                }
                .help("Add Project… (⇧⌘O)")
            }

            ToolbarItem(placement: .primaryAction) {
                Picker("View Mode", selection: $store.activeViewMode) {
                    Text("Formatted").tag(DocumentViewMode.formatted)
                    Text("Raw Text").tag(DocumentViewMode.rawText)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 160)
                .disabled(!store.canToggleSourceView)
                .help("Toggle Formatted / Raw Text View (⌘/)")
            }
        }
    }
}

private struct DocumentDetailPaneView: View {
    let store: WorkspaceStore

    var body: some View {
        if store.activeProject == nil {
            ContentUnavailableView {
                Label("Welcome to rtfd", systemImage: "doc.text.magnifyingglass")
            } description: {
                Text("Add a project in the explorer to view and edit Markdown documentation.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let activeTab = store.activeTab {
            VStack(spacing: 8) {
                Text(activeTab.title)
                    .font(.title2.weight(.semibold))
                Text(activeTab.relativePath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(activeTab.viewMode == .formatted ? "Formatted View (Phase 4)" : "Raw Text Editor (Phase 3)")
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView {
                Label("No Open Document", systemImage: "doc.text")
            } description: {
                Text("Select a Markdown file from the explorer to open it in a tab.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
