import AppKit
import NaturalLanguage
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ReaderModel: NSObject, ObservableObject {
    @Published var text = ""
    @Published var pdf: PDFDocument?  // shown in place of `text` when set
    @Published var pageStarts: [Int] = []
    @Published var isChoosingFile = false
    @Published var title = "Reader"
    @Published var address = ""
    @Published var voices: [String] = []
    @Published var isFetching = false
    @Published var notice: String?

    let speech = SpeechEngine()
    let narrator: Narrator
    private var hotKey: HotKey?
    private var fetching: Task<Void, Never>?

    override init() {
        narrator = Narrator(speech: speech)
        super.init()
        speech.onVoices = { [weak self] in self?.voices = $0 }
        speech.onExit = { [weak self] in self?.notice = $0 }
        speech.start()
        hotKey = HotKey { [weak self] in
            MainActor.assumeIsolated { self?.readSelection() }
        }
        if hotKey == nil { notice = "Another app already uses the ⌃⌥R shortcut." }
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
                    return try await show(pdf: data, title: url.lastPathComponent)
                }
                let page = try await speech.fetch(url)
                if Task.isCancelled { return }
                show(page.text ?? "", title: page.title ?? url.absoluteString)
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
                try await show(pdf: Data(contentsOf: file), title: file.lastPathComponent)
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
            if !Task.isCancelled { isFetching = false }
        }
    }

    /// Shows the pages at once. Play works when the text is ready: a book can take ten seconds.
    private func show(pdf data: Data, title: String) async throws {
        guard let document = PDFDocument(data: data) else { throw EngineError("That is not a PDF Reader can open.") }
        guard !document.isLocked else { throw EngineError("That PDF is locked with a password.") }
        narrator.load([])
        narrator.problem = nil
        pageStarts = []
        text = ""
        pdf = document
        self.title = title
        // A second copy of the document, because the one on screen belongs to the main thread.
        let content = await Task.detached { PDFDocument(data: data).map(pdfContent) }.value
        try Task.checkCancellation()
        guard let content, !content.sentences.isEmpty else {
            throw EngineError("This PDF has no text in it. It may be a scan.")
        }
        isFetching = false
        pageStarts = content.pageStarts
        narrator.load(content.sentences)
        warnAboutLanguage(of: content.sentences.prefix(40).map(\.text).joined(separator: " "))
    }

    private func show(_ string: String, title: String) {
        isFetching = false
        pdf = nil
        // One line ending, so the offsets Reader, the text view and the engine use all agree.
        text = string.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = title
        notice = nil
        warnAboutLanguage(of: text)
        narrator.load(sentences(in: text))
        narrator.play()
    }

    private func warnAboutLanguage(of text: String) {
        let language = NLLanguageRecognizer.dominantLanguage(for: text)
        if let language, language != .english, text.count > 40 {
            let name = Locale(identifier: "en").localizedString(forLanguageCode: language.rawValue) ?? "another language"
            notice = "This looks like \(name). The Kokoro voices here are English only."
        }
    }

    func readSelection() {
        Task {
            do {
                let selection = try await copySelection()
                NSApp.activate()
                read(selection)
            } catch {
                NSApp.activate()
                notice = error.localizedDescription
            }
        }
    }

    func readClipboard() {
        if let string = NSPasteboard.general.string(forType: .string) { read(string) }
    }

    /// The Services menu item, "Read Aloud in Reader". Needs no permission.
    @objc func readService(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard let string = pasteboard.string(forType: .string) else { return }
        NSApp.activate()
        read(string)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = ReaderModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = model
    }
}

@main
struct ReaderApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        // Closing the window leaves the app running, so the shortcut still works.
        Window("Reader", id: "reader") {
            ReaderView(model: delegate.model, narrator: delegate.model.narrator)
        }
        .defaultSize(width: 760, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open PDF…") { delegate.model.isChoosingFile = true }
                    .keyboardShortcut("o")
            }
            CommandGroup(after: .pasteboard) {
                Button("Read Clipboard") { delegate.model.readClipboard() }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
            }
            CommandMenu("Playback") {
                Button("Play or Pause") { delegate.model.narrator.toggle() }
                    .keyboardShortcut("p")
                Button("Previous Sentence") { delegate.model.narrator.skip(-1) }
                    .keyboardShortcut(.leftArrow)
                Button("Next Sentence") { delegate.model.narrator.skip(1) }
                    .keyboardShortcut(.rightArrow)
            }
        }
    }
}

struct ReaderView: View {
    @ObservedObject var model: ReaderModel
    @ObservedObject var narrator: Narrator
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Web address, or text to read", text: $model.address)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(readAddress)
                if model.isFetching { ProgressView().controlSize(.small) }
                Button("Read", action: readAddress).disabled(model.address.isEmpty)
            }
            .padding(12)
            Divider()
            if let message = model.notice ?? narrator.problem {
                Label(message, systemImage: "info.circle")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(.yellow.opacity(0.2))
            }
            if let pdf = model.pdf {
                PDFPane(
                    document: pdf, pageStarts: model.pageStarts, sentence: narrator.currentSentence,
                    word: narrator.currentWord, onCursor: { narrator.moveCursor(to: $0) })
            } else if model.text.isEmpty {
                ContentUnavailableView(
                    "Nothing to read yet", systemImage: "text.viewfinder",
                    description: Text("Select text in any app and press ⌃⌥R, enter a web address above, or drop a PDF here."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TextPane(
                    text: model.text, sentence: narrator.currentSentence?.range, word: narrator.currentWord,
                    onCursor: { narrator.moveCursor(to: $0) })
            }
            Divider()
            controls.padding(12)
        }
        .navigationTitle(model.title)
        .frame(minWidth: 480, minHeight: 360)
        .fileImporter(isPresented: $model.isChoosingFile, allowedContentTypes: [.pdf]) { result in
            if case .success(let file) = result { model.open(file) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            url.isFileURL ? model.open(url) : model.read(url.absoluteString)
            return true
        }
        .onOpenURL { model.open($0) }
    }

    private var controls: some View {
        HStack(spacing: 16) {
            Button { narrator.skip(-1) } label: { Image(systemName: "backward.fill") }
                .help("Previous sentence")
                .accessibilityLabel("Previous sentence")
            Button { narrator.toggle() } label: {
                Image(systemName: narrator.isPlaying ? "pause.fill" : "play.fill").frame(width: 18)
            }
            .help(narrator.isPlaying ? "Pause" : "Play")
            .accessibilityLabel(narrator.isPlaying ? "Pause" : "Play")
            Button { narrator.skip(1) } label: { Image(systemName: "forward.fill") }
                .help("Next sentence")
                .accessibilityLabel("Next sentence")
            if narrator.isWaiting { ProgressView().controlSize(.small) }
            Spacer()
            Picker("Speed", selection: $narrator.rate) {
                ForEach([0.75, 1, 1.25, 1.5, 1.75, 2], id: \.self) { Text("\($0.formatted())×").tag($0) }
            }
            .fixedSize()
            Picker("Voice", selection: $narrator.voice) {
                ForEach(model.voices.isEmpty ? [narrator.voice] : model.voices, id: \.self) {
                    Text(voiceName($0)).tag($0)
                }
            }
            .fixedSize()
        }
        .disabled(model.text.isEmpty && model.pageStarts.isEmpty)
    }

    private func readAddress() {
        if !model.address.isEmpty { model.read(model.address) }
    }

    /// "bm_george" is British, male: "George (UK)".
    private func voiceName(_ id: String) -> String {
        id.dropFirst(3).capitalized + (id.hasPrefix("b") ? " (UK)" : " (US)")
    }
}
