import AppKit
import Carbon.HIToolbox

/// The global shortcut, Control-Option-R. Carbon's hot keys need no permission.
final class HotKey {
    private var reference: EventHotKeyRef?
    private let action: () -> Void

    init?(action: @escaping () -> Void) {
        self.action = action
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, context in
                Unmanaged<HotKey>.fromOpaque(context!).takeUnretainedValue().action()
                return noErr
            }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), nil)
        let status = RegisterEventHotKey(
            UInt32(kVK_ANSI_R), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x5244_5220, id: 1),
            GetApplicationEventTarget(), 0, &reference)
        if status != noErr { return nil }
    }
}

/// The selected text of the front app, taken with a synthetic Command-C because that works
/// in every app, and the clipboard put back afterwards.
@MainActor
func copySelection() async throws -> String {
    // kAXTrustedCheckOptionPrompt by value: it is a global var, which strict concurrency refuses.
    let prompt = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
    guard AXIsProcessTrustedWithOptions(prompt) else {
        throw EngineError("Allow Bookworm in System Settings › Privacy & Security › Accessibility, then press the shortcut again.")
    }
    let pasteboard = NSPasteboard.general
    let saved = (pasteboard.pasteboardItems ?? []).map { item in
        let copy = NSPasteboardItem()
        for type in item.types {
            if let data = item.data(forType: type) { copy.setData(data, forType: type) }
        }
        return copy
    }
    let before = pasteboard.changeCount
    let source = CGEventSource(stateID: .privateState)  // ignores the Control and Option still held down
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: down)
        event?.flags = .maskCommand
        event?.post(tap: .cgAnnotatedSessionEventTap)
    }
    for _ in 0..<25 where pasteboard.changeCount == before { try await Task.sleep(for: .milliseconds(20)) }
    guard pasteboard.changeCount != before else { throw EngineError("No text is selected in the front app.") }
    let text = pasteboard.string(forType: .string)
    pasteboard.clearContents()
    pasteboard.writeObjects(saved)
    guard let text, !text.isEmpty else { throw EngineError("The selection has no text in it.") }
    return text
}
