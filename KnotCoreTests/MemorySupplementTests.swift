import Foundation
import KnotCore
import Testing

private final class MockSupplementLLMTransport: LLMTransport, @unchecked Sendable {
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

@Suite("MemorySupplement")
struct MemorySupplementTests {
    private let utcPlus8 = TimeZone(secondsFromGMT: 8 * 3600)!

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("knot-supplement-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func fixedDate(day: Int = 17, hour: Int = 10, minute: Int = 30, second: Int = 0) -> Date {
        var c = DateComponents()
        c.calendar = Calendar(identifier: .gregorian)
        c.timeZone = utcPlus8
        c.year = 2026
        c.month = 12
        c.day = day
        c.hour = hour
        c.minute = minute
        c.second = second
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

    @Test("split separates Chinese and English raw record headings, handles missing raw record, and ignores headings inside code fences")
    func splitHandlesHeadingsAndCodeFences() {
        let zhBody = """
        - **时间**：2026-12-23 15:00
        - **地点**：市中心诊所

        ## 原始记录

        > 周三 牙医

        - 问：几点？
          答：下午三点
        """
        let zhSplit = MemorySupplement.split(body: zhBody)
        #expect(zhSplit.main == "- **时间**：2026-12-23 15:00\n- **地点**：市中心诊所")
        #expect(zhSplit.rawRecord == "## 原始记录\n\n> 周三 牙医\n\n- 问：几点？\n  答：下午三点")

        let enBody = """
        Decided on 120s timeout.

        ## Original Record

        > timeout 120s
        """
        let enSplit = MemorySupplement.split(body: enBody)
        #expect(enSplit.main == "Decided on 120s timeout.")
        #expect(enSplit.rawRecord == "## Original Record\n\n> timeout 120s")

        let noRawRecord = "只有主体内容\n\n第二段"
        let noRawSplit = MemorySupplement.split(body: noRawRecord)
        #expect(noRawSplit.main == "只有主体内容\n\n第二段")
        #expect(noRawSplit.rawRecord == nil)

        let fencedOnly = """
        说明如下：

        ```markdown
        ## 原始记录

        > 代码块里的示例
        ```

        后续正文
        """
        let fencedSplit = MemorySupplement.split(body: fencedOnly)
        #expect(fencedSplit.main == fencedOnly)
        #expect(fencedSplit.rawRecord == nil)

        let fencedThenReal = """
        ```markdown
        ## Original Record
        ```

        真正正文

        ## 原始记录

        > 真正的原话
        """
        let fencedThenRealSplit = MemorySupplement.split(body: fencedThenReal)
        #expect(fencedThenRealSplit.main == "```markdown\n## Original Record\n```\n\n真正正文")
        #expect(fencedThenRealSplit.rawRecord == "## 原始记录\n\n> 真正的原话")
    }

    @Test("supplementEntry formats Chinese and English entries with fixed date and timeZone")
    func supplementEntryFormatting() {
        let date = fixedDate(day: 17, hour: 10, minute: 30)

        let zhEntry = MemorySupplement.supplementEntry(
            text: "第一行\n第二行",
            date: date,
            timeZone: utcPlus8,
            language: .zhHans
        )
        #expect(zhEntry == """
        **补充 · 2026-12-17 10:30**
        > 第一行
        > 第二行
        """)

        let enEntry = MemorySupplement.supplementEntry(
            text: "Line 1\nLine 2",
            date: date,
            timeZone: utcPlus8,
            language: .en
        )
        #expect(enEntry == """
        **Supplement · 2026-12-17 10:30**
        > Line 1
        > Line 2
        """)
    }

    @Test("mergeAI restores missing attachment lines, preserves existing raw record, and handles organized vs raw without raw record")
    func mergeAIAllCases() {
        let date = fixedDate(day: 17, hour: 10, minute: 30)

        // 1. Restores missing attachment lines dropped by AI, while not duplicating kept ones; appends to existing raw record
        let originalWithAttachments = """
        原正文内容

        ![kept.png](../assets/2026-12/kept.png)
        ![dropped.png](../assets/2026-12/dropped%20pic.png)
        [spec.pdf](../assets/2026-12/spec.pdf)

        ## 原始记录

        > 原话内容

        - 问：哪家诊所？
          答：小区门口
        """
        let aiMainMissingAttachments = """
        整合后的正文内容

        ![kept.png](../assets/2026-12/kept.png)
        """
        let merged1 = MemorySupplement.mergeAI(
            originalBody: originalWithAttachments,
            aiMainBody: aiMainMissingAttachments,
            supplement: "补充一条新信息",
            date: date,
            timeZone: utcPlus8,
            language: .zhHans,
            originalStatus: .organized
        )
        #expect(merged1 == """
        整合后的正文内容

        ![kept.png](../assets/2026-12/kept.png)

        ![dropped.png](../assets/2026-12/dropped%20pic.png)
        [spec.pdf](../assets/2026-12/spec.pdf)

        ## 原始记录

        > 原话内容

        - 问：哪家诊所？
          答：小区门口

        **补充 · 2026-12-17 10:30**
        > 补充一条新信息
        """)

        // 2. No existing raw record + organized status -> creates raw record section with only supplement entry
        let organizedWithoutRaw = "已经整理好的正文"
        let merged2 = MemorySupplement.mergeAI(
            originalBody: organizedWithoutRaw,
            aiMainBody: "更新后的正文",
            supplement: "新增说明",
            date: date,
            timeZone: utcPlus8,
            language: .zhHans,
            originalStatus: .organized
        )
        #expect(merged2 == """
        更新后的正文

        ## 原始记录

        **补充 · 2026-12-17 10:30**
        > 新增说明
        """)

        // 3. No existing raw record + raw status -> quotes original main body first, then appends supplement entry
        let rawWithoutRecord = "原话第一行\n原话第二行"
        let merged3 = MemorySupplement.mergeAI(
            originalBody: rawWithoutRecord,
            aiMainBody: "整合后的完整内容",
            supplement: "更正地点到二楼",
            date: date,
            timeZone: utcPlus8,
            language: .zhHans,
            originalStatus: .raw
        )
        #expect(merged3 == """
        整合后的完整内容

        ## 原始记录

        > 原话第一行
        > 原话第二行

        **补充 · 2026-12-17 10:30**
        > 更正地点到二楼
        """)

        // 4. AI ignored the rule and emitted its own raw record section -> dropped, never duplicated
        let merged4 = MemorySupplement.mergeAI(
            originalBody: "旧正文\n\n## 原始记录\n\n> 旧原话",
            aiMainBody: "新正文\n\n## 原始记录\n\n> 模型自己抄的原话",
            supplement: "补一句",
            date: date,
            timeZone: utcPlus8,
            language: .zhHans,
            originalStatus: .organized
        )
        #expect(merged4 == """
        新正文

        ## 原始记录

        > 旧原话

        **补充 · 2026-12-17 10:30**
        > 补一句
        """)
    }

    @Test("appendVerbatim appends paragraph to main body and records supplement without quoting raw main body")
    func appendVerbatimBehavior() {
        let date = fixedDate(day: 17, hour: 10, minute: 30)

        // Without existing raw record
        let noRaw = "原始主体内容"
        let appended1 = MemorySupplement.appendVerbatim(
            originalBody: noRaw,
            supplement: "追加段落第一行\n追加段落第二行",
            date: date,
            timeZone: utcPlus8,
            language: .zhHans
        )
        #expect(appended1 == """
        原始主体内容

        追加段落第一行
        追加段落第二行

        ## 原始记录

        **补充 · 2026-12-17 10:30**
        > 追加段落第一行
        > 追加段落第二行
        """)

        // With existing raw record
        let withRaw = """
        现有主体

        ## 原始记录

        > 最初原话
        """
        let appended2 = MemorySupplement.appendVerbatim(
            originalBody: withRaw,
            supplement: "直接追加内容",
            date: date,
            timeZone: utcPlus8,
            language: .zhHans
        )
        #expect(appended2 == """
        现有主体

        直接追加内容

        ## 原始记录

        > 最初原话

        **补充 · 2026-12-17 10:30**
        > 直接追加内容
        """)
    }

    @Test("buildSupplementMessages includes title, main body, and supplement while excluding raw record section")
    func buildSupplementMessagesExcludesRawRecord() {
        let date = fixedDate(day: 17, hour: 10, minute: 30)
        let fullBodyWithRaw = """
        - **时间**：2026-12-18 14:00
        - **地点**：一楼会议室

        ## 原始记录

        > 这段原始记录不应发给模型
        """

        let messages = PromptBuilder.buildSupplementMessages(
            title: "方案评审会",
            currentMainBody: fullBodyWithRaw,
            supplement: "地点改到二楼会议室",
            currentDate: date,
            timeZone: utcPlus8
        )

        #expect(messages.count == 2)
        #expect(messages[0].role == "system")
        #expect(messages[1].role == "user")

        let system = messages[0].content
        #expect(system.contains("2026-12-17T10:30:00+08:00"))
        #expect(system.contains("- [ ]"))
        #expect(system.contains("📅"))
        #expect(system.contains("原始记录"))
        #expect(system.contains("\"body\""))
        #expect(system.contains("\"summary\""))

        let user = messages[1].content
        #expect(user.contains("<title>\n方案评审会\n</title>"))
        #expect(user.contains("<current_body>\n- **时间**：2026-12-18 14:00\n- **地点**：一楼会议室\n</current_body>"))
        #expect(user.contains("<supplement>\n地点改到二楼会议室\n</supplement>"))
        #expect(!user.contains("这段原始记录不应发给模型"))
        #expect(!user.contains("## 原始记录"))
    }

    @Test("parseSupplementResponse parses fenced JSON and <think> blocks, and throws invalidJSON when body is missing or empty")
    func parseSupplementResponseCases() throws {
        let fencedData = try makeChatCompletionData(content: """
        好的，整合结果如下：
        ```json
        {
          "body": "整合后的正文内容",
          "summary": "更新了会议地点到二楼",
        }
        ```
        """)
        let parsedFenced = try ResponseParser.parseSupplementResponse(fencedData)
        #expect(parsedFenced == SupplementResult(body: "整合后的正文内容", summary: "更新了会议地点到二楼"))

        let thinkData = try makeChatCompletionData(content: """
        <think>
        先分析一下需要替换旧地点。{"body":"不要解析思考里的JSON"}
        </think>
        {"body":"最终整合正文","summary":"一句话新摘要"}
        """)
        let parsedThink = try ResponseParser.parseSupplementResponse(thinkData)
        #expect(parsedThink == SupplementResult(body: "最终整合正文", summary: "一句话新摘要"))

        let missingBodyData = try makeChatCompletionData(content: #"{"summary":"只有摘要没有正文"}"#)
        do {
            _ = try ResponseParser.parseSupplementResponse(missingBodyData)
            Issue.record("Expected LLMError.invalidJSON when body is missing")
        } catch let error as LLMError {
            if case .invalidJSON = error {
                // expected
            } else {
                Issue.record("Unexpected LLMError: \(error)")
            }
        }

        let emptyBodyData = try makeChatCompletionData(content: #"{"body":"   ","summary":"空正文"}"#)
        do {
            _ = try ResponseParser.parseSupplementResponse(emptyBodyData)
            Issue.record("Expected LLMError.invalidJSON when body is blank")
        } catch let error as LLMError {
            if case .invalidJSON = error {
                // expected
            } else {
                Issue.record("Unexpected LLMError: \(error)")
            }
        }
    }

    @Test("completeSupplement retries once on invalid JSON and uses max_tokens >= 4096")
    func completeSupplementRetryAndMaxTokens() async throws {
        let badBody = try makeChatCompletionData(content: "抱歉，我直接给你普通文本了。")
        let goodBody = try makeChatCompletionData(
            content: #"{"body":"合并后的完整正文","summary":"整合后的新摘要"}"#
        )
        let transport = MockSupplementLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 200, body: badBody)),
            .success(LLMHTTPResponse(statusCode: 200, body: goodBody)),
        ])
        // Default client maxTokens is 1500; completeSupplement must raise it to at least 4096.
        let client = OpenAICompatibleClient(transport: transport)
        let config = KnotConfig(baseURL: "http://127.0.0.1:8080/v1", modelName: "example-model")

        let result = try await client.completeSupplement(
            title: "方案评审",
            currentMainBody: "原正文",
            supplement: "补充说明",
            currentDate: fixedDate(),
            timeZone: utcPlus8,
            config: config
        )

        #expect(result == SupplementResult(body: "合并后的完整正文", summary: "整合后的新摘要"))
        #expect(transport.recordedRequests.count == 2)

        let firstReq = try #require(transport.recordedRequests.first)
        let bodyObj = try #require(try JSONSerialization.jsonObject(with: firstReq.body) as? [String: Any])
        let maxTokens = try #require(bodyObj["max_tokens"] as? Int)
        #expect(maxTokens >= 4096)
        #expect(maxTokens == 4096)

        // When client is initialized with larger maxTokens (e.g. 8192), keep the larger value
        let largeTransport = MockSupplementLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 200, body: goodBody))
        ])
        let largeClient = OpenAICompatibleClient(transport: largeTransport, maxTokens: 8192)
        _ = try await largeClient.completeSupplement(
            title: "方案评审",
            currentMainBody: "原正文",
            supplement: "补充说明",
            currentDate: fixedDate(),
            timeZone: utcPlus8,
            config: config
        )
        let largeReq = try #require(largeTransport.recordedRequests.first)
        let largeBodyObj = try #require(try JSONSerialization.jsonObject(with: largeReq.body) as? [String: Any])
        #expect(largeBodyObj["max_tokens"] as? Int == 8192)

        // Fails after second invalid JSON (does not retry more than once)
        let doubleBadTransport = MockSupplementLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 200, body: badBody)),
            .success(LLMHTTPResponse(statusCode: 200, body: badBody)),
        ])
        let doubleBadClient = OpenAICompatibleClient(transport: doubleBadTransport)
        do {
            _ = try await doubleBadClient.completeSupplement(
                title: "方案评审",
                currentMainBody: "原正文",
                supplement: "补充说明",
                currentDate: fixedDate(),
                timeZone: utcPlus8,
                config: config
            )
            Issue.record("Expected invalidJSON after 2 attempts")
        } catch let error as LLMError {
            if case .invalidJSON = error {
                #expect(doubleBadTransport.recordedRequests.count == 2)
            } else {
                Issue.record("Unexpected LLMError: \(error)")
            }
        }
    }

    @Test("updateMemoryAndRebuildIndex writes trimmed newSummary when non-nil and preserves original when nil")
    func updateMemoryNewSummaryBehavior() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let store = MemoryStore(
            rootDirectory: root,
            now: { fixedDate(day: 17, hour: 10, minute: 30) },
            timeZone: utcPlus8,
            randomHex: { "c801" }
        )

        let saved = try store.saveAndRebuildIndex(
            draft: MemoryDraft(
                title: "方案讨论",
                category: "工作",
                tags: ["评审"],
                summary: "原始摘要内容",
                body: "一楼会议室讨论方案",
                rawInput: "一楼会议室讨论方案"
            ),
            taxonomy: taxonomy,
            language: .zhHans
        ).saved

        let before = try #require(try store.loadAllMemories().first)

        // 1. newSummary == nil preserves original summary
        let kept = try store.updateMemoryAndRebuildIndex(
            relativePath: saved.relativePath,
            expectedBody: before.note.body,
            newTitle: before.note.title,
            newBody: before.note.body + "\n补充细节",
            newSummary: nil,
            taxonomy: taxonomy,
            language: .zhHans
        )
        #expect(kept.note.summary == "原始摘要内容")

        let reloadedAfterKeep = try #require(try store.loadAllMemories().first)
        #expect(reloadedAfterKeep.note.summary == "原始摘要内容")

        // 2. non-nil newSummary writes trimmed value to disk and INDEX.md
        let updated = try store.updateMemoryAndRebuildIndex(
            relativePath: saved.relativePath,
            expectedBody: reloadedAfterKeep.note.body,
            newTitle: reloadedAfterKeep.note.title,
            newBody: "二楼会议室讨论方案",
            newSummary: "  二楼会议室确认方案  \n",
            taxonomy: taxonomy,
            language: .zhHans
        )
        #expect(updated.didRebuildIndex)
        #expect(updated.note.summary == "二楼会议室确认方案")

        let reloadedAfterUpdate = try #require(try store.loadAllMemories().first)
        #expect(reloadedAfterUpdate.note.summary == "二楼会议室确认方案")

        let indexContent = try String(
            contentsOf: root.appendingPathComponent("INDEX.md", isDirectory: false),
            encoding: .utf8
        )
        #expect(indexContent.contains("二楼会议室确认方案"))
    }

    @Test("User section after ## 原始记录 is excluded from rawRecord in split, mergeAI, and appendVerbatim")
    func userSectionAfterRawRecordHandling() {
        let date = fixedDate(day: 17, hour: 10, minute: 30)
        let original = """
        原始整理正文。

        ## 原始记录

        > 最初的原话

        ## 跟进

        - [ ] 下周一确认进度
        """

        // 1. split includes ## 跟进 in main, and keeps only ## 原始记录 interval in rawRecord
        let split = MemorySupplement.split(body: original)
        #expect(split.main == """
        原始整理正文。

        ## 跟进

        - [ ] 下周一确认进度
        """)
        #expect(split.rawRecord == "## 原始记录\n\n> 最初的原话")

        // 2. mergeAI outputs AI body + raw record (with supplement entry)
        let merged = MemorySupplement.mergeAI(
            originalBody: original,
            aiMainBody: "整合后的正文。\n\n## 跟进\n\n- [ ] 下周一确认进度（已同步）",
            supplement: "已同步给负责人",
            date: date,
            timeZone: utcPlus8,
            language: .zhHans,
            originalStatus: .organized
        )
        #expect(merged == """
        整合后的正文。

        ## 跟进

        - [ ] 下周一确认进度（已同步）

        ## 原始记录

        > 最初的原话

        **补充 · 2026-12-17 10:30**
        > 已同步给负责人
        """)

        // 3. appendVerbatim preserves order: original body, supplement, raw record (with entry), user section
        let appended = MemorySupplement.appendVerbatim(
            originalBody: original,
            supplement: "直接追加的说明",
            date: date,
            timeZone: utcPlus8,
            language: .zhHans
        )
        #expect(appended == """
        原始整理正文。

        直接追加的说明

        ## 原始记录

        > 最初的原话

        **补充 · 2026-12-17 10:30**
        > 直接追加的说明

        ## 跟进

        - [ ] 下周一确认进度
        """)
    }

    @Test("mergeAI restores dropped wiki-embed and assets/ links without duplicating equivalent links")
    func mergeAIRestoresAllLocalAttachmentFormats() {
        let date = fixedDate(day: 17, hour: 10, minute: 30)
        let original = """
        正文说明

        ![[丢掉的图.png]]
        ![[已保留图.png]]
        [说明](assets/2026-12/手册.pdf)
        ![截图](./assets/2026-12/screen.png)
        """

        // AI kept `已保留图.png` in Markdown link form and dropped the other three
        let aiBody = """
        整合后的正文说明

        ![已保留图.png](../assets/2026-12/已保留图.png)
        """

        let merged = MemorySupplement.mergeAI(
            originalBody: original,
            aiMainBody: aiBody,
            supplement: "补充细节",
            date: date,
            timeZone: utcPlus8,
            language: .zhHans,
            originalStatus: .organized
        )

        #expect(merged.contains("![[丢掉的图.png]]"))
        #expect(merged.contains("[说明](assets/2026-12/手册.pdf)"))
        #expect(merged.contains("![截图](./assets/2026-12/screen.png)"))
        // Equivalent link to 已保留图.png must NOT be duplicated
        #expect(!merged.contains("![[已保留图.png]]"))
    }

    @Test("mergeAI restores dropped supplement attachments, avoids duplicating kept ones, and records only filenames in raw record")
    func mergeAIWithSupplementAttachments() {
        let date = fixedDate(day: 17, hour: 10, minute: 30)
        let kept = AttachmentRef(relativePath: "assets/2026-12/kept.png", originalFilename: "kept.png")
        let dropped = AttachmentRef(relativePath: "assets/2026-12/dropped.pdf", originalFilename: "dropped.pdf")

        let merged = MemorySupplement.mergeAI(
            originalBody: "原正文",
            aiMainBody: "整合后正文\n\n![kept.png](../assets/2026-12/kept.png)",
            supplement: "附上两份材料",
            attachments: [kept, dropped],
            date: date,
            timeZone: utcPlus8,
            language: .zhHans,
            originalStatus: .organized
        )

        #expect(merged == """
        整合后正文

        ![kept.png](../assets/2026-12/kept.png)

        [dropped.pdf](../assets/2026-12/dropped.pdf)

        ## 原始记录

        **补充 · 2026-12-17 10:30**
        > 附上两份材料（附件：kept.png、dropped.pdf）
        """)
    }

    @Test("appendVerbatim writes attachment links to main body and only filenames to raw record, including attachment-only and English")
    func appendVerbatimWithAttachments() {
        let date = fixedDate(day: 17, hour: 10, minute: 30)
        let img = AttachmentRef(relativePath: "assets/2026-12/shot.png", originalFilename: "shot.png")
        let pdf = AttachmentRef(relativePath: "assets/2026-12/spec.pdf", originalFilename: "spec.pdf")

        // Text + attachments (Chinese)
        let zh = MemorySupplement.appendVerbatim(
            originalBody: "原有正文",
            supplement: "补充说明",
            attachments: [img, pdf],
            date: date,
            timeZone: utcPlus8,
            language: .zhHans
        )
        #expect(zh == """
        原有正文

        补充说明

        ![shot.png](../assets/2026-12/shot.png)
        [spec.pdf](../assets/2026-12/spec.pdf)

        ## 原始记录

        **补充 · 2026-12-17 10:30**
        > 补充说明（附件：shot.png、spec.pdf）
        """)

        // Image-only without text (Chinese)
        let zhImageOnly = MemorySupplement.appendVerbatim(
            originalBody: "原有正文",
            supplement: "   ",
            attachments: [img],
            date: date,
            timeZone: utcPlus8,
            language: .zhHans
        )
        #expect(zhImageOnly == """
        原有正文

        ![shot.png](../assets/2026-12/shot.png)

        ## 原始记录

        **补充 · 2026-12-17 10:30**
        > （附件：shot.png）
        """)

        // English (text + attachments and image-only)
        let en = MemorySupplement.appendVerbatim(
            originalBody: "Original body",
            supplement: "Added screenshot",
            attachments: [img, pdf],
            date: date,
            timeZone: utcPlus8,
            language: .en
        )
        #expect(en == """
        Original body

        Added screenshot

        ![shot.png](../assets/2026-12/shot.png)
        [spec.pdf](../assets/2026-12/spec.pdf)

        ## Original Record

        **Supplement · 2026-12-17 10:30**
        > Added screenshot (attachments: shot.png, spec.pdf)
        """)

        let enImageOnly = MemorySupplement.appendVerbatim(
            originalBody: "Original body",
            supplement: "",
            attachments: [img],
            date: date,
            timeZone: utcPlus8,
            language: .en
        )
        #expect(enImageOnly == """
        Original body

        ![shot.png](../assets/2026-12/shot.png)

        ## Original Record

        **Supplement · 2026-12-17 10:30**
        > (attachments: shot.png)
        """)
    }

    @Test("MemorySupplement.text includes attachment link lines for the supplement prompt")
    func supplementPromptIncludesAttachmentLinks() {
        let img = AttachmentRef(relativePath: "assets/2026-12/pic.png", originalFilename: "pic.png")
        let pdf = AttachmentRef(relativePath: "assets/2026-12/doc.pdf", originalFilename: "doc.pdf")
        let formatted = MemorySupplement.text("附上截图和文档", attachments: [img, pdf])
        #expect(formatted == "附上截图和文档\n\n![pic.png](../assets/2026-12/pic.png)\n[doc.pdf](../assets/2026-12/doc.pdf)")
        #expect(MemorySupplement.text("", attachments: [img]) == "![pic.png](../assets/2026-12/pic.png)")

        let messages = PromptBuilder.buildSupplementMessages(
            title: "记录",
            currentMainBody: "正文",
            supplement: formatted,
            currentDate: fixedDate(),
            timeZone: utcPlus8
        )
        #expect(messages[0].content.contains("![…](…)"))
        #expect(messages[1].content.contains("![pic.png](../assets/2026-12/pic.png)"))
        #expect(messages[1].content.contains("[doc.pdf](../assets/2026-12/doc.pdf)"))
    }
}
