import AVFoundation
import Combine
import os

private let log = Logger(subsystem: "local.glowworm", category: "narrator")

/// Plays a document sentence by sentence and says which word is being heard.
@MainActor
final class Narrator: ObservableObject {
    @Published private(set) var currentWord: NSRange?
    @Published private(set) var currentSentence: Sentence?
    @Published private(set) var isPlaying = false
    @Published private(set) var isWaiting = false  // playing, but no audio ready yet
    @Published var problem: String?
    static let rates = [0.75, 1, 1.25, 1.5, 1.75, 2]
    @Published var rate: Double = UserDefaults.standard.object(forKey: "rate") as? Double ?? 1 {
        didSet {
            pitch.rate = Float(rate)
            UserDefaults.standard.set(rate, forKey: "rate")
        }
    }
    @Published var model = VoiceModel.saved {
        didSet {
            guard model != oldValue else { return }
            UserDefaults.standard.set(model.rawValue, forKey: "model")
            voice = model.savedVoice  // restarts: no two models share a voice
        }
    }
    @Published var voice: String = VoiceModel.saved.savedVoice {
        didSet {
            model.save(voice: voice)
            if voice != oldValue { restartWithNewSound() }
        }
    }
    /// "7.4 V" is sent through a small language model first, and read as "seven point four volts".
    @Published var spellsOut = UserDefaults.standard.object(forKey: "spellsOut") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(spellsOut, forKey: "spellsOut")
            if spellsOut != oldValue { restartWithNewSound() }
        }
    }

    /// Takes effect from the next sentence that is made ready to play.
    @Published var pauses = Pauses.saved {
        didSet { pauses.save() }
    }

    private struct Clip {
        let samples: [Float]
        let words: [Word]
        let speech: Range<Int>  // the samples between the model's silences
    }

    private struct Scheduled {
        let sentence: Int
        let start: AVAudioFramePosition  // on the player's own clock
        let end: AVAudioFramePosition
        let offset: Double  // seconds skipped at the front of the clip
    }

    private static let sampleRate = 24000.0
    private let format = AVAudioFormat(standardFormatWithSampleRate: Narrator.sampleRate, channels: 1)!
    private let speech: SpeechEngine
    private let audio = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let pitch = AVAudioUnitTimePitch()
    private var timer: Timer?

    private(set) var sentenceList: [Sentence] = []
    private var progress = Progress()
    /// What the voice has said so far, to tell how long the rest takes. Starts with a guess.
    private static let guess = (characters: 1700.0, seconds: 100.0)
    private var pace = Narrator.guess
    private var clips: [Int: Clip] = [:]
    private var queue: [Scheduled] = []
    private var nextSentence = 0
    private var startCharacter: Int?  // first character to speak after a jump
    private var cursor: Int?  // moved by the reader since the last play; Play starts here
    private var nextFrame: AVAudioFramePosition = 0
    private var requesting: Task<Void, Never>?
    private var generation = 0  // bumped when clips in flight become worthless

    init(speech: SpeechEngine) {
        self.speech = speech
        audio.attach(player)
        audio.attach(pitch)
        audio.connect(player, to: pitch, format: format)
        audio.connect(pitch, to: audio.mainMixerNode, format: format)
        pitch.rate = Float(rate)
        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: audio, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.outputChanged() }
        }
    }

    // MARK: Controls

    /// Document offset of the last word heard. A click does not move it: a stray one must not lose the place.
    private(set) var place = 0

    /// Shows the sentence at `position` without playing it.
    func load(_ sentences: [Sentence], at position: Int = 0) {
        stop()
        generation += 1
        requesting = nil
        clips = [:]
        sentenceList = sentences
        progress = Progress(sentences)
        problem = sentenceList.isEmpty ? "There is nothing to read in that text." : nil
        nextSentence = 0
        startCharacter = nil
        cursor = nil
        place = 0
        guard position > 0, !sentences.isEmpty else { return }
        nextSentence = sentenceIndex(at: position)
        startCharacter = position
        place = position
        currentSentence = sentenceList[nextSentence]
    }

    /// Takes over what to say from here on. What is already made and waiting is said first.
    func use(_ sentences: [Sentence]) {
        guard sentences.map(\.text) == sentenceList.map(\.text), sentences != sentenceList else { return }
        let made = Set(queue.map(\.sentence))
        for index in sentences.indices where sentences[index].spoken != sentenceList[index].spoken && !made.contains(index) {
            clips[index] = nil
        }
        generation += 1
        requesting = nil
        if let currentSentence, let index = sentenceList.firstIndex(of: currentSentence) {
            self.currentSentence = sentences[index]
        }
        sentenceList = sentences
        progress = Progress(sentences)
        if isPlaying { pump() }
    }

    func play() {
        guard !sentenceList.isEmpty, !isPlaying else { return }
        if let cursor { return play(from: cursor) }
        if queue.isEmpty, nextSentence >= sentenceList.count { nextSentence = 0 }
        resume()
    }

    func play(from character: Int) {
        guard !sentenceList.isEmpty else { return }
        jump(toSentence: sentenceIndex(at: character), character: character)
    }

    func pause() {
        player.pause()
        isPlaying = false
        isWaiting = false
        timer?.invalidate()
    }

    func toggle() { isPlaying ? pause() : play() }

    /// Never starts or stops the sound; the next Play does.
    func moveCursor(to character: Int) { cursor = character }

    /// The sentence under `character`, or the next one on the page when it is in a gap.
    /// Reading order is not page order in a PDF, so this is a search and not a first match.
    private func sentenceIndex(at character: Int) -> Int {
        sentenceList.firstIndex { $0.range.contains(character) && $0.pieces.contains { $0.contains(character) } }
            ?? sentenceList.indices.filter { sentenceList[$0].range.location > character }
            .min { sentenceList[$0].range.location < sentenceList[$1].range.location }
            ?? sentenceList.count - 1
    }

    func skip(_ count: Int) {
        guard !sentenceList.isEmpty else { return }
        var target = readingSentence + count
        while sentenceList.indices.contains(target), sentenceList[target].speech.isEmpty { target += count.signum() }
        target = min(max(target, 0), sentenceList.count - 1)
        jump(toSentence: target, character: nil)
    }

    /// The next faster or slower speed in the list.
    func changeRate(_ step: Int) {
        rate = (step > 0 ? Self.rates.first { $0 > rate } : Self.rates.last { $0 < rate }) ?? rate
    }

    /// Goes to the start of the sentence at `fraction`, playing only if it already was.
    func seek(to fraction: Double) {
        guard !sentenceList.isEmpty else { return }
        jump(toSentence: progress.sentence(at: fraction), character: nil, plays: isPlaying)
    }

    // MARK: Progress

    /// 0 at the start of the document, 1 when it has been read to the end.
    var fraction: Double {
        progress.fraction(
            sentence: readingSentence, of: sentenceList, character: currentWord?.location ?? startCharacter)
    }

    /// Seconds the whole document takes at normal speed. An estimate, better the more has been heard.
    var duration: Double { Double(progress.total) * pace.seconds / pace.characters }

    /// Document offset of the place being read, or of the place at `fraction`.
    func location(at fraction: Double? = nil) -> Int {
        guard let last = sentenceList.indices.last else { return 0 }
        if let fraction { return sentenceList[progress.sentence(at: fraction)].range.location }
        return currentWord?.location ?? sentenceList[min(readingSentence, last)].range.location
    }

    /// The sentence being heard, or the one that will be heard next.
    private var readingSentence: Int { queue.first?.sentence ?? nextSentence }

    private func jump(toSentence index: Int, character: Int?, plays: Bool = true) {
        stop()
        cursor = nil
        nextSentence = index
        startCharacter = character
        place = character ?? sentenceList[index].range.location
        if plays { resume() } else { currentSentence = sentenceList[index] }
    }

    private func restartWithNewSound() {
        guard !sentenceList.isEmpty else { return }
        let wasPlaying = isPlaying
        let sentence = readingSentence
        let character = currentWord?.location ?? startCharacter
        let shown = currentSentence
        stop()
        currentSentence = shown
        generation += 1
        requesting = nil
        clips = [:]
        pace = Self.guess
        nextSentence = sentence
        startCharacter = character
        if wasPlaying { resume() }
    }

    /// Headphones came or went: the engine has stopped, so pick up at the same word.
    private func outputChanged() {
        guard isPlaying else { return }
        let sentence = readingSentence
        let character = currentWord?.location
        jump(toSentence: sentence, character: character)
    }

    private func stop() {
        player.stop()  // also resets the player's clock to zero
        queue = []
        nextFrame = 0
        pause()
        currentWord = nil
        currentSentence = nil
    }

    private func resume() {
        do { if !audio.isRunning { try audio.start() } } catch {
            problem = "The sound output did not start: \(error.localizedDescription)"
            return
        }
        player.play()
        isPlaying = true
        timer?.invalidate()
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)  // keeps going while a menu or scroll is live
        self.timer = timer
        pump()
    }

    // MARK: Clock

    private var playedFrames: AVAudioFramePosition {
        guard let render = player.lastRenderTime, render.isSampleTimeValid,
            let time = player.playerTime(forNodeTime: render)
        else { return 0 }
        return time.sampleTime
    }

    private func tick() {
        let played = playedFrames
        // What is rendered now is heard later, by 100 ms or more on Bluetooth.
        let latency = audio.outputNode.presentationLatency + pitch.latency
        let heard = played - AVAudioFramePosition(latency * rate * Self.sampleRate)
        while let first = queue.first, heard >= first.end { queue.removeFirst() }
        pump()
        isWaiting = queue.isEmpty
        guard let item = queue.first, heard >= item.start, let clip = clips[item.sentence] else {
            if queue.isEmpty, nextSentence >= sentenceList.count {
                place = 0
                stop()
            }
            return
        }
        let time = Double(heard - item.start) / Self.sampleRate + item.offset
        let range = word(at: time, in: clip.words)?.range
        let sentence = sentenceList[item.sentence]
        if sentence != currentSentence { currentSentence = sentence }
        if let range, range != currentWord {
            place = range.location
            currentWord = range
            log.debug("word \(range.location) sentence \(item.sentence) at \(time, format: .fixed(precision: 3))")
        }
    }

    // MARK: Supply

    private func pump() {
        while queue.count < 2, nextSentence < sentenceList.count {
            if !sentenceList[nextSentence].speech.isEmpty {
                guard let clip = clips[nextSentence] else { break }
                schedule(clip, sentence: nextSentence)
            }
            nextSentence += 1
            startCharacter = nil
        }
        // Keep the clips around the reading point only; a long article is a lot of samples.
        let reading = readingSentence
        let coming = (reading..<max(reading, sentenceList.count)).lazy
            .filter { [sentenceList] in !sentenceList[$0].speech.isEmpty }.prefix(7)
        clips = clips.filter { $0.key >= reading - 2 && $0.key <= coming.last ?? reading }
        // One request at a time, so that after a jump at most one stale sentence is in the way.
        guard requesting == nil,
            let wanted = coming.prefix(4).first(where: { clips[$0] == nil })
        else { return }
        let sentence = sentenceList[wanted]
        let generation = generation
        requesting = Task {
            let clip = await clip(for: sentence)
            guard generation == self.generation else { return }
            requesting = nil
            if let clip {
                clips[wanted] = clip
                pace.characters += Double(sentence.speech.utf16.count)
                pace.seconds +=
                    pauses.isShaped
                    ? Double(clip.speech.count) / Self.sampleRate + pauses.gap(after: sentence)
                    : Double(clip.samples.count) / Self.sampleRate
                if isPlaying { pump() }
            } else {
                pause()
            }
        }
    }

    private func clip(for sentence: Sentence) async -> Clip? {
        do {
            let reply = try await speech.speak(sentence.speech, model: model, voice: voice, spellsOut: spellsOut)
            let data = Data(base64Encoded: reply.audio ?? "") ?? Data()
            let samples = data.withUnsafeBytes { raw in raw.bindMemory(to: Int16.self).map { Float($0) / 32768 } }
            let words = (reply.words ?? []).map { row in
                Word(
                    range: sentence.heardRange(NSRange(location: Int(row[0]), length: Int(row[1] - row[0]))),
                    start: row[2], end: row[3])
            }
            return Clip(samples: samples, words: words, speech: Pauses.speech(in: samples, sampleRate: Self.sampleRate))
        } catch {
            problem = error.localizedDescription
            return nil
        }
    }

    private func schedule(_ clip: Clip, sentence: Int) {
        var offset = 0.0
        if let startCharacter, let word = clip.words.first(where: { NSMaxRange($0.range) > startCharacter }) {
            offset = word.start
        }
        let shaped = pauses.isShaped
        if shaped { offset = max(offset, Double(clip.speech.lowerBound) / Self.sampleRate) }
        let first = min(Int(offset * Self.sampleRate), clip.samples.count)
        let count = (shaped ? clip.speech.upperBound : clip.samples.count) - first
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
        else { return }
        buffer.frameLength = AVAudioFrameCount(count)
        let channel = buffer.floatChannelData![0]
        clip.samples.withUnsafeBufferPointer { samples in
            channel.update(from: samples.baseAddress! + first, count: count)
        }
        if shaped { Pauses.fadeEdges(channel, count: count, sampleRate: Self.sampleRate) }
        // An explicit start time, because the player's clock runs on through a gap in the supply.
        let start = max(nextFrame, playedFrames + 2400)
        player.scheduleBuffer(buffer, at: AVAudioTime(sampleTime: start, atRate: Self.sampleRate))
        let end = start + AVAudioFramePosition(count)
        queue.append(Scheduled(sentence: sentence, start: start, end: end, offset: offset))
        // The player's frames are sped up by `rate`, so a gap heard as g seconds is g × rate of them.
        let gap = shaped ? Pauses.heard(pauses.gap(after: sentenceList[sentence]), rate: rate) * rate : 0
        nextFrame = end + AVAudioFramePosition(gap * Self.sampleRate)
    }
}
