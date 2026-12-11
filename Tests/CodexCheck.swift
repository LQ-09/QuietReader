import AppKit
import PDFKit

// Local check of the Codex CLI bridge using fake `codex` scripts. No real Codex call, no network, no credentials.
@main struct CodexCheck {
    @MainActor static func main() {
        let app = NSApplication.shared; app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("qr-codex-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            do {
                let fm = FileManager.default
                try fm.createDirectory(at: root, withIntermediateDirectories: true)
                func script(_ name: String, _ body: String) throws -> URL {
                    let dir = root.appendingPathComponent(name); try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    let file = dir.appendingPathComponent("codex")
                    try ("#!/bin/sh\nD='\(dir.path)'\n" + body).write(to: file, atomically: true, encoding: .utf8)
                    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
                    return file
                }
                func text(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "<missing>" }
                let record = """
                echo x >> "$D/calls"; N=$(wc -l < "$D/calls" | tr -d ' ')
                for a in "$@"; do printf '%s\\n' "$a"; done > "$D/args.$N"
                cat > "$D/stdin.$N"; pwd > "$D/cwd.$N"; echo "${OPENAI_API_KEY-unset}" > "$D/apikey"; echo "$PATH" > "$D/path"

                """
                let okLines = """
                while [ "$#" -gt 0 ]; do
                    if [ "$1" = "--output-last-message" ]; then
                        printf '%s\\n' 'I’ll calculate the Black–Scholes price assuming a European call with no dividends.' 'Hello **world**' > "$2"
                        break
                    fi
                    shift
                done
                printf '%s\\n' '{"type":"thread.started","thread_id":"t"}' '{"type":"item.completed","item":{"id":"i","type":"reasoning","text":"SECRET INTERNAL"}}' '{"type":"item.completed","item":{"id":"j","type":"agent_message","text":"I will show the calculation next."}}' '{"type":"turn.completed","usage":{}}'

                """
                let base = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "OPENAI_API_KEY": "sk-fake-not-real"]

                // 1. Exact stdin, argument array, single call, isolated cwd, no API key, shim folder on PATH.
                let ok = try script("ok", record + okLines)
                let prompt = "  你好 $(touch PWNED) `id` ; rm -rf / 'q' \"z\"\nline2"
                let answer = try await CodexRunner.run(prompt: prompt, executable: ok, baseEnvironment: base)
                let d = ok.deletingLastPathComponent()
                precondition(answer == "Hello **world**", "answer: \(answer)")
                precondition(text(d.appendingPathComponent("stdin.1")) == prompt, "stdin was not exactly the typed text")
                precondition(text(d.appendingPathComponent("calls")).split(separator: "\n").count == 1, "CLI must be called once")
                let args = text(d.appendingPathComponent("args.1")).split(separator: "\n").map(String.init)
                precondition(Array(args.dropLast(3)) == Array(CodexRunner.arguments.dropLast()) &&
                             args.suffix(3).first == "--output-last-message" && args.last == "-", "args: \(args)")
                let cwd = text(d.appendingPathComponent("cwd.1")).trimmingCharacters(in: .whitespacesAndNewlines)
                precondition(cwd.contains("QuietReader-codex-") && !fm.fileExists(atPath: cwd), "cwd must be an isolated temp dir that is removed: \(cwd)")
                precondition(!fm.fileExists(atPath: fm.currentDirectoryPath + "/PWNED"), "shell injection")
                precondition(text(d.appendingPathComponent("apikey")).trimmingCharacters(in: .whitespacesAndNewlines) == "unset", "API key leaked into CLI env")
                precondition(text(d.appendingPathComponent("path")).hasPrefix(d.path + ":"), "shim folder must lead PATH")
                precondition(CodexRunner.answerBody("我会先计算。假设无股息。\n$$C=S N(d_1)-Ke^{-rT}N(d_2)$$") ==
                             "假设无股息。\n$$C=S N(d_1)-Ke^{-rT}N(d_2)$$", "explanation and formula must be preserved")
                print("PASS: exact stdin, argument array, single call, isolated cwd, no API key, PATH, internal events hidden")

                let attached = try script("attachment", record + """
                for arg in "$@"; do
                    case "$arg" in
                        --image=*) image=${arg#--image=} ;;
                    esac
                done
                [ "$image" -ef "$PWD/desk.jpg" ] && [ "$(cat "$image")" = "fake desk image" ] || exit 4
                """ + "\n" + okLines)
                _ = try await CodexRunner.run(prompt: "Read the image", executable: attached,
                                              photo: Data("fake desk image".utf8), baseEnvironment: base)
                let attachedWork = text(attached.deletingLastPathComponent().appendingPathComponent("cwd.1"))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                precondition(!fm.fileExists(atPath: attachedWork), "desk attachment remained on disk")
                print("PASS: one temporary image attachment reaches the CLI and is removed")

                // 2. Failures.
                let failing = try script("fail", record + "printf '%s\\n' '{\"type\":\"error\",\"message\":\"{\\\"error\\\":{\\\"message\\\":\\\"Not logged in\\\"}}\"}' '{\"type\":\"turn.failed\",\"error\":{\"message\":\"Not logged in\"}}'\nexit 1\n")
                do { _ = try await CodexRunner.run(prompt: "q", executable: failing, baseEnvironment: base); preconditionFailure("expected failure") }
                catch { precondition(error.localizedDescription == "Not logged in", "message: \(error.localizedDescription)") }
                let noisy = try script("noisy", "cat >/dev/null; echo 'boom happened' >&2; exit 3\n")
                do { _ = try await CodexRunner.run(prompt: "q", executable: noisy, baseEnvironment: base); preconditionFailure("expected failure") }
                catch { precondition(error.localizedDescription.contains("boom happened") && error.localizedDescription.contains("3"), "message: \(error.localizedDescription)") }
                let empty = try script("empty", "cat >/dev/null\nexit 0\n")
                do { _ = try await CodexRunner.run(prompt: "q", executable: empty, baseEnvironment: base); preconditionFailure("expected failure") }
                catch { precondition(error.localizedDescription.contains("没有返回"), "message: \(error.localizedDescription)") }
                print("PASS: JSONL error, stderr + exit code, and empty output are reported")

                // 3. Cancellation kills the process tree.
                let slow = try script("slow", "echo $$ > \"$D/mainpid\"\nsleep 60 &\necho $! > \"$D/childpid\"\nwait\n")
                let sd = slow.deletingLastPathComponent()
                let job = Task { try await CodexRunner.run(prompt: "q", executable: slow, baseEnvironment: base) }
                for _ in 0..<50 { if fm.fileExists(atPath: sd.appendingPathComponent("childpid").path) { break }; try await Task.sleep(for: .milliseconds(100)) }
                let mainPid = Int32(text(sd.appendingPathComponent("mainpid")).trimmingCharacters(in: .whitespacesAndNewlines))!
                let childPid = Int32(text(sd.appendingPathComponent("childpid")).trimmingCharacters(in: .whitespacesAndNewlines))!
                job.cancel()
                do { _ = try await job.value; preconditionFailure("expected cancellation") } catch { precondition(error is CancellationError, "got \(error)") }
                try await Task.sleep(for: .milliseconds(500))
                precondition(kill(mainPid, 0) != 0 && kill(childPid, 0) != 0, "process tree still alive")
                print("PASS: cancel stops the CLI and its child process")

                // 4. Locator.
                let home = root.appendingPathComponent("home")
                for v in ["v9.0.0", "v24.1.0"] {
                    let bin = home.appendingPathComponent(".nvm/versions/node/\(v)/bin"); try fm.createDirectory(at: bin, withIntermediateDirectories: true)
                    let f = bin.appendingPathComponent("codex"); try "#!/bin/sh\n".write(to: f, atomically: true, encoding: .utf8)
                    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path)
                }
                precondition(CodexLocator.find(environment: ["PATH": "/nonexistent"], home: home)?.path.contains("v24.1.0") == true, "newest nvm node first")
                precondition(CodexLocator.find(custom: ok.path, environment: [:], home: home)?.path == ok.path, "custom path first")
                precondition(CodexLocator.find(environment: ["PATH": d.path], home: home)?.path == ok.path, "PATH lookup")
                print("PASS: locator order (custom, PATH, newest nvm)")

                // 5. Reader integration.
                let pdfURL = root.appendingPathComponent("doc.pdf")
                let image = NSImage(size: NSSize(width: 612, height: 792), flipped: false) { r in NSColor.white.setFill(); r.fill(); return true }
                let doc = PDFDocument(); doc.insert(PDFPage(image: image)!, at: 0); precondition(doc.write(to: pdfURL))
                let reader = Reader()
                reader.open(pdfURL)
                @MainActor func settle() async throws { for _ in 0..<400 { if !reader.sending { return }; try await Task.sleep(for: .milliseconds(50)) }; preconditionFailure("Request did not settle") }
                func calls(_ dir: URL) -> Int { guard fm.fileExists(atPath: dir.appendingPathComponent("calls").path) else { return 0 }; return text(dir.appendingPathComponent("calls")).split(separator: "\n").count }
                let ok2 = try script("ok2", record + okLines); let d2 = ok2.deletingLastPathComponent()
                reader.codexPath = ok2.path
                reader.draft = "   "; reader.send(); precondition(!reader.sending && calls(d2) == 0, "blank input must not call the CLI")
                reader.draft = "first question"; reader.send(); reader.send()
                precondition(reader.sending && reader.draft.isEmpty)
                try await settle()
                precondition(calls(d2) == 1 && text(d2.appendingPathComponent("stdin.1")) == "first question", "double submit or wrong stdin")
                precondition(reader.pageCount == 2 && reader.pdf.document?.page(at: 1)?.string?.contains("Hello world") == true)
                precondition(reader.pdf.document?.page(at: 1)?.string?.contains("calculate") == false)
                reader.draft = "second question"; reader.send(); try await settle()
                precondition(calls(d2) == 2 && text(d2.appendingPathComponent("stdin.2")) == "second question", "history/context must not be sent")
                precondition(reader.pageCount == 3)
                print("PASS: reader sends only typed text once and appends the result")
                let failing2 = try script("fail2", "cat >/dev/null; echo 'oops' >&2; exit 2\n")
                reader.codexPath = failing2.path
                reader.draft = "third question"; reader.send(); try await settle()
                precondition(!reader.error.isEmpty && reader.pageCount == 3 && reader.draft == "third question", "failure must keep existing pages and restore the input")
                let hang = try script("hang", "cat >/dev/null\nsleep 60 &\nwait\n")
                reader.codexPath = hang.path; reader.error = ""
                reader.draft = "to cancel"; reader.send(); try await Task.sleep(for: .milliseconds(400))
                reader.draft = "typed while running"; reader.send()
                reader.stop(); try await settle()
                precondition(!reader.sending && reader.status == "已停止" && reader.pageCount == 3, "cancel state: \(reader.status) \(reader.pageCount)")
                print("PASS: failure and cancel restore the input; no duplicate call while running")
                exit(0)
            } catch { print("FAIL: \(error)"); exit(1) }
        }
        app.run()
    }
}
