import Foundation

/// Runs the locally installed Codex CLI (already signed in with ChatGPT) once per question.
/// Only the user's typed text goes to stdin: no system prompt, PDF text, page image or history.
/// The CLI is started with an argument array (never through a shell), in an empty temporary directory.
enum CodexLocator {
    /// Order: explicit path, `PATH`, nvm node versions (newest first), then common install folders.
    static func find(custom: String? = nil,
                     environment: [String: String] = ProcessInfo.processInfo.environment,
                     home: URL = FileManager.default.homeDirectoryForCurrentUser,
                     fileManager: FileManager = .default) -> URL? {
        var candidates: [URL] = []
        if let custom = custom ?? environment["QUIETREADER_CODEX"], !custom.isEmpty { candidates.append(URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)) }
        for directory in (environment["PATH"] ?? "").split(separator: ":") where !directory.isEmpty {
            candidates.append(URL(fileURLWithPath: String(directory)).appendingPathComponent("codex"))
        }
        let nvm = home.appendingPathComponent(".nvm/versions/node")
        let versions = ((try? fileManager.contentsOfDirectory(atPath: nvm.path)) ?? []).sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        for version in versions { candidates.append(nvm.appendingPathComponent(version).appendingPathComponent("bin/codex")) }
        for path in ["/opt/homebrew/bin/codex", "/usr/local/bin/codex"] { candidates.append(URL(fileURLWithPath: path)) }
        for relative in [".local/bin/codex", ".npm-global/bin/codex", ".volta/bin/codex", ".bun/bin/codex"] { candidates.append(home.appendingPathComponent(relative)) }
        return candidates.first { fileManager.isExecutableFile(atPath: $0.path) }
    }
}

struct CodexFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum CodexRunner {
    /// `-a` is a global option, so it precedes `exec`. The trailing `-` reads the prompt from stdin.
    static let arguments = ["-a", "never", "exec", "--json", "--ephemeral", "--sandbox", "read-only",
                            "--skip-git-repo-check", "--ignore-user-config", "--color", "never", "-"]

    /// npm shims start with `#!/usr/bin/env node`; a GUI app's PATH usually lacks node, so the shim's own
    /// folder (and the resolved folder) go first. API-key variables are removed so the ChatGPT login is used.
    static func environment(for executable: URL, base: [String: String]) -> [String: String] {
        var env = base
        for name in ["OPENAI_API_KEY", "CODEX_API_KEY", "OPENAI_BASE_URL"] { env[name] = nil }
        var directories = [executable.deletingLastPathComponent().path,
                           executable.resolvingSymlinksInPath().deletingLastPathComponent().path]
        directories += (base["PATH"] ?? "").split(separator: ":").map(String.init)
        directories += ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        var seen = Set<String>()
        env["PATH"] = directories.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ":")
        return env
    }

    /// Reads the CLI's final reply after the turn completes.
    static func run(prompt: String, executable: URL, photo: Data? = nil,
                    baseEnvironment: [String: String] = ProcessInfo.processInfo.environment) async throws -> String {
        let job = CodexJob()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                job.start(executable: executable, environment: environment(for: executable, base: baseEnvironment),
                          prompt: prompt, photo: photo) { continuation.resume(with: $0) }
            }
        } onCancel: { job.cancel() }
    }

    /// Reads failures from JSONL. The answer comes from the final-message file.
    static func failure(in line: String) -> String? {
        guard let data = line.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let type = object["type"] as? String
        if type == "turn.failed", let error = object["error"] as? [String: Any], let message = error["message"] as? String { return clean(message) }
        if type == "error", let message = object["message"] as? String { return clean(message) }
        return nil
    }

    static func answerBody(_ reply: String) -> String {
        // Remove first-person planning lines even when they appear in the final reply.
        let narration = #"(?im)^[ \t]*(?:I(?:['’]ll\b|\s+will\b|\s+am\s+going\s+to\b)|我(?:将(?:会)?|会先|接下来(?:会)?|这就|先(?:来)?(?:算|计算|分析|推导|代入)))[^\r\n]*?(?:[.!?](?=\s|$)|[。！？]|$)[ \t]*"#
        return reply.replacingOccurrences(of: narration, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Error messages are sometimes JSON strings; keep only a short readable sentence.
    static func clean(_ raw: String) -> String {
        var text = raw
        if text.hasPrefix("{"), let data = text.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = object["error"] as? [String: Any], let message = error["message"] as? String { text = message }
            else if let message = object["message"] as? String { text = message }
        }
        let collapsed = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        return collapsed.count > 300 ? String(collapsed.prefix(300)) + "…" : collapsed
    }
}

final class CodexJob: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    private var finished = false
    private var buffer = Data()
    private var failure: String?
    private var stderrTail = Data()

    func start(executable: URL, environment: [String: String], prompt: String, photo: Data?,
               completion: @escaping @Sendable (Result<String, Error>) -> Void) {
        signal(SIGPIPE, SIG_IGN)
        lock.lock()
        if cancelled { lock.unlock(); completion(.failure(CancellationError())); return }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("QuietReader-codex-\(UUID().uuidString)")
        do { try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700]) }
        catch { lock.unlock(); completion(.failure(CodexFailure("无法创建临时目录。"))); return }
        var arguments = CodexRunner.arguments
        let finalReply = work.appendingPathComponent("answer.md")
        arguments.insert(contentsOf: ["--output-last-message", finalReply.path], at: arguments.count - 1)
        if let photo {
            let attachment = work.appendingPathComponent("desk.jpg")
            do {
                try photo.write(to: attachment, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: attachment.path)
                arguments.insert(contentsOf: ["--image=\(attachment.path)", "--"], at: arguments.count - 1)
            } catch {
                lock.unlock(); try? FileManager.default.removeItem(at: work)
                completion(.failure(CodexFailure("无法准备临时桌面照片。"))); return
            }
        }
        let task = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
        task.executableURL = executable; task.arguments = arguments
        task.environment = environment; task.currentDirectoryURL = work
        task.standardInput = input; task.standardOutput = output; task.standardError = errors
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self?.consume(data)
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self?.appendError(data)
        }
        task.terminationHandler = { [weak self] finished in
            guard let self else { return }
            output.fileHandleForReading.readabilityHandler = nil; errors.fileHandleForReading.readabilityHandler = nil
            self.consume(output.fileHandleForReading.readDataToEndOfFile())
            self.appendError(errors.fileHandleForReading.readDataToEndOfFile())
            self.finish(status: finished.terminationStatus, work: work, finalReply: finalReply, completion: completion)
        }
        do { try task.run() }
        catch {
            lock.unlock(); try? FileManager.default.removeItem(at: work)
            completion(.failure(CodexFailure("无法启动 Codex：\(error.localizedDescription)"))); return
        }
        process = task
        lock.unlock()
        DispatchQueue.global().async {
            try? input.fileHandleForWriting.write(contentsOf: Data(prompt.utf8))
            try? input.fileHandleForWriting.close()
        }
    }

    private func consume(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
            failure = CodexRunner.failure(in: line) ?? failure
            buffer.removeSubrange(buffer.startIndex...newline)
        }
    }

    private func appendError(_ data: Data) {
        lock.lock(); stderrTail.append(data)
        if stderrTail.count > 4096 { stderrTail = stderrTail.suffix(4096) }
        lock.unlock()
    }

    private func finish(status: Int32, work: URL, finalReply: URL, completion: @Sendable (Result<String, Error>) -> Void) {
        lock.lock()
        if !buffer.isEmpty {
            failure = CodexRunner.failure(in: String(decoding: buffer, as: UTF8.self)) ?? failure
            buffer = Data()
        }
        if finished { lock.unlock(); return }
        finished = true
        let wasCancelled = cancelled, reason = failure
        let lastError = String(decoding: stderrTail, as: UTF8.self).split(whereSeparator: \.isNewline).last.map { CodexRunner.clean(String($0)) }
        lock.unlock()
        let reply = (try? String(contentsOf: finalReply, encoding: .utf8)) ?? ""
        try? FileManager.default.removeItem(at: work)
        let answer = CodexRunner.answerBody(reply)
        if wasCancelled { completion(.failure(CancellationError())) }
        else if status == 0, !answer.isEmpty { completion(.success(answer)) }
        else if let reason, !reason.isEmpty { completion(.failure(CodexFailure(reason))) }
        else if status != 0 { completion(.failure(CodexFailure((lastError?.isEmpty == false ? lastError! + " " : "") + "(Codex 退出码 \(status))"))) }
        else { completion(.failure(CodexFailure("Codex 没有返回内容。"))) }
    }

    /// Stops the CLI and everything it spawned (the npm shim launches a native child).
    func cancel() {
        lock.lock(); cancelled = true
        let running = process?.isRunning == true ? process : nil
        lock.unlock()
        guard let running else { return }
        let pids = [running.processIdentifier] + Self.descendants(of: running.processIdentifier)
        for pid in pids.reversed() { kill(pid, SIGTERM) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) {
            for pid in pids where kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        }
    }

    private static func descendants(of pid: Int32) -> [Int32] {
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep"); task.arguments = ["-P", String(pid)]
        task.standardOutput = pipe; task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile(); task.waitUntilExit()
        let children = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { Int32($0) }
        return children + children.flatMap { descendants(of: $0) }
    }
}
