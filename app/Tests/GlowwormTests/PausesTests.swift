import Foundation
import Testing

@testable import Glowworm

@Test func theLastSentenceOfEachParagraphEndsIt() {
    let found = sentences(in: "A heading\n\nOne. Two?\nThree.")
    #expect(found.map(\.endsParagraph) == [true, false, true, true])
}

@Test func theGapFollowsTheKindOfBreak() {
    let pauses = Pauses(isShaped: true, sentence: 0.2, paragraph: 0.5, longerAfterQuestions: true)
    func gap(_ text: String, paragraph: Bool = false) -> Double {
        var sentence = Sentence(text: text, range: NSRange(location: 0, length: text.utf16.count))
        sentence.endsParagraph = paragraph
        return pauses.gap(after: sentence)
    }
    #expect(gap("It rained.") == 0.2)
    #expect(gap("It rained.", paragraph: true) == 0.5)
    #expect(gap("Did it rain?") == 0.4)
    #expect(gap("“It rained!” ") == 0.4)
    #expect(gap("And then…", paragraph: true) == 1.0)
    var plain = pauses
    plain.longerAfterQuestions = false
    #expect(plain.gap(after: Sentence(text: "Why?", range: NSRange(location: 0, length: 4))) == 0.2)
}

@Test func aPauseShrinksLessThanTheSpeech() {
    #expect(Pauses.heard(0.3, rate: 1) == 0.3)
    let fast = Pauses.heard(0.3, rate: 2)
    #expect(fast > 0.15 && fast < 0.3)
}

@Test func speechIsFoundBetweenTheSilences() {
    let rate = 1000.0
    let samples =
        [Float](repeating: 0.001, count: 300) + [Float](repeating: 0.5, count: 400)
        + [Float](repeating: 0, count: 300)
    #expect(Pauses.speech(in: samples, sampleRate: rate) == 280..<750)
    let silent = [Float](repeating: 0, count: 10)
    #expect(Pauses.speech(in: silent, sampleRate: rate) == 0..<10)
}

@Test func fadedEdgesStartAndEndAtZero() {
    var samples = [Float](repeating: 1, count: 100)
    samples.withUnsafeMutableBufferPointer { Pauses.fadeEdges($0.baseAddress!, count: 100, sampleRate: 1000) }
    #expect(samples.first == 0 && samples.last == 0 && samples[50] == 1)
}
