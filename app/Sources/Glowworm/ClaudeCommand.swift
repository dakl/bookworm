import Foundation

/// One run of the `claude` command, with no tools and none of the user's settings: text in, text out.
enum ClaudeCommand {
    private static let folders = [
        "/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.local/bin", NSHomeDirectory() + "/.claude/local",
    ]

    private struct Reply: Decodable {
        let result: String?
        // swift-format-ignore: AlwaysUseLowerCamelCase, the names in the reply
        let is_error: Bool?
        // swift-format-ignore: AlwaysUseLowerCamelCase
        let total_cost_usd: Double?
    }

    static func run(prompt: String, input: String, dollars: Double) async throws -> (text: String, cost: Double) {
        // `defaults write local.glowworm claudePath …` for one that is somewhere else.
        let own = UserDefaults.standard.string(forKey: "claudePath").map { [$0] } ?? []
        let paths = own + folders.map { $0 + "/claude" }
        guard let path = paths.first(where: FileManager.default.isExecutableFile) else {
            throw EngineError("The claude command is not installed. Install Claude Code first.")
        }
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = [
            "-p", "--model", "sonnet", "--effort", "low", "--tools", "", "--safe-mode", "--strict-mcp-config",
            "--no-session-persistence", "--max-budget-usd", String(dollars), "--output-format", "json",
            "--system-prompt", prompt,
        ]
        process.currentDirectoryURL = .temporaryDirectory
        process.environment = [
            "HOME": NSHomeDirectory(), "USER": NSUserName(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin",
        ]
        let input = Data(input.utf8)
        let (stdin, stdout) = (Pipe(), Pipe())
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        return try await withTaskCancellationHandler {
            try process.run()
            if Task.isCancelled { process.terminate() }
            let data = await Task.detached {
                try? stdin.fileHandleForWriting.write(contentsOf: input)
                try? stdin.fileHandleForWriting.close()
                return stdout.fileHandleForReading.readDataToEndOfFile()
            }.value
            process.waitUntilExit()
            try Task.checkCancellation()
            guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
                throw EngineError("Claude did not answer (status \(process.terminationStatus)).")
            }
            guard reply.is_error != true, let text = reply.result else {
                let reason = reply.result ?? "no reason given"
                throw EngineError(
                    reason.contains("authenticate") || reason.contains("login")
                        ? "Claude is signed out. Run “claude auth login” in Terminal, then try again."
                        : "Claude stopped: \(reason)")
            }
            return (text, reply.total_cost_usd ?? 0)
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}
