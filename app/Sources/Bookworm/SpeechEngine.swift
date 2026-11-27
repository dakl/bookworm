import Foundation

struct EngineError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct Reply: Decodable {
    let id: Int
    var audio: String?
    var words: [[Double]]?
    var title: String?
    var text: String?
    var voices: [String]?
    var error: String?
}

/// The Python child process: one JSON request per line in, one reply per line out.
@MainActor
final class SpeechEngine {
    private let process = Process()
    private let input = Pipe()
    private var waiting: [Int: CheckedContinuation<Reply, Error>] = [:]
    private var nextID = 1
    private var buffer = Data()
    private var failure: EngineError?
    var onExit: (String) -> Void = { _ in }

    func start() {
        // A build for this Mac runs the engine from the checkout; one for a DMG has it inside.
        let directory =
            Bundle.main.object(forInfoDictionaryKey: "BookwormEngineDirectory") as? String
            ?? Bundle.main.bundlePath + "/Contents/Resources/engine"
        let output = Pipe()
        process.executableURL = URL(filePath: directory + "/.venv/bin/python")
        process.arguments = [directory + "/engine.py"]
        process.currentDirectoryURL = URL(filePath: directory)
        process.standardInput = input
        process.standardOutput = output
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.receive(data) } }
        }
        process.terminationHandler = { process in
            let status = process.terminationStatus
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.fail("The speech engine stopped (status \(status)).") }
            }
        }
        // A write to a dead child must be an error, not a SIGPIPE that kills the app.
        signal(SIGPIPE, SIG_IGN)
        do { try process.run() } catch { fail("The speech engine did not start: \(error.localizedDescription)") }
    }

    /// Makes the model ready, and returns its voices.
    func load(_ model: VoiceModel) async throws -> [String] {
        try await send(["cmd": "load", "model": model.rawValue]).voices ?? []
    }

    func speak(_ text: String, model: VoiceModel, voice: String, spellsOut: Bool) async throws -> Reply {
        try await send([
            "cmd": "speak", "text": text, "model": model.rawValue, "voice": voice, "spell_out": spellsOut,
        ])
    }

    func fetch(_ url: URL) async throws -> Reply {
        try await send(["cmd": "fetch", "url": url.absoluteString])
    }

    private func send(_ request: [String: Any]) async throws -> Reply {
        if let failure { throw failure }
        let id = nextID
        nextID += 1
        var line = try JSONSerialization.data(withJSONObject: request.merging(["id": id]) { $1 })
        line.append(0x0A)
        return try await withCheckedThrowingContinuation { continuation in
            waiting[id] = continuation
            do { try input.fileHandleForWriting.write(contentsOf: line) } catch {
                waiting.removeValue(forKey: id)?.resume(throwing: error)
            }
        }
    }

    private func receive(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer = Data(buffer[(newline + 1)...])
            guard let reply = try? JSONDecoder().decode(Reply.self, from: line) else { continue }
            guard let continuation = waiting.removeValue(forKey: reply.id) else { continue }
            if let error = reply.error {
                continuation.resume(throwing: EngineError(error))
            } else {
                continuation.resume(returning: reply)
            }
        }
    }

    private func fail(_ message: String) {
        let error = EngineError(message)
        failure = error
        for request in waiting.values { request.resume(throwing: error) }
        waiting = [:]
        onExit(message)
    }
}
