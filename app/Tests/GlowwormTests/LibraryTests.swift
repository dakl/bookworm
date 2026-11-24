import Foundation
import Testing

@testable import Glowworm

@Test func aDocumentKeepsItsPlaceAcrossLaunches() throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let page = Data("text".utf8)
    let web = URL(string: "https://example.com")!
    let first = Library(folder: folder)
    #expect(first.open(page, title: "A", source: web).position == 0)
    first.move(Library.id(of: page), to: 42)

    let second = Library(folder: folder)
    #expect(try second.content(of: second.documents[0]) == page)
    #expect(second.open(Data("other".utf8), title: "B", source: web).position == 0)
    #expect(second.open(page, title: "A", source: web).position == 42)
    #expect(second.documents.map(\.title) == ["A", "B"])
}

@Test func anUnreadableLibraryIsSetAsideNotLost() throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("not json".utf8).write(to: folder.appending(path: "library.json"))
    #expect(Library(folder: folder).documents.isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path()).contains { $0.hasPrefix("library-unreadable") })
}
