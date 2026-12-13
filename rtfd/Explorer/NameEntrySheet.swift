import RTFDCore
import SwiftUI

struct NamePromptState: Identifiable {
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
        case .newFile: "New File"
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

    var isNewFile: Bool {
        if case .newFile = mode { return true }
        return false
    }
}

struct NameEntrySheet: View {
    let prompt: NamePromptState
    let creatableFormats: [any DocumentFormat]
    let onSubmit: (_ name: String, _ formatID: String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var selectedFormatID: String
    @FocusState private var isTextFieldFocused: Bool

    init(
        prompt: NamePromptState,
        creatableFormats: [any DocumentFormat],
        onSubmit: @escaping (_ name: String, _ formatID: String?) -> Void
    ) {
        self.prompt = prompt
        self.creatableFormats = creatableFormats
        self.onSubmit = onSubmit
        self._text = State(initialValue: prompt.initialText)
        self._selectedFormatID = State(initialValue: creatableFormats.first?.id ?? "markdown")
    }

    private var selectedFormat: (any DocumentFormat)? {
        creatableFormats.first { $0.id == selectedFormatID } ?? creatableFormats.first
    }

    private var effectivePlaceholder: String {
        if prompt.isNewFile, let ext = selectedFormat?.defaultExtension, !ext.isEmpty {
            return "e.g. notes.\(ext)"
        }
        return prompt.placeholder
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(prompt.title)
                .font(.headline)

            if prompt.isNewFile && !creatableFormats.isEmpty {
                Picker("File Type", selection: $selectedFormatID) {
                    ForEach(creatableFormats, id: \.id) { format in
                        Text("\(format.displayName) (.\(format.defaultExtension))")
                            .tag(format.id)
                    }
                }
                .pickerStyle(.menu)
            }

            TextField(effectivePlaceholder, text: $text)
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
        .frame(width: 360)
        .onAppear {
            isTextFieldFocused = true
        }
    }

    private func submit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onSubmit(trimmed, prompt.isNewFile ? selectedFormatID : nil)
        dismiss()
    }
}
