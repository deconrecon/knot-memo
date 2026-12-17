import Foundation

/// OpenAI-compatible `/chat/completions` client with 1-time JSON-parse retry.
public final class OpenAICompatibleClient: Sendable {
    public static let defaultTemperature: Double = 0.3
    public static let defaultMaxTokens: Int = 1500

    private let transport: any LLMTransport
    private let temperature: Double
    private let maxTokens: Int

    public init(
        transport: any LLMTransport = URLSessionTransport(),
        temperature: Double = OpenAICompatibleClient.defaultTemperature,
        maxTokens: Int = OpenAICompatibleClient.defaultMaxTokens
    ) {
        self.transport = transport
        self.temperature = temperature
        self.maxTokens = maxTokens
    }

    /// Calls `{baseURL}/models` via GET and returns sorted, deduplicated model names.
    public static let listModelsTimeoutSeconds = 15

    public func listModels(
        config: KnotConfig,
        apiKey: String? = nil
    ) async throws -> [String] {
        guard let endpointURL = config.modelsURL else {
            throw LLMError.invalidBaseURL(config.baseURL)
        }

        var headers: [String: String] = [
            "Accept": "application/json",
        ]
        if let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            headers["Authorization"] = "Bearer \(key)"
        }

        let request = LLMHTTPRequest(
            url: endpointURL,
            method: "GET",
            headers: headers,
            body: Data(),
            // Listing models is a quick metadata call; don't make the settings page spin for the full chat timeout.
            timeoutInterval: TimeInterval(min(config.clampedTimeoutSeconds, Self.listModelsTimeoutSeconds))
        )

        let response = try await transport.send(request)
        guard (200...299).contains(response.statusCode) else {
            let message = String(data: response.body, encoding: .utf8) ?? ""
            throw LLMError.httpError(statusCode: response.statusCode, message: message)
        }

        return try ResponseParser.parseModelListResponse(response.body)
    }

    /// Calls `{baseURL}/chat/completions`, automatically retrying once if the first response fails JSON parsing.
    public func complete(
        context: PromptContext,
        config: KnotConfig,
        apiKey: String? = nil
    ) async throws -> LLMResponseAction {
        guard let endpointURL = config.chatCompletionsURL else {
            throw LLMError.invalidBaseURL(config.baseURL)
        }
        let model = config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            throw LLMError.missingModel
        }

        let messages = PromptBuilder.buildMessages(context: context)

        do {
            return try await sendAndParse(
                messages: messages,
                endpointURL: endpointURL,
                model: model,
                config: config,
                apiKey: apiKey,
                maxQuestions: context.maxQuestions
            )
        } catch let error as LLMError {
            switch error {
            case .invalidJSON(let rawOutput):
                var retryMessages = messages
                if !rawOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    retryMessages.append(ChatMessage(role: "assistant", content: rawOutput))
                }
                retryMessages.append(PromptBuilder.retryJSONReminderMessage())
                return try await sendAndParse(
                    messages: retryMessages,
                    endpointURL: endpointURL,
                    model: model,
                    config: config,
                    apiKey: apiKey,
                    maxQuestions: context.maxQuestions
                )
            case .emptyResponse:
                var retryMessages = messages
                retryMessages.append(PromptBuilder.retryJSONReminderMessage())
                return try await sendAndParse(
                    messages: retryMessages,
                    endpointURL: endpointURL,
                    model: model,
                    config: config,
                    apiKey: apiKey,
                    maxQuestions: context.maxQuestions
                )
            default:
                throw error
            }
        }
    }

    /// Calls `{baseURL}/chat/completions` to integrate a supplement into an existing memory body,
    /// using at least 4096 `max_tokens` and retrying once on `invalidJSON` or `emptyResponse`.
    public func completeSupplement(
        title: String,
        currentMainBody: String,
        supplement: String,
        currentDate: Date = Date(),
        timeZone: TimeZone = .current,
        config: KnotConfig,
        apiKey: String? = nil
    ) async throws -> SupplementResult {
        guard let endpointURL = config.chatCompletionsURL else {
            throw LLMError.invalidBaseURL(config.baseURL)
        }
        let model = config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            throw LLMError.missingModel
        }

        let messages = PromptBuilder.buildSupplementMessages(
            title: title,
            currentMainBody: currentMainBody,
            supplement: supplement,
            currentDate: currentDate,
            timeZone: timeZone
        )
        let supplementMaxTokens = max(self.maxTokens, 4096)

        do {
            return try await sendAndParseSupplement(
                messages: messages,
                endpointURL: endpointURL,
                model: model,
                config: config,
                apiKey: apiKey,
                maxTokens: supplementMaxTokens
            )
        } catch let error as LLMError {
            switch error {
            case .invalidJSON(let rawOutput):
                var retryMessages = messages
                if !rawOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    retryMessages.append(ChatMessage(role: "assistant", content: rawOutput))
                }
                retryMessages.append(PromptBuilder.retryJSONReminderMessage())
                return try await sendAndParseSupplement(
                    messages: retryMessages,
                    endpointURL: endpointURL,
                    model: model,
                    config: config,
                    apiKey: apiKey,
                    maxTokens: supplementMaxTokens
                )
            case .emptyResponse:
                var retryMessages = messages
                retryMessages.append(PromptBuilder.retryJSONReminderMessage())
                return try await sendAndParseSupplement(
                    messages: retryMessages,
                    endpointURL: endpointURL,
                    model: model,
                    config: config,
                    apiKey: apiKey,
                    maxTokens: supplementMaxTokens
                )
            default:
                throw error
            }
        }
    }

    /// Builds provider-compatible thinking/reasoning parameters for the given `ThinkingMode`.
    public static func thinkingParameters(for mode: ThinkingMode) -> [String: Any] {
        switch mode {
        case .off:
            return ["chat_template_kwargs": ["enable_thinking": false]]
        case .auto:
            return [:]
        case .low:
            return ["reasoning_effort": "low"]
        case .medium:
            return ["reasoning_effort": "medium"]
        case .high:
            return ["reasoning_effort": "high"]
        }
    }

    // MARK: - Internal Helpers

    private func sendAndParse(
        messages: [ChatMessage],
        endpointURL: URL,
        model: String,
        config: KnotConfig,
        apiKey: String?,
        maxQuestions: Int
    ) async throws -> LLMResponseAction {
        let responseBody = try await sendChatCompletion(
            messages: messages,
            endpointURL: endpointURL,
            model: model,
            config: config,
            apiKey: apiKey,
            maxTokensOverride: nil
        )
        return try ResponseParser.parseChatCompletionResponse(
            responseBody,
            maxQuestions: maxQuestions
        )
    }

    private func sendAndParseSupplement(
        messages: [ChatMessage],
        endpointURL: URL,
        model: String,
        config: KnotConfig,
        apiKey: String?,
        maxTokens: Int
    ) async throws -> SupplementResult {
        let responseBody = try await sendChatCompletion(
            messages: messages,
            endpointURL: endpointURL,
            model: model,
            config: config,
            apiKey: apiKey,
            maxTokensOverride: maxTokens
        )
        return try ResponseParser.parseSupplementResponse(responseBody)
    }

    private func sendChatCompletion(
        messages: [ChatMessage],
        endpointURL: URL,
        model: String,
        config: KnotConfig,
        apiKey: String?,
        maxTokensOverride: Int?
    ) async throws -> Data {
        let bodyData = try buildRequestBody(
            model: model,
            messages: messages,
            thinkingMode: config.thinkingMode,
            maxTokensOverride: maxTokensOverride
        )

        var headers: [String: String] = [
            "Content-Type": "application/json",
            "Accept": "application/json",
        ]
        if let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            headers["Authorization"] = "Bearer \(key)"
        }

        let request = LLMHTTPRequest(
            url: endpointURL,
            method: "POST",
            headers: headers,
            body: bodyData,
            timeoutInterval: TimeInterval(config.clampedTimeoutSeconds)
        )

        let response = try await transport.send(request)
        guard (200...299).contains(response.statusCode) else {
            let message = String(data: response.body, encoding: .utf8) ?? ""
            throw LLMError.httpError(statusCode: response.statusCode, message: message)
        }

        return response.body
    }

    private func buildRequestBody(
        model: String,
        messages: [ChatMessage],
        thinkingMode: ThinkingMode,
        maxTokensOverride: Int? = nil
    ) throws -> Data {
        var payload: [String: Any] = [
            "model": model,
            "messages": messages.map { ["role": $0.role, "content": $0.content] },
            "temperature": temperature,
            "max_tokens": maxTokensOverride ?? maxTokens,
        ]
        for (key, value) in Self.thinkingParameters(for: thinkingMode) {
            payload[key] = value
        }
        return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }
}
