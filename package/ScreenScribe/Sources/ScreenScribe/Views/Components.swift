import SwiftUI
import ScreenScribeCore

enum AppCopy {
    static let formattedTranscriptDisclaimer = "Formatted transcripts are a starting point, not complete transcripts with every possible detail. Check them against the recording before analysis."
}

struct Panel<Content: View>: View {
    var title: String?
    var eyebrow: String?
    @ViewBuilder var content: Content

    init(_ title: String? = nil, eyebrow: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.eyebrow = eyebrow
        self.content = content()
    }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                if let title {
                    Text(title)
                        .font(.headline)
                }
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
        } label: {
            if let eyebrow {
                Text(eyebrow.uppercased())
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .groupBoxStyle(.automatic)
    }
}

struct MetricPill: View {
    var icon: String
    var label: String
    var value: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 0) {
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
            }
        } icon: {
            Image(systemName: icon)
                .foregroundStyle(.tint)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }
}

struct EmptyStateView: View {
    var body: some View {
        ContentUnavailableView {
            Label("Bring in a screen-recording", systemImage: "rectangle.inset.filled.and.person.filled")
        } description: {
            Text("ScreenRecordingScribe transcribes local speech, reads on-screen text with Vision, and produces research-ready transcripts of talk and visible activity.")
        } actions: {
            Text("Drag a recording here or choose File > Import Recording.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct LabeledValue: View {
    var label: String
    var value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout)
                .textSelection(.enabled)
        }
    }
}


/// A link that also shows the macOS pointing-hand cursor.
struct HoverLink: View {
    var title: String
    var destination: URL

    var body: some View {
        Link(destination: destination) {
            Text(title)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .pointingHandOnHover()
    }
}

private struct PointingHandOnHover: ViewModifier {
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                guard inside != hovering else { return }
                hovering = inside
                if inside {
                    NSCursor.pointingHand.push()
                } else {
                    NSCursor.pop()
                }
            }
            .onDisappear {
                if hovering {
                    NSCursor.pop()
                    hovering = false
                }
            }
    }
}

extension View {
    /// Shows the pointing-hand cursor while the view is hovered.
    func pointingHandOnHover() -> some View {
        modifier(PointingHandOnHover())
    }
}
