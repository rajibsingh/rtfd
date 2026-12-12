import RTFDCore
import SwiftUI

struct ExplorerPaneView: View {
    @Bindable var store: WorkspaceStore

    @State private var namePrompt: NamePromptState?
    @State private var pendingTrashNode: ExplorerNode?

    var body: some View {
        Group {
            if store.sortedProjects.isEmpty {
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
                        ForEach(Array(store.sortedProjects.enumerated()), id: \.element.id) { index, project in
                            if index > 0 {
                                Divider()
                                    .padding(.vertical, 6)
                            }
                            ProjectSectionView(
                                store: store,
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
            NameEntrySheet(prompt: prompt) { enteredName in
                switch prompt.mode {
                case .newFile(let parentPath):
                    store.createMarkdownFile(named: enteredName, inParentRelativePath: parentPath)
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
                    Button("New Markdown File…") {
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
                } else if store.isLoadingTree && store.activeProjectTree.isEmpty {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Scanning…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.leading, 30)
                    .padding(.vertical, 4)
                } else if store.activeProjectTree.isEmpty {
                    Text("No Markdown files found")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 30)
                        .padding(.vertical, 4)
                } else {
                    ForEach(store.activeProjectTree) { node in
                        ExplorerNodeRow(
                            store: store,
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
        store.isFolderExpanded(node.relativePath, in: projectID)
    }

    private var leadingPadding: CGFloat {
        CGFloat(22 + depth * 14)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Button {
                if node.isDirectory {
                    store.toggleFolderExpanded(node.relativePath, in: projectID)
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
                    Button("New Markdown File…") {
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
                    Button("Reveal in Finder") {
                        store.revealInFinder(projectID: projectID, relativePath: node.relativePath)
                    }
                    Divider()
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

private struct NamePromptState: Identifiable {
    enum Mode {
        case newFile(parentRelativePath: String)
        case newFolder(parentRelativePath: String)
        case rename(node: ExplorerNode)
    }

    let id = UUID()
    let mode: Mode
    let initialText: String

    var title: String {
        switch mode {
        case .newFile: "New Markdown File"
        case .newFolder: "New Folder"
        case .rename(let node): node.isDirectory ? "Rename Folder" : "Rename File"
        }
    }

    var placeholder: String {
        switch mode {
        case .newFile: "e.g. ARCHITECTURE.md"
        case .newFolder: "e.g. guides"
        case .rename: "New name"
        }
    }

    var actionLabel: String {
        switch mode {
        case .newFile, .newFolder: "Create"
        case .rename: "Rename"
        }
    }
}

private struct NameEntrySheet: View {
    let prompt: NamePromptState
    let onSubmit: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @FocusState private var isTextFieldFocused: Bool

    init(prompt: NamePromptState, onSubmit: @escaping (String) -> Void) {
        self.prompt = prompt
        self.onSubmit = onSubmit
        self._text = State(initialValue: prompt.initialText)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(prompt.title)
                .font(.headline)

            TextField(prompt.placeholder, text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($isTextFieldFocused)
                .onSubmit(submit)

            HStack {
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(prompt.actionLabel, action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 340)
        .onAppear {
            isTextFieldFocused = true
        }
    }

    private func submit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onSubmit(trimmed)
        dismiss()
    }
}
