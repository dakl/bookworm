import Foundation
import Testing

@testable import Glowworm

private let text = "One two. Three four five.\n\nSix seven."
private let found = sentences(in: text)

@Test func progressCountsSpokenCharacters() {
    let progress = Progress(found)
    #expect(progress.fraction(sentence: 0, of: found, character: nil) == 0)
    #expect(progress.fraction(sentence: found.count, of: found, character: nil) == 1)
    let inside = progress.fraction(sentence: 1, of: found, character: found[1].range.location + 6)
    #expect(inside > progress.fraction(sentence: 1, of: found, character: nil))
    // A word of the sentence before must not count.
    #expect(progress.fraction(sentence: 2, of: found, character: 0) == progress.fraction(sentence: 2, of: found, character: nil))
    for index in found.indices {
        #expect(progress.sentence(at: progress.fraction(sentence: index, of: found, character: nil)) == index)
    }
    #expect(progress.sentence(at: 1) == found.count - 1)
    #expect(Progress().fraction(sentence: 0, of: [], character: nil) == 0)
}

@Test func progressInASentenceWithSkippedParts() {
    // "ab" at 10, then a skipped page header, then "cd" at 50.
    let sentence = Sentence(text: "abcd", range: NSRange(location: 10, length: 42), offsets: [10, 11, 50, 51])
    #expect(Progress([sentence]).fraction(sentence: 0, of: [sentence], character: 50) == 0.5)
    #expect(matches(of: "BC", in: [sentence]) == [NSRange(location: 11, length: 40)])
}

@Test func findsEveryMatchInWhatIsSpoken() {
    let ranges = matches(of: "e", in: found)
    #expect(ranges.map { (text as NSString).substring(with: $0) } == Array(repeating: "e", count: ranges.count))
    #expect(ranges.count == text.filter { $0 == "e" }.count)
    #expect(matches(of: "SEVEN", in: found).count == 1)
    #expect(matches(of: "", in: found).isEmpty)
    #expect(matches(of: "eight", in: found).isEmpty)
}

@Test func timeLeftIsInMinutesAndHours() {
    #expect(timeLeft(10) == "Under 1 min left")
    #expect(timeLeft(125) == "2 min left")
    #expect(timeLeft(3 * 3600 + 600) == "3 h 10 min left")
}
