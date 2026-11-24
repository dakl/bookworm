import Foundation
import Testing

@testable import Reader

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
