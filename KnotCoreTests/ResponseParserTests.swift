import Foundation
import KnotCore
import Testing

@Suite("ResponseParser")
struct ResponseParserTests {
    @Test("Parses clean ask JSON and truncates questions to maxQuestions=3")
    func parseAskAndTruncate() throws {
        let raw = """
        {"action":"ask","questions":["问题1？","问题2？","问题3？","问题4？","问题5？"]}
        """
        let action = try ResponseParser.parseModelText(raw, maxQuestions: 3)
        #expect(action == .ask(questions: ["问题1？", "问题2？", "问题3？"]))
    }

    @Test("Falls back to reasoning_content and reasoning when content is empty")
    func fallbackToReasoningField() throws {
        let payload: [String: Any] = [
            "choices": [
                [
                    "message": [
                        "content": "   ",
                        "reasoning_content": """
                        先思考一下，然后给出结果：
                        {"action":"draft","title":"测试标题","category":"研发","suggested_new_category":null,"tags":["Swift"],"summary":"简短摘要","body":"正文内容"}
                        """
                    ]
                ]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let action = try ResponseParser.parseChatCompletionResponse(data)

        #expect(action == .draft(DraftPayload(
            title: "测试标题",
            category: "研发",
            suggestedNewCategory: nil,
            tags: ["Swift"],
            summary: "简短摘要",
            body: "正文内容"
        )))
    }

    @Test("Strips closed and unclosed <think> tags as well as Markdown code fences")
    func stripThinkAndCodeFences() throws {
        let withClosedThink = """
        <think>
        模型内部思考：{"action":"ask","questions":["不要解析这个"]}
        </think>
        好的，这是结果：
        ```json
        {
          "action": "draft",
          "title": "端口说明",
          "category": "工作",
          "tags": ["网关", "本地模型"],
          "summary": "端口分工",
          "body": "正文里也有代码块：\\n```bash\\necho ok\\n```"
        }
        ```
        """
        let parsed1 = try ResponseParser.parseModelText(withClosedThink)
        if case .draft(let draft) = parsed1 {
            #expect(draft.title == "端口说明")
            #expect(draft.body.contains("echo ok"))
        } else {
            Issue.record("Expected draft action")
        }

        let withUnclosedThinkAfterJSON = """
        {"action":"ask","questions":["具体是哪一天？"]}
        <think>这里是不完整的思考标签且没有闭合
        """
        let parsed2 = try ResponseParser.parseModelText(withUnclosedThinkAfterJSON)
        #expect(parsed2 == .ask(questions: ["具体是哪一天？"]))

        let withUnclosedThinkBeforeJSON = """
        <think>忘记写闭合标签的思考过程
        {"action":"ask","questions":["预算范围是多少？"]}
        """
        let parsed3 = try ResponseParser.parseModelText(withUnclosedThinkBeforeJSON)
        #expect(parsed3 == .ask(questions: ["预算范围是多少？"]))
    }

    @Test("Handles braces inside escaped strings and trailing commas")
    func braceBalancingAndTrailingCommas() throws {
        let dirty = """
        说明文字（带一个孤立引号 " 也不影响）：
        {
          "action": "draft",
          "title": "含花括号 } 和 \\"转义\\" 的标题",
          "category": "踩坑",
          "tags": ["JSON, }", "解析",],
          "summary": "处理逗号和花括号",
          "body": "示例: { \\"a\\": 1, \\"b\\": \\"}\\" }",
        }
        附注：处理完成。
        """
        let action = try ResponseParser.parseModelText(dirty)
        if case .draft(let draft) = action {
            #expect(draft.title == "含花括号 } 和 \"转义\" 的标题")
            #expect(draft.tags == ["JSON, }", "解析"])
            #expect(draft.body == "示例: { \"a\": 1, \"b\": \"}\" }")
        } else {
            Issue.record("Expected draft action")
        }
    }

    @Test("Fills defaults for missing draft fields and throws invalidJSON on garbage")
    func missingFieldsAndGarbage() throws {
        let minimal = """
        {"action":"draft","body":"只有正文"}
        """
        let action = try ResponseParser.parseModelText(minimal)
        #expect(action == .draft(DraftPayload(
            title: "",
            category: "",
            suggestedNewCategory: nil,
            tags: [],
            summary: "",
            body: "只有正文"
        )))

        #expect(throws: LLMError.self) {
            _ = try ResponseParser.parseModelText("这不是 JSON，只是普通聊天回复。")
        }
    }

    @Test("Preserves <think>...</think> inside JSON body while stripping leading think blocks")
    func preservesThinkTagsInsideJSONBody() throws {
        let raw = """
        <think>
        这是前置思考：{"action":"ask","questions":["不要解析"]}
        </think>
        {"action":"draft","title":"思考标签说明","category":"研发","tags":["LLM"],"summary":"说明思考标签","body":"模型会输出 <think>推理过程</think> 再给答案"}
        """
        let action = try ResponseParser.parseModelText(raw)
        if case .draft(let payload) = action {
            #expect(payload.title == "思考标签说明")
            #expect(payload.body == "模型会输出 <think>推理过程</think> 再给答案")
        } else {
            Issue.record("Expected draft action")
        }

        // Orphan </think> before JSON is stripped, while </think> inside JSON body is preserved
        let orphanBefore = """
        前置推理内容</think>
        {"action":"draft","title":"孤立结束标签","category":"研发","tags":[],"summary":"摘要","body":"正文含 </think> 标签"}
        """
        let parsedOrphan = try ResponseParser.parseModelText(orphanBefore)
        if case .draft(let payload) = parsedOrphan {
            #expect(payload.body == "正文含 </think> 标签")
        } else {
            Issue.record("Expected draft action for orphan </think>")
        }
    }

    @Test("Parses bare newlines/tabs inside JSON strings and preserves code fences in body")
    func parsesBareNewlinesAndPreservesBodyCodeFences() throws {
        let bareNewlinesWithCodeFence = "{\n"
            + "\"action\": \"draft\",\n"
            + "\"title\": \"脚本示例\",\n"
            + "\"category\": \"研发\",\n"
            + "\"tags\": [\"bash\"],\n"
            + "\"summary\": \"包含裸换行与代码块的示例\",\n"
            + "\"body\": \"第一行\n\t缩进第二行\n```bash\necho hello\n```\"\n"
            + "}"

        let action = try ResponseParser.parseModelText(bareNewlinesWithCodeFence)
        if case .draft(let payload) = action {
            #expect(payload.title == "脚本示例")
            #expect(payload.body == "第一行\n\t缩进第二行\n```bash\necho hello\n```")
        } else {
            Issue.record("Expected draft action")
        }
    }

    @Test("Rejects reasoning fallback on finish_reason=length, takes last complete JSON from thinking, and requires complete fields")
    func thinkingContentStrictParsingRules() throws {
        // 1. finish_reason == "length" with empty content and reasoning containing JSON -> throws .outputTruncated
        let truncatedReasoningPayload: [String: Any] = [
            "choices": [
                [
                    "finish_reason": "length",
                    "message": [
                        "content": "",
                        "reasoning_content": #"先写个草稿：{"action":"draft","title":"残缺草稿","category":"工作","body":"半截"}"#,
                    ],
                ]
            ]
        ]
        let truncatedData = try JSONSerialization.data(withJSONObject: truncatedReasoningPayload)
        #expect(throws: LLMError.outputTruncated) {
            _ = try ResponseParser.parseChatCompletionResponse(truncatedData)
        }
        #expect(throws: LLMError.outputTruncated) {
            _ = try ResponseParser.parseSupplementResponse(truncatedData)
        }

        // 2. Non-truncated reasoning with TWO JSON objects takes the LAST one
        let twoJSONPayload: [String: Any] = [
            "choices": [
                [
                    "finish_reason": "stop",
                    "message": [
                        "content": "",
                        "reasoning_content": """
                        初稿：{"action":"draft","title":"初稿标题","category":"工作","body":"初稿正文"}
                        修正后：{"action":"draft","title":"终稿标题","category":"研发","body":"终稿正文"}
                        """,
                    ],
                ]
            ]
        ]
        let twoJSONData = try JSONSerialization.data(withJSONObject: twoJSONPayload)
        let parsedTwo = try ResponseParser.parseChatCompletionResponse(twoJSONData)
        if case .draft(let draft) = parsedTwo {
            #expect(draft.title == "终稿标题")
            #expect(draft.body == "终稿正文")
        } else {
            Issue.record("Expected last draft from reasoning_content")
        }

        // 3. Thinking fallback missing `action` (organize) or missing `summary` (supplement) is rejected with empty rawOutput
        let missingActionPayload: [String: Any] = [
            "choices": [
                [
                    "finish_reason": "stop",
                    "message": [
                        "content": "",
                        "reasoning_content": #"思考草稿：{"title":"缺action","body":"正文"}"#,
                    ],
                ]
            ]
        ]
        let missingActionData = try JSONSerialization.data(withJSONObject: missingActionPayload)
        do {
            _ = try ResponseParser.parseChatCompletionResponse(missingActionData)
            Issue.record("Expected invalidJSON when reasoning JSON lacks action")
        } catch let error as LLMError {
            #expect(error == .invalidJSON(rawOutput: ""))
        }

        let missingSummaryPayload: [String: Any] = [
            "choices": [
                [
                    "finish_reason": "stop",
                    "message": [
                        "content": "",
                        "reasoning_content": #"思考草稿：{"body":"只有正文没有摘要"}"#,
                    ],
                ]
            ]
        ]
        let missingSummaryData = try JSONSerialization.data(withJSONObject: missingSummaryPayload)
        do {
            _ = try ResponseParser.parseSupplementResponse(missingSummaryData)
            Issue.record("Expected invalidJSON when reasoning supplement JSON lacks summary")
        } catch let error as LLMError {
            #expect(error == .invalidJSON(rawOutput: ""))
        }
    }
}
