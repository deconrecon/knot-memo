import Foundation
import KnotCore
import Testing

private final class MockLLMTransport: LLMTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var queuedResults: [Result<LLMHTTPResponse, Error>]
    private(set) var recordedRequests: [LLMHTTPRequest] = []

    init(results: [Result<LLMHTTPResponse, Error>]) {
        self.queuedResults = results
    }

    func send(_ request: LLMHTTPRequest) async throws -> LLMHTTPResponse {
        lock.lock()
        recordedRequests.append(request)
        let next = queuedResults.isEmpty
            ? Result<LLMHTTPResponse, Error>.failure(LLMError.networkError("No mock response queued"))
            : queuedResults.removeFirst()
        lock.unlock()
        return try next.get()
    }
}

@Suite("LLMClient & PromptBuilder")
struct LLMClientTests {
    private let utcPlus8 = TimeZone(secondsFromGMT: 8 * 3600)!

    private func fixedDate() -> Date {
        var c = DateComponents()
        c.calendar = Calendar(identifier: .gregorian)
        c.timeZone = utcPlus8
        c.year = 2026
        c.month = 12
        c.day = 15
        c.hour = 14
        c.minute = 23
        c.second = 1
        return c.date!
    }

    private func makeChatCompletionData(content: String) throws -> Data {
        let obj: [String: Any] = [
            "choices": [
                ["message": ["role": "assistant", "content": content]]
            ]
        ]
        return try JSONSerialization.data(withJSONObject: obj)
    }

    @Test("PromptBuilder injects current time, categories, top tags, input/qa tags, and force_draft")
    func promptBuilderContent() {
        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let context = PromptContext(
            rawInput: "周三 牙医",
            qaHistory: [QATurn(question: "上午还是下午？", answer: "下午三点")],
            taxonomy: taxonomy,
            frequentTags: ["日程", "医疗"],
            currentDate: fixedDate(),
            timeZone: utcPlus8,
            forceDraft: true,
            maxQuestions: 3
        )

        let messages = PromptBuilder.buildMessages(context: context)
        #expect(messages.count == 2)
        #expect(messages[0].role == "system")
        #expect(messages[1].role == "user")

        let system = messages[0].content
        #expect(system.contains("2026-12-15T14:23:01+08:00"))
        #expect(system.contains("工作"))
        #expect(system.contains("收件箱"))
        #expect(system.contains("日程"))
        #expect(system.contains("force_draft=true"))
        #expect(system.contains("不得补充用户没说的事实"))

        let user = messages[1].content
        #expect(user.contains("<input>\n周三 牙医\n</input>"))
        #expect(user.contains("<qa_history>"))
        #expect(user.contains("下午三点"))
    }

    @Test("PromptBuilder includes bilingual task checkbox and due-date marker guidance")
    func promptBuilderTaskCheckboxRule() {
        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let context = PromptContext(
            rawInput: "明天提交测试报告",
            taxonomy: taxonomy,
            currentDate: fixedDate(),
            timeZone: utcPlus8
        )

        let system = PromptBuilder.buildSystemPrompt(context: context)
        #expect(system.contains("- [ ]"))
        #expect(system.contains("📅"))
    }

    @Test("Builds OpenAI-compatible payload without Authorization when API key is empty and applies thinkingMode")
    func requestFormatAndThinkingMode() async throws {
        let responseBody = try makeChatCompletionData(
            content: #"{"action":"ask","questions":["预约几点？"]}"#
        )
        let transport = MockLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 200, body: responseBody))
        ])
        let client = OpenAICompatibleClient(transport: transport)

        var config = KnotConfig(
            baseURL: "http://127.0.0.1:8080/v1/",
            modelName: "example-model",
            thinkingMode: .off,
            timeoutSeconds: 90
        )

        let context = PromptContext(
            rawInput: "周三看牙",
            taxonomy: .defaultTaxonomy(for: .zhHans),
            currentDate: fixedDate(),
            timeZone: utcPlus8
        )

        let action = try await client.complete(context: context, config: config, apiKey: "")
        #expect(action == .ask(questions: ["预约几点？"]))

        let req = try #require(transport.recordedRequests.first)
        #expect(req.url.absoluteString == "http://127.0.0.1:8080/v1/chat/completions")
        #expect(req.headers["Authorization"] == nil)
        #expect(req.timeoutInterval == 90)

        let bodyObj = try #require(try JSONSerialization.jsonObject(with: req.body) as? [String: Any])
        #expect(bodyObj["model"] as? String == "example-model")
        let temp = try #require(bodyObj["temperature"] as? Double)
        #expect(abs(temp - 0.3) < 0.0001)
        #expect(bodyObj["max_tokens"] as? Int == 1500)
        #expect(bodyObj["response_format"] == nil)
        let kwargs = try #require(bodyObj["chat_template_kwargs"] as? [String: Any])
        #expect(kwargs["enable_thinking"] as? Bool == false)
        #expect(bodyObj["reasoning_effort"] == nil)

        // Verify Authorization header when API key is set and both thinking keys omitted when thinkingMode == .auto
        config.thinkingMode = .auto
        let transport2 = MockLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 200, body: responseBody))
        ])
        let client2 = OpenAICompatibleClient(transport: transport2)
        _ = try await client2.complete(context: context, config: config, apiKey: "test-token-placeholder")
        let req2 = try #require(transport2.recordedRequests.first)
        #expect(req2.headers["Authorization"] == "Bearer test-token-placeholder")
        let bodyObj2 = try #require(try JSONSerialization.jsonObject(with: req2.body) as? [String: Any])
        #expect(bodyObj2["chat_template_kwargs"] == nil)
        #expect(bodyObj2["reasoning_effort"] == nil)

        // Verify reasoning_effort == "high" when thinkingMode == .high
        config.thinkingMode = .high
        let transport3 = MockLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 200, body: responseBody))
        ])
        let client3 = OpenAICompatibleClient(transport: transport3)
        _ = try await client3.complete(context: context, config: config, apiKey: nil)
        let req3 = try #require(transport3.recordedRequests.first)
        let bodyObj3 = try #require(try JSONSerialization.jsonObject(with: req3.body) as? [String: Any])
        #expect(bodyObj3["chat_template_kwargs"] == nil)
        #expect(bodyObj3["reasoning_effort"] as? String == "high")
    }

    @Test("thinkingParameters returns expected payload fragment for all five ThinkingMode values")
    func thinkingParametersForAllModes() throws {
        let offParams = OpenAICompatibleClient.thinkingParameters(for: .off)
        #expect(offParams.count == 1)
        let offKwargs = try #require(offParams["chat_template_kwargs"] as? [String: Bool])
        #expect(offKwargs == ["enable_thinking": false])

        let autoParams = OpenAICompatibleClient.thinkingParameters(for: .auto)
        #expect(autoParams.isEmpty)

        let lowParams = OpenAICompatibleClient.thinkingParameters(for: .low)
        #expect(lowParams.count == 1)
        #expect(lowParams["reasoning_effort"] as? String == "low")

        let mediumParams = OpenAICompatibleClient.thinkingParameters(for: .medium)
        #expect(mediumParams.count == 1)
        #expect(mediumParams["reasoning_effort"] as? String == "medium")

        let highParams = OpenAICompatibleClient.thinkingParameters(for: .high)
        #expect(highParams.count == 1)
        #expect(highParams["reasoning_effort"] as? String == "high")
    }

    @Test("Retries once on invalid JSON and succeeds on second response")
    func retryOnceOnInvalidJSON() async throws {
        let badBody = try makeChatCompletionData(content: "抱歉，我没有按 JSON 格式输出。")
        let goodBody = try makeChatCompletionData(
            content: #"{"action":"draft","title":"重试成功","category":"工作","suggested_new_category":null,"tags":["测试"],"summary":"摘要","body":"正文"}"#
        )
        let transport = MockLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 200, body: badBody)),
            .success(LLMHTTPResponse(statusCode: 200, body: goodBody)),
        ])
        let client = OpenAICompatibleClient(transport: transport)
        let config = KnotConfig(baseURL: "http://127.0.0.1:8080/v1", modelName: "example-model")
        let context = PromptContext(
            rawInput: "测试重试",
            taxonomy: .defaultTaxonomy(for: .zhHans),
            currentDate: fixedDate(),
            timeZone: utcPlus8
        )

        let action = try await client.complete(context: context, config: config)
        #expect(transport.recordedRequests.count == 2)
        if case .draft(let payload) = action {
            #expect(payload.title == "重试成功")
        } else {
            Issue.record("Expected draft after retry")
        }
    }

    @Test("Does not retry on HTTP 507 error and fails after second invalid JSON")
    func httpErrorAndDoubleParseFailure() async throws {
        let httpTransport = MockLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 507, body: Data("Insufficient Storage".utf8)))
        ])
        let client1 = OpenAICompatibleClient(transport: httpTransport)
        let config = KnotConfig(baseURL: "http://127.0.0.1:8080/v1", modelName: "example-model")
        let context = PromptContext(
            rawInput: "测试 507",
            taxonomy: .defaultTaxonomy(for: .zhHans),
            currentDate: fixedDate(),
            timeZone: utcPlus8
        )

        do {
            _ = try await client1.complete(context: context, config: config)
            Issue.record("Expected httpError(507)")
        } catch let error as LLMError {
            #expect(error == .httpError(statusCode: 507, message: "Insufficient Storage"))
            #expect(httpTransport.recordedRequests.count == 1)
        }

        let badBody = try makeChatCompletionData(content: "还是纯文本")
        let doubleBadTransport = MockLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 200, body: badBody)),
            .success(LLMHTTPResponse(statusCode: 200, body: badBody)),
        ])
        let client2 = OpenAICompatibleClient(transport: doubleBadTransport)
        do {
            _ = try await client2.complete(context: context, config: config)
            Issue.record("Expected invalidJSON after 2 attempts")
        } catch let error as LLMError {
            if case .invalidJSON = error {
                #expect(doubleBadTransport.recordedRequests.count == 2)
            } else {
                Issue.record("Unexpected LLMError: \(error)")
            }
        }
    }

    @Test("listModels sends GET to /models, handles auth headers, and parses OpenAI data format")
    func listModelsOpenAIFormatAndHeaders() async throws {
        let openAIBody = Data("""
        {
          "object": "list",
          "data": [
            {"id": "model-10"},
            {"id": "  model-2  "},
            {"id": ""},
            {"id": "   "},
            {"id": "model-2"},
            {"id": "alpha-model"}
          ]
        }
        """.utf8)

        let transport1 = MockLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 200, body: openAIBody))
        ])
        let client1 = OpenAICompatibleClient(transport: transport1)
        let config1 = KnotConfig(
            baseURL: "http://127.0.0.1:8080/v1/chat/completions",
            timeoutSeconds: 60
        )

        let models1 = try await client1.listModels(config: config1, apiKey: nil)
        #expect(models1 == ["alpha-model", "model-2", "model-10"])

        let req1 = try #require(transport1.recordedRequests.first)
        #expect(req1.method == "GET")
        #expect(req1.url.absoluteString == "http://127.0.0.1:8080/v1/models")
        #expect(req1.headers["Authorization"] == nil)
        #expect(req1.timeoutInterval == 15) // capped at listModelsTimeoutSeconds
        #expect(req1.body.isEmpty)

        // With API key -> Authorization: Bearer header is included
        let transport2 = MockLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 200, body: openAIBody))
        ])
        let client2 = OpenAICompatibleClient(transport: transport2)
        let config2 = KnotConfig(baseURL: "https://api.example.com/v1/", timeoutSeconds: 45)
        let models2 = try await client2.listModels(config: config2, apiKey: "test-token-placeholder")
        #expect(models2 == ["alpha-model", "model-2", "model-10"])

        let req2 = try #require(transport2.recordedRequests.first)
        #expect(req2.method == "GET")
        #expect(req2.url.absoluteString == "https://api.example.com/v1/models")
        #expect(req2.headers["Authorization"] == "Bearer test-token-placeholder")
        #expect(req2.timeoutInterval == 15)
    }

    @Test("listModels parses top-level models array with id/name, deduplicates, and sorts")
    func listModelsAlternativeModelsArrayFormat() async throws {
        let altBody = Data("""
        {
          "models": [
            {"name": "qwen-14b"},
            {"id": "qwen-3b"},
            {"id": "   ", "name": "qwen-7b"},
            {"name": "qwen-3b"},
            {"name": ""}
          ]
        }
        """.utf8)

        let transport = MockLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 200, body: altBody))
        ])
        let client = OpenAICompatibleClient(transport: transport)
        let config = KnotConfig(baseURL: "http://127.0.0.1:8080/v1")

        let models = try await client.listModels(config: config, apiKey: "")
        #expect(models == ["qwen-3b", "qwen-7b", "qwen-14b"])
        #expect(transport.recordedRequests.first?.headers["Authorization"] == nil)
    }

    @Test("listModels throws on invalid baseURL, non-2xx HTTP, malformed JSON, and empty list")
    func listModelsErrorCases() async throws {
        let config = KnotConfig(baseURL: "http://127.0.0.1:8080/v1")

        // 1. Empty baseURL -> invalidBaseURL
        let emptyURLClient = OpenAICompatibleClient(transport: MockLLMTransport(results: []))
        do {
            _ = try await emptyURLClient.listModels(config: KnotConfig(baseURL: "   "))
            Issue.record("Expected invalidBaseURL")
        } catch let error as LLMError {
            if case .invalidBaseURL = error {
                // expected
            } else {
                Issue.record("Unexpected error: \(error)")
            }
        }

        // 2. Non-2xx -> httpError
        let httpClient = OpenAICompatibleClient(transport: MockLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 404, body: Data("Not Found".utf8)))
        ]))
        do {
            _ = try await httpClient.listModels(config: config)
            Issue.record("Expected httpError(404)")
        } catch let error as LLMError {
            #expect(error == .httpError(statusCode: 404, message: "Not Found"))
        }

        // 3. Invalid JSON -> invalidJSON
        let badJSONClient = OpenAICompatibleClient(transport: MockLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 200, body: Data("<html>not json</html>".utf8)))
        ]))
        do {
            _ = try await badJSONClient.listModels(config: config)
            Issue.record("Expected invalidJSON")
        } catch let error as LLMError {
            if case .invalidJSON = error {
                // expected
            } else {
                Issue.record("Unexpected error: \(error)")
            }
        }

        // 4. Valid JSON missing data/models -> invalidJSON
        let wrongShapeClient = OpenAICompatibleClient(transport: MockLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 200, body: Data(#"{"items":[]}"#.utf8)))
        ]))
        do {
            _ = try await wrongShapeClient.listModels(config: config)
            Issue.record("Expected invalidJSON for unknown top-level schema")
        } catch let error as LLMError {
            if case .invalidJSON = error {
                // expected
            } else {
                Issue.record("Unexpected error: \(error)")
            }
        }

        // 5. Empty model list -> emptyModelList
        let emptyListClient = OpenAICompatibleClient(transport: MockLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 200, body: Data(#"{"data":[{"id":"  "}]}"#.utf8)))
        ]))
        do {
            _ = try await emptyListClient.listModels(config: config)
            Issue.record("Expected emptyModelList")
        } catch let error as LLMError {
            #expect(error == .emptyModelList)
        }
    }

    @Test(
        "Live LLM integration (skipped unless KNOT_LIVE_LLM=1)",
        .enabled(if: ProcessInfo.processInfo.environment["KNOT_LIVE_LLM"] == "1")
    )
    func liveLLMIntegration() async throws {
        let env = ProcessInfo.processInfo.environment
        let baseURL = try #require(env["KNOT_LLM_BASE_URL"])
        let model = try #require(env["KNOT_LLM_MODEL"])
        let apiKey = env["KNOT_LLM_API_KEY"]

        let config = KnotConfig(
            baseURL: baseURL,
            modelName: model,
            thinkingMode: .off,
            timeoutSeconds: 180
        )
        let client = OpenAICompatibleClient()
        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)

        // Sparse input should return valid ask or draft (capped at <= 3 questions)
        let sparseContext = PromptContext(
            rawInput: "周三 牙医",
            taxonomy: taxonomy,
            currentDate: Date(),
            forceDraft: false,
            maxQuestions: 3
        )
        let sparseResult = try await client.complete(context: sparseContext, config: config, apiKey: apiKey)
        switch sparseResult {
        case .ask(let questions):
            #expect(!questions.isEmpty && questions.count <= 3)
        case .draft(let payload):
            #expect(!payload.body.isEmpty)
        }

        // Rich input with forceDraft should return a draft
        let richContext = PromptContext(
            rawInput: "今天确认了服务端口分工：8000 端口仅用于健康检查，模型推理请求统一走 8080 网关。",
            taxonomy: taxonomy,
            currentDate: Date(),
            forceDraft: true,
            maxQuestions: 3
        )
        let richResult = try await client.complete(context: richContext, config: config, apiKey: apiKey)
        if case .draft(let payload) = richResult {
            #expect(!payload.title.isEmpty)
            #expect(!payload.body.isEmpty)
        } else {
            Issue.record("Expected draft for rich input with forceDraft=true")
        }
    }

    private func makeChatCompletionData(content: String, finishReason: String) throws -> Data {
        let obj: [String: Any] = [
            "choices": [
                [
                    "finish_reason": finishReason,
                    "message": ["role": "assistant", "content": content],
                ]
            ]
        ]
        return try JSONSerialization.data(withJSONObject: obj)
    }

    @Test("Scales max_tokens for long inputs and thinking mode, and retries once with doubled max_tokens on finish_reason=length")
    func maxTokensScalingAndOutputTruncatedRetry() async throws {
        let validDraft = try makeChatCompletionData(
            content: #"{"action":"draft","title":"长文整理","category":"研发","tags":[],"summary":"摘要","body":"完整正文"}"#,
            finishReason: "stop"
        )

        // 1. Long input scales max_tokens upward (1500 chars -> 1500*2+600 = 3600; thinking != .off adds 2000 -> 5600)
        let longInput = String(repeating: "测", count: 1500)
        let longContext = PromptContext(
            rawInput: longInput,
            taxonomy: .defaultTaxonomy(for: .zhHans),
            currentDate: fixedDate(),
            timeZone: utcPlus8
        )

        let scaleTransportOff = MockLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 200, body: validDraft))
        ])
        let scaleClientOff = OpenAICompatibleClient(transport: scaleTransportOff)
        let offConfig = KnotConfig(baseURL: "http://127.0.0.1:8080/v1", modelName: "example-model", thinkingMode: .off)
        _ = try await scaleClientOff.complete(context: longContext, config: offConfig)
        let offReq = try #require(scaleTransportOff.recordedRequests.first)
        let offBody = try #require(try JSONSerialization.jsonObject(with: offReq.body) as? [String: Any])
        #expect(offBody["max_tokens"] as? Int == 3600)

        let scaleTransportHigh = MockLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 200, body: validDraft))
        ])
        let scaleClientHigh = OpenAICompatibleClient(transport: scaleTransportHigh)
        let highConfig = KnotConfig(baseURL: "http://127.0.0.1:8080/v1", modelName: "example-model", thinkingMode: .high)
        _ = try await scaleClientHigh.complete(context: longContext, config: highConfig)
        let highReq = try #require(scaleTransportHigh.recordedRequests.first)
        let highBody = try #require(try JSONSerialization.jsonObject(with: highReq.body) as? [String: Any])
        #expect(highBody["max_tokens"] as? Int == 5600)

        // 2. finish_reason == "length" with unparseable truncated JSON retries once with doubled max_tokens
        //    and does NOT include the truncated output in retry messages
        let truncatedText = #"{"action":"draft","title":"被截断","body":"说到一半就"#
        let truncatedBody = try makeChatCompletionData(content: truncatedText, finishReason: "length")
        let retryTransport = MockLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 200, body: truncatedBody)),
            .success(LLMHTTPResponse(statusCode: 200, body: validDraft)),
        ])
        let retryClient = OpenAICompatibleClient(transport: retryTransport)
        let shortContext = PromptContext(
            rawInput: "短输入",
            taxonomy: .defaultTaxonomy(for: .zhHans),
            currentDate: fixedDate(),
            timeZone: utcPlus8
        )

        let recovered = try await retryClient.complete(context: shortContext, config: offConfig)
        #expect(retryTransport.recordedRequests.count == 2)
        if case .draft(let payload) = recovered {
            #expect(payload.title == "长文整理")
        } else {
            Issue.record("Expected draft after truncation retry")
        }

        let firstReqBody = try #require(try JSONSerialization.jsonObject(with: retryTransport.recordedRequests[0].body) as? [String: Any])
        let secondReqBody = try #require(try JSONSerialization.jsonObject(with: retryTransport.recordedRequests[1].body) as? [String: Any])
        #expect(firstReqBody["max_tokens"] as? Int == 1500)
        #expect(secondReqBody["max_tokens"] as? Int == 3000)

        let secondMessages = try #require(secondReqBody["messages"] as? [[String: Any]])
        #expect(secondMessages.count == 2)
        #expect(!secondMessages.contains(where: { ($0["role"] as? String) == "assistant" }))
        let secondReqText = String(data: retryTransport.recordedRequests[1].body, encoding: .utf8) ?? ""
        #expect(!secondReqText.contains("说到一半就"))

        // 3. Still truncated on retry -> throws LLMError.outputTruncated
        let doubleTruncatedTransport = MockLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 200, body: truncatedBody)),
            .success(LLMHTTPResponse(statusCode: 200, body: truncatedBody)),
        ])
        let doubleTruncatedClient = OpenAICompatibleClient(transport: doubleTruncatedTransport)
        do {
            _ = try await doubleTruncatedClient.complete(context: shortContext, config: offConfig)
            Issue.record("Expected LLMError.outputTruncated")
        } catch let error as LLMError {
            #expect(error == .outputTruncated)
            #expect(doubleTruncatedTransport.recordedRequests.count == 2)
        }
    }

    @Test("Retries on HTTP 400/422 by adapting max_completion_tokens, temperature, and thinking params, caches working profile, and supports testConnection")
    func parameterCompatibilityRetryAndCaching() async throws {
        let validDraft = try makeChatCompletionData(
            content: #"{"action":"draft","title":"兼容重试成功","category":"研发","tags":[],"summary":"摘要","body":"正文"}"#,
            finishReason: "stop"
        )
        let config = KnotConfig(
            baseURL: "https://api.example.com/v1",
            modelName: "strict-model",
            thinkingMode: .off
        )
        let context = PromptContext(
            rawInput: "测试严格接口",
            taxonomy: .defaultTaxonomy(for: .zhHans),
            currentDate: fixedDate(),
            timeZone: utcPlus8
        )

        // 1. All three adjustments in sequence on 400/422, then 200; second call uses cached profile directly
        let transport = MockLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 400, body: Data("Unsupported parameter: use 'max_completion_tokens' instead of 'max_tokens'".utf8))),
            .success(LLMHTTPResponse(statusCode: 422, body: Data("Unsupported parameter: 'temperature' is not supported".utf8))),
            .success(LLMHTTPResponse(statusCode: 400, body: Data("Unknown parameter: 'chat_template_kwargs'".utf8))),
            .success(LLMHTTPResponse(statusCode: 200, body: validDraft)),
            .success(LLMHTTPResponse(statusCode: 200, body: validDraft)),
            .success(LLMHTTPResponse(statusCode: 200, body: validDraft)),
        ])
        let client = OpenAICompatibleClient(transport: transport)

        let first = try await client.complete(context: context, config: config, apiKey: "test-key")
        if case .draft(let payload) = first {
            #expect(payload.title == "兼容重试成功")
        } else {
            Issue.record("Expected draft after compatibility adjustments")
        }
        #expect(transport.recordedRequests.count == 4)

        let req2Body = try #require(try JSONSerialization.jsonObject(with: transport.recordedRequests[1].body) as? [String: Any])
        #expect(req2Body["max_completion_tokens"] != nil)
        #expect(req2Body["max_tokens"] == nil)

        let req3Body = try #require(try JSONSerialization.jsonObject(with: transport.recordedRequests[2].body) as? [String: Any])
        #expect(req3Body["max_completion_tokens"] != nil)
        #expect(req3Body["temperature"] == nil)

        let req4Body = try #require(try JSONSerialization.jsonObject(with: transport.recordedRequests[3].body) as? [String: Any])
        #expect(req4Body["max_completion_tokens"] != nil)
        #expect(req4Body["temperature"] == nil)
        #expect(req4Body["chat_template_kwargs"] == nil)

        // Second call immediately uses the cached profile in 1 request
        _ = try await client.complete(context: context, config: config, apiKey: "test-key")
        #expect(transport.recordedRequests.count == 5)
        let req5Body = try #require(try JSONSerialization.jsonObject(with: transport.recordedRequests[4].body) as? [String: Any])
        #expect(req5Body["max_completion_tokens"] != nil)
        #expect(req5Body["temperature"] == nil)
        #expect(req5Body["chat_template_kwargs"] == nil)

        // testConnection uses the same path and cached profile
        try await client.testConnection(config: config, apiKey: "test-key", timeoutSeconds: 12)
        #expect(transport.recordedRequests.count == 6)
        #expect(transport.recordedRequests[5].timeoutInterval == 12)

        // 2. Unadjustable 400 (thinkingMode = .auto so no thinking params, unrelated error message) sends only 1 request
        let unadjustableTransport = MockLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 400, body: Data("Invalid request: context length exceeded".utf8)))
        ])
        let unadjustableClient = OpenAICompatibleClient(transport: unadjustableTransport)
        let autoConfig = KnotConfig(baseURL: "https://api.example.com/v1", modelName: "plain-model", thinkingMode: .auto)
        do {
            _ = try await unadjustableClient.complete(context: context, config: autoConfig)
            Issue.record("Expected HTTP 400 error")
        } catch let error as LLMError {
            #expect(error == .httpError(statusCode: 400, message: "Invalid request: context length exceeded"))
            #expect(unadjustableTransport.recordedRequests.count == 1)
        }

        // 3. Failed thinking-content parse retries without echoing thinking text as assistant message
        let reasoningOnlyBody = try JSONSerialization.data(withJSONObject: [
            "choices": [[
                "finish_reason": "stop",
                "message": [
                    "content": "",
                    "reasoning_content": "纯思考过程，不应放进重试的 assistant 消息",
                ],
            ]]
        ])
        let thinkRetryTransport = MockLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 200, body: reasoningOnlyBody)),
            .success(LLMHTTPResponse(statusCode: 200, body: validDraft)),
        ])
        let thinkRetryClient = OpenAICompatibleClient(transport: thinkRetryTransport)
        _ = try await thinkRetryClient.complete(context: context, config: autoConfig)
        #expect(thinkRetryTransport.recordedRequests.count == 2)
        let retryReqBody = try #require(try JSONSerialization.jsonObject(with: thinkRetryTransport.recordedRequests[1].body) as? [String: Any])
        let retryMessages = try #require(retryReqBody["messages"] as? [[String: Any]])
        #expect(!retryMessages.contains(where: { ($0["role"] as? String) == "assistant" }))
        let retryRaw = String(data: thinkRetryTransport.recordedRequests[1].body, encoding: .utf8) ?? ""
        #expect(!retryRaw.contains("纯思考过程"))
    }
}
