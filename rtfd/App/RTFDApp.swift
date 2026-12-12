import AppKit
import SwiftUI

@main
struct RTFDApp: App {
    @State private var store = WorkspaceStore()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("rtfd", id: "main") {
            ContentView(store: store)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
                    store.saveActiveTabIfDirty()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    store.saveActiveTabIfDirty()
                }
        }
        .defaultSize(width: 1120, height: 740)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Acknowledgements…") {
                    openWindow(id: "acknowledgements")
                }
            }

            CommandGroup(after: .newItem) {
                Button("Add Project…") {
                    store.presentAddProjectPanel()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            }

            CommandGroup(replacing: .saveItem) {
                Button("Close Tab") {
                    store.closeActiveTab()
                }
                .keyboardShortcut("w", modifiers: [.command])
                .disabled(!store.canCloseActiveTab)

                Divider()

                Button("Save") {
                    store.saveActiveTabNow()
                }
                .keyboardShortcut("s", modifiers: [.command])
                .disabled(store.activeBuffer?.isDirty != true)
            }

            CommandGroup(after: .textEditing) {
                Divider()
                Button("Find…") {
                    store.triggerFindInActiveDocument()
                }
                .keyboardShortcut("f", modifiers: [.command])
                .disabled(store.activeTab == nil)
            }

            CommandGroup(after: .toolbar) {
                Button("Toggle Source View") {
                    store.toggleSourceView()
                }
                .keyboardShortcut("/", modifiers: [.command])
                .disabled(!store.canToggleSourceView)

                Button("Refresh Explorer") {
                    store.refreshActiveProjectTree()
                }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(store.activeProjectID == nil)

                Divider()

                Button("Previous Tab") {
                    store.selectPreviousTab()
                }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled((store.activeSession?.openTabs.count ?? 0) < 2)

                Button("Next Tab") {
                    store.selectNextTab()
                }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled((store.activeSession?.openTabs.count ?? 0) < 2)
            }
        }

        Window("Acknowledgements", id: "acknowledgements") {
            AcknowledgementsView()
        }
        .defaultSize(width: 580, height: 500)
    }
}
