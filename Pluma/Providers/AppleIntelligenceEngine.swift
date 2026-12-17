import Foundation
import FoundationModels

enum AppleIntelligenceEngine {
    private static let model = SystemLanguageModel(
        useCase: .general,
        guardrails: .permissiveContentTransformations
    )

    // Foundation Models cancels overlapping sessions on the same system model.
    // Every rewrite, completion, and spelling pass shares this gate so only one
    // LanguageModelSession is live at a time — others wait their turn.
    private static let gate = SessionGate()

    private actor SessionGate {
        func run<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
            try await operation()
        }
    }

    static func status() -> ProviderStatus {
        switch model.availability {
        case .available:
            ProviderStatus(
                state: .ready,
                title: "Apple Intelligence ready",
                detail: "Private and on-device.",
                symbolName: "apple.intelligence"
            )
        case .unavailable(.modelNotReady):
            ProviderStatus(
                state: .waiting,
                title: "Model downloading",
                detail: "Apple Intelligence will be ready when the download finishes.",
                symbolName: "arrow.down.circle"
            )
        case .unavailable(.appleIntelligenceNotEnabled):
            ProviderStatus(
                state: .unavailable,
                title: "Apple Intelligence is off",
                detail: "Turn it on in System Settings to use the default model.",
                symbolName: "apple.intelligence"
            )
        case .unavailable(.deviceNotEligible):
            ProviderStatus(
                state: .unavailable,
                title: "Mac not supported",
                detail: "Choose Ollama to use another local model.",
                symbolName: "exclamationmark.triangle"
            )
        @unknown default:
            ProviderStatus(
                state: .unavailable,
                title: "Model unavailable",
                detail: "Apple Intelligence is not available right now.",
                symbolName: "exclamationmark.triangle"
            )
        }
    }

    static func rewrite(_ text: String, directive: String) async throws -> String {
        try await gate.run {
            try await rewriteUnlocked(text, directive: directive)
        }
    }

    static func complete(
        _ context: String,
        surrounding: String? = nil,
        conversation: String? = nil,
        memory: String? = nil,
        styleProfile: String? = nil,
        directives: [CompletionDirective] = CompletionDirective.defaultChain
    ) async throws -> String {
        try await gate.run {
            try await completeUnlocked(
                context, surrounding: surrounding, conversation: conversation,
                memory: memory, styleProfile: styleProfile, directives: directives
            )
        }
    }

    // A full reply from the visible thread plus the user's intent. Shares the
    // session gate: a draft racing a completion would cancel both.
    static func draftReply(
        intent: String,
        conversation: String?,
        memory: String? = nil,
        styleProfile: String? = nil
    ) async throws -> String {
        try await gate.run {
            try await draftReplyUnlocked(
                intent: intent, conversation: conversation,
                memory: memory, styleProfile: styleProfile
            )
        }
    }

    // One corrected word for a misspelling or garbled fragment. Queued behind
    // the same gate as completions so a spelling pass never races a suggestion.
    // `preceding` is the text before the token; the model uses it to pick among
    // plausible fixes (system admini → administrator).
    static func correctSpelling(word: String, preceding: String) async throws -> String {
        try await gate.run {
            try await correctSpellingUnlocked(word: word, preceding: preceding)
        }
    }

    private static func rewriteUnlocked(_ text: String, directive: String) async throws -> String {
        guard model.isAvailable else {
            throw RewriteEngineError.modelUnavailable(status().detail)
        }

        let session = LanguageModelSession(
            model: model,
            instructions: PromptComposer.systemInstructions
        )
        do {
            let response = try await session.respond(
                to: PromptComposer.userPrompt(directive: directive, text: text),
                options: GenerationOptions(sampling: .greedy)
            )
            return try RewriteRunner.validatedOutput(response.content, original: text)
        } catch let error as LanguageModelSession.GenerationError {
            let reason: String
            switch error {
            case .exceededContextWindowSize: reason = "Select a shorter passage and try again."
            case .assetsUnavailable: reason = "Wait for the Apple Intelligence download to finish."
            case .rateLimited, .concurrentRequests: reason = "Apple Intelligence is busy. Try again shortly."
            case .refusal, .guardrailViolation: reason = "Apple Intelligence declined this edit."
            default: reason = "Apple Intelligence couldn't finish this edit. Please try again."
            }
            throw RewriteEngineError.modelUnavailable(reason)
        }
    }

    private static func completeUnlocked(
        _ context: String,
        surrounding: String?,
        conversation: String?,
        memory: String?,
        styleProfile: String?,
        directives: [CompletionDirective]
    ) async throws -> String {
        guard model.isAvailable else {
            throw RewriteEngineError.modelUnavailable(status().detail)
        }

        let session = LanguageModelSession(
            model: model,
            instructions: PromptComposer.completionInstructions(
                styleProfile: styleProfile, directives: directives
            )
        )
        let response = try await session.respond(
            to: PromptComposer.completionUserPrompt(
                context: context, surrounding: surrounding,
                conversation: conversation, memory: memory
            ),
            options: GenerationOptions(temperature: 0.3, maximumResponseTokens: 80)
        )
        let output = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !output.isEmpty else {
            throw RewriteEngineError.invalidResponse
        }
        return output
    }

    private static func draftReplyUnlocked(
        intent: String,
        conversation: String?,
        memory: String?,
        styleProfile: String?
    ) async throws -> String {
        guard model.isAvailable else {
            throw RewriteEngineError.modelUnavailable(status().detail)
        }

        let session = LanguageModelSession(
            model: model,
            instructions: PromptComposer.draftReplyInstructions(styleProfile: styleProfile)
        )
        // A drafted reply is a whole message, not a phrase, so the token budget
        // is far larger than a completion's — but still bounded, because the
        // result lands at a caret the user has to review.
        let response = try await session.respond(
            to: PromptComposer.draftReplyUserPrompt(
                intent: intent, conversation: conversation, memory: memory
            ),
            options: GenerationOptions(temperature: 0.4, maximumResponseTokens: 500)
        )
        let output = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !output.isEmpty else {
            throw RewriteEngineError.invalidResponse
        }
        return output
    }

    private static func correctSpellingUnlocked(word: String, preceding: String) async throws -> String {
        guard model.isAvailable else {
            throw RewriteEngineError.modelUnavailable(status().detail)
        }

        let session = LanguageModelSession(
            model: model,
            instructions: PromptComposer.spellingCorrectionInstructions
        )
        let options = GenerationOptions(temperature: 0.0, maximumResponseTokens: 8)
        let response = try await session.respond(
            to: PromptComposer.spellingCorrectionUserPrompt(word: word, preceding: preceding),
            options: options
        )
        let first = SpellCorrection.sanitizedModelReplacement(
            response.content, forMisspelling: word, preceding: preceding
        )
        if !first.isEmpty { return first }

        // First pass often returns a noun ("separation") where grammar wants
        // a verb ("separate"). One retry in the same session with an explicit
        // verb constraint recovers that without opening another gated session.
        guard SpellCorrection.precedingLikelyNeedsVerb(preceding) else {
            throw RewriteEngineError.invalidResponse
        }
        let rejected = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
        let retry = try await session.respond(
            to: PromptComposer.spellingCorrectionVerbRetryPrompt(
                word: word, preceding: preceding, rejected: rejected
            ),
            options: options
        )
        let second = SpellCorrection.sanitizedModelReplacement(
            retry.content, forMisspelling: word, preceding: preceding
        )
        guard !second.isEmpty else {
            throw RewriteEngineError.invalidResponse
        }
        return second
    }
}
