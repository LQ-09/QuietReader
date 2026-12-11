import Foundation
import AppKit
import PDFKit

@main struct Checks {
    @MainActor static func main() async throws {
        var config = Connection(baseURL: "https://api.openai.com/v1/chat/completions", model: "gpt-5.4-mini", format: "responses")
        assert(try! config.base().absoluteString == "https://api.openai.com/v1")
        let sample = ChatMessage(role: "user", text: "Explain this", context: "[p. 2] A fact", scope: "Page 2")
        let request = try config.request(messages: [sample], image: Data([1, 2]), key: "test-secret")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        assert(body["max_tokens"] == nil && body["max_output_tokens"] as? Int == 8192)
        assert(body["store"] as? Bool == false)
        assert(request.url!.absoluteString == "https://api.openai.com/v1/responses")
        assert((body["input"] as? [[String: Any]])?.count == 2)
        config.format = "chat"
        let chat = try config.request(messages: [sample], image: nil, key: "test-secret")
        let chatBody = try JSONSerialization.jsonObject(with: chat.httpBody!) as! [String: Any]
        assert(chatBody["max_tokens"] == nil && chatBody["max_completion_tokens"] != nil)
        assert(chat.url!.path == "/v1/chat/completions")
        for bad in ["http://example.com/v1", "https://user:secret@example.com", "https://api.openai.com/v1?key=abc", "https://api.openai.com/#x", "file:///tmp/test"] {
            config.baseURL = bad
            do { _ = try config.base(); fatalError("Accepted unsafe URL") } catch {}
        }
        let message = ChatAPI.errorText(Data(#"{"error":{"message":"Unsupported parameter; test-secret"}}"#.utf8), status: 400, key: "test-secret")
        assert(message.contains("Unsupported parameter") && !message.contains("test-secret"))
        assert(try! ChatAPI.parse(#"{"type":"response.output_text.delta","delta":"Hi"}"#, format: "responses").text == "Hi")
        assert(try! ChatAPI.parse(#"{"type":"response.completed","response":{"usage":{"input_tokens":2,"output_tokens":1}}}"#, format: "responses").done)
        assert(try! ChatAPI.parse(#"{"type":"response.incomplete","response":{}}"#, format: "responses").error != nil)
        assert(try! ChatAPI.parse(#"{"choices":[{"delta":{"content":"Hi"}}]}"#, format: "chat").text == "Hi")
        assert(try! ChatAPI.parse("[DONE]", format: "chat").done)
        let decoded = try JSONDecoder().decode([ChatMessage].self, from: JSONEncoder().encode([sample]))
        assert(decoded.first?.context == sample.context)
        if CommandLine.arguments.count > 1 {
            let port = CommandLine.arguments[1]
            var received = ""
            config = Connection(baseURL: "http://127.0.0.1:\(port)/v1", model: "fixture", format: "responses")
            _ = try await ChatAPI.stream(connection: config, key: "mock-key", messages: [sample], image: nil) { received += $0 }
            assert(received == "Hello reader.")
            config.format = "chat"; received = ""
            _ = try await ChatAPI.stream(connection: config, key: "mock-key", messages: [sample], image: nil) { received += $0 }
            assert(received == "Hello reader.")
            config.model = "error"
            do { _ = try await ChatAPI.stream(connection: config, key: "mock-key", messages: [sample], image: nil) { _ in }; fatalError("Expected HTTP error") }
            catch { assert(error.localizedDescription.contains("Unsupported fixture parameter")) }
            config.model = "disconnect"
            do { _ = try await ChatAPI.stream(connection: config, key: "mock-key", messages: [sample], image: nil) { _ in }; fatalError("Expected stream error") }
            catch { assert(error.localizedDescription.contains("连接提前结束")) }
            config.model = "redirect"
            do { _ = try await ChatAPI.stream(connection: config, key: "mock-key", messages: [sample], image: nil) { _ in }; fatalError("Expected redirect error") }
            catch { assert(error.localizedDescription.contains("HTTP 307")) }
        }
        print("PASS: request formats, URL validation, error redaction, SSE parsing, persistence, both streaming protocols, server errors, truncated stream, redirect blocking")
    }
}
