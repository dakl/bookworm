import Foundation
import NaturalLanguage

struct Sentence: Equatable {
    let text: String  // what is spoken
    let range: NSRange  // in the document, first character to last
    /// Document offset of each UTF-16 unit of `text`, when the spoken text skips parts of the
    /// document (a PDF's line-end hyphens and page headers). Nil when it is a plain slice.
    var offsets: [Int]?

    /// The document range of a range of `text`.
    func documentRange(_ local: NSRange) -> NSRange {
        guard let offsets else { return NSRange(location: range.location + local.location, length: local.length) }
        guard local.length > 0, NSMaxRange(local) <= offsets.count else { return NSRange(location: range.location, length: 0) }
        let start = offsets[local.location]
        return NSRange(location: start, length: offsets[NSMaxRange(local) - 1] + 1 - start)
    }

    /// The document ranges that are spoken, without the skipped parts.
    var pieces: [NSRange] {
        guard let offsets, let first = offsets.first else { return [range] }
        var result: [NSRange] = []
        var start = first
        var last = first
        for offset in offsets.dropFirst() {
            if offset > last + 3 {  // more than a hyphen and a line break
                result.append(NSRange(location: start, length: last + 1 - start))
                start = offset
            }
            last = offset
        }
        return result + [NSRange(location: start, length: last + 1 - start)]
    }
}

/// Splits by paragraph first, so a heading with no full stop does not run into
/// the text below it. Lines with nothing to say are dropped.
func sentences(in text: String) -> [Sentence] {
    var result: [Sentence] = []
    text.enumerateSubstrings(in: text.startIndex..., options: .byParagraphs) { paragraph, range, _, _ in
        guard let paragraph else { return }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = paragraph
        let offset = NSRange(range, in: text).location
        tokenizer.enumerateTokens(in: paragraph.startIndex..<paragraph.endIndex) { token, _ in
            let sentence = String(paragraph[token])
            if sentence.contains(where: { $0.isLetter || $0.isNumber }) {
                var found = NSRange(token, in: paragraph)
                found.location += offset
                result.append(Sentence(text: sentence, range: found))
            }
            return true
        }
    }
    return result
}

/// The whole string as a web address, or nil when it is anything else.
func webAddress(_ string: String) -> URL? {
    let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
    let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed
    guard let url = URL(string: candidate), let host = url.host(), host.contains("."),
        url.scheme == "https" || url.scheme == "http"
    else { return nil }
    return url
}

struct Word: Equatable {
    let range: NSRange  // in the whole document
    let start: Double
    let end: Double
}

/// The word being spoken at `time`. Between two words it stays on the first.
func word(at time: Double, in words: [Word]) -> Word? {
    words.last { $0.start <= time } ?? words.first
}
