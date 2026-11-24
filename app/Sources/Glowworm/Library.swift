import CryptoKit
import Foundation

struct SavedDocument: Codable, Equatable, Identifiable {
    let id: String  // hash of the content, so a moved or re-downloaded file keeps its place
    var title: String
    var source: URL  // a file, or the web address it came from
    var position: Int  // document offset to read on from
    var opened: Date
}

/// Where each document was left. Web pages and web PDFs are kept as copies; local PDFs are not.
final class Library {
    private(set) var documents: [SavedDocument] = []  // newest first
    private let folder: URL
    private static let limit = 50

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let data = try? Data(contentsOf: index) else { return }
        do { documents = try JSONDecoder().decode([SavedDocument].self, from: data) } catch {
            // Never write over a file this version cannot read.
            try? FileManager.default.moveItem(at: index, to: folder.appending(path: "library-unreadable-\(UUID()).json"))
        }
    }

    static var standard: Library {
        let name = Bundle.main.bundleIdentifier ?? "local.glowworm"
        return Library(folder: URL.applicationSupportDirectory.appending(path: name))
    }

    static func id(of content: Data) -> String {
        SHA256.hash(data: content).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Records that the document was opened, and returns the place to read on from.
    func open(_ content: Data, title: String, source: URL) -> SavedDocument {
        let id = Self.id(of: content)
        let position = documents.first { $0.id == id }?.position ?? 0
        let document = SavedDocument(id: id, title: title, source: source, position: position, opened: .now)
        documents.removeAll { $0.id == id }
        documents.insert(document, at: 0)
        if !source.isFileURL { try? content.write(to: copy(id)) }
        for old in documents.dropFirst(Self.limit) { try? FileManager.default.removeItem(at: copy(old.id)) }
        documents = Array(documents.prefix(Self.limit))
        save()
        return document
    }

    func move(_ id: String, to position: Int) {
        guard let place = documents.firstIndex(where: { $0.id == id }), documents[place].position != position else { return }
        documents[place].position = position
        save()
    }

    func content(of document: SavedDocument) throws -> Data {
        try Data(contentsOf: document.source.isFileURL ? document.source : copy(document.id))
    }

    private var index: URL { folder.appending(path: "library.json") }
    private func copy(_ id: String) -> URL { folder.appending(path: id) }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        try? encoder.encode(documents).write(to: index, options: .atomic)
    }
}
