import SwiftUI
import ScreenScribeCore

struct SidebarView: View {
    @Binding var selection: AppSection?
    var batch: BatchSession
    var snapshotsEnabled = false

    var body: some View {
        if snapshotsEnabled {
            List {
                sidebarRows
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.defaultMinListRowHeight, 28)
            .navigationTitle("ScreenRecordingScribe")
        } else {
            List {
                sidebarRows
            }
            .listStyle(.sidebar)
            .environment(\.defaultMinListRowHeight, 28)
            .navigationTitle("ScreenRecordingScribe")
        }
    }

    @ViewBuilder
    private var sidebarRows: some View {
        Group {
            row(for: .importRecording)
            row(for: .review)
            row(for: .exports)

            Divider()
                .listRowInsets(EdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10))
                .listRowBackground(Color.clear)

            row(for: .batch)
            row(for: .about)
        }
    }

    private func row(for section: AppSection) -> some View {
        Button {
            selection = section
        } label: {
            HStack(spacing: 9) {
                Image(systemName: section.icon)
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 18)
                Text(section.sidebarTitle)
                    .font(.callout)
                Spacer(minLength: 0)
                if section == .batch, batch.summary.queued + batch.summary.running > 0 {
                    Text("\(batch.summary.queued + batch.summary.running)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                selection == section ? Color.primary.opacity(0.08) : Color.clear,
                in: RoundedRectangle(cornerRadius: 7)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 1, leading: 6, bottom: 1, trailing: 6))
        .listRowBackground(Color.clear)
        .accessibilityAddTraits(selection == section ? .isSelected : [])
    }
}

enum AppSection: String, CaseIterable, Identifiable {
    case importRecording
    case review
    case exports
    case batch
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .importRecording: "Import"
        case .review: "Review Transcript"
        case .exports: "Export"
        case .batch: "Batch"
        case .about: "About"
        }
    }

    var sidebarTitle: String { title }

    var icon: String {
        switch self {
        case .importRecording: "square.and.arrow.down"
        case .review: "doc.text.magnifyingglass"
        case .exports: "square.and.arrow.up"
        case .batch: "list.bullet.rectangle"
        case .about: "info.circle"
        }
    }
}
