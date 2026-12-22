import Foundation

/// OpenAI-compatible `/chat/completions` client with 1-time JSON-parse retry.
public final class OpenAICompatibleClient: Sendable {
    public static let defaultTemperature: Double = 0.3
    public static let defaultMaxTokens: Int = 1500

    private let transport: any LLMTransport
    private let temperature: Double
    private let maxTokens: Int
    private let compatibilityCache = CompatibilityCache()

    public init(
        transport: any LLMTransport = URLSessionTransport(),
        temperature: Double = OpenAICompatibleClient.defaultTemperature,
        maxTokens: Int = OpenAICompatibleClient.defaultMaxTokens
    ) {
        self.transport = transport
        self.temperature = temperature
        self.maxTokens = maxTokens
    }

    /// Sends a tiny request to verify endpoint, key and model. Throws `LLMError` on failure.
    public func testConnection(
        config: KnotConfig,
        apiKey: String?,
        timeoutSeconds: Int = 30
    ) async throws {
        guard let endpointURL = config.chatCompletionsURL else {
            throw LLMError.invalidBaseURL(config.baseURL)
        }
        let model = config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            throw LLMError.missingModel
        }
        let messages = [ChatMessage(role: "user", content: "ping")]
        _ = try await sendChatCompletion(
            messages: messages,
            endpointURL: endpointURL,
            model: model,
            config: config,
            apiKey: apiKey,
            maxTokensOverride: 16,
            timeoutOverride: TimeInterval(max(1, timeoutSeconds))
        )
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

    /// Calls `{baseURL}/chat/completions`, scaling `max_tokens` to input length and automatically
    /// retrying once on invalid JSON, empty response, or truncated output (`finish_reason == "length"`).
    public func complete(
        context: PromptContext,
        config: KnotConfig,
        apiKey: String? = nil
    ) async throws -> LLMResponseAction {
        let messages = PromptBuilder.buildMessages(context: context)
        let inputChars = context.rawInput.count + context.qaHistory.reduce(0) { total, turn in
            total + turn.question.count + turn.answer.count
        }
        let initialMaxTokens = resolvedMaxTokens(
            floor: self.maxTokens,
            inputChars: inputChars,
            thinkingMode: config.thinkingMode
        )

        return try await completeWithRetry(
            messages: messages,
            initialMaxTokens: initialMaxTokens,
            config: config,
            apiKey: apiKey
        ) { responseBody in
            try ResponseParser.parseChatCompletionResponse(
                responseBody,
                maxQuestions: context.maxQuestions
            )
        }
    }

    /// Calls `{baseURL}/chat/completions` to integrate a supplement into an existing memory body,
    /// using at least 4096 `max_tokens` (scaled up for long inputs) and retrying once on
    /// `invalidJSON`, `emptyResponse`, or `outputTruncated`.
    public func completeSupplement(
        title: String,
        currentMainBody: String,
        supplement: String,
        currentDate: Date = Date(),
        timeZone: TimeZone = .current,
        config: KnotConfig,
        apiKey: String? = nil
    ) async throws -> SupplementResult {
        let messages = PromptBuilder.buildSupplementMessages(
            title: title,
            currentMainBody: currentMainBody,
            supplement: supplement,
            currentDate: currentDate,
            timeZone: timeZone
        )
        let cleanMain = MemorySupplement.split(body: currentMainBody).main
        let inputChars = cleanMain.count + supplement.trimmingCharacters(in: .whitespacesAndNewlines).count
        let initialMaxTokens = resolvedMaxTokens(
            floor: max(self.maxTokens, 4096),
            inputChars: inputChars,
            thinkingMode: config.thinkingMode
        )

        return try await completeWithRetry(
            messages: messages,
            initialMaxTokens: initialMaxTokens,
            config: config,
            apiKey: apiKey
        ) { responseBody in
            try ResponseParser.parseSupplementResponse(responseBody)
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

    private func resolvedMaxTokens(
        floor: Int,
        inputChars: Int,
        thinkingMode: ThinkingMode
    ) -> Int {
        let scaled = max(floor, min(8000, inputChars * 2 + 600))
        if thinkingMode != .off {
            return min(max(floor, 10000), scaled + 2000)
        }
        return scaled
    }

    private func completeWithRetry<T>(
        messages: [ChatMessage],
        initialMaxTokens: Int,
        config: KnotConfig,
        apiKey: String?,
        parse: (Data) throws -> T
    ) async throws -> T {
        guard let endpointURL = config.chatCompletionsURL else {
            throw LLMError.invalidBaseURL(config.baseURL)
        }
        let model = config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            throw LLMError.missingModel
        }

        do {
            let responseBody = try await sendChatCompletion(
                messages: messages,
                endpointURL: endpointURL,
                model: model,
                config: config,
                apiKey: apiKey,
                maxTokensOverride: initialMaxTokens
            )
            return try parse(responseBody)
        } catch let error as LLMError {
            switch error {
            case .invalidJSON(let rawOutput):
                var retryMessages = messages
                if !rawOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    retryMessages.append(ChatMessage(role: "assistant", content: rawOutput))
                }
                retryMessages.append(PromptBuilder.retryJSONReminderMessage())
                let responseBody = try await sendChatCompletion(
                    messages: retryMessages,
                    endpointURL: endpointURL,
                    model: model,
                    config: config,
                    apiKey: apiKey,
                    maxTokensOverride: initialMaxTokens
                )
                return try parse(responseBody)

            case .emptyResponse:
                var retryMessages = messages
                retryMessages.append(PromptBuilder.retryJSONReminderMessage())
                let responseBody = try await sendChatCompletion(
                    messages: retryMessages,
                    endpointURL: endpointURL,
                    model: model,
                    config: config,
                    apiKey: apiKey,
                    maxTokensOverride: initialMaxTokens
                )
                return try parse(responseBody)

            case .outputTruncated:
                let retryMaxTokens = min(16000, max(initialMaxTokens, initialMaxTokens * 2))
                let responseBody = try await sendChatCompletion(
                    messages: messages,
                    endpointURL: endpointURL,
                    model: model,
                    config: config,
                    apiKey: apiKey,
                    maxTokensOverride: retryMaxTokens
                )
                return try parse(responseBody)

            default:
                throw error
            }
        }
    }

    private struct RequestCompatibility: Equatable, Sendable {
        var useMaxCompletionTokens: Bool = false
        var omitTemperature: Bool = false
        var omitThinkingParameters: Bool = false
    }

    private final class CompatibilityCache: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: RequestCompatibility] = [:]

        func get(forKey key: String) -> RequestCompatibility? {
            lock.lock()
            defer { lock.unlock() }
            return storage[key]
        }

        func set(_ value: RequestCompatibility, forKey key: String) {
            lock.lock()
            defer { lock.unlock() }
            storage[key] = value
        }
    }

    private func sendChatCompletion(
        messages: [ChatMessage],
        endpointURL: URL,
        model: String,
        config: KnotConfig,
        apiKey: String?,
        maxTokensOverride: Int?,
        timeoutOverride: TimeInterval? = nil
    ) async throws -> Data {
        var headers: [String: String] = [
            "Content-Type": "application/json",
            "Accept": "application/json",
        ]
        if let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            headers["Authorization"] = "Bearer \(key)"
        }

        let cacheKey = "\(endpointURL.absoluteString)|\(model)"
        var compat = compatibilityCache.get(forKey: cacheKey) ?? RequestCompatibility()
        let timeoutInterval = timeoutOverride ?? TimeInterval(config.clampedTimeoutSeconds)
        var adjustments = 0

        while true {
            let hasThinkingParams = !compat.omitThinkingParameters
                && !Self.thinkingParameters(for: config.thinkingMode).isEmpty
            let bodyData = try buildRequestBody(
                model: model,
                messages: messages,
                thinkingMode: config.thinkingMode,
                maxTokensOverride: maxTokensOverride,
                compatibility: compat
            )

            let request = LLMHTTPRequest(
                url: endpointURL,
                method: "POST",
                headers: headers,
                body: bodyData,
                timeoutInterval: timeoutInterval
            )

            let response = try await transport.send(request)
            if (200...299).contains(response.statusCode) {
                if compat != RequestCompatibility() {
                    compatibilityCache.set(compat, forKey: cacheKey)
                }
                return response.body
            }

            let message = String(data: response.body, encoding: .utf8) ?? ""
            if (response.statusCode == 400 || response.statusCode == 422), adjustments < 3 {
                let lower = message.lowercased()
                if !compat.useMaxCompletionTokens && lower.contains("max_completion_tokens") {
                    compat.useMaxCompletionTokens = true
                    adjustments += 1
                    continue
                }
                if !compat.omitTemperature && lower.contains("temperature") {
                    compat.omitTemperature = true
                    adjustments += 1
                    continue
                }
                if hasThinkingParams {
                    compat.omitThinkingParameters = true
                    adjustments += 1
                    continue
                }
            }

            throw LLMError.httpError(statusCode: response.statusCode, message: message)
        }
    }

    private func buildRequestBody(
        model: String,
        messages: [ChatMessage],
        thinkingMode: ThinkingMode,
        maxTokensOverride: Int? = nil,
        compatibility: RequestCompatibility = RequestCompatibility()
    ) throws -> Data {
        let tokenLimit = maxTokensOverride ?? maxTokens
        let tokenKey = compatibility.useMaxCompletionTokens ? "max_completion_tokens" : "max_tokens"
        var payload: [String: Any] = [
            "model": model,
            "messages": messages.map { ["role": $0.role, "content": $0.content] },
            tokenKey: tokenLimit,
        ]
        if !compatibility.omitTemperature {
            payload["temperature"] = temperature
        }
        if !compatibility.omitThinkingParameters {
            for (key, value) in Self.thinkingParameters(for: thinkingMode) {
                payload[key] = value
            }
        }
        return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }
}
