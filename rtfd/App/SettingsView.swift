import SwiftUI

/// Native macOS Settings window (`⌘,`).
struct SettingsView: View {
    @Bindable var preferences: AppPreferences

    var body: some View {
        Form {
            Section("Editing & Navigation") {
                Toggle("Enable vi keybindings", isOn: $preferences.viKeybindingsEnabled)
                Text("Enables core vi modal editing (Normal, Insert, Visual, counts, motions, text objects, and `/` search) in raw text view, plus `j`/`k`, `Ctrl+D`/`Ctrl+U`, `gg`/`G`, and `/` navigation in formatted preview.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 440, height: 180)
    }
}
