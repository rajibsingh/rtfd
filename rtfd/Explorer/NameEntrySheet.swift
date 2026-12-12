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

struct NameEntrySheet: View {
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
