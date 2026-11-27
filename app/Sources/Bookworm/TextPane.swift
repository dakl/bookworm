import AppKit
import SwiftUI

/// The document, with the sentence and the word being read highlighted.
struct TextPane: NSViewRepresentable {
    let text: String
    let sentence: NSRange?
    let word: NSRange?
    let onShow: (ReadingPage) -> Void
    let onCursor: (Int) -> Void
    let onPlay: (Int) -> Void

    func makeCoordinator() -> ReadOnly { ReadOnly() }

    final class ReadOnly: NSObject, NSTextViewDelegate {
        func textView(_: NSTextView, shouldChangeTextInRanges _: [NSValue], replacementStrings _: [String]?) -> Bool {
            false
        }
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        // TextKit 1, for temporary attributes: highlights that do not touch the text itself.
        let view = ReadingTextView(usingTextLayoutManager: false)
        view.textContainer?.replaceLayoutManager(LampLayout())
        // Editable for the caret and the arrow keys only: the delegate refuses every change.
        view.isEditable = true
        view.delegate = context.coordinator
        view.isRichText = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.drawsBackground = false
        view.insertionPointColor = Desk.accent
        view.autoresizingMask = [.width]
        view.isVerticallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets.bottom = Desk.playerHeight
        scroll.scrollerInsets.bottom = -Desk.playerHeight
        scroll.documentView = view
        onShow(view)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? ReadingTextView, let layout = view.layoutManager else { return }
        view.onCursor = onCursor
        view.onPlay = onPlay
        if view.string != text {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 6
            style.paragraphSpacing = 10
            view.isLoading = true
            view.textStorage?.setAttributedString(
                NSAttributedString(
                    string: text,
                    attributes: [
                        .font: NSFont.systemFont(ofSize: view.textSize), .foregroundColor: Desk.text,
                        .paragraphStyle: style,
                    ]))
            view.setSelectedRange(NSRange(location: 0, length: 0))
            view.scroll(.zero)
            view.isLoading = false
            // A new window gets its size after its text.
            DispatchQueue.main.async { if let place = view.lastSentence { view.reveal(place) } }
        }
        let whole = NSRange(location: 0, length: view.string.utf16.count)
        layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: whole)
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: whole)
        if let sentence, NSMaxRange(sentence) <= whole.length {
            layout.addTemporaryAttribute(
                .backgroundColor, value: Desk.sentence, forCharacterRange: sentence)
        }
        if let word, NSMaxRange(word) <= whole.length {
            layout.addTemporaryAttributes(
                [.backgroundColor: Desk.lamp, .foregroundColor: Desk.ink], forCharacterRange: word)
        }
        view.setNeedsDisplay(view.visibleRect)  // the glow reaches outside the word
        // Scroll once per sentence, so scrolling by hand is not fought on every word.
        if sentence != view.lastSentence {
            view.lastSentence = sentence
            if let sentence { view.reveal(sentence) }
        }
    }
}

/// The view the document is shown in, for the View and Edit menus.
@MainActor
protocol ReadingPage: AnyObject {
    /// 1 is larger, -1 is smaller and 0 is the usual size.
    func zoom(_ step: Int)
    /// Selects `range` and brings it into view.
    func find(_ range: NSRange)
    /// Highlights the selection in `marker`'s colour. False when there is nothing to highlight.
    func mark(_ marker: Marker) -> Bool
}

extension ReadingPage {
    /// Only a PDF can keep highlights: other text has no file to save them in.
    func mark(_ marker: Marker) -> Bool { false }
}

/// A menu item that carries what its action works on.
@MainActor
func menuItem(_ title: String, _ object: Any, target: AnyObject, action: Selector) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
    item.target = target
    item.representedObject = object
    return item
}

/// The document offset to read from, on a Read from Here menu item.
@MainActor
func readFromHere(_ offset: Int, target: AnyObject, action: Selector) -> NSMenuItem {
    menuItem("Read from Here", offset, target: target, action: action)
}

final class ReadingTextView: NSTextView, ReadingPage {
    var onCursor: (Int) -> Void = { _ in }
    var onPlay: (Int) -> Void = { _ in }
    var lastSentence: NSRange?
    var isLoading = false

    // Every caret move comes through here, including a click on the place it already is.
    override func setSelectedRanges(
        _ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool
    ) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if !stillSelecting, !isLoading { onCursor(selectedRange().location) }
    }

    // NSTextView tracks the whole click inside mouseDown, so the word is selected when super returns.
    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if event.clickCount == 2 { onPlay(selectedRange().location) }
    }

    // A column in the middle: long lines are hard to follow.
    override func setFrameSize(_ size: NSSize) {
        let inset = NSSize(width: max(32, (size.width - 680) / 2), height: 32)
        if textContainerInset != inset { textContainerInset = inset }
        super.setFrameSize(size)
    }

    private static let usualSize = 18.0
    private(set) var textSize = UserDefaults.standard.object(forKey: "textSize") as? Double ?? usualSize {
        didSet { UserDefaults.standard.set(textSize, forKey: "textSize") }
    }

    func zoom(_ step: Int) {
        textSize = step == 0 ? Self.usualSize : min(max(textSize + 2 * Double(step), 10), 48)
        guard let textStorage else { return }
        textStorage.addAttribute(
            .font, value: NSFont.systemFont(ofSize: textSize), range: NSRange(location: 0, length: textStorage.length))
        if let lastSentence { DispatchQueue.main.async { self.reveal(lastSentence) } }
    }

    func find(_ range: NSRange) {
        guard NSMaxRange(range) <= string.utf16.count else { return }
        setSelectedRange(range)
        reveal(range)
        showFindIndicator(for: range)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        let menu = super.menu(for: event) ?? NSMenu()  // selects the word under the pointer
        let start = selectedRange().contains(index) ? selectedRange().location : index
        menu.insertItem(readFromHere(start, target: self, action: #selector(playFromMenu)), at: 0)
        menu.insertItem(.separator(), at: 1)
        return menu
    }

    @objc private func playFromMenu(_ item: NSMenuItem) {
        if let offset = item.representedObject as? Int { onPlay(offset) }
    }

    func reveal(_ range: NSRange) {
        guard let layout = layoutManager, let container = textContainer else { return }
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
            .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        let visible = visibleRect
        if rect.minY >= visible.minY, rect.maxY <= visible.minY + (visible.height - Desk.playerHeight) * 0.8 { return }
        guard let clip = enclosingScrollView?.contentView else { return }
        let top = max(0, min(rect.minY - visible.height * 0.25, bounds.height + Desk.playerHeight - visible.height))
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            clip.animator().setBoundsOrigin(NSPoint(x: 0, y: top))
        }
        enclosingScrollView?.reflectScrolledClipView(clip)
    }
}

/// Round corners for the sentence and the word, and the glow of the word.
private final class LampLayout: NSLayoutManager {
    override func fillBackgroundRectArray(
        _ rects: UnsafePointer<NSRect>, count: Int, forCharacterRange range: NSRange, color: NSColor
    ) {
        NSGraphicsContext.saveGraphicsState()
        if color.alphaComponent == 1, color == Desk.lamp {
            let glow = NSShadow()
            glow.shadowColor = Desk.glow.withAlphaComponent(0.6)
            glow.shadowBlurRadius = 10
            glow.set()
        }
        for index in 0..<count {
            NSBezierPath(roundedRect: rects[index].insetBy(dx: -1, dy: 0), xRadius: 3, yRadius: 3).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}
