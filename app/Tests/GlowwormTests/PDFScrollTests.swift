import AppKit
import PDFKit
import Testing

@testable import Glowworm

@MainActor
private func wheel(_ delta: Int32, over view: NSView) -> NSEvent {
    let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0)!
    let point = view.window!.convertPoint(toScreen: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil))
    event.location = CGPoint(x: point.x, y: NSScreen.screens[0].frame.height - point.y)
    return NSEvent(cgEvent: event)!
}

/// A bottom inset on PDFKit's scroll view once moved the pages up on every scroll, either way.
@MainActor @Test func theWheelScrollsAPDFBothWays() throws {
    let label = NSTextField(wrappingLabelWithString: (1...400).map { "Line \($0)." }.joined(separator: "\n"))
    label.frame = NSRect(x: 0, y: 0, width: 500, height: 7000)
    let document = try #require(PDFDocument(data: label.dataWithPDF(inside: label.bounds)))
    let view = ReadingPDFView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
    let window = NSWindow(
        contentRect: NSRect(x: 100, y: 100, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    window.orderFront(nil)
    defer { window.close() }
    view.displayMode = .singlePageContinuous
    view.document = document
    view.setUp()
    let scroll = try #require(view.documentView?.enclosingScrollView)
    let clip = scroll.contentView
    clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: 3000))
    scroll.reflectScrolledClipView(clip)
    func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
    settle()
    // Lower in the document is a larger y when the view is flipped, and a smaller one when it is not.
    let down: CGFloat = clip.isFlipped ? 1 : -1
    var before = clip.bounds.origin.y
    scroll.scrollWheel(with: wheel(-60, over: view))
    settle()
    #expect((clip.bounds.origin.y - before) * down > 0)
    before = clip.bounds.origin.y
    scroll.scrollWheel(with: wheel(60, over: view))
    settle()
    #expect((clip.bounds.origin.y - before) * down < 0)
    before = clip.bounds.origin.y
    view.layoutDocumentView()
    settle()
    #expect(abs(clip.bounds.origin.y - before) < 1)
}

/// A pinch zooms PDFKit's scroll view, and SwiftUI sets the same frame size again every
/// 60 ms or so meanwhile. Neither that nor a later resize may fit the page back.
@MainActor @Test func aPinchZoomStaysThroughARelayout() throws {
    let label = NSTextField(labelWithString: "One two three")
    label.frame = NSRect(x: 0, y: 0, width: 600, height: 400)  // fits under the 1.5× cap
    let document = try #require(PDFDocument(data: label.dataWithPDF(inside: label.bounds)))
    let view = ReadingPDFView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
    view.document = document
    view.setUp()
    let fitted = view.scaleFactor
    let scroll = try #require(view.documentView?.enclosingScrollView)
    NotificationCenter.default.post(name: NSScrollView.willStartLiveMagnifyNotification, object: scroll)
    view.scaleFactor = fitted * 2
    view.setFrameSize(view.frame.size)
    #expect(abs(view.scaleFactor - fitted * 2) < 0.01)
    view.setFrameSize(NSSize(width: 900, height: 500))
    #expect(abs(view.scaleFactor - fitted * 2) < 0.01)
    view.zoom(0)
    let refitted = view.scaleFactor
    view.setFrameSize(NSSize(width: 1100, height: 500))
    #expect(view.scaleFactor > refitted)  // fitted again after Reset Zoom, so it follows the width
}
