import SwiftUI

/// Non-blocking inline warning banner shown when an agentic tool or external editor modifies/deletes
/// an open file while the user has unsaved local edits.
struct DocumentConflictBannerView: View {
    let fileName: String
    let conflict: DocumentConflict
    let onReloadFromDisk: () -> Void
    let onKeepLocalChanges: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.title3)

            VStack(alignment: .leading, spacing: 2) {
                Text(headline)
                    .font(.callout.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 8) {
                switch conflict {
                case .modifiedOnDisk:
                    Button("Reload from Disk", action: onReloadFromDisk)
                        .controlSize(.small)
                    Button("Keep Local Changes", action: onKeepLocalChanges)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                case .deletedOnDisk:
                    Button("Discard & Close", role: .destructive, action: onReloadFromDisk)
                        .controlSize(.small)
                    Button("Save Local Copy", action: onKeepLocalChanges)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(0.12))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private var headline: String {
        switch conflict {
        case .modifiedOnDisk:
            "\"\(fileName)\" changed on disk"
        case .deletedOnDisk:
            "\"\(fileName)\" was deleted on disk"
        }
    }

    private var detail: String {
        switch conflict {
        case .modifiedOnDisk:
            "Auto-save is paused so your edits and the external changes aren't silently lost."
        case .deletedOnDisk:
            "Auto-save is paused. Save your local copy to recreate the file, or discard your changes."
        }
    }
}
