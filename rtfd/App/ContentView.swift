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
        .navigationTitle(store.windowTitle)
        .navigationSubtitle(store.windowSubtitle)
        .background(
            WindowDocumentStateBridge(
                isDocumentEdited: store.isWindowDocumentEdited,
                representedURL: store.activeDocumentProxyURL
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        )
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
        .alert(
            "Resolve File Conflict Before Saving",
            isPresented: Binding(
                get: { store.pendingConflictSaveAlertTabID != nil },
                set: { if !$0 { store.pendingConflictSaveAlertTabID = nil } }
            ),
            presenting: store.pendingConflictSaveAlertTabID
        ) { tabID in
            let isDeleted = store.syncController.buffers[tabID]?.conflict == .deletedOnDisk
            Button(isDeleted ? "Discard & Close" : "Reload from Disk", role: isDeleted ? .destructive : nil) {
                store.pendingConflictSaveAlertTabID = nil
                store.resolveConflictByReloading(tabID: tabID)
            }
            Button(isDeleted ? "Save Local Copy" : "Keep Local Changes") {
                store.pendingConflictSaveAlertTabID = nil
                store.resolveConflictByKeepingLocal(tabID: tabID)
            }
            Button("Cancel", role: .cancel) {
                store.pendingConflictSaveAlertTabID = nil
            }
        } message: { tabID in
            let isDeleted = store.syncController.buffers[tabID]?.conflict == .deletedOnDisk
            if isDeleted {
                Text("This file was deleted on disk while you had unsaved edits. Save your local copy to recreate it, or discard your changes.")
            } else {
                Text("This file was modified on disk by another tool while you had unsaved edits. Choose whether to reload the disk version or overwrite it with your local changes.")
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
        } else if let session = store.activeSession, !session.openTabs.isEmpty, let activeTab = session.activeTab {
            VStack(spacing: 0) {
                DocumentTabBarView(store: store, session: session)
                ActiveDocumentContentView(store: store, tab: activeTab)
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

private struct ActiveDocumentContentView: View {
    let store: WorkspaceStore
    let tab: DocumentTab

    private var buffer: DocumentBuffer? {
        store.syncController.buffers[tab.id]
    }

    var body: some View {
        Group {
            if let buffer, buffer.isLoaded {
                if let loadError = buffer.loadError {
                    ContentUnavailableView {
                        Label("Unable to Open Document", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(loadError)
                    } actions: {
                        HStack(spacing: 10) {
                            Button("Retry") {
                                store.retryLoadActiveTab()
                            }
                            if let projectID = store.activeProjectID {
                                Button("Reveal in Finder") {
                                    store.revealInFinder(projectID: projectID, relativePath: tab.relativePath)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 0) {
                        if let conflict = buffer.conflict {
                            DocumentConflictBannerView(
                                fileName: tab.title,
                                conflict: conflict,
                                onReloadFromDisk: { store.resolveConflictByReloading(tabID: tab.id) },
                                onKeepLocalChanges: { store.resolveConflictByKeepingLocal(tabID: tab.id) }
                            )
                        }

                        switch tab.viewMode {
                        case .rawText:
                            MarkdownTextEditorView(
                                tabID: tab.id,
                                text: buffer.text,
                                externalRevision: buffer.externalRevision,
                                findTriggerNonce: store.findTriggerNonce,
                                viKeybindingsEnabled: store.preferences.viKeybindingsEnabled,
                                navigationRequest: store.pendingEditorNavigation,
                                onConsumeNavigation: { store.consumeEditorNavigation(id: $0) },
                                onTextChange: { newText in
                                    store.updateBufferText(newText, for: tab.id)
                                }
                            )
                        case .formatted:
                            MarkdownFormattedView(
                                controller: store.formattedWebViewController,
                                tabID: tab.id,
                                markdown: buffer.text,
                                externalRevision: buffer.externalRevision,
                                documentRelativePath: tab.relativePath,
                                projectRootURL: store.activeProjectURL,
                                findTriggerNonce: store.findTriggerNonce,
                                viKeybindingsEnabled: store.preferences.viKeybindingsEnabled
                            )
                        }
                    }
                }
            } else {
                ProgressView("Loading \(tab.title)…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            store.ensureActiveTabBufferLoaded()
        }
        .onChange(of: tab.id) { _, _ in
            store.ensureActiveTabBufferLoaded()
        }
    }
}
