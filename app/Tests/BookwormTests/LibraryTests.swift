import Foundation
import Testing

@testable import Bookworm

private func temporaryFolder() -> URL { URL.temporaryDirectory.appending(path: "Library \(UUID().uuidString)") }

private func json(_ url: URL) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
}

@Test func aDocumentKeepsItsPlaceAndScriptInItsOwnFolder() throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let page = Data("text".utf8)
    let web = URL(string: "https://example.com")!
    let first = Library(folder: folder, device: "Mac")
    let opened = first.open(page, title: "A", source: web)
    #expect(opened.position == 0)
    first.move(opened.id, to: 42, fraction: 0.5, seconds: 90)
    first.save(Script(), of: opened.id)

    let place = folder.appending(path: opened.id)
    #expect(UUID(uuidString: opened.id) != nil)
    #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "library.json").path(percentEncoded: false)))
    #expect(try Data(contentsOf: place.appending(path: "original.html")) == page)
    let document = try json(place.appending(path: "document.json"))
    #expect(document["title"] as? String == "A")
    #expect(document["kind"] as? String == "html")
    #expect(document["source"] as? String == "https://example.com")
    #expect(document["firstHash"] as? String == Library.id(of: page))
    let position = try json(place.appending(path: "positions/Mac.json"))
    #expect(position["character"] as? Int == 42)
    #expect(position["device"] as? String == "Mac")

    let second = Library(folder: folder, device: "Mac")
    #expect(try second.content(of: second.documents[0]) == page)
    #expect(second.script(of: opened.id) != nil)
    #expect(second.documents[0].fraction == 0.5)
    #expect(second.open(Data("other".utf8), title: "B", source: web).position == 0)
    #expect(second.open(page, title: "A", source: web) == second.documents[0])
    #expect(second.documents.map(\.title) == ["A", "B"])
    #expect(second.documents[0].position == 42)
}

@Test func theNewestPlaceOfAnyDeviceIsWhereReadingGoesOn() throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let mac = Library(folder: folder, device: "Mac")
    let id = mac.open(Data("text".utf8), title: "A", source: URL(string: "https://example.com")!).id
    mac.move(id, to: 10, fraction: 0.1, seconds: 90)
    let phone = #"{"character": 70, "fraction": 0.7, "updated": "2999-01-01T00:00:00Z", "device": "iPhone"}"#
    try Data(phone.utf8).write(to: folder.appending(path: "\(id)/positions/iPhone.json"))

    let again = Library(folder: folder, device: "Mac")
    #expect(again.documents[0].position == 70)
    again.move(id, to: 80, fraction: 0.8, seconds: 90)
    // The Mac writes only its own file.
    #expect(try json(folder.appending(path: "\(id)/positions/iPhone.json"))["character"] as? Int == 70)
    #expect(try json(folder.appending(path: "\(id)/positions/Mac.json"))["character"] as? Int == 80)
}

@Test func aFileOpenedAgainFindsItsHighlightedCopy() throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let before = Data("%PDF one".utf8)
    let after = Data("%PDF one, highlighted".utf8)
    let file = URL(filePath: "/tmp/paper.pdf")
    let library = Library(folder: folder, device: "Mac")
    let opened = library.open(before, title: "A", source: file)
    let copy = try #require(library.original(of: opened.id))
    #expect(copy.lastPathComponent == "original.pdf")
    #expect(copy.path(percentEncoded: false).hasPrefix(folder.path(percentEncoded: false)))
    try after.write(to: copy)
    library.rehash(opened.id, content: after)

    let again = Library(folder: folder, device: "Mac")
    #expect(again.known(before)?.id == opened.id)  // the file in Downloads, as first opened
    #expect(again.known(after)?.id == opened.id)  // the copy, as it is now
    #expect(again.known(Data("%PDF two".utf8)) == nil)
    #expect(try again.content(of: try #require(again.known(before))) == after)
    #expect(again.open(after, title: "A", source: file).id == opened.id)
    #expect(again.documents.count == 1)
}

@Test func anOldLibraryIsMovedInAndSetAside() throws {
    let root = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let old = root.appending(path: "local.bookworm")
    try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
    let pdf = Data("%PDF local".utf8)
    let local = root.appending(path: "paper.pdf")
    try pdf.write(to: local)
    try Data("page".utf8).write(to: old.appending(path: "webid"))
    try JSONEncoder().encode(Script()).write(to: old.appending(path: "webid.script.json"))
    let list = """
        [{"id":"webid","title":"Web","source":"https://example.com","position":7,"opened":0,"fraction":0.25,"seconds":60},
         {"id":"\(Library.id(of: pdf))","title":"Paper","source":"\(local.absoluteString)","position":3,"opened":10},
         {"id":"goneid","title":"Gone","source":"file:///nowhere/gone.pdf","position":5,"opened":20}]
        """
    try Data(list.utf8).write(to: old.appending(path: "library.json"))

    let library = Library.open(root.appending(path: "Bookworm"), migrating: old, device: "Mac")
    #expect(!FileManager.default.fileExists(atPath: old.path(percentEncoded: false)))
    #expect(
        FileManager.default.fileExists(
            atPath: root.appending(path: "local.bookworm-before-icloud/library.json").path(percentEncoded: false)))
    #expect(library.documents.map(\.title) == ["Gone", "Paper", "Web"])

    let web = try #require(library.documents.first { $0.title == "Web" })
    #expect(web.position == 7)
    #expect(web.fraction == 0.25)
    #expect(try library.content(of: web) == Data("page".utf8))
    #expect(library.script(of: web.id) != nil)
    #expect(library.known(Data("page".utf8))?.id == web.id)

    let paper = try #require(library.documents.first { $0.title == "Paper" })
    #expect(try library.content(of: paper) == pdf)
    #expect(library.known(pdf)?.id == paper.id)

    // Its local PDF had disappeared, so it is kept without a copy and cannot be opened.
    let gone = try #require(library.documents.first { $0.title == "Gone" })
    #expect(library.original(of: gone.id) == nil)
    #expect(throws: EngineError.self) { try library.content(of: gone) }
    #expect(gone.position == 5)

    // On the next launch there is nothing left to move.
    #expect(Library.open(root.appending(path: "Bookworm"), migrating: old, device: "Mac").documents.count == 3)
}

@Test func withoutICloudTheOldFolderBecomesTheNewLibrary() throws {
    let root = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let old = root.appending(path: "local.bookworm")
    try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
    try Data("page".utf8).write(to: old.appending(path: "webid"))
    let list = #"[{"id":"webid","title":"Web","source":"https://example.com","position":7,"opened":0}]"#
    try Data(list.utf8).write(to: old.appending(path: "library.json"))

    let library = Library.open(old, migrating: old, device: "Mac")
    #expect(library.documents.map(\.position) == [7])
    #expect(!FileManager.default.fileExists(atPath: old.appending(path: "library.json").path(percentEncoded: false)))
    #expect(Library(folder: old, device: "Mac").documents.count == 1)
}

@Test func anUnreadableOldLibraryIsSetAsideNotLost() throws {
    let root = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let old = root.appending(path: "local.bookworm")
    try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
    try Data("not json".utf8).write(to: old.appending(path: "library.json"))
    #expect(Library.open(root.appending(path: "Bookworm"), migrating: old, device: "Mac").documents.isEmpty)
    #expect(
        FileManager.default.fileExists(
            atPath: root.appending(path: "local.bookworm-before-icloud/library.json").path(percentEncoded: false)))
}

@Test func aRemovedDocumentGoesToTheTrash() throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = Library(folder: folder, device: "Mac")
    let kept = library.open(Data("one".utf8), title: "A", source: URL(string: "https://example.com/a")!)
    let removed = library.open(Data("two".utf8), title: "B", source: URL(string: "https://example.com/b")!)

    let trashed = try #require(try library.remove(removed.id))
    defer { try? FileManager.default.removeItem(at: trashed) }
    #expect(FileManager.default.fileExists(atPath: trashed.appending(path: "document.json").path(percentEncoded: false)))
    #expect(!FileManager.default.fileExists(atPath: folder.appending(path: removed.id).path(percentEncoded: false)))
    #expect(library.documents.map(\.id) == [kept.id])
    #expect(Library(folder: folder, device: "Mac").documents.map(\.id) == [kept.id])
}
