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
        .foregroundStyle(Desk.ink.swiftUI)
        .background(Desk.lamp.swiftUI, in: .rect(cornerRadius: 6))
        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
        .fixedSize()
        .accessibilityHidden(true)  // the menus say the same
    }
}

extension View {
    /// Shows `keys` above or below this control while ⌘ is held.
    func shortcutHint(_ keys: String, _ commandKey: CommandKey, below: Bool = false, distance: Double = 24) -> some View {
        overlay(alignment: below ? .bottom : .top) {
            if commandKey.isDown {
                ShortcutPill(keys: keys).offset(y: below ? distance : -distance).allowsHitTesting(false).transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.1), value: commandKey.isDown)
        .zIndex(1)
    }
}

/// The toolbar buttons, by the keys that press them. A toolbar clips what a button draws outside
/// itself, so their pills are drawn over the window instead, below where the buttons are.
@MainActor
final class HintAnchors {
    private var views: [(keys: String, view: Weak)] = []
    struct Weak { weak var view: NSView? }

    func add(_ view: NSView, _ keys: String) {
        views.removeAll { $0.view.view == nil }
        views.append((keys, Weak(view: view)))
    }

    /// The middle of each button, from the left edge of the window. A button that is hidden has none.
    var places: [(keys: String, x: CGFloat)] {
        views.compactMap { keys, weak in
            guard let view = weak.view, view.window != nil, !view.isHiddenOrHasHiddenAncestor else { return nil }
            return (keys, view.convert(view.bounds, to: nil).midX)
        }
    }
}

struct HintAnchor: NSViewRepresentable {
    let keys: String
    let anchors: HintAnchors

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchors.add(view, keys)
        return view
    }

    func updateNSView(_: NSView, context: Context) {}
}

/// The pills for the toolbar, and for the commands that have no control in the window.
struct ToolbarHints: View {
    let anchors: HintAnchors
    @ObservedObject var commandKey: CommandKey

    var body: some View {
        ZStack(alignment: .topLeading) {
            if commandKey.isDown {
                HStack(spacing: 6) {
                    ShortcutPill(name: "Library", keys: "⌃⌘S")
                    ShortcutPill(name: "Zoom", keys: "⌘+ ⌘−")
                }
                .padding(.leading, 12)
                .padding(.top, 8)
                ForEach(anchors.places, id: \.keys) { place in
                    ShortcutPill(keys: place.keys)
                        .alignmentGuide(.leading) { $0.width / 2 - place.x }
                        .padding(.top, 8)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.easeOut(duration: 0.1), value: commandKey.isDown)
        .allowsHitTesting(false)
    }
}
