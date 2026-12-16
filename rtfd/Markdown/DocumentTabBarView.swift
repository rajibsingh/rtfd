import RTFDCore
import SwiftUI

struct DocumentTabBarView: View {
    let store: WorkspaceStore
    let session: TabSession

    var body: some View {
        let subtitles = session.disambiguatingSubtitlesByTabID()
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(session.openTabs) { tab in
                    DocumentTabItemView(
                        tab: tab,
                        subtitle: subtitles[tab.id],
                        isActive: session.activeTabID == tab.id,
                        buffer: store.syncController.buffers[tab.id],
                        onSelect: { store.selectTab(id: tab.id) },
                        onClose: { store.closeTab(id: tab.id) },
                        onCloseOthers: {
                            for other in session.openTabs where other.id != tab.id {
                                store.closeTab(id: other.id)
                            }
                        }
                    )

                    Divider()
                        .frame(height: 18)
                }
            }
            .frame(minHeight: 34)
        }
        .background(.bar)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }
}

private struct DocumentTabItemView: View {
    let tab: DocumentTab
    let subtitle: String?
    let isActive: Bool
    let buffer: DocumentBuffer?
    let onSelect: () -> Void
    let onClose: () -> Void
    let onCloseOthers: () -> Void

    @State private var isHovering = false

    private var isUnsaved: Bool {
        buffer?.hasUnsavedChanges == true
    }

    private var hasConflict: Bool {
        buffer?.hasConflict == true
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: tab.viewMode == .rawText ? "doc.plaintext" : "doc.text")
                .font(.caption)
                .foregroundStyle(isActive ? Color.accentColor : Color.secondary)

            HStack(spacing: 4) {
                Text(tab.title)
                    .font(.callout.weight(isActive ? .medium : .regular))
                    .foregroundStyle(isActive ? .primary : .secondary)
                    .lineLimit(1)

                if let subtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }

            if hasConflict {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .help("External change conflict — unsaved changes")
            }

            Button(action: onClose) {
                ZStack {
                    if isUnsaved && !isHovering {
                        Circle()
                            .fill(isActive ? Color.primary.opacity(0.65) : Color.secondary.opacity(0.75))
                            .frame(width: 7, height: 7)
                    } else {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 16, height: 16)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(isHovering ? Color.primary.opacity(0.08) : Color.clear)
                )
            }
            .buttonStyle(.plain)
            .opacity(isUnsaved || isActive || isHovering ? 1 : 0)
            .accessibilityLabel(isUnsaved ? "Close \(tab.title) (unsaved changes)" : "Close \(tab.title)")
            .help(isUnsaved ? "Unsaved changes — Click to Save & Close (⌘W)" : "Close Tab (⌘W)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(minWidth: 110, maxWidth: 260)
        .background(isActive ? Color(nsColor: .textBackgroundColor) : Color.clear)
        .overlay(alignment: .bottom) {
            if isActive {
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(height: 2)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hovering in
            isHovering = hovering
        }
        .help(tab.relativePath)
        .contextMenu {
            Button("Close Tab", action: onClose)
            Button("Close Other Tabs", action: onCloseOthers)
        }
    }
}
