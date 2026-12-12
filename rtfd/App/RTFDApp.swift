import SwiftUI

@main
struct RTFDApp: App {
    @State private var store = WorkspaceStore()

    var body: some Scene {
        Window("rtfd", id: "main") {
            ContentView(store: store)
        }
        .defaultSize(width: 1120, height: 740)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Add Project…") {
                    store.presentAddProjectPanel()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            }

            CommandGroup(after: .toolbar) {
                Button("Toggle Source View") {
                    store.toggleSourceView()
                }
                .keyboardShortcut("/", modifiers: [.command])
                .disabled(!store.canToggleSourceView)
            }
        }
    }
}
