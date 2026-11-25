import Foundation

/// How a document is read aloud where that differs from how it is written. Kept as edits that quote
/// the document, so each spoken word can be traced back to the place that is highlighted.
struct Script: Codable, Equatable {
    struct Edit: Codable, Equatable {
        let sentence: String  // the whole sentence: a number would move with the next extraction
        let find: String
        let say: String  // empty to leave it out
    }

    var edits: [Edit] = []
    var refused = 0
    var isComplete = false

    var skipped: Int { edits.count { $0.say.isEmpty } }

    /// The sentences with what to say for each.
    func applied(to sentences: [Sentence]) -> [Sentence] {
        let own = Dictionary(grouping: edits, by: \.sentence)
        return sentences.map { sentence in
            var sentence = sentence
            sentence.spoken = own[sentence.text].map { Spoken(sentence.text, $0) }
            return sentence
        }
    }
}

/// What to say for a sentence, and which part of the sentence each character stands for.
struct Spoken: Equatable {
    let text: String
    private let sources: [NSRange]  // one for each UTF-16 unit

    init(_ sentence: String, _ edits: [Script.Edit]) {
        let written = Array(sentence.utf16)
        var changes: [(range: NSRange, say: String)] = []
        for edit in edits {
            let range = place(of: edit.find, in: sentence) { range in
                changes.contains { NSIntersectionRange($0.range, range).length > 0 }
            }
            if let range { changes.append((range, edit.say)) }
        }
        var units: [UInt16] = []
        var sources: [NSRange] = []
        var position = 0
        func keep(to end: Int) {
            while position < end {
                units.append(written[position])
                sources.append(NSRange(location: position, length: 1))
                position += 1
            }
        }
        for (range, say) in changes.sorted(by: { $0.range.location < $1.range.location }) {
            keep(to: range.location)
            position = NSMaxRange(range)
            var say = say
            // A symbol can touch a word: "only≃350" must not become "onlyabout three hundred fifty".
            if let first = say.unicodeScalars.first, isWord(first), isWordUnit(range.location - 1, of: written) { say = " " + say }
            if let last = say.unicodeScalars.last, isWord(last), isWordUnit(position, of: written) { say += " " }
            units += Array(say.utf16)
            sources += Array(repeating: range, count: say.utf16.count)
            // "deep nets [41], but" must not become "deep nets , but".
            let next = position < written.count ? written[position] : 0x20
            if say.isEmpty, units.last == 0x20, next == 0x20 || ",.;:)!?".utf16.contains(next) {
                units.removeLast()
                sources.removeLast()
            }
        }
        keep(to: written.count)
        let text = String(decoding: units, as: UTF16.self)
        let says = text.contains { $0.isLetter || $0.isNumber }
        self.text = says ? text : ""
        self.sources = says ? sources : []
    }

    /// The part of the sentence that a part of `text` stands for.
    func source(_ local: NSRange) -> NSRange {
        guard local.length > 0, NSMaxRange(local) <= sources.count else { return NSRange(location: 0, length: 0) }
        return NSUnionRange(sources[local.location], sources[NSMaxRange(local) - 1])
    }
}

private func isWord(_ scalar: Unicode.Scalar) -> Bool { CharacterSet.alphanumerics.contains(scalar) }

private func isWordUnit(_ index: Int, of units: [UInt16]) -> Bool {
    units.indices.contains(index) && Unicode.Scalar(units[index]).map(isWord) == true
}

/// Where the quote stands on its own, not inside a longer word or number.
func place(of quote: String, in sentence: String, isTaken: (NSRange) -> Bool = { _ in false }) -> NSRange? {
    let text = sentence as NSString
    func isWordUnit(_ index: Int) -> Bool {
        guard index >= 0, index < text.length, let unit = Unicode.Scalar(text.character(at: index)) else { return false }
        return CharacterSet.alphanumerics.contains(unit)
    }
    var rest = NSRange(location: 0, length: text.length)
    while rest.length > 0 {
        let found = text.range(of: quote, options: .literal, range: rest)
        guard found.length > 0 else { return nil }
        let end = NSMaxRange(found)
        let isInside = isWordUnit(found.location) && isWordUnit(found.location - 1) || isWordUnit(end - 1) && isWordUnit(end)
        if !isInside, !isTaken(found) { return found }
        rest = NSRange(location: found.location + 1, length: text.length - found.location - 1)
    }
    return nil
}

/// Reads a reply and keeps the edits that are safe: a model can drop or reword a real sentence.
struct ScriptReader {
    private let sentences: [String]
    private let abstract: Int?  // where the text starts, when it says so
    private let references: Int?

    init(_ sentences: [String]) {
        self.sentences = sentences
        func heading(_ pattern: String) -> Int? {
            sentences.firstIndex {
                $0.count < 30 && $0.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
            }
        }
        abstract = heading(#"^\W*abstract\W*$"#)
        references = heading(#"^[\W\d]*(references|bibliography|works cited)\W*$"#)
    }

    private struct Line: Decodable {
        let n: Int
        var find: String?
        var say: String?
        var skip: String?
    }

    /// Edits for the sentences in `part`, and how many lines were refused.
    func read(_ reply: String, part: Range<Int>) -> (edits: [Script.Edit], refused: Int) {
        var edits: [Script.Edit] = []
        var refused = 0
        for text in reply.split(whereSeparator: \.isNewline) where text.trimmingCharacters(in: .whitespaces).hasPrefix("{") {
            guard let line = try? JSONDecoder().decode(Line.self, from: Data(text.utf8)), part.contains(line.n),
                let edit = edit(line)
            else {
                refused += 1
                continue
            }
            edits.append(edit)
        }
        return (edits, refused)
    }

    /// Now and then a reply stops after a few lines: most of the sentences with a number have no line.
    func isThin(_ reply: String, part: Range<Int>) -> Bool {
        let done = Set(reply.split(whereSeparator: \.isNewline).compactMap { try? JSONDecoder().decode(Line.self, from: Data($0.utf8)).n })
        let needed = part.filter { sentences[$0].contains(where: \.isNumber) }
        return needed.count >= 10 && needed.count(where: done.contains) * 2 < needed.count
    }

    private func edit(_ line: Line) -> Script.Edit? {
        let sentence = sentences[line.n]
        if let reason = line.skip {
            return canSkip(line.n, reason) ? Script.Edit(sentence: sentence, find: sentence, say: "") : nil
        }
        guard let find = line.find, let say = line.say, !find.isEmpty, place(of: find, in: sentence) != nil,
            say.isEmpty ? isCitation(find) || isAuthors(find) : canSay(say, for: find)
        else { return nil }
        return Script.Edit(sentence: sentence, find: find, say: say)
    }

    private func canSkip(_ n: Int, _ reason: String) -> Bool {
        let sentence = sentences[n]
        let words = sentence.split(separator: " ")
        switch reason {
        case "reference":
            if let references { return n >= references }
            // Without a heading: an entry has a number, or is a piece such as "Phys. Rev." near the end.
            return sentence.contains(where: \.isNumber) || (sentence.count < 30 && n * 2 > sentences.count)
        case "author":
            // The page can run the authors into the first sentence. A title has small words too, but few names do.
            let small = words.count { Self.proseWords.contains($0.lowercased()) || $0 == "a" }
            if n == abstract || small >= 3 && (sentence.contains("@") || small * 4 >= words.count) { return false }
            if let abstract { if n < abstract { return true } }
            let names = words.count { $0.first?.isUppercase == true || $0.contains("@") || $0.contains(where: \.isNumber) }
            return names * 2 >= words.count
        case "table":
            // A sentence that the page ran together with a table has the small words of prose.
            let small = Set(words.map { $0.lowercased() }).intersection(Self.proseWords)
            if small.count >= 4 { return false }
            let numbers = words.count { $0.contains(where: \.isNumber) || !$0.contains(where: \.isLetter) }
            let isProse = words.count >= 8 && sentence.trimmingCharacters(in: .whitespaces).last.map { ".!?".contains($0) } == true
            return !isProse || numbers * 3 >= words.count
        default: return false
        }
    }

    private static let proseWords: Set<String> = [
        "the", "of", "to", "in", "and", "is", "are", "we", "our", "that", "for", "with", "as", "on", "by", "from", "this",
    ]

    /// Names with an address, in front of a sentence that they run into.
    private func isAuthors(_ text: String) -> Bool {
        text.contains("@") && text.split(separator: " ").count { Self.proseWords.contains($0.lowercased()) } < 3
    }

    /// In brackets, or with no words at all, such as a raised "12,13".
    private func isCitation(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: " ,;"))
        guard let first = trimmed.first, let last = trimmed.last else { return false }
        if !trimmed.contains(where: \.isLetter) { return true }
        // A remark in brackets is part of the text; a citation has a year or only numbers.
        return "([".contains(first) && ")]".contains(last) && trimmed.contains(where: \.isNumber) && trimmed.count < 200
    }

    /// Numbers, symbols, short forms and broken words may be said in another way; plain words may not.
    private func canSay(_ say: String, for find: String) -> Bool {
        func letters(_ text: some StringProtocol) -> String { text.lowercased().filter(\.isLetter) }
        if letters(say) == letters(find) { return true }  // a broken word put together, or a symbol dropped
        guard say.count < 6 * find.count + 30, find.count < 200 else { return false }
        let words = find.split(separator: " ")
        let plain = words.filter(isPlainWord)
        // An equation can have a word or two in it, as in "where x = 2".
        if plain.count * 2 < words.count { return true }
        // "Figure 1" may become "figure one": the plain words are all still there, in order.
        var spoken = say.split { $0 == " " || $0 == "-" }.map(letters)[...]
        return plain.count < words.count
            && plain.flatMap { $0.split(separator: "-") }.map(letters).allSatisfy { word in
                guard let index = spoken.firstIndex(of: word) else { return false }
                spoken = spoken[(index + 1)...]
                return true
            }
    }

    private static let shortWords = Set(
        "ah am an as at be by do go he hi if in is it me my no of oh ok on or so to up us we".split(separator: " ").map(String.init))

    private func isPlainWord(_ word: Substring) -> Bool {
        let core = word.trimmingCharacters(in: CharacterSet(charactersIn: ",;:!?()[]“”\"'‘’."))
        guard core.count > 1, core.allSatisfy({ $0.isLetter || $0 == "-" || $0 == "’" }) else { return false }
        if word.hasSuffix("."), core.count <= 5 { return false }  // "Fig."
        if core.count == 2, !Self.shortWords.contains(core.lowercased()) { return false }  // "Hz", or a symbol such as "dk"
        if core.unicodeScalars.contains(where: { !$0.isASCII && CharacterSet.letters.contains($0) && !isLatin($0) }) { return false }
        return core.dropFirst().allSatisfy { $0.isLowercase || $0 == "-" || $0 == "’" }  // "GPUs" and "VGG" are short forms
    }

    private func isLatin(_ scalar: Unicode.Scalar) -> Bool { scalar.value < 0x250 }
}
