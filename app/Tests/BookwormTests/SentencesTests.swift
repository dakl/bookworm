import Foundation
import Testing

@testable import Bookworm

@Test func sentenceRangesPointAtTheirOwnText() {
    let text = "A heading\n\nFirst “one” 🎉 here. Second one?\n—\nLast"
    let found = sentences(in: text)
    #expect(
        found.map { $0.text.trimmingCharacters(in: .whitespaces) } == [
            "A heading", "First “one” 🎉 here.", "Second one?", "Last",
        ])
    for sentence in found { #expect((text as NSString).substring(with: sentence.range) == sentence.text) }
}

@Test func onlyAWholeStringIsAWebAddress() {
    #expect(webAddress(" https://example.com/a?b=c ")?.absoluteString == "https://example.com/a?b=c")
    #expect(webAddress("example.com/a")?.absoluteString == "https://example.com/a")
    #expect(webAddress("See https://example.com") == nil)
    #expect(webAddress("Hello") == nil)
    #expect(webAddress("file:///etc/passwd") == nil)
}

@Test func wordHoldsThroughTheGapAfterIt() {
    let words = [
        Word(range: NSRange(location: 0, length: 3), start: 0.3, end: 0.5),
        Word(range: NSRange(location: 4, length: 3), start: 0.8, end: 1.0),
    ]
    #expect(word(at: 0, in: words) == words[0])
    #expect(word(at: 0.6, in: words) == words[0])
    #expect(word(at: 0.8, in: words) == words[1])
    #expect(word(at: 9, in: words) == words[1])
}
