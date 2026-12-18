import Foundation

enum OpenAIChatEngine {
    static func rewrite(
        _ text: String,
        directive: String,
        model: OpenAIChatModel,
        session: URLSession = .shared
    ) async throws -> String {
        try await respond(
            body: payload(text: text, directive: directive, model: model),
            original: text,
            session: session
        )
    }

    // The previously missing OpenAI generation path: composing a fresh reply
    // rather than editing supplied text. Same Responses call, different prompt.
    static func draftReply(
        intent: String,
        conversation: String?,
        model: OpenAIChatModel,
        memory: String? = nil,
        styleProfile: String? = nil,
        session: URLSession = .shared
    ) async throws -> String {
        try await respond(
            body: [
                "model": model.rawValue,
                "instructions": PromptComposer.draftReplyInstructions(styleProfile: styleProfile),
                "input": PromptComposer.draftReplyUserPrompt(
                    intent: intent, conversation: conversation, memory: memory
                ),
                "reasoning": ["effort": "none"],
                "store": false
            ],
            session: session
        )
    }

    private static func respond(
        body: [String: Any],
        original: String? = nil,
        session: URLSession
    ) async throws -> String {
        guard let key = OpenAIKey.current else {
            throw RewriteEngineError.modelUnavailable("Add an OpenAI API key in settings")
        }

        var request = URLRequest(url: try OpenAIEndpoint.url("responses"))
        request.timeoutInterval = RewriteTimeouts.serviceRequest
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw RewriteEngineError.invalidResponse }
        guard http.statusCode == 200 else {
            // A gateway can echo the transcript in its error body. Don't forward
            // it to callers that log failures when falling back to plain speech.
            throw RewriteEngineError.modelUnavailable("Text generation failed (HTTP \(http.statusCode)).")
        }
        return try validatedResponse(data, original: original)
    }

    static func validatedResponse(_ data: Data, original: String?) throws -> String {
        let reply = try JSONDecoder().decode(ResponsesReply.self, from: data)
        let output = try reply.completedText()
        return try RewriteRunner.validatedOutput(output, original: original)
    }

    // Reasoning effort is none deliberately: this is a mechanical edit in the
    // middle of a keystroke, and a model that deliberates first is a model the
    // user waits on.
    static func payload(
        text: String, directive: String, model: OpenAIChatModel
    ) -> [String: Any] {
        [
            "model": model.rawValue,
            "instructions": PromptComposer.systemInstructions,
            "input": PromptComposer.userPrompt(directive: directive, text: text),
            "reasoning": ["effort": "none"],
            "store": false
        ]
    }

    // A successful HTTP request can still contain unfinished output, a refusal,
    // or partial text. A convenience output_text must never override that state.
    private struct ResponsesReply: Decodable {
        struct Failure: Decodable {}
        struct Output: Decodable {
            struct Content: Decodable {
                let type: String
                let text: String?
                let refusal: String?
            }

            let type: String
            let status: String?
            let content: [Content]?
        }

        let status: String
        let error: Failure?
        let incompleteDetails: Failure?
        let outputText: String?
        let output: [Output]?

        enum CodingKeys: String, CodingKey {
            case status, error, output
            case incompleteDetails = "incomplete_details"
            case outputText = "output_text"
        }

        func completedText() throws -> String {
            guard status == "completed", error == nil, incompleteDetails == nil else {
                throw RewriteEngineError.invalidResponse
            }
            guard let output else {
                guard let outputText else { throw RewriteEngineError.invalidResponse }
                return outputText
            }
            var text = ""
            for item in output {
                guard item.status == nil || item.status == "completed" else {
                    throw RewriteEngineError.invalidResponse
                }
                if item.type == "reasoning" { continue }
                guard item.type == "message", let content = item.content, !content.isEmpty else {
                    throw RewriteEngineError.invalidResponse
                }
                for part in content {
                    guard part.type == "output_text", part.refusal == nil, let segment = part.text else {
                        throw RewriteEngineError.invalidResponse
                    }
                    text += segment
                }
            }
            return text
        }
    }
}
