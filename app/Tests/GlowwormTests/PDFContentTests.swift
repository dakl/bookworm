import AppKit
import PDFKit
import Testing

@testable import Glowworm

private func sized(_ rows: [(String, CGFloat, CGFloat)]) -> [PDFLine] {
    zip(page(0, rows.map { ($0.0, $0.1) }, from: 0), rows).map { line, row in
        var line = line
        line.size = row.2
        return line
    }
}

private func said(_ lines: [PDFLine]) -> [String] {
    pdfSentences(lines).map { $0.text.trimmingCharacters(in: .whitespaces) }
}

private func page(_ number: Int, _ rows: [(String, CGFloat)], from start: Int) -> [PDFLine] {
    var location = start
    return rows.map { text, top in
        defer { location += text.utf16.count + 1 }
        return PDFLine(text: text, location: location, page: number, top: top, inMargin: top < 70 || top > 730)
    }
}

@Test func linesBecomeSentencesThatPointBackIntoThePage() {
    let rows: [(String, CGFloat)] = [
        ("1 Introduction", 692), ("This is an impor-", 664), ("tant topic. It also", 651), ("matters.", 638),
        ("12", 40),
    ]
    let source = rows.map(\.0).joined(separator: "\n") as NSString
    let found = pdfSentences(page(0, rows, from: 0))
    #expect(
        found.map { $0.text.trimmingCharacters(in: .whitespaces) } == [
            "1 Introduction", "This is an important topic.", "It also matters.",
        ])
    let word = (found[1].text as NSString).range(of: "important")
    #expect(source.substring(with: found[1].documentRange(word)) == "impor-\ntant")
    #expect(found[1].pieces.count == 1)
}

@Test func aSentenceRunsAcrossPagesPastTheHeader() {
    var lines: [PDFLine] = []
    var start = 0
    for number in 0..<3 {
        let rows: [(String, CGFloat)] = [("Header text \(number)", 750), ("the start", 700), ("and an end.", 687), ("Then more of", 674)]
        lines += page(number, rows, from: start)
        start += rows.map { $0.0.utf16.count + 1 }.reduce(0, +)
    }
    let found = pdfSentences(lines)
    #expect(!found.contains { $0.text.contains("Header") })
    #expect(found[1].text.trimmingCharacters(in: .whitespaces) == "Then more of the start and an end.")
    #expect(found[1].pieces.count == 2)  // the header between them is not highlighted
}

@Test func aFigureInsideASentenceIsReadAfterIt() {
    let found = said(
        sized([
            ("Body text comes first here.", 700, 10), ("Then visual tasks have also", 688, 10),
            ("iter. (1e4)", 560, 6.5), ("Figure 1. A caption.", 540, 9),
            ("greatly benefited from depth.", 500, 10), ("The end.", 488, 10),
        ]))
    #expect(
        found == [
            "Body text comes first here.", "Then visual tasks have also greatly benefited from depth.",
            "Figure 1. A caption.", "The end.",
        ])
}

@Test func aSuperscriptOnItsOwnLineStaysInTheSentence() {
    let found = said(
        sized([
            ("We scale the dot products by one", 700, 10), ("over √d", 696, 7), ("and go on.", 688, 10), ("More body.", 676, 10),
        ]))
    #expect(found == ["We scale the dot products by one over √d and go on.", "More body."])
}

@Test func aLineEndHyphenStaysOnlyWhenItBelongsToTheWord() {
    let found = said(
        sized([
            ("a fine-tuned model and a fine-", 700, 10), ("tuned layer with high-", 688, 10), ("level impor-", 676, 10),
            ("tant 152-", 664, 10), ("layer nets.", 652, 10),
        ]))
    #expect(found == ["a fine-tuned model and a fine-tuned layer with high-level important 152-layer nets."])
}

@Test func anAbbreviationDoesNotEndASentence() {
    #expect(sentences(in: "As shown in Fig. 2, it works. See B. P. Abbott et al. for more.").count == 2)
}

@Test func aRowOfNumbersIsNotRead() {
    let rows: [(String, CGFloat, CGFloat)] = [
        ("Both of", 684, 10), ("them are", 672, 10), ("all shown", 660, 10), ("in the table.", 648, 10),
        ("VGG-16 73.2 76.4 70.4 73.8 12 14 16 18", 600, 10),
        ("It is used in text [16, 17, 18, 19, 20], vocoders [21, 22, 23, 24] and more.", 540, 10),
    ]
    #expect(said(sized(rows)) == ["Both of them are all shown in the table.", rows[5].0])
}

@Test func aPageStoredOnItsSideIsRead() throws {
    var box = CGRect(x: 0, y: 0, width: 400, height: 600)
    let data = NSMutableData()
    let context = try #require(CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil))
    context.beginPDFPage(nil)
    context.rotate(by: .pi / 2)
    context.textPosition = CGPoint(x: 100, y: -200)
    let font = NSFont.systemFont(ofSize: 14)
    CTLineDraw(
        CTLineCreateWithAttributedString(NSAttributedString(string: "This slide is on its side.", attributes: [.font: font])), context)
    context.endPDFPage()
    context.closePDF()
    let document = try #require(PDFDocument(data: data as Data))
    document.page(at: 0)?.rotation = 90
    #expect(pdfContent(document).sentences.map(\.text) == ["This slide is on its side."])
}

@Test func theTitleIsTheLargestTypeOnTheFirstPage() {
    func line(_ text: String, _ size: CGFloat, page: Int = 0) -> PDFLine {
        PDFLine(text: text, location: 0, page: page, top: 0, inMargin: false, size: size)
    }
    let body = Array(repeating: line("Some text that is set in the size of the body.", 10), count: 9)
    let paper = [line("Journal of Lamps", 9), line("How a Desk Lamp", 17.2), line("Helps You Read", 17), line("A. Author", 12)]
    #expect(printedTitle(paper + body + [line("A later page", 30, page: 1)]) == "How a Desk Lamp Helps You Read")
    #expect(printedTitle(body) == nil)
}

@Test func aStoredTitleThatIsAFileNameIsNotUsed() {
    #expect(storedTitle("A Good Title") == "A Good Title")
    for bad in [nil, "", "untitled", "paper-v2", "Microsoft Word - final paper.docx", "my notes.tex"] {
        #expect(storedTitle(bad) == nil)
    }
}

/// The real papers are not in the repo: `PAPERS=<folder> swift test` prints their titles.
@Test func titlesOfRealPapers() throws {
    guard let folder = ProcessInfo.processInfo.environment["PAPERS"] else { return }
    for file in try FileManager.default.contentsOfDirectory(at: URL(filePath: folder), includingPropertiesForKeys: nil)
    where file.pathExtension == "pdf" {
        print("TITLE", file.lastPathComponent, PDFDocument(url: file).map { pdfContent($0).title ?? "none" } ?? "unreadable")
    }
}
