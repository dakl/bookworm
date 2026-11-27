import AppKit
import Testing

@testable import Bookworm

@MainActor @Test func aSavedDocumentThatDoesNotOpenStopsTheSpinner() {
    _ = NSApplication.shared
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = BookwormModel(library: Library(folder: folder))
    model.open(folder.appending(path: "slow.pdf"))
    #expect(model.isFetching)
    model.reopen(
        SavedDocument(
            id: "no copy of it", title: "Gone", source: URL(string: "https://example.com/gone.pdf")!, position: 0, opened: .now))
    #expect(!model.isFetching)
}
