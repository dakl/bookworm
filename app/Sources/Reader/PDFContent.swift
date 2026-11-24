import Foundation
import PDFKit

struct PDFContent {
    let pageStarts: [Int]  // document offset of each page's first character
    let sentences: [Sentence]
}

struct PDFLine {
    let text: String
    let location: Int  // document offset
    let page: Int
    let top: CGFloat
    let inMargin: Bool  // top or bottom tenth of the page
}

/// Document offsets run through the pages' own strings, so a range minus its page's start is
/// a range PDFKit turns straight into a place on that page.
func pdfContent(_ document: PDFDocument) -> PDFContent {
    var lines: [PDFLine] = []
    var pageStarts: [Int] = []
    var offset = 0
    for index in 0..<document.pageCount {
        pageStarts.append(offset)
        guard let page = document.page(at: index), let string = page.string as NSString? else { continue }
        let box = page.bounds(for: .cropBox)
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: .byLines) { text, range, _, _ in
            guard let text, let rect = page.selection(for: range)?.bounds(for: page) else { return }
            let height = (rect.midY - box.minY) / box.height
            lines.append(
                PDFLine(
                    text: text, location: offset + range.location, page: index, top: rect.maxY,
                    inMargin: height < 0.1 || height > 0.9))
        }
        offset += string.length
    }
    return PDFContent(pageStarts: pageStarts, sentences: pdfSentences(lines))
}

func pdfSentences(_ lines: [PDFLine]) -> [Sentence] {
    paragraphs(withoutHeaders(lines)).flatMap { units, offsets in
        sentences(in: String(decoding: units, as: UTF16.self)).map { sentence in
            let own = Array(offsets[sentence.range.location..<NSMaxRange(sentence.range)])
            return Sentence(
                text: sentence.text, range: NSRange(location: own[0], length: own[own.count - 1] + 1 - own[0]),
                offsets: own)
        }
    }
}

/// Drops page numbers, and any margin line that repeats at one height on three pages or more.
private func withoutHeaders(_ lines: [PDFLine]) -> [PDFLine] {
    func key(_ line: PDFLine) -> String { line.text.filter(\.isLetter) + "@\(Int(line.top / 4))" }
    let counts = Dictionary(grouping: lines.filter(\.inMargin), by: key).mapValues { Set($0.map(\.page)).count }
    return lines.filter { line in
        guard line.inMargin else { return true }
        return line.text.contains(where: \.isLetter) && counts[key(line), default: 0] < 3
    }
}

/// Joins lines into paragraphs. A gap clearly larger than the page's usual line spacing ends
/// one; a new column or page does not, because a sentence often runs across it.
private func paragraphs(_ lines: [PDFLine]) -> [(units: [UInt16], offsets: [Int])] {
    var drops: [Int: [CGFloat]] = [:]
    for (line, next) in zip(lines, lines.dropFirst()) where line.page == next.page && line.top - next.top > 4 {
        drops[line.page, default: []].append(line.top - next.top)
    }
    let spacing = drops.mapValues { $0.sorted()[$0.count / 2] }

    var result: [(units: [UInt16], offsets: [Int])] = []
    var units: [UInt16] = []
    var offsets: [Int] = []
    for (index, line) in lines.enumerated() {
        units += Array(line.text.utf16)
        offsets += line.location..<(line.location + line.text.utf16.count)
        let next = index + 1 < lines.count ? lines[index + 1] : nil
        let continues = next?.text.first?.isLowercase ?? false
        let gap = next.map { $0.page == line.page ? line.top - $0.top : 0 } ?? 0
        if next == nil || (!continues && gap > 1.4 * spacing[line.page, default: .infinity]) {
            result.append((units, offsets))
            units = []
            offsets = []
        } else if continues, line.text.hasSuffix("-"), line.text.dropLast().last?.isLetter == true {
            // "impor-" + "tant": one word, so speak neither the hyphen nor the line break.
            units.removeLast()
            offsets.removeLast()
        } else if !offsets.isEmpty {
            units.append(0x20)
            offsets.append(offsets[offsets.count - 1] + 1)
        }
    }
    return result
}
