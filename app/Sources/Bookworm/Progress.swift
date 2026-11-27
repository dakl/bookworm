import Foundation

/// How far through the document a place is, counted in spoken characters. Reading order is not
/// page order in a PDF, so this goes by sentence and not by document offset.
struct Progress {
    private var starts: [Int] = []  // spoken characters before each sentence
    private(set) var total = 0

    init(_ sentences: [Sentence] = []) {
        for sentence in sentences {
            starts.append(total)
            total += sentence.speech.utf16.count
        }
    }

    /// 0 at the start, 1 at the end. `character` is a document offset inside `sentence`, if known.
    func fraction(sentence index: Int, of sentences: [Sentence], character: Int?) -> Double {
        guard total > 0 else { return 0 }
        guard index < starts.count else { return 1 }
        var spoken = starts[index]
        if let character, sentences[index].range.contains(character) {
            let offsets = sentences[index].offsets
            let place = offsets.map { $0.firstIndex { $0 >= character } ?? 0 } ?? character - sentences[index].range.location
            let written = max(sentences[index].text.utf16.count, 1)
            spoken += place * sentences[index].speech.utf16.count / written
        }
        return Double(spoken) / Double(total)
    }

    /// The sentence at `fraction`, for a drag of the progress bar.
    func sentence(at fraction: Double) -> Int {
        starts.lastIndex { Double($0) <= fraction * Double(total) } ?? 0
    }
}

/// `seconds` is how long the whole document takes.
func progressLabel(_ fraction: Double, _ seconds: Double) -> String {
    fraction >= 1 ? "Finished" : timeLeft((1 - fraction) * seconds)
}

func timeLeft(_ seconds: Double) -> String {
    let minutes = Int((seconds / 60).rounded())
    if minutes < 1 { return "Under 1 min left" }
    if minutes < 60 { return "\(minutes) min left" }
    return "\(minutes / 60) h \(minutes % 60) min left"
}

/// Where `query` is spoken, as document ranges in reading order.
func matches(of query: String, in sentences: [Sentence]) -> [NSRange] {
    guard !query.isEmpty else { return [] }
    var found: [NSRange] = []
    for sentence in sentences {
        let text = sentence.text as NSString
        var rest = NSRange(location: 0, length: text.length)
        while rest.length > 0 {
            let match = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: rest)
            guard match.length > 0 else { break }
            found.append(sentence.documentRange(match))
            rest = NSRange(location: NSMaxRange(match), length: text.length - NSMaxRange(match))
        }
    }
    return found
}
