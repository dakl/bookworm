import Foundation
import NaturalLanguage

struct Sentence: Equatable {
    let range: NSRange
    let text: String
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
                result.append(Sentence(range: found, text: sentence))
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
