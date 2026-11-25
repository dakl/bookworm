import AppKit
import PDFKit
import Testing

@testable import Glowworm

@MainActor
private func rightClick(at point: NSPoint, in window: NSWindow) -> NSEvent {
    NSEvent.mouseEvent(
        with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
}

@MainActor
private func choose(_ item: NSMenuItem?) -> Bool {
    guard let item, item.title == "Read from Here", let action = item.action else { return false }
    return NSApplication.shared.sendAction(action, to: item.target, from: item)
}

@MainActor
private func window(showing view: NSView) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    window.layoutIfNeeded()
    return window
}

@MainActor @Test func readFromHereStartsAtTheWordInText() throws {
    let view = ReadingTextView(usingTextLayoutManager: false)
    let window = window(showing: view)
    view.string = "One two three"
    var played: Int?
    view.onPlay = { played = $0 }
    let rect = view.layoutManager!.boundingRect(
        forGlyphRange: NSRange(location: 4, length: 3), in: view.textContainer!)
    let place = NSPoint(x: rect.midX + view.textContainerOrigin.x, y: rect.midY + view.textContainerOrigin.y)
    let menu = view.menu(for: rightClick(at: view.convert(place, to: nil), in: window))
    #expect(choose(menu?.items.first))
    #expect((4...6).contains(try #require(played)))
}

@MainActor @Test func readFromHereCountsFromThePageInAPDF() throws {
    let label = NSTextField(labelWithString: "One two three")
    label.frame = NSRect(x: 0, y: 0, width: 300, height: 40)
    let document = try #require(PDFDocument(data: label.dataWithPDF(inside: label.bounds)))
    let view = ReadingPDFView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    let window = window(showing: view)
    view.document = document
    view.pageStarts = [1000]
    view.layoutDocumentView()
    var played: Int?
    view.onPlay = { played = $0 }
    let page = try #require(document.page(at: 0))
    let word = page.characterBounds(at: 5)
    let place = view.convert(NSPoint(x: word.midX, y: word.midY), from: page)
    let menu = view.menu(for: rightClick(at: view.convert(place, to: nil), in: window))
    #expect(choose(menu?.items.first))
    // The right click selects the word, "two" at 4...6, and reading starts at the selection.
    #expect((1004...1006).contains(try #require(played)))
}
