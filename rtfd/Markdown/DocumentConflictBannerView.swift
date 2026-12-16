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
                Text(conflict.bannerHeadline(for: fileName))
                    .font(.callout.weight(.semibold))
                Text(conflict.bannerDetail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 8) {
                Button(
                    conflict.reloadActionTitle,
                    role: conflict.isDestructiveReload ? .destructive : nil,
                    action: onReloadFromDisk
                )
                .controlSize(.small)

                Button(conflict.keepLocalActionTitle, action: onKeepLocalChanges)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(0.12))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }
}
