import Foundation
import Testing

@testable import Bookworm

private let paper = [
    "A. Author, B. Author", "Abstract", "Residual nets reach 3.57% error [41], which won.",
    "As Lindquist (2004) showed, it holds (see the remark).", "Conv 3 × 3 64", "ofthe network", "We like this a lot.",
    "References", "[1] C. M. Bishop. Pattern recognition.",
]

private func read(_ reply: String) -> (edits: [Script.Edit], refused: Int) {
    ScriptReader(paper).read(reply, part: 0..<paper.count)
}

@Test func aScriptSaysNumbersAndLeavesOutCitations() throws {
    let edits = read(
        #"""
        {"n": 2, "find": "3.57%", "say": "three point five seven percent"}
        {"n": 2, "find": "[41]", "say": ""}
        """#
    ).edits
    let spoken = Spoken(paper[2], edits)
    #expect(spoken.text == "Residual nets reach three point five seven percent error, which won.")
    // Every spoken word lights the written words it stands for.
    func written(_ word: String) -> String {
        (paper[2] as NSString).substring(with: spoken.source((spoken.text as NSString).range(of: word)))
    }
    #expect(written("five") == "3.57%")
    #expect(written("error") == "error")
    #expect(written("which won.") == "which won.")
}

@Test func aScriptMayOnlyLeaveOutWhatIsNotText() {
    #expect(read(#"{"n": 0, "skip": "author"}"#).edits.count == 1)
    #expect(read(#"{"n": 4, "skip": "table"}"#).edits.count == 1)
    #expect(read(#"{"n": 8, "skip": "reference"}"#).edits.count == 1)
    #expect(read(#"{"n": 3, "find": "(2004)", "say": ""}"#).edits.count == 1)
    for reply in [
        #"{"n": 6, "skip": "author"}"#, #"{"n": 6, "skip": "reference"}"#, #"{"n": 6, "skip": "boring"}"#,
        #"{"n": 3, "find": "(see the remark)", "say": ""}"#, #"{"n": 6, "find": "like this", "say": ""}"#,
    ] {
        #expect(read(reply).edits.isEmpty && read(reply).refused == 1)
    }
}

@Test func aScriptMayNotChangePlainWords() {
    #expect(read(#"{"n": 5, "find": "ofthe", "say": "of the"}"#).edits.count == 1)
    for reply in [
        #"{"n": 6, "find": "like", "say": "love"}"#, #"{"n": 6, "find": "We like this a lot.", "say": "Good."}"#,
        #"{"n": 2, "find": "not there", "say": "x"}"#, #"{"n": 2, "find": "5", "say": "five"}"#,
        #"{"n": 99, "find": "x", "say": "y"}"#, "{broken",
    ] {
        #expect(read(reply).edits.isEmpty && read(reply).refused == 1)
    }
}

@Test func aSentenceThatIsLeftOutHasNothingToSay() {
    let edits = read(#"{"n": 8, "skip": "reference"}"#).edits
    let sentence = Sentence(text: paper[8], range: NSRange(location: 0, length: paper[8].utf16.count))
    #expect(Script(edits: edits).applied(to: [sentence])[0].speech.isEmpty)
    #expect(Spoken("Nothing here [4].", [.init(sentence: "", find: "[4]", say: "")]).text == "Nothing here.")
}

@Test func aQuoteMayHoldPlainWordsThatAreStillSaid() {
    let text = ["Figure 1 shows 3.6 billion steps at 75 Hz, with mean 0 and variance dk."]
    func count(_ find: String, _ say: String) -> Int {
        ScriptReader(text).read(#"{"n": 0, "find": "\#(find)", "say": "\#(say)"}"#, part: 0..<1).edits.count
    }
    #expect(count("Figure 1", "Figure one") == 1)
    #expect(count("3.6 billion", "three point six billion") == 1)
    #expect(count("75 Hz", "seventy-five hertz") == 1)
    #expect(count("mean 0 and variance dk", "mean zero and variance d k") == 1)
    #expect(count("3.6 billion", "three point six million") == 0)
    #expect(count("shows 3.6 billion steps", "three point six billion steps") == 0)
}

@Test func proseThatRanIntoATableIsNotLeftOut() {
    let text = ["To evaluate the importance of the parts we varied our model in 4 ways 512 2048 8 64 64 0.1 0.1 25.8 65."]
    #expect(ScriptReader(text).read(#"{"n": 0, "skip": "table"}"#, part: 0..<1).refused == 1)
}

@Test func aSymbolThatTouchesAWordGetsASpace() {
    let text = "It is only≃350 km."
    let edits = ScriptReader([text]).read(#"{"n": 0, "find": "≃350 km", "say": "about three hundred fifty kilometers"}"#, part: 0..<1).edits
    #expect(Spoken(text, edits).text == "It is only about three hundred fifty kilometers.")
}

@Test func authorsThatRunIntoASentenceLeaveTheSentence() {
    let text = [
        "Observation of Gravitational Waves from a Merger",
        "Ann Lee Bo Ek {ann,bo}@example.org In this paper, we present a model that reads text.",
        "Ann Lee, University of Uppsala", "Abstract",
    ]
    func count(_ reply: String) -> Int { ScriptReader(text).read(reply, part: 0..<4).edits.count }
    #expect(count(#"{"n": 0, "skip": "author"}"#) == 0)
    #expect(count(#"{"n": 1, "skip": "author"}"#) == 0)
    #expect(count(#"{"n": 2, "skip": "author"}"#) == 1)
    #expect(count(#"{"n": 3, "skip": "author"}"#) == 0)
    #expect(count(#"{"n": 1, "find": "Ann Lee Bo Ek {ann,bo}@example.org", "say": ""}"#) == 1)
}

@Test func aReplyThatStopsEarlyIsSeen() {
    let reader = ScriptReader((0..<20).map { "It is \($0) m." })
    let full = (0..<20).map { #"{"n": \#($0), "find": "\#($0)", "say": "x"}"# }.joined(separator: "\n")
    #expect(!reader.isThin(full, part: 0..<20))
    #expect(reader.isThin(#"{"n": 0, "skip": "none"}"#, part: 0..<20))
}
