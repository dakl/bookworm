import Foundation

/// The silence between sentences, set by the kind of break instead of left to the model.
struct Pauses: Codable, Equatable {
    var isShaped = true
    var sentence = 0.15  // seconds at normal speed
    var paragraph = 0.3
    var longerAfterQuestions = true  // twice as long after ? ! …

    static let key = "pauses"
    static var saved: Pauses {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Pauses.self, from: $0) } ?? Pauses()
    }
    func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key) }

    /// Seconds of silence after `sentence` at normal speed.
    func gap(after sentence: Sentence) -> Double {
        let base = sentence.endsParagraph ? paragraph : self.sentence
        let closers = CharacterSet(charactersIn: "\"'”’»)]").union(.whitespacesAndNewlines)
        let end = sentence.speech.trimmingCharacters(in: closers).last
        return longerAfterQuestions && ["?", "!", "…"].contains(end) ? 2 * base : base
    }

    /// The gap as heard at `rate`. It shrinks less than the speech, so fast reading still has room to breathe.
    static func heard(_ gap: Double, rate: Double) -> Double { gap / pow(rate, 0.6) }

    /// The samples that hold speech, with 20 ms before and 50 ms after. The models leave about
    /// 0.25 s of silence at each end, and their word times do not mark where the sound stops.
    static func speech(in samples: [Float], sampleRate: Double) -> Range<Int> {
        let threshold: Float = 0.005  // -46 dBFS
        guard let first = samples.firstIndex(where: { abs($0) > threshold }),
            let last = samples.lastIndex(where: { abs($0) > threshold })
        else { return samples.indices }
        return max(0, first - Int(0.02 * sampleRate))..<min(samples.count, last + 1 + Int(0.05 * sampleRate))
    }

    /// Fades the first and last 5 ms, so that a cut in the sound does not click.
    static func fadeEdges(_ samples: UnsafeMutablePointer<Float>, count: Int, sampleRate: Double) {
        let length = min(Int(0.005 * sampleRate), count / 2)
        for index in 0..<length {
            let gain = Float(index) / Float(length)
            samples[index] *= gain
            samples[count - 1 - index] *= gain
        }
    }
}
