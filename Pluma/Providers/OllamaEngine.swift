import Foundation

struct OllamaEngine: Sendable {
    private let session: URLSession
    private static let localSession: URLSession = makeSession(.ephemeral)

    init(configuration: URLSessionConfiguration? = nil) {
        session = configuration.map(Self.makeSession) ?? Self.localSession
    }

    private static func makeSession(_ config: URLSessionConfiguration) -> URLSession {
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.connectionProxyDictionary = [:]
        config.httpCookieStorage = nil
        config.timeoutIntervalForResource = RewriteTimeouts.serviceRequest
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private let baseURL = URL(string: "http://127.0.0.1:11434")!

    func availableModels() async throws -> [String] {
        let url = baseURL.appending(path: "api/tags")
        var request = URLRequest(url: url, timeoutInterval: 2)
        request.httpMethod = "GET"

        let data = try await perform(request)

        guard let payload = try? JSONDecoder().decode(ModelListResponse.self, from: data) else {
            throw RewriteEngineError.invalidResponse
        }
        let grouped = Dictionary(grouping: payload.models, by: \.name)
        return grouped.filter { $0.value.count == 1 && $0.value[0].isLocal }.keys.sorted()
    }

    func rewrite(_ text: String, directive: String, model: String) async throws -> String {
        try await requireLocal(model)

        let url = baseURL.appending(path: "api/chat")
        var request = URLRequest(url: url, timeoutInterval: RewriteTimeouts.serviceRequest)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(
            ChatRequest(
                model: model,
                messages: [
                    .init(role: "system", content: PromptComposer.systemInstructions),
                    .init(
                        role: "user",
                        content: PromptComposer.userPrompt(directive: directive, text: text)
                    )
                ],
                stream: false,
                options: .init(numPredict: nil, temperature: 0, seed: 0)
            )
        )

        let data = try await perform(request)

        guard let payload = try? JSONDecoder().decode(ChatResponse.self, from: data),
              payload.message.role == "assistant", payload.done != false, payload.error == nil
        else { throw RewriteEngineError.invalidResponse }
        let output = payload.message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !output.isEmpty else {
            throw RewriteEngineError.invalidResponse
        }
        return try RewriteRunner.validatedOutput(output, original: text)
    }

    func draftReply(
        intent: String,
        conversation: String?,
        model: String,
        memory: String? = nil,
        styleProfile: String? = nil
    ) async throws -> String {
        try await requireLocal(model)

        let url = baseURL.appending(path: "api/chat")
        var request = URLRequest(url: url, timeoutInterval: RewriteTimeouts.serviceRequest)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(
            ChatRequest(
                model: model,
                messages: [
                    .init(
                        role: "system",
                        content: PromptComposer.draftReplyInstructions(styleProfile: styleProfile)
                    ),
                    .init(
                        role: "user",
                        content: PromptComposer.draftReplyUserPrompt(
                            intent: intent, conversation: conversation, memory: memory
                        )
                    )
                ],
                stream: false,
                options: .init(numPredict: 500, temperature: 0.4)
            )
        )

        let data = try await perform(request)

        guard let payload = try? JSONDecoder().decode(ChatResponse.self, from: data),
              payload.message.role == "assistant", payload.done != false, payload.error == nil
        else { throw RewriteEngineError.invalidResponse }
        let output = payload.message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !output.isEmpty else {
            throw RewriteEngineError.invalidResponse
        }
        return output
    }

    func complete(
        _ context: String,
        model: String,
        surrounding: String? = nil,
        conversation: String? = nil,
        memory: String? = nil,
        styleProfile: String? = nil,
        directives: [CompletionDirective] = CompletionDirective.defaultChain
    ) async throws -> String {
        try await requireLocal(model)

        let url = baseURL.appending(path: "api/chat")
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(
            ChatRequest(
                model: model,
                messages: [
                    .init(
                        role: "system",
                        content: PromptComposer.completionInstructions(
                            styleProfile: styleProfile, directives: directives
                        )
                    ),
                    .init(
                        role: "user",
                        content: PromptComposer.completionUserPrompt(
                            context: context, surrounding: surrounding,
                            conversation: conversation, memory: memory
                        )
                    )
                ],
                stream: false,
                options: .init(numPredict: 64, temperature: 0.3)
            )
        )

        let data = try await perform(request)

        guard let payload = try? JSONDecoder().decode(ChatResponse.self, from: data),
              payload.message.role == "assistant", payload.done != false, payload.error == nil
        else { throw RewriteEngineError.invalidResponse }
        let output = payload.message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !output.isEmpty else {
            throw RewriteEngineError.invalidResponse
        }
        return output
    }

    private func requireLocal(_ model: String) async throws {
        guard !model.isEmpty else { throw RewriteEngineError.noOllamaModels }
        guard try await availableModels().contains(model) else {
            throw RewriteEngineError.modelUnavailable("Choose an installed local Ollama model. Remote and unverified models are disabled.")
        }
    }

    static func allows(_ url: URL?) -> Bool {
        guard let url, url.scheme == "http", url.host == "127.0.0.1", url.port == 11434,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
        else { return false }
        return ["/api/tags", "/api/chat"].contains(url.path)
    }

    private func perform(_ request: URLRequest) async throws -> Data {
        guard Self.allows(request.url) else { throw RewriteEngineError.invalidResponse }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, Self.allows(http.url),
                  http.url == request.url else { throw RewriteEngineError.invalidResponse }
            switch http.statusCode {
            case 200..<300: return data
            case 300..<400: throw RewriteEngineError.modelUnavailable("Ollama redirects are disabled.")
            case 404: throw RewriteEngineError.modelUnavailable("Refresh your local Ollama models.")
            default: throw RewriteEngineError.modelUnavailable("Ollama returned HTTP \(http.statusCode). Check the local server.")
            }
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .timedOut: throw RewriteEngineError.serviceTimedOut
            default: throw RewriteEngineError.modelUnavailable("Start Ollama on this Mac, then check again.")
            }
        }
    }
}

private extension OllamaEngine {
    struct ModelListResponse: Decodable {
        let models: [Model]
    }

    struct Model: Decodable {
        let name: String
        let digest: String?
        let size: Int64?
        let details: Details?
        let remote_model: String?
        let remote_host: String?

        struct Details: Decodable { let format: String? }

        var isLocal: Bool {
            let lower = name.lowercased()
            return !name.isEmpty && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
                && (size ?? 0) > 0 && digest?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                && details?.format?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                && remote_model == nil && remote_host == nil
                && !lower.contains(":cloud") && !lower.contains("-cloud")
                && !lower.hasPrefix("cloud/") && !lower.hasPrefix("cloud:")
        }
    }

    struct ChatRequest: Encodable {
        let model: String
        let messages: [Message]
        let stream: Bool
        var options: Options?

        struct Options: Encodable {
            let numPredict: Int?
            let temperature: Double
            var seed: Int? = nil

            enum CodingKeys: String, CodingKey {
                case numPredict = "num_predict"
                case temperature, seed
            }
        }
    }

    struct Message: Codable {
        let role: String
        let content: String
    }

    struct ChatResponse: Decodable {
        let done: Bool?
        let error: String?
        let message: Message
    }
}
