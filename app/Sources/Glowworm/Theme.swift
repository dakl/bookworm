import AppKit
import SwiftUI

/// The desk lamp: a navy desk, a lit page, and the yellow of the word being read.
enum Desk {
    static let top = NSColor(hex: 0x0C1624)
    static let header = NSColor(hex: 0x101B2C)
    static let bar = NSColor(hex: 0x16243A)
    static let edge = NSColor(hex: 0x2A3C57)
    static let track = NSColor(hex: 0x2C3F5B)
    static let text = NSColor(hex: 0xDFE7F1)
    static let secondary = NSColor(hex: 0xB8C6D8)
    static let lamp = NSColor(hex: 0xFFD60A)
    static let ink = NSColor(hex: 0x101B2C)  // on the lamp colour

    /// What the player bar covers at the bottom of the page.
    static let playerHeight = 100.0
}

extension NSColor {
    convenience init(hex: Int) {
        self.init(
            srgbRed: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255, alpha: 1)
    }

    var swiftUI: Color { Color(nsColor: self) }
}

/// An icon or a word that lights up under the pointer.
struct DeskButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: Configuration
        @State private var isOver = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .foregroundStyle(Desk.secondary.swiftUI.opacity(isEnabled ? 1 : 0.4))
                .background(
                    Desk.edge.swiftUI.opacity(!isEnabled ? 0 : configuration.isPressed ? 1 : isOver ? 0.6 : 0),
                    in: .rect(cornerRadius: 8))
                .contentShape(.rect)
                .onHover { isOver = $0 }
        }
    }
}
