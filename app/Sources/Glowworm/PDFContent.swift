import Foundation
import PDFKit

struct PDFContent {
    let pageStarts: [Int]  // document offset of each page's first character
    let sentences: [Sentence]
    var title: String?
}

struct PDFLine {
    let text: String
    let location: Int  // document offset
    let page: Int
    let top: CGFloat
    let inMargin: Bool  // top or bottom tenth of the page
    var size: CGFloat = 10  // the font size of most of the line
}

/// Document offsets run through the pages' own strings, so a range minus its page's start is
/// a range PDFKit turns straight into a place on that page.
func pdfContent(_ document: PDFDocument) -> PDFContent {
    var lines: [PDFLine] = []
    var pageStarts: [Int] = []
    var offset = 0
    for index in 0..<document.pageCount {
        pageStarts.append(offset)
        guard let page = document.page(at: index), let styled = page.attributedString else { continue }
        let string = styled.string as NSString
        // As displayed: the pages of a slide deck are often stored on their side.
        let display = page.transform(for: .cropBox)
        let box = page.bounds(for: .cropBox).applying(display)
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: .byLines) { text, range, _, _ in
            guard let text, let stored = page.selection(for: range)?.bounds(for: page) else { return }
            let rect = stored.applying(display)
            // Rotated text: an axis label, or the arXiv stamp up the side of the page.
            if text.count > 3, rect.height > 2 * rect.width { return }
            let height = (rect.midY - box.minY) / box.height
            lines.append(
                PDFLine(
                    text: text, location: offset + range.location, page: index, top: rect.maxY,
                    inMargin: height < 0.1 || height > 0.9, size: commonSize(styled, range)))
        }
        offset += string.length
    }
    let stored = document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String
    return PDFContent(
        pageStarts: pageStarts, sentences: pdfSentences(lines), title: storedTitle(stored) ?? printedTitle(lines))
}

/// The title kept in the file, unless it is only a file name or a placeholder: two words at least.
func storedTitle(_ title: String?) -> String? {
    guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), title.contains(" "),
        !title.lowercased().hasPrefix("untitled"), !title.hasPrefix("Microsoft Word"), !title.hasPrefix("PowerPoint"),
        title.range(of: #"\.\w{2,4}$"#, options: .regularExpression) == nil
    else { return nil }
    return title
}

/// The largest type on the first page, when it is larger than the text.
func printedTitle(_ lines: [PDFLine]) -> String? {
    let page = lines.filter { $0.page == 0 && $0.text.filter(\.isLetter).count > 2 }
    guard let largest = page.map(\.size).max(), largest > 1.15 * bodySize(lines),
        let first = page.firstIndex(where: { $0.size > 0.96 * largest })
    else { return nil }
    let title = page[first...].prefix { $0.size > 0.96 * largest }
        .map { $0.text.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
    return (5...200).contains(title.count) ? title : nil
}

private func commonSize(_ string: NSAttributedString, _ range: NSRange) -> CGFloat {
    var counts: [CGFloat: Int] = [:]
    string.enumerateAttribute(.font, in: range) { font, part, _ in
        counts[(font as? NSFont)?.pointSize ?? 0, default: 0] += part.length
    }
    return counts.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key ?? 0
}

func pdfSentences(_ all: [PDFLine]) -> [Sentence] {
    let lines = withoutHeaders(all)
    let body = bodySize(lines)
    let hyphens = Hyphens(lines)
    return inReadingOrder(blocks(lines, body: body)).flatMap { spoken($0, hyphens) }
}

private func spoken(_ block: Block, _ hyphens: Hyphens) -> [Sentence] {
    let (units, offsets) = joined(block.lines, hyphens)
    var result = sentences(in: String(decoding: units, as: UTF16.self)).map { sentence in
        let own = Array(offsets[sentence.range.location..<NSMaxRange(sentence.range)])
        let start = own.min()!
        return Sentence(text: sentence.text, range: NSRange(location: start, length: own.max()! + 1 - start), offsets: own)
    }
    // Numbers alone are table cells, footnote marks and equation numbers.
    result.removeAll { !$0.text.contains(where: \.isLetter) || isTableRow($0.text) }
    // A block is one paragraph: its lines are joined with spaces.
    if !result.isEmpty { result[result.count - 1].endsParagraph = true }
    // Backwards, so that an insertion does not move the places of those before it.
    for (resume, asides) in block.interruptions.reversed() {
        let cut = result.lastIndex { $0.offsets?.contains(resume) ?? false } ?? result.count - 1
        result.insert(contentsOf: asides.flatMap { spoken($0, hyphens) }, at: cut + 1)
    }
    return result
}

/// Half numbers or more, and no end: rows of a table set in the body size.
private func isTableRow(_ text: String) -> Bool {
    let words = text.split(separator: " ")
    guard words.count >= 8, let last = words.last?.last, !".!?:".contains(last) else { return false }
    let numbers = words.filter { word in
        word.contains(where: \.isNumber) && !word.contains { $0.isLetter || "[]()".contains($0) }
    }
    return numbers.count * 2 >= words.count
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

/// The size most of the text is set in. Half points, because one font comes back as 9.9 to 10.1.
private func bodySize(_ lines: [PDFLine]) -> CGFloat {
    var counts: [CGFloat: Int] = [:]
    for line in lines { counts[(line.size * 2).rounded() / 2, default: 0] += line.text.count }
    return counts.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key ?? 10
}

private struct Block {
    var lines: [PDFLine]
    let isAside: Bool  // caption, footnote, figure text: not part of the running text
    let isBody: Bool  // set in the body size; a heading is neither
    var isMarginal = false  // a footer, so the next page's text does not belong to it
    /// Asides that cut a sentence, with the document offset where the text goes on after them.
    var interruptions: [(resume: Int, asides: [Block])] = []

    var isOpen: Bool { lines.last.map { !endsSentence($0.text) } ?? false }

    /// Figure labels and table cells: scraps in small type. Small prose is kept.
    func isClutter(_ body: CGFloat) -> Bool {
        guard let first = lines.first, let last = lines.last, isAside, !isCaption(first.text) else { return false }
        let text = lines.map(\.text).joined(separator: " ")
        let words = text.split(separator: " ").count
        if words <= 3 * lines.count, !endsSentence(last.text) { return true }
        let letters = text.filter(\.isLetter).count
        return first.size < 0.72 * body && (letters * 10 < text.count * 6 || words < 5 * lines.count)
    }
}

private func endsSentence(_ text: String) -> Bool {
    let end = text.trimmingCharacters(in: CharacterSet(charactersIn: " )]”\"'’0123456789"))
    return end.last.map { ".!?:".contains($0) } ?? true
}

private func isCaption(_ text: String) -> Bool {
    text.range(of: #"^(Figure|Fig\.|FIG\.|Table|TABLE|Algorithm)\s*[\dIVX]+"#, options: .regularExpression) != nil
}

private func isNumberedHeading(_ text: String) -> Bool {
    text.count < 80 && !endsSentence(text)
        && text.range(of: #"^(\d+(\.\d+)*|[IVX]+|[A-Z](\.\d+)*)\.?\s+[A-Z]"#, options: .regularExpression) != nil
}

/// A new block starts at a change of size, at a gap clearly larger than the usual line spacing,
/// or at a caption. A new column or page alone does not start one.
private func blocks(_ lines: [PDFLine], body: CGFloat) -> [Block] {
    func isBody(_ line: PDFLine) -> Bool { abs(line.size - body) <= 0.04 * body }
    var drops: [Int: [CGFloat]] = [:]
    for (line, next) in zip(lines, lines.dropFirst())
    where line.page == next.page && isBody(line) && isBody(next) && line.top - next.top > 4 {
        drops[line.page, default: []].append(line.top - next.top)
    }
    let spacing = drops.mapValues { $0.sorted()[$0.count / 2] }

    var result: [Block] = []
    for line in lines {
        if let last = result.last?.lines.last, let first = result.last?.lines.first {
            let gap = last.page == line.page ? last.top - line.top : 0
            let runsOn = (line.text.first?.isLowercase ?? false) && !endsSentence(last.text)
            // Beside the line before it, not below: a subscript or superscript set on its own.
            let isInline =
                last.page == line.page && abs(gap) < 0.9 * body
                && (!result[result.count - 1].isAside || !isBody(line))
            // A numbered heading in the body size stands closer to its text than a paragraph does.
            let limit = result[result.count - 1].lines.count == 1 && isNumberedHeading(last.text) ? 1.15 : 1.3
            let hasGap = !runsOn && gap > limit * spacing[line.page, default: 1.2 * body]
            let leavesMargin = result[result.count - 1].isMarginal && line.page != last.page
            let breaks = !isInline && (abs(line.size - first.size) > 0.04 * body || hasGap || leavesMargin)
            if !breaks, !isCaption(line.text) {
                result[result.count - 1].lines.append(line)
                continue
            }
        }
        // Headings are larger than the body and stay where they are.
        let isMarginal = line.inMargin && result.last?.lines.last?.page == line.page
        let isAside = line.size < 0.96 * body || isCaption(line.text) || isMarginal
        result.append(
            Block(lines: [line], isAside: isAside, isBody: !isAside && isBody(line), isMarginal: isMarginal))
    }
    return result.filter { !$0.isClutter(body) }
}

/// Where asides cut a sentence of the running text in two, the halves are put together and
/// the asides follow that sentence. An aside between two paragraphs stays in place.
private func inReadingOrder(_ blocks: [Block]) -> [Block] {
    var result: [Block] = []
    var index = 0
    while index < blocks.count {
        var block = blocks[index]
        index += 1
        while block.isBody, block.isOpen,
            let next = blocks[index...].prefix(12).firstIndex(where: \.isBody), resumes(block, blocks[next], next - index)
        {
            block.interruptions.append((blocks[next].lines[0].location, Array(blocks[index..<next])))
            block.lines += blocks[next].lines
            index = next + 1
        }
        result.append(block)
    }
    return result
}

/// Whether `next` carries on the sentence `block` left open. Lowercase is proof enough. A capital
/// ("in which σ denotes" / "ReLU") counts only when asides sit between and the block is no heading.
private func resumes(_ block: Block, _ next: Block, _ between: Int) -> Bool {
    next.lines[0].text.first?.isLowercase == true || (between > 0 && block.lines.count > 2)
}

/// The block's spoken text, with the document offset of each of its UTF-16 units.
private func joined(_ lines: [PDFLine], _ hyphens: Hyphens) -> (units: [UInt16], offsets: [Int]) {
    var units: [UInt16] = []
    var offsets: [Int] = []
    for (index, line) in lines.enumerated() {
        units += Array(line.text.utf16)
        offsets += line.location..<(line.location + line.text.utf16.count)
        guard index + 1 < lines.count, let last = offsets.last else { continue }
        let next = lines[index + 1].text
        let isBroken = line.text.hasSuffix("-") && line.text.dropLast().last.map { $0.isLetter || $0.isNumber } ?? false
        if isBroken, !hyphens.keeps(line.text, next) {
            units.removeLast()
            offsets.removeLast()
        } else if !isBroken {
            units.append(0x20)
            offsets.append(last + 1)
        }
    }
    return (units, offsets)
}

/// Decides whether a hyphen at a line end belongs to the word ("high-level") or not ("impor-tant").
private struct Hyphens {
    private var inDocument: Set<String> = []
    private static let dictionary: Set<String> = {
        let list = (try? String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8)) ?? ""
        return Set(list.lowercased().split(separator: "\n").map(String.init))
    }()

    init(_ lines: [PDFLine]) {
        for line in lines {
            // The first and last word of a line may be halves.
            for word in line.text.lowercased().split(separator: " ").dropFirst().dropLast() {
                inDocument.insert(word.trimmingCharacters(in: .punctuationCharacters))
            }
        }
    }

    func keeps(_ line: String, _ next: String) -> Bool {
        func isPart(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "-" }
        let left = String(line.dropLast().reversed().prefix(while: isPart).reversed()).lowercased()
        let right = String(next.prefix(while: isPart)).lowercased()
        // "post-" + "Newtonian", "152-" + "layer"
        if next.first?.isLowercase != true || left.last?.isLetter != true { return true }
        if inDocument.contains(left + "-" + right) { return true }
        if inDocument.contains(left + right) { return false }
        let before = left.split(separator: "-").last.map(String.init) ?? left
        let after = right.split(separator: "-").first.map(String.init) ?? right
        if Self.isWord(before + after) { return false }
        return before.count > 2 && after.count > 2 && Self.isWord(before) && Self.isWord(after)
    }

    /// The system word list has no inflected forms, so a few endings are tried as well.
    private static func isWord(_ word: String) -> Bool {
        if dictionary.contains(word) { return true }
        return ["s", "es", "d", "ed", "ing", "ly", "r", "er"].contains { ending in
            guard word.hasSuffix(ending), word.count > ending.count + 2 else { return false }
            let stem = String(word.dropLast(ending.count))
            return dictionary.contains(stem) || dictionary.contains(stem + "e")
        }
    }
}
