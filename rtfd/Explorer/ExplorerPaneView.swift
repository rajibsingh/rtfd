import RTFDCore
import SwiftUI

struct ExplorerPaneView: View {
    @Bindable var store: WorkspaceStore

    @State private var namePrompt: NamePromptState?
    @State private var pendingTrashNode: ExplorerNode?

    var body: some View {
        Group {
            if store.projects.isEmpty {
                ContentUnavailableView {
                    Label("No Projects", systemImage: "folder.badge.plus")
                } description: {
                    Text("Add a local project folder to browse its documentation.")
                } actions: {
                    Button("Add Project…") {
                        store.presentAddProjectPanel()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(store.projects.enumerated()), id: \.element.id) { index, project in
                            if index > 0 {
                                Divider()
                                    .padding(.vertical, 6)
                            }
                            ProjectSectionView(
                                store: store,
                                explorer: store.explorerController,
                                project: project,
                                isExpanded: store.activeProjectID == project.id,
                                onRequestNewFile: { parentPath in
                                    namePrompt = NamePromptState(
                                        mode: .newFile(parentRelativePath: parentPath),
                                        initialText: ""
                                    )
                                },
                                onRequestNewFolder: { parentPath in
                                    namePrompt = NamePromptState(
                                        mode: .newFolder(parentRelativePath: parentPath),
                                        initialText: ""
                                    )
                                },
                                onRequestRename: { node in
                                    namePrompt = NamePromptState(
                                        mode: .rename(node: node),
                                        initialText: node.name
                                    )
                                },
                                onRequestTrash: { node in
                                    pendingTrashNode = node
                                }
                            )
                        }
                    }
                    .padding(.vertical, 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Add Project…") {
                store.presentAddProjectPanel()
            }
        }
        .sheet(item: $namePrompt) { prompt in
            NameEntrySheet(
                prompt: prompt,
                creatableFormats: store.formatRegistry.creatableFormats
            ) { enteredName, formatID in
                switch prompt.mode {
                case .newFile(let parentPath):
                    store.createFile(named: enteredName, formatID: formatID, inParentRelativePath: parentPath)
                case .newFolder(let parentPath):
                    store.createFolder(named: enteredName, inParentRelativePath: parentPath)
                case .rename(let node):
                    store.renameNode(node, to: enteredName)
                }
            }
        }
        .alert(
            "Move to Trash?",
            isPresented: Binding(
                get: { pendingTrashNode != nil },
                set: { if !$0 { pendingTrashNode = nil } }
            ),
            presenting: pendingTrashNode
        ) { node in
            Button("Move to Trash", role: .destructive) {
                store.trashNode(node)
                pendingTrashNode = nil
            }
            Button("Cancel", role: .cancel) {
                pendingTrashNode = nil
            }
        } message: { node in
            if node.isDirectory {
                Text("Are you sure you want to move the folder \"\(node.name)\" and its contents to the Trash?")
            } else {
                Text("Are you sure you want to move \"\(node.name)\" to the Trash?")
            }
        }
        .alert(
            "Workspace Error",
            isPresented: Binding(
                get: { store.userErrorMessage != nil },
                set: { if !$0 { store.userErrorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                store.userErrorMessage = nil
            }
        } message: {
            Text(store.userErrorMessage ?? "")
        }
    }
}

private struct ProjectSectionView: View {
    let store: WorkspaceStore
    let explorer: ProjectExplorerController
    let project: ProjectRecord
    let isExpanded: Bool
    let onRequestNewFile: (String) -> Void
    let onRequestNewFolder: (String) -> Void
    let onRequestRename: (ExplorerNode) -> Void
    let onRequestTrash: (ExplorerNode) -> Void

    private var projectError: String? {
        store.projectErrors[project.id]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                store.selectProject(id: project.id)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)
                    Image(systemName: projectError != nil ? "exclamationmark.triangle.fill" : (isExpanded ? "folder.fill" : "folder"))
                        .foregroundStyle(projectError != nil ? Color.orange : (isExpanded ? Color.accentColor : Color.secondary))
                    Text(project.displayName)
                        .font(.headline)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(project.displayName) project")
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .contextMenu {
                if projectError == nil {
                    Button("New File…") {
                        store.selectProject(id: project.id)
                        onRequestNewFile("")
                    }
                    Button("New Folder…") {
                        store.selectProject(id: project.id)
                        onRequestNewFolder("")
                    }
                    Divider()
                    Button("Reveal in Finder") {
                        store.revealInFinder(projectID: project.id)
                    }
                    Divider()
                } else {
                    Button("Relink Project Folder…") {
                        store.relinkProject(id: project.id)
                    }
                    Divider()
                }
                Button("Remove Project", role: .destructive) {
                    store.removeProject(id: project.id)
                }
            }

            if isExpanded {
                if let error = projectError {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Relink Folder…") {
                            store.relinkProject(id: project.id)
                        }
                        .controlSize(.small)
                    }
                    .padding(.leading, 30)
                    .padding(.trailing, 12)
                    .padding(.vertical, 4)
                } else if explorer.isLoadingTree && explorer.activeProjectTree.isEmpty {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Scanning…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.leading, 30)
                    .padding(.vertical, 4)
                } else if explorer.activeProjectTree.isEmpty {
                    Text("No Markdown files found")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 30)
                        .padding(.vertical, 4)
                } else {
                    ForEach(explorer.activeProjectTree) { node in
                        ExplorerNodeRow(
                            store: store,
                            explorer: explorer,
                            projectID: project.id,
                            node: node,
                            depth: 0,
                            onRequestNewFile: onRequestNewFile,
                            onRequestNewFolder: onRequestNewFolder,
                            onRequestRename: onRequestRename,
                            onRequestTrash: onRequestTrash
                        )
                    }
                }
            }
        }
    }
}

private struct ExplorerNodeRow: View {
    let store: WorkspaceStore
    let explorer: ProjectExplorerController
    let projectID: UUID
    let node: ExplorerNode
    let depth: Int
    let onRequestNewFile: (String) -> Void
    let onRequestNewFolder: (String) -> Void
    let onRequestRename: (ExplorerNode) -> Void
    let onRequestTrash: (ExplorerNode) -> Void

    private var isSelectedFile: Bool {
        !node.isDirectory && store.activeTab?.relativePath == node.relativePath
    }

    private var isExpanded: Bool {
        explorer.isFolderExpanded(node.relativePath, in: projectID)
    }

    private var leadingPadding: CGFloat {
        CGFloat(22 + depth * 14)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Button {
                if node.isDirectory {
                    explorer.toggleFolderExpanded(node.relativePath, in: projectID)
                } else {
                    store.openFile(relativePath: node.relativePath)
                }
            } label: {
                HStack(spacing: 6) {
                    if node.isDirectory {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 10)
                        Image(systemName: isExpanded ? "folder.fill" : "folder")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        Spacer()
                            .frame(width: 10)
                        Image(systemName: "doc.text")
                            .font(.callout)
                            .foregroundStyle(isSelectedFile ? Color.accentColor : Color.secondary)
                    }
                    Text(node.name)
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                }
                .padding(.leading, leadingPadding)
                .padding(.trailing, 10)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(isSelectedFile ? Color.accentColor.opacity(0.16) : Color.clear)
                        .padding(.horizontal, 6)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(node.isDirectory ? "\(node.name) folder" : node.name)
            .accessibilityValue(node.isDirectory ? (isExpanded ? "Expanded" : "Collapsed") : (isSelectedFile ? "Open" : ""))
            .contextMenu {
                if node.isDirectory {
                    Button("New File…") {
                        onRequestNewFile(node.relativePath)
                    }
                    Button("New Folder…") {
                        onRequestNewFolder(node.relativePath)
                    }
                    Divider()
                    Button("Reveal in Finder") {
                        store.revealInFinder(projectID: projectID, relativePath: node.relativePath)
                    }
                    Button("Rename…") {
                        onRequestRename(node)
                    }
                    Button("Move to Trash…", role: .destructive) {
                        onRequestTrash(node)
                    }
                } else {
                    Button("Open") {
                        store.openFile(relativePath: node.relativePath)
                    }
                    Divider()
                    Button("New File…") {
                        let parentDir = (node.relativePath as NSString).deletingLastPathComponent
                        onRequestNewFile(parentDir)
                    }
                    Button("New Folder…") {
                        let parentDir = (node.relativePath as NSString).deletingLastPathComponent
                        onRequestNewFolder(parentDir)
                    }
                    Divider()
                    Button("Reveal in Finder") {
                        store.revealInFinder(projectID: projectID, relativePath: node.relativePath)
                    }
                    Button("Rename…") {
                        onRequestRename(node)
                    }
                    Button("Move to Trash…", role: .destructive) {
                        onRequestTrash(node)
                    }
                }
            }

            if node.isDirectory && isExpanded {
                ForEach(node.children) { child in
                    ExplorerNodeRow(
                        store: store,
                        explorer: explorer,
                        projectID: projectID,
                        node: child,
                        depth: depth + 1,
                        onRequestNewFile: onRequestNewFile,
                        onRequestNewFolder: onRequestNewFolder,
                        onRequestRename: onRequestRename,
                        onRequestTrash: onRequestTrash
                    )
                }
            }
        }
    }
}
