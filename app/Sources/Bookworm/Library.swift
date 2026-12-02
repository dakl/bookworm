import CryptoKit
import Foundation
import SystemConfiguration

/// A document as the sidebar shows it. Before the iCloud layout, `library.json` held a list of these.
struct SavedDocument: Codable, Equatable, Identifiable {
    let id: String  // the name of its folder; in an old `library.json`, the hash of its content
    var title: String
    var source: URL  // a file, or the web address it came from
    var position: Int  // document offset to read on from
    var opened: Date
    // Added later, so an older library has neither.
    var fraction: Double?  // how much has been read
    var seconds: Double?  // how long all of it takes at normal speed
}

/// `<uuid>/document.json`.
private struct DocumentFile: Codable {
    var title: String
    var kind: String  // "pdf" or "html", the extension of `original.*`
    var source: URL
    var firstHash: String  // of the file as first opened, so opening it again finds this document
    var hash: String  // of `original.*` now, after any highlights
    var opened: Date
}

/// `<uuid>/positions/<device>.json`. Each device writes only its own.
private struct PositionFile: Codable {
    var sentence: Int?  // into the phone audio's sentences, which do not exist yet
    var character: Int
    var fraction: Double?
    var seconds: Double?
    var updated: Date
    var device: String
}

/// One folder per document, named by a uuid that never changes. Every document is kept,
/// with a copy of its original, until it is removed.
final class Library {
    private(set) var documents: [SavedDocument] = []  // newest first
    private var files: [String: DocumentFile] = [:]
    private let folder: URL
    private let device: String

    init(folder: URL, device: String = Library.thisMac) {
        self.folder = folder
        self.device = device
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        for id in names {
            guard let file: DocumentFile = read(place(id).appending(path: "document.json")) else { continue }
            files[id] = file
            documents.append(saved(id, file, newestPosition(id)))
        }
        sort()
    }

    /// In iCloud Drive when it is on, so the phone can read it; in Application Support when it is off.
    static var standard: Library {
        let name = Bundle.main.bundleIdentifier ?? "local.bookworm"
        let support = URL.applicationSupportDirectory.appending(path: name)
        let iCloud = URL.homeDirectory.appending(path: "Library/Mobile Documents/com~apple~CloudDocs")
        let folder =
            FileManager.default.fileExists(atPath: iCloud.path(percentEncoded: false)) ? iCloud.appending(path: "Bookworm") : support
        return open(folder, migrating: support)
    }

    /// Opens the library in `folder`. An old library in `old` is set aside as
    /// `<old>-before-icloud` first, and its documents are moved in from there.
    static func open(_ folder: URL, migrating old: URL, device: String = thisMac) -> Library {
        let aside = old.deletingLastPathComponent().appending(path: old.lastPathComponent + "-before-icloud")
        let hasOld = FileManager.default.fileExists(atPath: old.appending(path: "library.json").path(percentEncoded: false))
        // When the move fails, the old library stays where it is, so it is not moved in twice.
        let moved = hasOld && (try? FileManager.default.moveItem(at: old, to: aside)) != nil
        let library = Library(folder: folder, device: device)
        if moved { library.migrate(aside) }
        return library
    }

    static func id(of content: Data) -> String {
        SHA256.hash(data: content).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// The Mac's name, as in Sharing settings, made safe for a file name.
    static var thisMac: String {
        let name = SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac"
        return name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    }

    /// The document with this content, as first opened or as it is now.
    func known(_ content: Data) -> SavedDocument? {
        let hash = Self.id(of: content)
        return documents.first { files[$0.id]?.hash == hash || files[$0.id]?.firstHash == hash }
    }

    /// Records that the document was opened, and returns the place to read on from.
    /// A new document is copied in; a known one keeps its copy, which may have highlights.
    func open(_ content: Data, title: String, source: URL) -> SavedDocument {
        if var document = known(content), var file = files[document.id] {
            file.opened = .now
            write(file, of: document.id)
            document.opened = file.opened
            replace(document)
            return document
        }
        let id = UUID().uuidString
        let hash = Self.id(of: content)
        let file = DocumentFile(
            title: title, kind: Self.kind(of: content), source: source, firstHash: hash, hash: hash, opened: .now)
        try? FileManager.default.createDirectory(at: place(id), withIntermediateDirectories: true)
        try? content.write(to: place(id).appending(path: "original.\(file.kind)"), options: .atomic)
        write(file, of: id)
        let document = saved(id, file, nil)
        replace(document)
        return document
    }

    /// Bookworm changed the copy, so the document's hash follows it.
    func rehash(_ id: String, content: Data) {
        guard var file = files[id] else { return }
        file.hash = Self.id(of: content)
        write(file, of: id)
    }

    func move(_ id: String, to position: Int, fraction: Double, seconds: Double) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        var document = documents[index]
        document.position = position
        document.fraction = fraction
        document.seconds = seconds
        guard document != documents[index] else { return }
        documents[index] = document
        write(PositionFile(character: position, fraction: fraction, seconds: seconds, updated: .now, device: device), of: id)
    }

    /// The copy Bookworm reads and highlights.
    func original(of id: String) -> URL? {
        guard let kind = files[id]?.kind else { return nil }
        let url = place(id).appending(path: "original.\(kind)")
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? url : nil
    }

    func content(of document: SavedDocument) throws -> Data {
        guard let url = original(of: document.id) else {
            throw EngineError("Bookworm has no copy of “\(document.title)”. Open the file again to add it.")
        }
        return try Data(contentsOf: url)
    }

    func script(of id: String) -> Script? { read(scriptFile(id)) }

    func save(_ script: Script?, of id: String) {
        guard files[id] != nil else { return }
        if let script {
            try? JSONEncoder().encode(script).write(to: scriptFile(id), options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: scriptFile(id))
        }
    }

    /// Moves the document's folder to the Trash, and returns where it went.
    @discardableResult func remove(_ id: String) throws -> URL? {
        var trashed: NSURL?
        try FileManager.default.trashItem(at: place(id), resultingItemURL: &trashed)
        files[id] = nil
        documents.removeAll { $0.id == id }
        return trashed as URL?
    }

    /// Moves each document of an old `library.json` into a folder of its own.
    private func migrate(_ old: URL) {
        guard let data = try? Data(contentsOf: old.appending(path: "library.json")),
            let list = try? JSONDecoder().decode([SavedDocument].self, from: data)
        else { return }
        for document in list {
            // A local PDF was never copied, and may be gone. Then the folder has no original.
            let content = try? Data(contentsOf: document.source.isFileURL ? document.source : old.appending(path: document.id))
            let kind = content.map(Self.kind) ?? (document.source.pathExtension.lowercased() == "pdf" ? "pdf" : "html")
            let id = UUID().uuidString
            let file = DocumentFile(
                title: document.title, kind: kind, source: document.source, firstHash: document.id,
                hash: content.map(Self.id) ?? document.id, opened: document.opened)
            try? FileManager.default.createDirectory(at: place(id), withIntermediateDirectories: true)
            if let content { try? content.write(to: place(id).appending(path: "original.\(kind)"), options: .atomic) }
            try? FileManager.default.copyItem(at: old.appending(path: document.id + ".script.json"), to: scriptFile(id))
            write(file, of: id)
            let position = PositionFile(
                character: document.position, fraction: document.fraction, seconds: document.seconds,
                updated: document.opened, device: device)
            write(position, of: id)
            replace(saved(id, file, position))
        }
    }

    // MARK: Files

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static func kind(of content: Data) -> String { content.starts(with: Data("%PDF".utf8)) ? "pdf" : "html" }

    private func place(_ id: String) -> URL { folder.appending(path: id, directoryHint: .isDirectory) }
    private func positions(_ id: String) -> URL { place(id).appending(path: "positions", directoryHint: .isDirectory) }
    private func scriptFile(_ id: String) -> URL { place(id).appending(path: "script.json") }

    private func read<T: Decodable>(_ url: URL) -> T? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: url)).flatMap { try? decoder.decode(T.self, from: $0) }
    }

    private func write(_ file: DocumentFile, of id: String) {
        files[id] = file
        try? Self.encoder.encode(file).write(to: place(id).appending(path: "document.json"), options: .atomic)
    }

    private func write(_ position: PositionFile, of id: String) {
        try? FileManager.default.createDirectory(at: positions(id), withIntermediateDirectories: true)
        try? Self.encoder.encode(position).write(to: positions(id).appending(path: device + ".json"), options: .atomic)
    }

    /// Each device's place is kept apart, and the newest of them is where to go on from.
    private func newestPosition(_ id: String) -> PositionFile? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: positions(id).path(percentEncoded: false))) ?? []
        let all: [PositionFile] = names.filter { $0.hasSuffix(".json") }.compactMap { read(positions(id).appending(path: $0)) }
        return all.max { $0.updated < $1.updated }
    }

    private func saved(_ id: String, _ file: DocumentFile, _ position: PositionFile?) -> SavedDocument {
        SavedDocument(
            id: id, title: file.title, source: file.source, position: position?.character ?? 0,
            opened: max(file.opened, position?.updated ?? file.opened),
            fraction: position?.fraction, seconds: position?.seconds)
    }

    private func replace(_ document: SavedDocument) {
        documents.removeAll { $0.id == document.id }
        documents.append(document)
        sort()
    }

    private func sort() { documents.sort { $0.opened > $1.opened } }
}
