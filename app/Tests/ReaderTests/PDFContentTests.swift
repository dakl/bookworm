import Foundation
import Testing

@testable import Reader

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
    #expect(found.map { $0.text.trimmingCharacters(in: .whitespaces) } == [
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
    let found = said(sized([
        ("Body text comes first here.", 700, 10), ("Then visual tasks have also", 688, 10),
        ("iter. (1e4)", 560, 6.5), ("Figure 1. A caption.", 540, 9),
        ("greatly benefited from depth.", 500, 10), ("The end.", 488, 10),
    ]))
    #expect(found == [
        "Body text comes first here.", "Then visual tasks have also greatly benefited from depth.",
        "Figure 1. A caption.", "The end.",
    ])
}

@Test func aSuperscriptOnItsOwnLineStaysInTheSentence() {
    let found = said(sized([
        ("We scale the dot products by one", 700, 10), ("over √d", 696, 7), ("and go on.", 688, 10), ("More body.", 676, 10),
    ]))
    #expect(found == ["We scale the dot products by one over √d and go on.", "More body."])
}

@Test func aLineEndHyphenStaysOnlyWhenItBelongsToTheWord() {
    let found = said(sized([
        ("a fine-tuned model and a fine-", 700, 10), ("tuned layer with high-", 688, 10), ("level impor-", 676, 10),
        ("tant 152-", 664, 10), ("layer nets.", 652, 10),
    ]))
    #expect(found == ["a fine-tuned model and a fine-tuned layer with high-level important 152-layer nets."])
}

@Test func anAbbreviationDoesNotEndASentence() {
    #expect(sentences(in: "As shown in Fig. 2, it works. See B. P. Abbott et al. for more.").count == 2)
}
