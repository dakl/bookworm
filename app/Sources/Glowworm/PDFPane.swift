import PDFKit
import SwiftUI

/// The PDF itself, with the sentence and the word being read highlighted on the page.
struct PDFPane: NSViewRepresentable {
    let document: PDFDocument
    let pageStarts: [Int]
    let sentence: Sentence?
    let word: NSRange?
    let onShow: (ReadingPage) -> Void
    let onCursor: (Int) -> Void
    let onPlay: (Int) -> Void
    let canMark: Bool  // only a PDF on this Mac can keep its highlights
    let onMark: (Marker?) -> Void  // a highlight was added in that colour, or removed

    func makeNSView(context: Context) -> ReadingPDFView {
        let view = ReadingPDFView()
        view.displayMode = .singlePageContinuous
        view.backgroundColor = Desk.underPage
        // The desk shows on all sides of the page.
        view.pageBreakMargins = NSEdgeInsets(top: 22, left: 36, bottom: 22, right: 36)
        onShow(view)
        return view
    }

    func updateNSView(_ view: ReadingPDFView, context: Context) {
        if view.document !== document {
            view.document = document
            view.isFitted = true
            view.setUp()
            view.showPlace()
        }
        view.pageStarts = pageStarts
        view.onCursor = onCursor
        view.onPlay = onPlay
        view.canMark = canMark
        view.onMark = onMark
        view.highlight(sentence, word: word)
    }
}

final class ReadingPDFView: PDFView, ReadingPage {
    var pageStarts: [Int] = []
    var onCursor: (Int) -> Void = { _ in }
    var onPlay: (Int) -> Void = { _ in }
    var canMark = false
    var onMark: (Marker?) -> Void = { _ in }
    private var lastSentence: Sentence?
    private var lastWord: NSRange?
    private var sentenceSelections: [PDFSelection] = []
    private var wordSelections: [PDFSelection] = []
    var isFitted = true  // until the reader zooms
    private let glow = [WordGlow(), WordGlow()]  // a word can be broken over two lines
    private static let largestFit = 1.5  // a page across a wide screen is too large to read

    /// The glow lies on the pages. No bottom inset for the player: PDFKit's document view is not
    /// flipped, and with one, every scroll and relayout moved the pages up by the inset.
    func setUp() {
        guard let scroll = documentView?.enclosingScrollView else { return }
        scroll.automaticallyAdjustsContentInsets = false
        for view in glow { documentView?.addSubview(view) }
        // A pinch zooms the scroll view, not through scaleFactor, so this is how a pinch is seen.
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSScrollView.willStartLiveMagnifyNotification, object: nil)
        center.addObserver(self, selector: #selector(pinched), name: NSScrollView.willStartLiveMagnifyNotification, object: scroll)
        fit()
    }

    @objc private func pinched() { isFitted = false }

    private func fit() {
        guard isFitted, !frame.isEmpty else { return }
        scaleFactor = min(scaleFactorForSizeToFit, Self.largestFit)
    }

    override func layout() {
        super.layout()
        placeGlow()
    }

    /// The word is drawn here and not as a highlighted selection, for round corners and the glow.
    private func placeGlow() {
        let lines = wordSelections.flatMap { $0.selectionsByLine() }.compactMap(rect)
        for (index, view) in glow.enumerated() {
            view.isHidden = index >= lines.count
            if index < lines.count { view.frame = lines[index].insetBy(dx: -2, dy: -1) }
        }
    }

    /// The place being read, or the top. Waits until the new pages are laid out.
    func showPlace() {
        DispatchQueue.main.async { [self] in
            guard let place = wordSelections.first ?? sentenceSelections.first else { return goToFirstPage(nil) }
            if !isVisible(place) { reveal(place) }
        }
    }

    // A new window gets its size after its document, and a new size moves the page.
    // The size is set again unchanged about every 60 ms during a pinch: fitting then undid the pinch.
    override func setFrameSize(_ size: NSSize) {
        let isFirst = frame.isEmpty
        let isNew = size != frame.size
        super.setFrameSize(size)
        if isNew { fit() }
        if isFirst || pageStarts.isEmpty { showPlace() }
    }

    func highlight(_ sentence: Sentence?, word: NSRange?) {
        guard sentence != lastSentence || word != lastWord else { return }
        let follows = sentence != lastSentence || wordSelections.contains(where: isVisible)
        if sentence != lastSentence {
            sentenceSelections = selections(sentence?.pieces ?? [], Desk.lamp.withAlphaComponent(0.28))
        }
        wordSelections = selections(word.map { [$0] } ?? [], Desk.lamp)
        lastSentence = sentence
        lastWord = word
        highlightedSelections = sentenceSelections
        placeGlow()
        // Follow the reading unless the reader has scrolled away within this sentence.
        if follows, let first = wordSelections.first ?? sentenceSelections.first, !isVisible(first) { reveal(first) }
    }

    /// PDFKit's selections for document ranges, one for each page a range touches.
    private func selections(_ ranges: [NSRange], _ color: NSColor) -> [PDFSelection] {
        ranges.flatMap { range -> [PDFSelection] in
            guard let first = pageStarts.lastIndex(where: { $0 <= range.location }) else { return [] }
            return (first..<pageStarts.count).prefix { pageStarts[$0] < NSMaxRange(range) }.compactMap { index in
                guard let page = document?.page(at: index) else { return nil }
                let whole = NSRange(location: pageStarts[index], length: page.numberOfCharacters)
                guard let part = range.intersection(whole), part.length > 0 else { return nil }
                let local = NSRange(location: part.location - whole.location, length: part.length)
                let selection = page.selection(for: local)
                selection?.color = color
                return selection
            }
        }
    }

    private func rect(_ selection: PDFSelection) -> CGRect? {
        guard let page = selection.pages.first, let view = documentView else { return nil }
        let rect = convert(convert(selection.bounds(for: page), from: page), to: view)
        // PDFKit can return NaN here, and a view given a NaN frame crashes the app (2026-11-25).
        guard [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite) else { return nil }
        return rect
    }

    private func isVisible(_ selection: PDFSelection) -> Bool {
        guard let rect = rect(selection), let view = documentView else { return false }
        var clear = bounds
        clear.size.height -= Desk.playerHeight
        if !isFlipped { clear.origin.y += Desk.playerHeight }
        return convert(clear, to: view).contains(rect)
    }

    private func reveal(_ selection: PDFSelection) {
        guard let rect = rect(selection), let view = documentView else { return }
        // Room on both sides, so the next lines are in view as well.
        view.scrollToVisible(rect.insetBy(dx: -20, dy: -view.visibleRect.height * 0.35))
    }

    // PDFView tracks the whole drag inside mouseDown, so a drag selection is done when super returns.
    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        let point = convert(event.locationInWindow, from: nil)
        if let selection = currentSelection, let page = selection.pages.first, !(selection.string ?? "").isEmpty,
            selection.numberOfTextRanges(on: page) > 0
        {
            move(to: page, character: selection.range(at: 0, on: page).location, plays: event.clickCount == 2)
        } else if let page = page(for: point, nearest: false) {
            let place = convert(point, to: page)
            let character = page.characterIndex(at: place)
            guard character >= 0, character < page.numberOfCharacters else { return }
            // A PDF has no caret; the selected word shows where Play will start.
            currentSelection = page.selectionForWord(at: place)
            move(to: page, character: character, plays: event.clickCount == 2)
        }
    }

    func zoom(_ step: Int) {
        switch step {
        case 1: zoomIn(nil)
        case -1: zoomOut(nil)
        default: break
        }
        isFitted = step == 0
        fit()
        placeGlow()
        showPlace()
    }

    func find(_ range: NSRange) {
        let found = selections([range], .selectedTextBackgroundColor)
        guard let first = found.first else { return }
        let whole = PDFSelection(document: first.pages[0].document ?? PDFDocument())
        whole.add(found)
        currentSelection = whole
        if !isVisible(first) { reveal(first) }
        onCursor(range.location)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let menu = super.menu(for: event) ?? NSMenu()  // selects the word under the pointer, if none was
        var items: [NSMenuItem] = []
        if let offset = offset(at: point) { items.append(readFromHere(offset, target: self, action: #selector(playFromMenu))) }
        if canMark {
            if !(currentSelection?.string ?? "").isEmpty {
                items += Marker.allCases.map { marker in
                    let item = NSMenuItem(title: "Highlight in \(marker.name)", action: #selector(markFromMenu), keyEquivalent: "")
                    item.target = self
                    item.representedObject = marker.rawValue
                    item.image = swatch(marker.color)
                    return item
                }
            }
            if let page = page(for: point, nearest: false), let highlight = page.highlight(at: convert(point, to: page)) {
                let item = NSMenuItem(title: "Remove Highlight", action: #selector(unmarkFromMenu), keyEquivalent: "")
                item.target = self
                item.representedObject = highlight
                items.append(item)
            }
        }
        guard !items.isEmpty else { return menu }
        for (index, item) in (items + [.separator()]).enumerated() { menu.insertItem(item, at: index) }
        return menu
    }

    @objc private func playFromMenu(_ item: NSMenuItem) {
        if let offset = item.representedObject as? Int { onPlay(offset) }
    }

    @objc private func markFromMenu(_ item: NSMenuItem) {
        if let marker = (item.representedObject as? String).flatMap(Marker.init) { _ = mark(marker) }
    }

    @objc private func unmarkFromMenu(_ item: NSMenuItem) {
        guard let highlight = item.representedObject as? PDFAnnotation, let page = highlight.page else { return }
        page.removeAnnotation(highlight)
        onMark(nil)
    }

    /// Highlights the selection. False when nothing is selected.
    func mark(_ marker: Marker) -> Bool {
        guard canMark, let selection = currentSelection, !(selection.string ?? "").isEmpty else { return false }
        for (page, annotation) in selection.highlights(marker) { page.addAnnotation(annotation) }
        currentSelection = nil  // the selection would hide the colour
        onMark(marker)
        return true
    }

    private func swatch(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
    }

    /// The start of the selection under `point`, or the word there.
    private func offset(at point: NSPoint) -> Int? {
        guard let page = page(for: point, nearest: false), let index = document?.index(for: page),
            index < pageStarts.count
        else { return nil }
        let character = page.characterIndex(at: convert(point, to: page))
        guard character >= 0, character < page.numberOfCharacters else { return nil }
        if let selection = currentSelection, selection.pages.first == page, selection.numberOfTextRanges(on: page) > 0 {
            let range = selection.range(at: 0, on: page)
            if range.contains(character) { return pageStarts[index] + range.location }
        }
        return pageStarts[index] + character
    }

    private func move(to page: PDFPage, character: Int, plays: Bool) {
        guard let index = document?.index(for: page), index < pageStarts.count else { return }
        (plays ? onPlay : onCursor)(pageStarts[index] + character)
    }
}

/// The word being read, lit like paper under a lamp. Multiplied, so the print stays black.
private final class WordGlow: NSView {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerUsesCoreImageFilters = true
        compositingFilter = CIFilter(name: "CIMultiplyBlendMode")
        isHidden = true
        layer?.backgroundColor = Desk.lamp.cgColor
        layer?.cornerRadius = 3
        layer?.shadowColor = NSColor(hex: 0xFFC800).cgColor
        layer?.shadowOpacity = 0.75
        layer?.shadowRadius = 5
        layer?.shadowOffset = .zero
        clipsToBounds = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_: NSPoint) -> NSView? { nil }
}
