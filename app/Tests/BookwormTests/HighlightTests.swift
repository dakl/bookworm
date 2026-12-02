import AppKit
import PDFKit
import Testing

@testable import Bookworm

/// Drawn straight into a PDF: a label's PDF holds its text twice, which doubles the selected lines.
private func twoLinePDF() throws -> PDFDocument {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 400, height: 100)
    let consumer = try #require(CGDataConsumer(data: data))
    let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
    context.beginPDFPage(nil)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    let font: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 18)]
    ("The first line of the page" as NSString).draw(at: NSPoint(x: 10, y: 60), withAttributes: font)
    ("and the second line of it" as NSString).draw(at: NSPoint(x: 10, y: 30), withAttributes: font)
    NSGraphicsContext.current = nil
    context.endPDFPage()
    context.closePDF()
    return try #require(PDFDocument(data: data as Data))
}

@MainActor @Test func aHighlightIsKeptInTheSavedPDF() throws {
    let document = try twoLinePDF()
    let page = try #require(document.page(at: 0))
    let text = try #require(page.string) as NSString
    let start = text.range(of: "line of the").location
    let end = NSMaxRange(text.range(of: "and the"))
    let selection = try #require(page.selection(for: NSRange(location: start, length: end - start)))
    let made = selection.highlights(.green)
    #expect(made.count == 1)  // one page
    for (page, annotation) in made { page.addAnnotation(annotation) }

    let data = try #require(document.dataRepresentation())
    let saved = try #require(PDFDocument(data: data))
    let highlights = try #require(saved.page(at: 0)).annotations.filter { $0.isHighlight }
    #expect(highlights.count == 1)
    #expect(highlights.first?.quadrilateralPoints?.count == 8)  // two lines, four corners each
    let color = try #require(highlights.first?.color.usingColorSpace(.sRGB))
    let green = Marker.green.color.usingColorSpace(.sRGB)!
    #expect(abs(color.greenComponent - green.greenComponent) < 0.02 && abs(color.redComponent - green.redComponent) < 0.02)

}

@MainActor @Test func aHighlightIsFoundAndRemovedWhereItIs() throws {
    let document = try twoLinePDF()
    let page = try #require(document.page(at: 0))
    let selection = try #require(page.selection(for: NSRange(location: 4, length: 5)))  // "first"
    for (page, annotation) in selection.highlights(.pink) { page.addAnnotation(annotation) }
    let word = selection.bounds(for: page)
    let highlight = try #require(page.highlight(at: NSPoint(x: word.midX, y: word.midY)))
    let beside = page.highlight(at: NSPoint(x: word.maxX + 150, y: word.midY))
    #expect(beside == nil)
    page.removeAnnotation(highlight)
    #expect(!page.annotations.contains { $0.isHighlight })
}

@MainActor @Test func onlyASelectionOnAFileCanBeMarked() throws {
    let view = ReadingPDFView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    view.document = try twoLinePDF()
    var marked: [Marker?] = []
    view.onMark = { marked.append($0) }
    let page = try #require(view.document?.page(at: 0))
    view.currentSelection = page.selection(for: NSRange(location: 4, length: 5))
    #expect(!view.mark(.blue))  // a PDF from the web
    view.canMark = true
    #expect(view.mark(.blue))
    #expect(marked == [.blue])
    #expect(page.annotations.filter { $0.isHighlight }.count == 1)
    #expect(!view.mark(.blue))  // the selection is gone
}

@Test func aSavedFileKeepsItsPlaceAndScript() throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let before = Data("%PDF one".utf8)
    let after = Data("%PDF one, highlighted".utf8)
    let file = URL(filePath: "/tmp/paper.pdf")
    let library = Library(folder: folder, device: "Mac")
    let id = library.open(before, title: "A", source: file).id
    library.move(id, to: 42, fraction: 0.5, seconds: 90)
    library.save(Script(), of: id)
    library.rehash(id, content: after)

    let again = Library(folder: folder, device: "Mac")
    let reopened = again.open(after, title: "A", source: file)
    #expect(reopened.id == id)
    #expect(reopened.position == 42)
    #expect(again.script(of: id) != nil)
}

@MainActor @Test func savingWritesTheHighlightIntoTheFileItCameFrom() throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "paper.pdf")
    try #require(try twoLinePDF().dataRepresentation()).write(to: file)
    let document = try #require(PDFDocument(url: file))
    let page = try #require(document.page(at: 0))
    let selection = try #require(page.selection(for: NSRange(location: 4, length: 5)))
    for (page, annotation) in selection.highlights(.yellow) { page.addAnnotation(annotation) }

    let written = try overwrite(file, with: document)
    #expect(try Data(contentsOf: file) == written)
    let reopened = try #require(PDFDocument(url: file))
    #expect(try #require(reopened.page(at: 0)).annotations.filter { $0.isHighlight }.count == 1)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path()) == ["paper.pdf"])
}

/// Waits for a document that opens in the background.
@MainActor private func opened(_ model: BookwormModel) async throws {
    for _ in 0..<100 where model.file == nil { try await Task.sleep(for: .milliseconds(50)) }
}

@MainActor @Test func aPDFFromTheWebCanBeHighlightedInItsCopy() async throws {
    _ = NSApplication.shared
    let folder = URL.temporaryDirectory.appending(path: "Library \(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = Library(folder: folder, device: "Mac")
    let web = URL(string: "https://example.com/paper.pdf")!
    let kept = library.open(try #require(try twoLinePDF().dataRepresentation()), title: "Paper", source: web)
    let model = BookwormModel(library: library)

    model.reopen(kept)
    try await opened(model)
    #expect(model.canMark)
    #expect(model.file == library.original(of: kept.id))
}

@MainActor @Test func aPDFOpenedAgainShowsTheHighlightsInItsCopy() async throws {
    _ = NSApplication.shared
    let folder = URL.temporaryDirectory.appending(path: "Library \(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let original = folder.appending(path: "paper.pdf")
    let unmarked = try #require(try twoLinePDF().dataRepresentation())
    try unmarked.write(to: original)
    let library = Library(folder: folder.appending(path: "Bookworm"), device: "Mac")
    let kept = library.open(unmarked, title: "Paper", source: original)
    let copy = try #require(library.original(of: kept.id))
    let marked = try #require(PDFDocument(url: copy))
    let page = try #require(marked.page(at: 0))
    for (page, highlight) in try #require(page.selection(for: NSRange(location: 4, length: 5))).highlights(.green) {
        page.addAnnotation(highlight)
    }
    library.rehash(kept.id, content: try overwrite(copy, with: marked))
    let model = BookwormModel(library: library)

    model.open(original)  // as first opened, without the highlight
    try await opened(model)
    #expect(model.file == copy)
    #expect(model.pdf?.page(at: 0)?.annotations.contains { $0.isHighlight } == true)
    #expect(try Data(contentsOf: original) == unmarked)  // the file it came from stays as it was
}
