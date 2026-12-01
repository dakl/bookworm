import AppKit
import Combine
import NaturalLanguage
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class BookwormModel: NSObject, ObservableObject {
    @Published var text = ""
    @Published var pdf: PDFDocument?  // shown in place of `text` when set
    @Published var pageStarts: [Int] = []
    @Published var isChoosingFile = false
    @Published var title = "Bookworm"
    @Published var address = ""
    @Published private(set) var voices: [String] = []
    @Published private(set) var isLoadingVoices = false
    @Published private(set) var voiceProblem: String?
    @Published var isChoosingAddress = false
    @Published var isFetching = false
    @Published var notice: String?
    @Published private(set) var recent: [SavedDocument] = []

    @Published var isFinding = false
    @Published var findText = "" { didSet { if findText != oldValue { find() } } }
    @Published private(set) var found: [NSRange] = []
    @Published private(set) var foundIndex = 0

    let speech = SpeechEngine()
    let narrator: Narrator
    weak var page: ReadingPage?
    private var nowPlaying: NowPlaying?
    var openWindow: () -> Void = {}
    private var hotKey: HotKey?
    private var fetching: Task<Void, Never>?
    private let library: Library
    @Published private(set) var openDocument: String?  // its id in the library; nil for text that is not kept
    private var saving: AnyCancellable?
    private var loading: AnyCancellable?
    let maker = ScriptMaker()
    @Published private(set) var script: Script?
    @Published var isShowingScript = false
    @Published private(set) var file: URL?  // the library's copy of a PDF from this Mac, which Save writes to
    @Published var marker = Marker.latest { didSet { Marker.latest = marker } }
    @Published private(set) var hasUnsavedHighlights = false

    init(library: Library = .standard) {
        self.library = library
        narrator = Narrator(speech: speech)
        super.init()
        speech.onExit = { [weak self] in self?.notice = $0 }
        speech.start()
        loading = narrator.$model.removeDuplicates().sink { [weak self] in self?.load($0) }
        hotKey = HotKey { [weak self] in
            MainActor.assumeIsolated { self?.readSelection() }
        }
        if hotKey == nil { notice = "Another app already uses the ⌃⌥R shortcut." }
        nowPlaying = NowPlaying(narrator: narrator, title: $title)
        recent = library.documents
        saving = narrator.$currentWord.map { _ in }.merge(with: narrator.$isPlaying.map { _ in })
            .throttle(for: 2, scheduler: RunLoop.main, latest: true)
            .sink { [weak self] in self?.savePlace() }
    }

    private func load(_ model: VoiceModel) {
        voices = []
        voiceProblem = nil
        isLoadingVoices = true
        Task {
            var problem: String?
            var loaded: [String] = []
            do { loaded = try await speech.load(model) } catch { problem = error.localizedDescription }
            guard model == narrator.model else { return }  // changed again meanwhile
            voices = loaded
            voiceProblem = problem
            isLoadingVoices = false
        }
    }

    /// Starts with what is read now, and goes on when another document is opened.
    func prepareScript() {
        guard let id = openDocument else { return }
        maker.start(id, narrator.sentenceList) { [weak self] script in
            guard let self else { return }
            library.save(script, of: id)
            if openDocument == id { use(script) }
        }
    }

    func removeScript() {
        guard let openDocument else { return }
        library.save(nil, of: openDocument)
        use(nil)
    }

    private func use(_ script: Script?) {
        self.script = script
        narrator.use((script ?? Script()).applied(to: narrator.sentenceList))
    }

    func savePlace() {
        guard let openDocument else { return }
        library.move(openDocument, to: narrator.place, fraction: narrator.fraction, seconds: narrator.duration)
    }

    /// Text without a source, such as a selection, is not kept: it can be private.
    private func keep(_ content: Data, title: String, source: URL?) -> SavedDocument? {
        guard let source else { return nil }
        let document = library.open(content, title: title, source: source)
        recent = library.documents
        return document
    }

    // MARK: Highlights

    /// A PDF from the web has no file of its own to keep highlights in.
    var canMark: Bool { pdf != nil && file != nil }

    /// Highlights the selection, in the colour chosen last when none is given.
    func mark(_ marker: Marker? = nil) {
        if let marker { self.marker = marker }
        if page?.mark(self.marker) == false, marker == nil { NSSound.beep() }
    }

    /// The page added a highlight in `marker`'s colour, or removed one.
    func marked(_ marker: Marker?) {
        if let marker { self.marker = marker }
        hasUnsavedHighlights = true
    }

    /// Writes the PDF with its highlights over the library's copy. The file it came from stays as it was.
    func save() {
        guard let pdf, let file else { return }
        do {
            let content = try overwrite(file, with: pdf)
            hasUnsavedHighlights = false
            if let openDocument { library.rehash(openDocument, content: content) }
        } catch {
            notice = "The highlights were not saved: \(error.localizedDescription)"
        }
    }

    /// Before the document goes away. There is no Cancel: the next document is already on its way.
    func askToSaveHighlights() {
        guard hasUnsavedHighlights else { return }
        let alert = NSAlert()
        alert.messageText = "Save the highlights in “\(title)”?"
        alert.informativeText = "They are written into Bookworm’s copy of the PDF."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don’t Save")
        if alert.runModal() == .alertFirstButtonReturn { save() }
        hasUnsavedHighlights = false
    }

    private func leaveDocument() {
        askToSaveHighlights()
        savePlace()
        recent = library.documents  // the sidebar shows where it was left
        script = nil
        maker.forgetProblem()
        openDocument = nil
        stopFinding()
    }

    /// In the same style as the highlights prompt. Recently Deleted in iCloud Drive keeps it for 30 days.
    func askToRemove(_ document: SavedDocument) {
        let alert = NSAlert()
        alert.messageText = "Remove “\(document.title)”?"
        alert.informativeText = "Its copy, highlights, place and phone audio are moved to the Trash."
        alert.addButton(withTitle: "Remove").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { remove(document) }
    }

    /// Moves the document's folder to the Trash. The file it was first opened from stays.
    func remove(_ document: SavedDocument) {
        if document.id == openDocument {
            fetching?.cancel()
            narrator.pause()
            hasUnsavedHighlights = false  // they would go to the Trash with the copy
            openDocument = nil
            leaveDocument()
            narrator.load([])
            narrator.problem = nil
            (text, pdf, file, pageStarts, title) = ("", nil, nil, [], "Bookworm")
        }
        do { try library.remove(document.id) } catch {
            notice = "“\(document.title)” was not removed: \(error.localizedDescription)"
        }
        recent = library.documents
    }

    /// At launch, unless a file was opened already.
    func reopenLast() {
        if pdf == nil, text.isEmpty, !isFetching, let last = recent.first { reopen(last) }
    }

    func reopen(_ document: SavedDocument) {
        if document.id == openDocument { return }
        fetching?.cancel()
        isFetching = false  // a cancelled fetch leaves it on
        do {
            let content = try library.content(of: document)
            guard content.starts(with: Data("%PDF".utf8)) else {
                return show(String(decoding: content, as: UTF8.self), title: document.title, source: document.source, plays: false)
            }
            fetching = Task {
                do { try await show(pdf: content, title: document.title, source: document.source) } catch {
                    if !Task.isCancelled { notice = error.localizedDescription }
                }
            }
        } catch { notice = error.localizedDescription }
    }

    /// A lone web address is fetched; anything else is read as it is.
    func read(_ string: String) {
        fetching?.cancel()
        guard let url = webAddress(string) else { return show(string, title: "Selected text") }
        narrator.pause()
        notice = nil
        isFetching = true
        fetching = Task {
            do {
                if url.path.lowercased().hasSuffix(".pdf") || url.path.hasPrefix("/pdf/") {
                    let (data, _) = try await URLSession.shared.data(from: url)
                    return try await show(pdf: data, title: url.lastPathComponent, source: url)
                }
                let page = try await speech.fetch(url)
                if Task.isCancelled { return }
                show(page.text ?? "", title: page.title ?? url.absoluteString, source: url)
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
            if !Task.isCancelled { isFetching = false }
        }
    }

    func open(_ file: URL) {
        fetching?.cancel()
        narrator.pause()
        notice = nil
        isFetching = true
        fetching = Task {
            let scoped = file.startAccessingSecurityScopedResource()
            defer { if scoped { file.stopAccessingSecurityScopedResource() } }
            do {
                // A file opened before is read from the library's copy, which has its highlights.
                var data = try Data(contentsOf: file)
                if let known = library.known(data) { data = try library.content(of: known) }
                try await show(pdf: data, title: file.deletingPathExtension().lastPathComponent, source: file)
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
            if !Task.isCancelled { isFetching = false }
        }
    }

    /// Shows the pages at once. Play works when the text is ready: a book can take ten seconds.
    private func show(pdf data: Data, title: String, source: URL) async throws {
        guard let document = PDFDocument(data: data) else { throw EngineError("That is not a PDF Bookworm can open.") }
        guard !document.isLocked else { throw EngineError("That PDF is locked with a password.") }
        leaveDocument()
        narrator.load([])
        narrator.problem = nil
        pageStarts = []
        text = ""
        file = nil
        pdf = document
        self.title = recent.first { $0.source == source }?.title ?? title
        // A second copy of the document, because the one on screen belongs to the main thread.
        let content = await Task.detached { PDFDocument(data: data).map(pdfContent) }.value
        try Task.checkCancellation()
        guard let content, !content.sentences.isEmpty else {
            throw EngineError("This PDF has no text in it. It may be a scan.")
        }
        isFetching = false
        pageStarts = content.pageStarts
        self.title = content.title ?? title
        let kept = keep(data, title: self.title, source: source)
        // Only a PDF from this Mac is highlighted, as before the library kept copies of every PDF.
        if source.isFileURL { file = kept.flatMap { library.original(of: $0.id) } }
        load(content.sentences, kept)
        warnAboutLanguage(of: content.sentences.prefix(40).map(\.text).joined(separator: " "))
    }

    private func show(_ string: String, title: String, source: URL? = nil, plays: Bool = true) {
        leaveDocument()
        isFetching = false
        file = nil
        pdf = nil
        pageStarts = []
        // One line ending, so the offsets Bookworm, the text view and the engine use all agree.
        text = string.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = title
        notice = nil
        warnAboutLanguage(of: text)
        let sentences = sentences(in: text)
        let kept = sentences.isEmpty ? nil : keep(Data(text.utf8), title: title, source: source)
        load(sentences, kept)
        if plays { narrator.play() }
    }

    private func load(_ sentences: [Sentence], _ kept: SavedDocument?) {
        script = kept.flatMap { library.script(of: $0.id) }
        narrator.load(script?.applied(to: sentences) ?? sentences, at: kept?.position ?? 0)
        openDocument = kept?.id
    }

    private func warnAboutLanguage(of text: String) {
        let language = NLLanguageRecognizer.dominantLanguage(for: text)
        if let language, language != .english, text.count > 40 {
            let name = Locale(identifier: "en").localizedString(forLanguageCode: language.rawValue) ?? "another language"
            notice = "This looks like \(name). The voices here are English only."
        }
    }

    var canFind: Bool { !text.isEmpty || !pageStarts.isEmpty }

    /// Searches what is read aloud, so page headers and figure labels are not found.
    private func find() {
        found = matches(of: findText, in: narrator.sentenceList)
        let place = narrator.location()
        foundIndex = found.firstIndex { $0.location >= place } ?? 0
        if !found.isEmpty { page?.find(found[foundIndex]) }
    }

    func stopFinding() {
        isFinding = false
        findText = ""
        NSApp.mainWindow?.makeFirstResponder(nil)  // so Space plays
    }

    func findNext(_ step: Int) {
        guard !found.isEmpty else { return }
        foundIndex = (foundIndex + step + found.count) % found.count
        page?.find(found[foundIndex])
    }

    private func showWindow() {
        openWindow()
        NSApp.activate()
    }

    func readSelection() {
        Task {
            do {
                let selection = try await copySelection()
                showWindow()
                read(selection)
            } catch {
                showWindow()
                notice = error.localizedDescription
            }
        }
    }

    func openAddress() {
        showWindow()
        isChoosingAddress = true
    }

    func readClipboard() {
        if let string = NSPasteboard.general.string(forType: .string) { read(string) }
    }

    /// The Services menu item, "Read Aloud in Bookworm". Needs no permission.
    @objc func readService(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard let string = pasteboard.string(forType: .string) else { return }
        showWindow()
        read(string)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = BookwormModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        Theme.saved.apply()
        NSApp.servicesProvider = model
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [model] event in
            guard Self.isSpaceToPlay(event) else { return event }
            if !event.isARepeat { model.narrator.toggle() }
            return nil
        }
        model.reopenLast()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        model.askToSaveHighlights()
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.savePlace()
        model.maker.stop()
    }

    /// Space in the main window, except in a text field or on a focused control.
    private static func isSpaceToPlay(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard event.charactersIgnoringModifiers == " ", modifiers.isEmpty, let window = event.window,
            !(window is NSPanel), window.attachedSheet == nil,
            window.identifier?.rawValue.contains("Settings") != true
        else { return false }
        if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor { return editor.string.isEmpty }
        // With keyboard navigation on, Space presses the button that has the focus.
        guard NSApp.isFullKeyboardAccessEnabled, let view = window.firstResponder as? NSView else { return true }
        return sequence(first: view, next: \.superview).contains { $0 is ReadingPDFView || $0 is ReadingTextView }
    }
}

@main
struct BookwormApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        // Closing the window leaves the app running, so the shortcut still works.
        Window("Bookworm", id: "bookworm") {
            BookwormView(model: delegate.model, narrator: delegate.model.narrator)
        }
        .defaultSize(width: 1040, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open PDF…") { delegate.model.isChoosingFile = true }
                    .keyboardShortcut("o")
                Button("Open Web Address…") { delegate.model.openAddress() }
                    .keyboardShortcut("l")
                RecentMenu(model: delegate.model)
            }
            CommandGroup(replacing: .saveItem) { SaveMenu(model: delegate.model) }
            // A document is never edited, so ⇧⌘Z is free for Highlight. Undo stays for the text fields.
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) }.keyboardShortcut("z")
                Button("Redo") { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) }
                Divider()
                HighlightMenu(model: delegate.model)
            }
            CommandGroup(after: .pasteboard) {
                Button("Read Clipboard") { delegate.model.readClipboard() }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
            }
            CommandGroup(after: .textEditing) { FindMenu(model: delegate.model) }
            // SidebarCommands puts this on ⌃⌘S; ⌘B is what other apps use.
            CommandGroup(before: .sidebar) {
                Button("Toggle Sidebar") {
                    NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("b")
            }
            CommandGroup(before: .toolbar) {
                Button("Reset Zoom") { delegate.model.page?.zoom(0) }.keyboardShortcut("0")
                Button("Zoom In") { delegate.model.page?.zoom(1) }.keyboardShortcut("+")
                Button("Zoom Out") { delegate.model.page?.zoom(-1) }.keyboardShortcut("-")
                Divider()
            }
            CommandMenu("Playback") {
                Button("Play or Pause") { delegate.model.narrator.toggle() }
                    .keyboardShortcut("p")
                Button("Previous Sentence") { delegate.model.narrator.skip(-1) }
                    .keyboardShortcut(.leftArrow)
                Button("Next Sentence") { delegate.model.narrator.skip(1) }
                    .keyboardShortcut(.rightArrow)
                Divider()
                Button("Faster") { delegate.model.narrator.changeRate(1) }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                Button("Slower") { delegate.model.narrator.changeRate(-1) }
                    .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            }
        }
        Settings {
            TabView {
                SettingsView(model: delegate.model, narrator: delegate.model.narrator)
                    .tabItem { Label("General", systemImage: "gearshape") }
                ScriptSettings().tabItem { Label("Claude", systemImage: "sparkles") }
            }
            .tint(Desk.accent.swiftUI)
        }
    }
}

struct RecentMenu: View {
    @ObservedObject var model: BookwormModel

    var body: some View {
        Menu("Open Recent") {
            ForEach(model.recent.prefix(10)) { document in
                Button(document.title) { model.reopen(document) }
            }
        }
        .disabled(model.recent.isEmpty)
    }
}

struct SaveMenu: View {
    @ObservedObject var model: BookwormModel

    var body: some View {
        Button("Save") { model.save() }.keyboardShortcut("s").disabled(!model.hasUnsavedHighlights)
    }
}

struct HighlightMenu: View {
    @ObservedObject var model: BookwormModel

    var body: some View {
        Group {
            Button("Highlight") { model.mark() }  // in the colour chosen last
                .keyboardShortcut("z", modifiers: [.command, .shift])
            ForEach(Marker.allCases) { marker in
                Button("Highlight in \(marker.name)") { model.mark(marker) }
                    .keyboardShortcut(KeyEquivalent(marker.key))
            }
        }
        .disabled(!model.canMark)
    }
}

struct FindMenu: View {
    @ObservedObject var model: BookwormModel

    var body: some View {
        Group {
            Button("Find…") { model.isFinding = true }.keyboardShortcut("f")
                .disabled(!model.canFind)
            Button("Find Next") { model.findNext(1) }.keyboardShortcut("g")
                .disabled(model.found.isEmpty)
            Button("Find Previous") { model.findNext(-1) }.keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(model.found.isEmpty)
        }
    }
}

struct BookwormView: View {
    @ObservedObject var model: BookwormModel
    @ObservedObject var narrator: Narrator
    @StateObject private var commandKey = CommandKey()
    @State private var anchors = HintAnchors()
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        NavigationSplitView {
            Sidebar(model: model, narrator: narrator)
                .navigationSplitViewColumnWidth(min: 200, ideal: 250, max: 340)
        } detail: {
            detail
                .frame(minWidth: 460, minHeight: 360)
                .background(Desk.top.swiftUI)
                .navigationTitle(model.title)
                .toolbar { toolbar }
        }
        .overlay { ToolbarHints(anchors: anchors, commandKey: commandKey) }
        .tint(Desk.accent.swiftUI)
        .fileImporter(isPresented: $model.isChoosingFile, allowedContentTypes: [.pdf]) { result in
            if case .success(let file) = result { model.open(file) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            url.isFileURL ? model.open(url) : model.read(url.absoluteString)
            return true
        }
        .onOpenURL { model.open($0) }
        .onChange(of: model.hasUnsavedHighlights) { NSApp.keyWindow?.isDocumentEdited = model.hasUnsavedHighlights }
        .onAppear { model.openWindow = { openWindow(id: "bookworm") } }
    }

    private var detail: some View {
        VStack(spacing: 0) {
            if model.isFinding { FindBar(model: model, commandKey: commandKey) }
            if let message = model.notice ?? narrator.problem {
                Label(message, systemImage: "info.circle")
                    .foregroundStyle(Desk.text.swiftUI)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Desk.lamp.swiftUI.opacity(0.16))
            }
            page.overlay(alignment: .bottom) {
                if model.pdf != nil || !model.text.isEmpty {
                    PlaybackBar(model: model, narrator: narrator, commandKey: commandKey)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 20)
                }
            }
        }
    }

    @ViewBuilder private var page: some View {
        if let pdf = model.pdf {
            PDFPane(
                document: pdf, pageStarts: model.pageStarts, sentence: narrator.currentSentence,
                word: narrator.currentWord, onShow: { model.page = $0 },
                onCursor: { narrator.moveCursor(to: $0) }, onPlay: { narrator.play(from: $0) },
                canMark: model.canMark, onMark: { model.marked($0) })
        } else if model.text.isEmpty {
            ContentUnavailableView(
                "Nothing to read yet", systemImage: "text.viewfinder",
                description: Text("Select text in any app and press ⌃⌥R, open a web address with ⌘L, or drop a PDF here.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            TextPane(
                text: model.text, sentence: narrator.currentSentence?.range, word: narrator.currentWord,
                onShow: { model.page = $0 }, onCursor: { narrator.moveCursor(to: $0) }, onPlay: { narrator.play(from: $0) })
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            ForEach(Marker.allCases) { marker in
                Button {
                    model.mark(marker)
                } label: {
                    MarkerDot(marker: marker, isLatest: marker == model.marker)
                }
                .help(
                    model.canMark
                        ? "Highlight the selection in \(marker.name.lowercased()) (⌘\(String(marker.key))\(marker == model.marker ? " or ⇧⌘Z" : ""))"
                        : "Only a PDF on this Mac can keep highlights"
                )
                .accessibilityLabel("Highlight in \(marker.name)")
                .background(HintAnchor(keys: "⌘\(marker.key)", anchors: anchors))
                .disabled(!model.canMark)
            }
            if model.isFetching {
                ProgressView().controlSize(.small).help("Opening the document").padding(.horizontal, 6)
            }
            Button {
                model.isShowingScript = true
            } label: {
                Image(systemName: "sparkles").foregroundStyle((model.script == nil ? Desk.secondary : Desk.accent).swiftUI)
            }
            .help("Prepare with Claude")
            .accessibilityLabel("Prepare with Claude")
            .disabled(model.openDocument == nil)
            .popover(isPresented: $model.isShowingScript, arrowEdge: .bottom) {
                ScriptPopover(model: model, maker: model.maker)
            }
            tool("Open PDF", "folder", "⌘O") { model.isChoosingFile = true }
            tool("Open web address", "link", "⌘L") { model.openAddress() }
                .popover(isPresented: $model.isChoosingAddress, arrowEdge: .bottom) { AddressField(model: model) }
            tool("Read clipboard", "doc.on.clipboard", "⇧⌘V") { model.readClipboard() }
            tool("Find", "magnifyingglass", "⌘F") { model.isFinding = true }
                .disabled(!model.canFind)
        }
    }

    private func tool(_ name: String, _ image: String, _ keys: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: image).foregroundStyle(Desk.secondary.swiftUI) }
            .help("\(name) (\(keys))")
            .accessibilityLabel(name)
            .background(HintAnchor(keys: keys, anchors: anchors))
    }
}

/// A marker colour in the toolbar. The one ⇧⌘Z uses has a ring.
struct MarkerDot: View {
    let marker: Marker
    let isLatest: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Circle()
            .fill(marker.color.swiftUI)
            .frame(width: 14, height: 14)
            .padding(3)
            .overlay { if isLatest { Circle().strokeBorder(Desk.secondary.swiftUI, lineWidth: 1.5) } }
            .opacity(isEnabled ? 1 : 0.35)
    }
}

struct AddressField: View {
    @ObservedObject var model: BookwormModel
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack {
            TextField("Web address, or text to read", text: $model.address)
                .textFieldStyle(.roundedBorder)
                .frame(width: 320)
                .focused($isFocused)
                .onSubmit(read)
            Button("Read", action: read).disabled(model.address.isEmpty)
        }
        .padding(14)
        .onAppear { isFocused = true }
    }

    private func read() {
        guard !model.address.isEmpty else { return }
        model.isChoosingAddress = false
        model.read(model.address)
    }
}

struct FindBar: View {
    @ObservedObject var model: BookwormModel
    @ObservedObject var commandKey: CommandKey
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack {
            TextField("Find", text: $model.findText)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit { model.findNext(1) }
                .onExitCommand(perform: model.stopFinding)
            Text(count).foregroundStyle(.secondary).monospacedDigit()
            Group {
                step(-1, "chevron.left", "Previous match", "⇧⌘G")
                step(1, "chevron.right", "Next match", "⌘G")
            }
            .disabled(model.found.isEmpty)
            Button("Done", action: model.stopFinding)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .onAppear { isFocused = true }
        .zIndex(1)
        Divider()
    }

    private func step(_ step: Int, _ image: String, _ name: String, _ keys: String) -> some View {
        Button {
            model.findNext(step)
        } label: {
            Image(systemName: image)
        }
        .help(name).accessibilityLabel(name)
        .shortcutHint(keys, commandKey, below: true)
    }

    private var count: String {
        if model.findText.isEmpty { return "" }
        return model.found.isEmpty ? "Not found" : "\(model.foundIndex + 1) of \(model.found.count)"
    }
}

struct PlaybackBar: View {
    @ObservedObject var model: BookwormModel
    @ObservedObject var narrator: Narrator
    @ObservedObject var commandKey: CommandKey
    @State private var dragged: Double?  // where a drag of the progress bar has come to
    @State private var isOverProgress = false

    var body: some View {
        HStack(spacing: 6) {
            skip(-1, "backward.fill", "Previous sentence", "⌘←")
            playButton
            skip(1, "forward.fill", "Next sentence", "⌘→")
            progress.frame(minWidth: 130, maxWidth: 300).padding(.horizontal, 8)
            speedMenu
            voiceMenu
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background {
            RoundedRectangle(cornerRadius: 24)
                .fill(Desk.bar.swiftUI)
                .strokeBorder(Desk.edge.swiftUI)
                .shadow(color: Desk.shadow.swiftUI, radius: 15, y: 10)
        }
        .disabled(isEmpty)
    }

    private var isEmpty: Bool { narrator.sentenceList.isEmpty }

    private func skip(_ step: Int, _ image: String, _ name: String, _ keys: String) -> some View {
        Button {
            narrator.skip(step)
        } label: {
            Image(systemName: image).frame(width: 34, height: 30)
        }
        .buttonStyle(DeskButtonStyle())
        .help("\(name) (\(keys))")
        .accessibilityLabel(name)
        .shortcutHint(keys, commandKey, distance: 38)  // above the bar
    }

    private var playButton: some View {
        Button {
            narrator.toggle()
        } label: {
            ZStack {
                Circle().fill(Desk.lamp.swiftUI.opacity(isEmpty ? 0.35 : 1))
                Image(systemName: narrator.isWaiting ? "ellipsis" : narrator.isPlaying ? "pause.fill" : "play.fill")
                    .symbolEffect(.variableColor.iterative, isActive: narrator.isWaiting)
                    .font(.system(size: 17, weight: narrator.isWaiting ? .bold : .regular))
                    .foregroundStyle(Desk.ink.swiftUI)
            }
            .frame(width: 42, height: 42)
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(narrator.isPlaying ? "Pause (Space)" : "Play (Space)")
        .accessibilityLabel(narrator.isPlaying ? "Pause" : "Play")
        .shortcutHint("Space", commandKey, distance: 32)
    }

    private var progress: some View {
        let fraction = dragged ?? narrator.fraction
        return VStack(spacing: 2) {
            HStack {
                Text(place(fraction))
                Spacer(minLength: 8)
                Text(left(fraction))
            }
            .font(.system(size: 11.5))
            .foregroundStyle(Desk.secondary.swiftUI)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            GeometryReader { space in
                Bar(fraction: fraction)
                    .overlay(alignment: .leading) {
                        Circle().fill(Desk.accent.swiftUI).frame(width: 12, height: 12)
                            .offset(x: space.size.width * fraction - 6)
                            .opacity(isOverProgress || dragged != nil ? 1 : 0)
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { dragged = min(max($0.location.x / space.size.width, 0), 1) }
                            .onEnded { _ in
                                if let dragged { narrator.seek(to: dragged) }
                                dragged = nil
                            }
                    )
                    .onHover { isOverProgress = $0 }
            }
            .frame(height: 14)  // easier to hit than the line
        }
        .accessibilityElement()
        .accessibilityLabel("Place in the document")
        .accessibilityValue("\(place(fraction)), \(left(fraction))")
        .accessibilityAdjustableAction { direction in
            narrator.seek(to: min(max(fraction + (direction == .increment ? 0.05 : -0.05), 0), 1))
        }
    }

    private func place(_ fraction: Double) -> String {
        guard !model.pageStarts.isEmpty else { return "\(Int(fraction * 100)) %" }
        let location = narrator.location(at: dragged)
        let page = (model.pageStarts.lastIndex { $0 <= location } ?? 0) + 1
        return "Page \(page) of \(model.pageStarts.count)"
    }

    private func left(_ fraction: Double) -> String {
        isEmpty ? "Preparing…" : progressLabel(fraction, narrator.duration / narrator.rate)
    }

    private var speedMenu: some View {
        Menu {
            Picker("Speed", selection: $narrator.rate) {
                ForEach(Narrator.rates, id: \.self) { Text("\($0.formatted())×").tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            menuLabel("\(narrator.rate.formatted())×")
        }
        .modifier(DeskMenu(name: "Speed", value: "\(narrator.rate.formatted())×"))
        .shortcutHint("⌥⌘↑ ⌥⌘↓", commandKey, distance: 38)
    }

    private var voiceMenu: some View {
        Menu {
            VoicePicker(model: model, narrator: narrator)
                .pickerStyle(.inline)
                .labelsHidden()
        } label: {
            menuLabel(String(narrator.model.voiceName(narrator.voice).prefix { $0 != "(" }).trimmingCharacters(in: .whitespaces))
        }
        .modifier(DeskMenu(name: "Voice", value: narrator.model.voiceName(narrator.voice)))
    }

    private func menuLabel(_ text: String) -> some View {
        Text(text).font(.system(size: 13, weight: .medium)).monospacedDigit().lineLimit(1)
            .padding(.horizontal, 8).frame(height: 30)
    }
}

struct VoicePicker: View {
    @ObservedObject var model: BookwormModel
    @ObservedObject var narrator: Narrator

    var body: some View {
        Picker("Voice", selection: $narrator.voice) {
            ForEach(model.voices.isEmpty ? [narrator.voice] : model.voices, id: \.self) {
                Text(narrator.model.voiceName($0)).tag($0)
            }
        }
    }
}

/// A menu that shows only its value.
private struct DeskMenu: ViewModifier {
    let name: String
    let value: String

    func body(content: Content) -> some View {
        content
            .menuStyle(.button)
            .buttonStyle(DeskButtonStyle())
            .menuIndicator(.hidden)
            .fixedSize()
            .help(name)
            .accessibilityLabel(name)
            .accessibilityValue(value)
    }
}
