import AppKit
import SwiftUI

/// The document, with the sentence and the word being read highlighted.
struct TextPane: NSViewRepresentable {
    let text: String
    let sentence: NSRange?
    let word: NSRange?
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
        // Editable for the caret and the arrow keys only: the delegate refuses every change.
        view.isEditable = true
        view.delegate = context.coordinator
        view.isRichText = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 32, height: 28)
        view.autoresizingMask = [.width]
        view.isVerticallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        scroll.documentView = view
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
                        .font: NSFont.systemFont(ofSize: 18), .foregroundColor: NSColor.labelColor,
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
                .backgroundColor, value: NSColor.controlAccentColor.withAlphaComponent(0.14), forCharacterRange: sentence)
        }
        if let word, NSMaxRange(word) <= whole.length {
            layout.addTemporaryAttributes(
                [.backgroundColor: NSColor.systemYellow, .foregroundColor: NSColor.black], forCharacterRange: word)
        }
        // Scroll once per sentence, so scrolling by hand is not fought on every word.
        if sentence != view.lastSentence {
            view.lastSentence = sentence
            if let sentence { view.reveal(sentence) }
        }
    }
}

final class ReadingTextView: NSTextView {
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

    func reveal(_ range: NSRange) {
        guard let layout = layoutManager, let container = textContainer else { return }
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
            .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        let visible = visibleRect
        if rect.minY >= visible.minY, rect.maxY <= visible.minY + visible.height * 0.75 { return }
        guard let clip = enclosingScrollView?.contentView else { return }
        let top = max(0, min(rect.minY - visible.height * 0.25, bounds.height - visible.height))
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            clip.animator().setBoundsOrigin(NSPoint(x: 0, y: top))
        }
        enclosingScrollView?.reflectScrolledClipView(clip)
    }
}
