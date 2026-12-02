import Foundation

enum AIError: LocalizedError {
    case noKey
    case http(String)
    case api(String)

    var errorDescription: String? {
        switch self {
        case .noKey: return "Add your Anthropic API key in Settings → AI Assistant."
        case .http(let s): return s
        case .api(let s): return "API error: \(s)"
        }
    }
}

/// Minimal streaming client for the Anthropic Messages API.
struct AnthropicClient {
    let apiKey: String
    let model: String

    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!

    private func request(turns: [ChatTurn], maxTokens: Int, stream: Bool) throws -> URLRequest {
        guard !apiKey.isEmpty else { throw AIError.noKey }
        var req = URLRequest(url: AnthropicClient.endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 600
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try AIPrompt.requestBody(model: model, turns: turns, maxTokens: maxTokens, stream: stream)
        return req
    }

    /// Streams text deltas of the assistant reply.
    func stream(turns: [ChatTurn], maxTokens: Int = 8000) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let req = try request(turns: turns, maxTokens: maxTokens, stream: true)
                    let (bytes, response) = try await URLSession.shared.bytes(for: req)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200 else {
                        var body = Data()
                        for try await b in bytes {
                            body.append(b)
                            if body.count > 16_000 { break }
                        }
                        throw AIError.http(SSEParser.errorMessage(from: body, status: status))
                    }
                    var parser = SSEParser()
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        switch parser.feed(line: line) {
                        case .text(let t):
                            continuation.yield(t)
                        case .error(let m):
                            throw AIError.api(m)
                        case .stop(let reason):
                            if reason == "max_tokens" { continuation.yield("\n\n*(Reply reached the length limit — ask “continue” for more.)*") }
                            continuation.finish()
                            return
                        default:
                            break
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Cheap request to confirm the key and model work.
    func validate() async throws {
        let req = try request(turns: [ChatTurn(role: .user, text: "Reply with the single word OK.")], maxTokens: 5, stream: false)
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw AIError.http(SSEParser.errorMessage(from: data, status: status)) }
    }
}
