import AppKit
import SwiftUI

/// Whether ⌘ is held down, to show the shortcuts beside the controls.
@MainActor
final class CommandKey: ObservableObject {
    @Published private(set) var isDown = false

    init() {
        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.isDown = event.modifierFlags.contains(.command)
            return event
        }
        // ⌘-Tab: the release goes to the other app.
        for name in [NSApplication.didResignActiveNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isDown = false }
            }
        }
    }
}

/// A key cap, with an optional name for a command that has no control to sit beside.
struct ShortcutPill: View {
    var name: String?
    let keys: String

    var body: some View {
        HStack(spacing: 5) {
            if let name { Text(name).opacity(0.7) }
            Text(keys).fontWeight(.semibold)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        // The glow of the word being read: it shows on a white page and on a dark bar.
        .foregroundStyle(Color(red: 0.06, green: 0.11, blue: 0.17))
        .background(Color(red: 1, green: 0.84, blue: 0.04), in: .rect(cornerRadius: 6))
        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
        .fixedSize()
        .accessibilityHidden(true)  // the menus say the same
    }
}

extension View {
    /// Shows `keys` above or below this control while ⌘ is held.
    func shortcutHint(_ keys: String, _ commandKey: CommandKey, below: Bool = false) -> some View {
        overlay(alignment: below ? .bottom : .top) {
            if commandKey.isDown {
                ShortcutPill(keys: keys).offset(y: below ? 24 : -24).allowsHitTesting(false).transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.1), value: commandKey.isDown)
        .zIndex(1)
    }
}
