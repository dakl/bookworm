import PDFKit

/// The colours of the marker pens. The raw value is what is saved.
enum Marker: String, CaseIterable, Identifiable {
    case yellow, green, blue, pink

    var id: Self { self }
    var name: String { rawValue.capitalized }

    var color: NSColor {
        switch self {
        case .yellow: NSColor(hex: 0xFFE14D)
        case .green: NSColor(hex: 0x8CE08A)
        case .blue: NSColor(hex: 0x8CC8FF)
        case .pink: NSColor(hex: 0xFF9AC8)
        }
    }

    private static let key = "marker"
    /// ⌘1 to ⌘4, in the order of the toolbar.
    var key: Character { Character(String(Self.allCases.firstIndex(of: self)! + 1)) }

    /// The colour ⇧⌘Z uses: the one chosen last.
    static var latest: Marker {
        get { UserDefaults.standard.string(forKey: key).flatMap(Marker.init) ?? .yellow }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}

extension PDFSelection {
    /// A highlight for each page the selection is on, with a quad for each line, as Preview writes them.
    func highlights(_ marker: Marker) -> [(page: PDFPage, annotation: PDFAnnotation)] {
        let lines = selectionsByLine()
        return pages.compactMap { page in
            let rects = lines.map { $0.bounds(for: page) }.filter { !$0.isEmpty && $0.width > 0 }
            guard let first = rects.first else { return nil }
            let bounds = rects.dropFirst().reduce(first) { $0.union($1) }
            let annotation = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
            annotation.color = marker.color
            // Relative to the bounds; each line is top left, top right, bottom left, bottom right.
            annotation.quadrilateralPoints = rects.flatMap { rect in
                [
                    NSPoint(x: rect.minX, y: rect.maxY), NSPoint(x: rect.maxX, y: rect.maxY),
                    NSPoint(x: rect.minX, y: rect.minY), NSPoint(x: rect.maxX, y: rect.minY),
                ].map { NSValue(point: NSPoint(x: $0.x - bounds.minX, y: $0.y - bounds.minY)) }
            }
            return (page, annotation)
        }
    }
}

/// Writes `pdf` over `file`, and returns what was written. It is written beside the file
/// first, so a failed write cannot leave half a PDF in its place.
func overwrite(_ file: URL, with pdf: PDFDocument) throws -> Data {
    let folder = try FileManager.default.url(
        for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: file, create: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let written = folder.appending(path: file.lastPathComponent)
    guard pdf.write(to: written) else { throw EngineError("The PDF could not be written.") }
    let content = try Data(contentsOf: written)
    _ = try FileManager.default.replaceItemAt(file, withItemAt: written)
    return content
}

extension PDFAnnotation {
    var isHighlight: Bool { type.map { $0.trimmingCharacters(in: ["/"]) } == "Highlight" }
}

extension PDFPage {
    /// The highlight under `point`, which is in page space.
    func highlight(at point: NSPoint) -> PDFAnnotation? {
        annotations.last { $0.isHighlight && $0.bounds.contains(point) }
    }
}
