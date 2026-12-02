import SwiftUI

/// Every document that was opened from a file or an address, with how much of it is left.
struct Sidebar: View {
    @ObservedObject var model: BookwormModel
    @ObservedObject var narrator: Narrator

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Reading")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Desk.secondary.swiftUI)
                .padding(EdgeInsets(top: 14, leading: 20, bottom: 8, trailing: 20))
                .accessibilityAddTraits(.isHeader)
            if model.recent.isEmpty {
                Text("The documents you open are listed here.")
                    .font(.system(size: 12))
                    .foregroundStyle(Desk.secondary.swiftUI)
                    .padding(.horizontal, 20)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(model.recent) { row($0) }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func row(_ document: SavedDocument) -> some View {
        let isOpen = document.id == model.openDocument
        // The open document moves as it is read; the others stand where they were left.
        let fraction = isOpen ? narrator.fraction : document.fraction
        let seconds = isOpen ? narrator.duration : document.seconds
        return Button {
            model.reopen(document)
        } label: {
            SidebarRow(
                title: document.title, fraction: fraction,
                status: status(fraction, seconds), isOpen: isOpen)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Remove from Library…") { model.askToRemove(document) }
        }
        .accessibilityLabel(document.title)
        .accessibilityValue(status(fraction, seconds) ?? "")
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }

    private func status(_ fraction: Double?, _ seconds: Double?) -> String? {
        guard let fraction, let seconds else { return nil }
        return progressLabel(fraction, seconds / narrator.rate)
    }
}

private struct SidebarRow: View {
    let title: String
    let fraction: Double?
    let status: String?
    let isOpen: Bool
    @State private var isOver = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 13, weight: isOpen ? .semibold : .regular))
                .foregroundStyle(Desk.text.swiftUI)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if let fraction, let status {
                Text(status)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Desk.secondary.swiftUI)
                    .monospacedDigit()
                Bar(fraction: fraction)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Desk.row.swiftUI.opacity(isOpen ? 0.75 : isOver ? 0.35 : 0), in: .rect(cornerRadius: 8))
        .contentShape(.rect)
        .onHover { isOver = $0 }
        .help(title)
    }
}

/// The thin line that fills as the document is read.
struct Bar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { space in
            Capsule().fill(Desk.track.swiftUI)
            Capsule().fill(Desk.accent.swiftUI).frame(width: max(4, space.size.width * fraction))
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}
