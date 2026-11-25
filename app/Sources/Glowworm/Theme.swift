import AppKit
import SwiftUI

/// Which look the app has. The raw value is what is saved.
enum Theme: String, CaseIterable {
    case light, dark, system

    static let key = "theme"

    static var saved: Theme { UserDefaults.standard.string(forKey: key).flatMap(Theme.init) ?? .system }

    var name: String { rawValue.capitalized }

    /// Nothing for the system's own look, which the app then follows as it changes.
    var appearance: NSAppearance? {
        switch self {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case .system: nil
        }
    }

    /// On the whole app and not on one view, so menus, sheets and the colours below follow as well.
    @MainActor func apply() { NSApp.appearance = appearance }
}

/// The system's own neutral colours, and the yellow of the word being read.
enum Desk {
    static let top = NSColor.textBackgroundColor
    static let underPage = NSColor.underPageBackgroundColor
    /// In the dark, lighter than the text behind it, which has the same colour as the window.
    static let bar = NSColor(light: .textBackgroundColor, dark: .underPageBackgroundColor)
    static let edge = NSColor.separatorColor
    static let hover = NSColor.systemFill
    static let row = NSColor.unemphasizedSelectedContentBackgroundColor  // in the sidebar
    static let track = NSColor.systemFill
    static let text = NSColor.labelColor
    /// The system's own is too faint by day for text this small.
    static let secondary = NSColor(light: .black.withAlphaComponent(0.65), dark: .secondaryLabelColor)
    /// Lines and controls in the lamp colour: the yellow itself does not show on white.
    static let accent = NSColor(light: NSColor(hex: 0x946300), dark: lamp)
    static let sentence = NSColor(light: lamp.withAlphaComponent(0.35), dark: lamp.withAlphaComponent(0.14))
    static let shadow = NSColor(light: .black.withAlphaComponent(0.2), dark: .black.withAlphaComponent(0.45))
    static let lamp = NSColor(hex: 0xFFD60A)  // always under dark print
    static let ink = NSColor.black  // on the lamp colour
    static let glow = NSColor(hex: 0xFFC800)  // around the word being read

    /// What the player bar covers at the bottom of the page.
    static let playerHeight = 100.0
}

extension NSColor {
    convenience init(hex: Int) {
        self.init(
            srgbRed: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255, alpha: 1)
    }

    convenience init(light: NSColor, dark: NSColor) {
        self.init(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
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
                    Desk.hover.swiftUI.opacity(!isEnabled ? 0 : configuration.isPressed ? 1 : isOver ? 0.6 : 0),
                    in: .rect(cornerRadius: 8)
                )
                .contentShape(.rect)
                .onHover { isOver = $0 }
        }
    }
}
