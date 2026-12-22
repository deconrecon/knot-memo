import Foundation
import KnotCore
import KnotMCPCore
import Testing

private final class ImportanceMockLLMTransport: LLMTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var queuedResults: [Result<LLMHTTPResponse, Error>]

    init(results: [Result<LLMHTTPResponse, Error>]) {
        self.queuedResults = results
    }

    func send(_ request: LLMHTTPRequest) async throws -> LLMHTTPResponse {
        lock.lock()
        let next = queuedResults.isEmpty
            ? Result<LLMHTTPResponse, Error>.failure(LLMError.networkError("No mock response queued"))
            : queuedResults.removeFirst()
        lock.unlock()
        return try next.get()
    }
}

@Suite("MemoryImportance")
struct MemoryImportanceTests {
    private let utcPlus8 = TimeZone(secondsFromGMT: 8 * 3600)!

    private func makeTempDir(_ prefix: String = "knot-imp") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeDate(
        year: Int = 2026,
        month: Int = 12,
        day: Int = 15,
        hour: Int = 10,
        minute: Int = 0,
        second: Int = 0
    ) -> Date {
        var c = DateComponents()
        c.calendar = Calendar(identifier: .gregorian)
        c.timeZone = utcPlus8
        c.year = year
        c.month = month
        c.day = day
        c.hour = hour
        c.minute = minute
        c.second = second
        return c.date!
    }

    private func makeNote(
        id: String = "knot-20261215-100000-0001",
        title: String = "示例笔记",
        category: String = "工作",
        tags: [String] = [],
        summary: String = "",
        created: Date? = nil,
        body: String = "正文",
        importance: MemoryImportance? = nil,
        expires: String? = nil
    ) -> MemoryNote {
        var extra: [String: String] = [:]
        if let importance {
            extra["importance"] = importance.rawValue
        }
        if let expires {
            extra["expires"] = expires
        }
        return MemoryNote(
            id: id,
            title: title,
            category: category,
            tags: tags,
            summary: summary,
            created: created ?? makeDate(),
            body: body,
            extraFields: extra
        )
    }

    private func makeChatCompletionData(content: String) throws -> Data {
        let obj: [String: Any] = [
            "choices": [
                ["message": ["role": "assistant", "content": content]]
            ]
        ]
        return try JSONSerialization.data(withJSONObject: obj)
    }

    private func sendJSON(_ server: KnotMCPServer, _ payload: JSONValue) async throws -> JSONValue {
        let raw = try payload.encodeCompactString()
        let responseText = try #require(await server.handleRequestString(raw))
        return try JSONValue.decode(from: responseText)
    }

    // MARK: - 1. MemoryImportance Enum

    @Test("MemoryImportance frontMatterValue normalizes case/whitespace and falls back to normal")
    func importanceParsingAndProperties() {
        #expect(MemoryImportance(frontMatterValue: "high") == .high)
        #expect(MemoryImportance(frontMatterValue: "  HIGH \n") == .high)
        #expect(MemoryImportance(frontMatterValue: "Normal") == .normal)
        #expect(MemoryImportance(frontMatterValue: "\tLoW ") == .low)
        #expect(MemoryImportance(frontMatterValue: nil) == .normal)
        #expect(MemoryImportance(frontMatterValue: "") == .normal)
        #expect(MemoryImportance(frontMatterValue: "   ") == .normal)
        #expect(MemoryImportance(frontMatterValue: "urgent") == .normal)

        #expect(MemoryImportance.high.sortRank == 2)
        #expect(MemoryImportance.normal.sortRank == 1)
        #expect(MemoryImportance.low.sortRank == 0)

        #expect(MemoryImportance.high.searchMultiplierPercent == 150)
        #expect(MemoryImportance.normal.searchMultiplierPercent == 100)
        #expect(MemoryImportance.low.searchMultiplierPercent == 70)

        #expect(MemoryImportance.low.clamped(allowTemporary: true) == .low)
        #expect(MemoryImportance.low.clamped(allowTemporary: false) == .normal)
        #expect(MemoryImportance.high.clamped(allowTemporary: false) == .high)
        #expect(MemoryImportance.normal.clamped(allowTemporary: false) == .normal)
    }

    // MARK: - 2. Backwards-Compatible Codable (MemoryDraft, KnotFlowState, KnotConfig)

    @Test("Legacy MemoryDraft JSON without importance decodes as normal; new draft round-trips")
    func memoryDraftCodableCompatibility() throws {
        let legacyJSON = """
        {
          "title": "旧草稿",
          "category": "工作",
          "tags": ["历史"],
          "summary": "没有 importance 字段",
          "body": "正文内容",
          "rawInput": "原话",
          "qaHistory": [],
          "status": "organized",
          "model": "qwen",
          "attachments": []
        }
        """
        let decodedLegacy = try JSONDecoder().decode(MemoryDraft.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.title == "旧草稿")
        #expect(decodedLegacy.importance == .normal)

        let modern = MemoryDraft(
            title: "重要决策",
            category: "研发",
            tags: ["架构"],
            summary: "采用新方案",
            body: "详细内容",
            rawInput: "原话",
            status: .organized,
            model: "qwen",
            importance: .high
        )
        let encoded = try JSONEncoder().encode(modern)
        let decodedModern = try JSONDecoder().decode(MemoryDraft.self, from: encoded)
        #expect(decodedModern == modern)
        #expect(decodedModern.importance == .high)

        // Legacy KnotFlowState preview wrapping a MemoryDraft without importance also decodes cleanly
        let previewState = KnotFlowState.preview(PreviewContext(
            draft: modern,
            isFallback: false,
            rawInput: "原话"
        ))
        let stateData = try JSONEncoder().encode(previewState)
        var stateObj = try #require(try JSONSerialization.jsonObject(with: stateData) as? [String: Any])
        var previewWrap = try #require(stateObj["preview"] as? [String: Any])
        var ctx = try #require(previewWrap["_0"] as? [String: Any])
        var draftDict = try #require(ctx["draft"] as? [String: Any])
        #expect(draftDict.removeValue(forKey: "importance") != nil)
        ctx["draft"] = draftDict
        previewWrap["_0"] = ctx
        stateObj["preview"] = previewWrap
        let legacyStateData = try JSONSerialization.data(withJSONObject: stateObj)
        let decodedState = try JSONDecoder().decode(KnotFlowState.self, from: legacyStateData)
        if case .preview(let ctx) = decodedState {
            #expect(ctx.draft.importance == .normal)
            #expect(ctx.draft.title == "重要决策")
        } else {
            Issue.record("Expected preview state")
        }
    }

    @Test("Legacy KnotConfig JSON without importance settings decodes defaults and clamps retention days")
    func knotConfigCodableAndClamping() throws {
        let legacyJSON = """
        {
          "rootDirectoryPath": "/tmp/vault",
          "baseURL": "http://127.0.0.1:8080/v1",
          "modelName": "test-model"
        }
        """
        let decoded = try JSONDecoder().decode(KnotConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.temporaryRetentionDays == 30)
        #expect(decoded.autoArchiveTemporary == true)
        #expect(decoded.allowAITemporary == true)
        #expect(decoded.clampedTemporaryRetentionDays == 30)

        var custom = KnotConfig(
            temporaryRetentionDays: 25,
            autoArchiveTemporary: false,
            allowAITemporary: false
        )
        #expect(custom.clampedTemporaryRetentionDays == 30)
        custom.temporaryRetentionDays = 10
        #expect(custom.clampedTemporaryRetentionDays == 7)

        let roundTripped = try JSONDecoder().decode(KnotConfig.self, from: try JSONEncoder().encode(custom))
        #expect(roundTripped.temporaryRetentionDays == 10)
        #expect(roundTripped.autoArchiveTemporary == false)
        #expect(roundTripped.allowAITemporary == false)
    }

    // MARK: - 3. MemoryImportancePolicy

    @Test("MemoryImportancePolicy handles expiresString across months/years, clamping, applying, extending, and isExpired boundaries")
    func importancePolicyRules() {
        // Cross-month (Jan 20 + 30 days -> Feb 19) and leap-year boundary (2028 is leap year)
        let jan20 = makeDate(year: 2027, month: 1, day: 20)
        #expect(MemoryImportancePolicy.expiresString(from: jan20, retentionDays: 30, timeZone: utcPlus8) == "2027-02-19")

        // Cross-year (2026-12-18 + 30 days -> 2027-01-17)
        let dec18 = makeDate(year: 2026, month: 12, day: 18)
        #expect(MemoryImportancePolicy.expiresString(from: dec18, retentionDays: 30, timeZone: utcPlus8) == "2027-01-17")

        // Leap year Feb (2028-02-01 + 30 days -> 2028-03-02)
        let feb01Leap = makeDate(year: 2028, month: 2, day: 1)
        #expect(MemoryImportancePolicy.expiresString(from: feb01Leap, retentionDays: 30, timeZone: utcPlus8) == "2028-03-02")

        // clampRetentionDays
        #expect(MemoryImportancePolicy.clampRetentionDays(-10) == 7)
        #expect(MemoryImportancePolicy.clampRetentionDays(7) == 7)
        #expect(MemoryImportancePolicy.clampRetentionDays(11) == 14)
        #expect(MemoryImportancePolicy.clampRetentionDays(30) == 30)
        #expect(MemoryImportancePolicy.clampRetentionDays(50) == 60)
        #expect(MemoryImportancePolicy.clampRetentionDays(120) == 90)

        // applying
        let base = makeNote()
        let asLow = MemoryImportancePolicy.applying(.low, to: base, now: dec18, retentionDays: 30, timeZone: utcPlus8)
        #expect(asLow.importance == .low)
        #expect(asLow.expires == "2027-01-17")

        let asHigh = MemoryImportancePolicy.applying(.high, to: asLow, now: dec18, retentionDays: 30, timeZone: utcPlus8)
        #expect(asHigh.importance == .high)
        #expect(asHigh.expires == nil)

        // extendingExpiry: keeps later existing date, advances earlier date, replaces invalid date, ignores non-low
        let farFutureLow = makeNote(importance: .low, expires: "2027-06-01")
        let keptFar = MemoryImportancePolicy.extendingExpiry(of: farFutureLow, now: dec18, retentionDays: 30, timeZone: utcPlus8)
        #expect(keptFar.expires == "2027-06-01")

        let soonLow = makeNote(importance: .low, expires: "2026-12-25")
        let extended = MemoryImportancePolicy.extendingExpiry(of: soonLow, now: dec18, retentionDays: 30, timeZone: utcPlus8)
        #expect(extended.expires == "2027-01-17")

        let invalidExpiryLow = makeNote(importance: .low, expires: "not-a-date")
        let repaired = MemoryImportancePolicy.extendingExpiry(of: invalidExpiryLow, now: dec18, retentionDays: 30, timeZone: utcPlus8)
        #expect(repaired.expires == "2027-01-17")

        let normalNote = makeNote(importance: .normal)
        let untouchedNormal = MemoryImportancePolicy.extendingExpiry(of: normalNote, now: dec18, retentionDays: 30, timeZone: utcPlus8)
        #expect(untouchedNormal == normalNote)

        // isExpired boundaries
        let dueToday = makeNote(importance: .low, expires: "2027-01-17")
        #expect(MemoryImportancePolicy.isExpired(dueToday, today: "2027-01-17") == true)
        #expect(MemoryImportancePolicy.isExpired(dueToday, today: "2027-01-18") == true)
        #expect(MemoryImportancePolicy.isExpired(dueToday, today: "2027-01-16") == false)

        let invalidDateNote = makeNote(importance: .low, expires: "2027-02-30")
        #expect(MemoryImportancePolicy.isExpired(invalidDateNote, today: "2027-03-01") == false)

        let missingExpiryLow = makeNote(importance: .low, expires: nil)
        #expect(MemoryImportancePolicy.isExpired(missingExpiryLow, today: "2027-03-01") == false)

        let highWithPastExpiry = makeNote(importance: .high, expires: "2020-01-01")
        #expect(MemoryImportancePolicy.isExpired(highWithPastExpiry, today: "2027-03-01") == false)
    }

    // MARK: - 4. FrontMatter Round-Trip

    @Test("FrontMatterCodec round-trips importance/expires and preserves invalid importance verbatim")
    func frontMatterImportanceRoundTrip() {
        let lowNote = makeNote(importance: .low, expires: "2027-01-17")
        let encoded = FrontMatterCodec.encode(lowNote, timeZone: utcPlus8)
        #expect(encoded.contains("importance: low"))
        #expect(encoded.contains("expires: 2027-01-17"))

        let decoded = FrontMatterCodec.decode(encoded)
        #expect(decoded.importance == .low)
        #expect(decoded.expires == "2027-01-17")

        let handEdited = """
        ---
        id: knot-20261215-100000-0002
        title: 手写非法值
        category: 工作
        tags: []
        summary: 测试保留原文
        created: 2026-12-15T10:00:00+08:00
        updated: 2026-12-15T10:00:00+08:00
        status: organized
        source: knot
        importance: urgent
        ---

        正文。
        """
        let decodedInvalid = FrontMatterCodec.decode(handEdited)
        #expect(decodedInvalid.extraFields["importance"] == "urgent")
        #expect(decodedInvalid.importance == .normal)

        let reencoded = FrontMatterCodec.encode(decodedInvalid, timeZone: utcPlus8)
        #expect(reencoded.contains("importance: urgent"))
    }

    // MARK: - 5. MemoryStore Save / Update / ToggleTask / SetImportance

    @Test("MemoryStore writes importance/expires, sets importance, and extends expiry on edit or task toggle")
    func storeImportanceOperations() throws {
        let root = try makeTempDir("knot-store-imp")
        defer { try? FileManager.default.removeItem(at: root) }

        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let day1 = makeDate(year: 2026, month: 12, day: 15, hour: 10)
        let day10 = makeDate(year: 2026, month: 12, day: 25, hour: 10)

        let storeDay1 = MemoryStore(rootDirectory: root, now: { day1 }, timeZone: utcPlus8, randomHex: { "a001" })

        // Normal draft still writes importance: normal without expires
        let savedNormal = try storeDay1.save(
            draft: MemoryDraft(
                title: "普通笔记",
                category: "工作",
                body: "普通正文",
                rawInput: "普通正文",
                importance: .normal
            ),
            taxonomy: taxonomy
        )
        let normalMarkdown = try String(contentsOf: savedNormal.fileURL, encoding: .utf8)
        #expect(normalMarkdown.contains("importance: normal"))
        #expect(!normalMarkdown.contains("expires:"))

        // Low draft writes importance: low and expires
        let savedLow = try storeDay1.saveAndRebuildIndex(
            draft: MemoryDraft(
                title: "取件码临时记录",
                category: "生活",
                body: "- [ ] 去菜鸟驿站拿快递",
                rawInput: "拿快递",
                importance: .low
            ),
            taxonomy: taxonomy,
            retentionDays: 14
        ).saved
        #expect(savedLow.note.importance == .low)
        #expect(savedLow.note.expires == "2026-12-29")

        // Edit on day10 with extendTemporaryExpiry: false keeps 2026-12-29
        let storeDay10 = MemoryStore(rootDirectory: root, now: { day10 }, timeZone: utcPlus8, randomHex: { "a002" })
        let noExtend = try storeDay10.updateMemoryAndRebuildIndex(
            relativePath: savedLow.relativePath,
            expectedBody: savedLow.note.body,
            newTitle: savedLow.note.title,
            newBody: "- [ ] 去菜鸟驿站拿快递（更新）",
            extendTemporaryExpiry: false,
            retentionDays: 14,
            taxonomy: taxonomy
        )
        #expect(noExtend.note.expires == "2026-12-29")

        // Edit on day10 with extendTemporaryExpiry: true extends to 2026-12-25 + 14 = 2027-01-08
        let extended = try storeDay10.updateMemoryAndRebuildIndex(
            relativePath: savedLow.relativePath,
            expectedBody: noExtend.note.body,
            newTitle: savedLow.note.title,
            newBody: "- [ ] 去菜鸟驿站拿快递（再次更新）",
            extendTemporaryExpiry: true,
            retentionDays: 14,
            taxonomy: taxonomy
        )
        #expect(extended.note.expires == "2027-01-08")

        // toggleTaskAndRebuildIndex also extends temporary expiry (using retentionDays: 30 -> 2027-01-24)
        let toggled = try storeDay10.toggleTaskAndRebuildIndex(
            relativePath: savedLow.relativePath,
            taskIndex: 0,
            expectedText: "去菜鸟驿站拿快递（再次更新）",
            done: true,
            retentionDays: 30,
            taxonomy: taxonomy
        )
        #expect(toggled.note.expires == "2027-01-24")

        // setImportanceAndRebuildIndex upgrades to high, removes expires, preserves body, and updates INDEX.md
        let upgraded = try storeDay10.setImportanceAndRebuildIndex(
            relativePath: savedLow.relativePath,
            importance: .high,
            taxonomy: taxonomy
        )
        #expect(upgraded.didRebuildIndex)
        #expect(upgraded.note.importance == .high)
        #expect(upgraded.note.expires == nil)
        #expect(upgraded.note.body == toggled.note.body)

        let indexContent = try String(contentsOf: root.appendingPathComponent("INDEX.md"), encoding: .utf8)
        #expect(indexContent.contains("## ★ 重要记忆"))
        #expect(indexContent.contains("[★ 取件码临时记录]"))
    }

    // MARK: - 6. TemporaryMemoryCleanup.plan

    @Test("TemporaryMemoryCleanup.plan protects openTasks, futureDue, referenced, excluded and flags confirmation >= 5")
    func cleanupPlanProtectionsAndThreshold() {
        let today = "2027-01-20"

        let expiredDue = StoredMemoryEntry(
            relativePath: "生活/已过期琐事.md",
            categoryFolder: "生活",
            note: makeNote(title: "已过期琐事", body: "普通已完成记录", importance: .low, expires: "2027-01-10")
        )
        let notExpired = StoredMemoryEntry(
            relativePath: "生活/未到期琐事.md",
            categoryFolder: "生活",
            note: makeNote(title: "未到期琐事", body: "还没过期", importance: .low, expires: "2027-01-25")
        )
        let openTaskEntry = StoredMemoryEntry(
            relativePath: "生活/有未完成待办.md",
            categoryFolder: "生活",
            note: makeNote(title: "有未完成待办", body: "- [ ] 还没办完的事", importance: .low, expires: "2027-01-01")
        )
        let futureDueEntry = StoredMemoryEntry(
            relativePath: "生活/有未来截止日.md",
            categoryFolder: "生活",
            note: makeNote(title: "有未来截止日", body: "- [x] 已提前做完 📅 2027-02-01 ✅ 2027-01-05", importance: .low, expires: "2027-01-01")
        )
        let wikiReferenced = StoredMemoryEntry(
            relativePath: "研发/被双链引用.md",
            categoryFolder: "研发",
            note: makeNote(title: "被双链引用", body: "旧草稿", importance: .low, expires: "2027-01-01")
        )
        let pipeReferenced = StoredMemoryEntry(
            relativePath: "研发/被别名双链引用.md",
            categoryFolder: "研发",
            note: makeNote(title: "被别名双链引用", body: "旧草稿", importance: .low, expires: "2027-01-01")
        )
        let pathReferenced = StoredMemoryEntry(
            relativePath: "研发/带空格 引用.md",
            categoryFolder: "研发",
            note: makeNote(title: "带空格 引用", body: "旧草稿", importance: .low, expires: "2027-01-01")
        )
        let excludedEntry = StoredMemoryEntry(
            relativePath: "生活/正在编辑.md",
            categoryFolder: "生活",
            note: makeNote(title: "正在编辑", body: "编辑中", importance: .low, expires: "2027-01-01")
        )
        let normalReferrer = StoredMemoryEntry(
            relativePath: "工作/汇总.md",
            categoryFolder: "工作",
            note: makeNote(
                title: "汇总",
                body: """
                参见 [[被双链引用]] 和 [[被别名双链引用|别名]]，
                以及 [链接](../研发/带空格%20引用.md)。
                """,
                importance: .normal
            )
        )

        let plan = TemporaryMemoryCleanup.plan(
            entries: [
                expiredDue,
                notExpired,
                openTaskEntry,
                futureDueEntry,
                wikiReferenced,
                pipeReferenced,
                pathReferenced,
                excludedEntry,
                normalReferrer,
            ],
            today: today,
            excludedPaths: [excludedEntry.relativePath]
        )

        #expect(plan.due.map(\.relativePath) == [expiredDue.relativePath])
        #expect(plan.requiresConfirmation == false)

        let protectedMap = Dictionary(uniqueKeysWithValues: plan.protected.map { ($0.entry.relativePath, $0.reason) })
        #expect(protectedMap[openTaskEntry.relativePath] == .openTasks)
        #expect(protectedMap[futureDueEntry.relativePath] == .futureDue)
        #expect(protectedMap[wikiReferenced.relativePath] == .referenced)
        #expect(protectedMap[pipeReferenced.relativePath] == .referenced)
        #expect(protectedMap[pathReferenced.relativePath] == .referenced)
        #expect(protectedMap[excludedEntry.relativePath] == .excluded)
        #expect(protectedMap[notExpired.relativePath] == nil)

        // Confirmation threshold: 4 -> false, 5 -> true
        let fiveExpired: [StoredMemoryEntry] = (1...5).map { idx in
            StoredMemoryEntry(
                relativePath: "生活/批量\(idx).md",
                categoryFolder: "生活",
                note: makeNote(title: "批量\(idx)", body: "正文", importance: .low, expires: "2027-01-01")
            )
        }
        let fourPlan = TemporaryMemoryCleanup.plan(entries: Array(fiveExpired.prefix(4)), today: today)
        #expect(fourPlan.due.count == 4)
        #expect(fourPlan.requiresConfirmation == false)

        let fivePlan = TemporaryMemoryCleanup.plan(entries: fiveExpired, today: today)
        #expect(fivePlan.due.count == 5)
        #expect(fivePlan.requiresConfirmation == true)
    }

    // MARK: - 7. Archive & Restore

    @Test("Archives notes and exclusive attachments, handles collisions and 50-entry log cap, and restores to normal")
    func archiveAndRestoreEndToEnd() throws {
        let root = try makeTempDir("knot-archive")
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceDir = try makeTempDir("knot-archive-src")
        defer { try? FileManager.default.removeItem(at: sourceDir) }

        let soloFile = sourceDir.appendingPathComponent("solo.png")
        let sharedFile = sourceDir.appendingPathComponent("shared.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x01]).write(to: soloFile)
        try Data([0x89, 0x50, 0x4E, 0x47, 0x02]).write(to: sharedFile)

        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let createdDate = makeDate(year: 2026, month: 12, day: 15, hour: 10)
        let archiveDate = makeDate(year: 2027, month: 1, day: 20, hour: 10)
        let restoreDate = makeDate(year: 2027, month: 1, day: 21, hour: 10)

        let store = MemoryStore(rootDirectory: root, now: { createdDate }, timeZone: utcPlus8, randomHex: { "b001" })
        let soloRef = try store.importAttachment(from: soloFile)
        let sharedRef = try store.importAttachment(from: sharedFile)

        let tempSaved = try store.saveAndRebuildIndex(
            draft: MemoryDraft(
                title: "临时快递截图",
                category: "生活",
                body: "快递取件截图。",
                rawInput: "取件截图",
                attachments: [soloRef, sharedRef],
                importance: .low
            ),
            taxonomy: taxonomy
        ).saved

        _ = try store.saveAndRebuildIndex(
            draft: MemoryDraft(
                title: "共享图片保留记录",
                category: "生活",
                body: "也用到了共享图片。",
                rawInput: "共享图片",
                attachments: [sharedRef],
                importance: .normal
            ),
            taxonomy: taxonomy
        )

        // Pre-create a colliding file in .knot/archive/生活/ to verify " (2)" suffixing
        let archiveLifeDir = root.appendingPathComponent(".knot/archive/生活", isDirectory: true)
        try FileManager.default.createDirectory(at: archiveLifeDir, withIntermediateDirectories: true)
        let existingCollision = archiveLifeDir.appendingPathComponent(tempSaved.fileURL.lastPathComponent)
        try "occupied".write(to: existingCollision, atomically: true, encoding: .utf8)

        // Archive tempSaved plus a missing path (missing path should be recorded in failures without stopping tempSaved)
        let archiveResult = try store.archiveMemoriesAndRebuildIndex(
            relativePaths: [tempSaved.relativePath, "生活/不存在.md"],
            taxonomy: taxonomy,
            language: .zhHans,
            now: archiveDate
        )

        #expect(archiveResult.didRebuildIndex)
        #expect(archiveResult.items.count == 1)
        #expect(archiveResult.failures.count == 1)
        #expect(archiveResult.items[0].originalPath == tempSaved.relativePath)
        #expect(archiveResult.items[0].archivedPath.hasSuffix(" (2).md"))
        #expect(archiveResult.items[0].title == "临时快递截图")

        // Note moved to archive; solo attachment archived; shared attachment untouched
        #expect(!FileManager.default.fileExists(atPath: tempSaved.fileURL.path))
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(archiveResult.items[0].archivedPath).path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(soloRef.relativePath).path))
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(sharedRef.relativePath).path))
        #expect(archiveResult.attachments.count == 1)
        #expect(archiveResult.attachments[0].from == soloRef.relativePath)
        #expect(archiveResult.attachments[0].to == ".knot/archive/\(soloRef.relativePath)")
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(archiveResult.attachments[0].to).path))

        // INDEX.md no longer lists archived note
        let indexAfterArchive = try String(contentsOf: root.appendingPathComponent("INDEX.md"), encoding: .utf8)
        #expect(!indexAfterArchive.contains("临时快递截图"))
        #expect(indexAfterArchive.contains("共享图片保留记录"))

        // Cleanup log recorded the run
        let log1 = try store.loadCleanupLog()
        #expect(log1.count == 1)
        #expect(log1[0].items == archiveResult.items)

        // Restore the archived run -> returns to original path, becomes normal without expires, reappears in INDEX.md
        let restoreStore = MemoryStore(rootDirectory: root, now: { restoreDate }, timeZone: utcPlus8)
        let restored = try restoreStore.restoreArchivedRun(archiveResult, taxonomy: taxonomy, language: .zhHans)
        #expect(restored.didRebuildIndex)
        #expect(restored.failures.isEmpty)
        #expect(restored.items.count == 1)
        #expect(restored.items[0].restoredPath == tempSaved.relativePath)
        #expect(restored.attachments.count == 1)
        #expect(FileManager.default.fileExists(atPath: tempSaved.fileURL.path))
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(soloRef.relativePath).path))

        let restoredMarkdown = try String(contentsOf: tempSaved.fileURL, encoding: .utf8)
        let restoredNote = FrontMatterCodec.decode(restoredMarkdown)
        #expect(restoredNote.importance == .normal)
        #expect(restoredNote.expires == nil)
        #expect(Int(restoredNote.updated.timeIntervalSince1970) == Int(restoreDate.timeIntervalSince1970))

        let indexAfterRestore = try String(contentsOf: root.appendingPathComponent("INDEX.md"), encoding: .utf8)
        #expect(indexAfterRestore.contains("临时快递截图"))

        // Cleanup log retains only the latest 50 runs
        for idx in 0..<52 {
            let runTime = makeDate(year: 2027, month: 2, day: 1, hour: 0, minute: idx)
            _ = try store.archiveMemoriesAndRebuildIndex(
                relativePaths: [],
                taxonomy: taxonomy,
                language: .zhHans,
                now: runTime
            )
        }
        let cappedLog = try store.loadCleanupLog()
        #expect(cappedLog.count == MemoryStore.maxCleanupLogEntries)
    }

    @Test("Manual archive records reason .manual and restores high-importance file verbatim without rewriting")
    func manualArchiveAndRestorePreservesFileVerbatim() throws {
        let root = try makeTempDir("knot-manual-archive")
        defer { try? FileManager.default.removeItem(at: root) }

        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let createdDate = makeDate(year: 2026, month: 12, day: 15, hour: 10)
        let archiveDate = makeDate(year: 2026, month: 12, day: 18, hour: 14)
        let restoreDate = makeDate(year: 2026, month: 12, day: 19, hour: 9)

        let store = MemoryStore(rootDirectory: root, now: { createdDate }, timeZone: utcPlus8, randomHex: { "d001" })
        let saved = try store.saveAndRebuildIndex(
            draft: MemoryDraft(
                title: "核心架构决策",
                category: "研发",
                tags: ["架构"],
                summary: "关键系统决策",
                body: "保留原始 Markdown 内容，不要在恢复时改写。",
                rawInput: "核心架构决策",
                importance: .high
            ),
            taxonomy: taxonomy
        ).saved

        let originalContent = try String(contentsOf: saved.fileURL, encoding: .utf8)
        #expect(originalContent.contains("importance: high"))

        let archiveResult = try store.archiveMemoriesAndRebuildIndex(
            relativePaths: [saved.relativePath],
            taxonomy: taxonomy,
            language: .zhHans,
            now: archiveDate,
            reason: .manual
        )

        #expect(archiveResult.reason == .manual)
        #expect(archiveResult.didRebuildIndex)
        #expect(archiveResult.failures.isEmpty)
        #expect(archiveResult.items.count == 1)
        #expect(!FileManager.default.fileExists(atPath: saved.fileURL.path))

        let log = try store.loadCleanupLog()
        #expect(log.count == 1)
        #expect(log[0].reason == .manual)

        let restoreStore = MemoryStore(rootDirectory: root, now: { restoreDate }, timeZone: utcPlus8)
        let restored = try restoreStore.restoreArchivedRun(archiveResult, taxonomy: taxonomy, language: .zhHans)
        #expect(restored.didRebuildIndex)
        #expect(restored.failures.isEmpty)
        #expect(restored.items.count == 1)
        #expect(restored.items[0].restoredPath == saved.relativePath)
        #expect(FileManager.default.fileExists(atPath: saved.fileURL.path))

        let restoredContent = try String(contentsOf: saved.fileURL, encoding: .utf8)
        #expect(restoredContent == originalContent)
        let restoredNote = FrontMatterCodec.decode(restoredContent)
        #expect(restoredNote.importance == .high)
    }

    @Test("Legacy cleanup-log JSON without reason decodes with nil reason and restores as expired")
    func legacyArchiveLogDecodesNilReasonAndRestoresAsExpired() throws {
        let root = try makeTempDir("knot-legacy-archive-log")
        defer { try? FileManager.default.removeItem(at: root) }

        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let createdDate = makeDate(year: 2026, month: 12, day: 15, hour: 10)
        let archiveDate = makeDate(year: 2027, month: 1, day: 20, hour: 10)
        let restoreDate = makeDate(year: 2027, month: 1, day: 21, hour: 11)

        let store = MemoryStore(rootDirectory: root, now: { createdDate }, timeZone: utcPlus8, randomHex: { "d002" })
        let saved = try store.saveAndRebuildIndex(
            draft: MemoryDraft(
                title: "旧版到期记忆",
                category: "生活",
                body: "旧版日志测试正文。",
                rawInput: "旧版日志",
                importance: .low
            ),
            taxonomy: taxonomy
        ).saved

        let archiveResult = try store.archiveMemoriesAndRebuildIndex(
            relativePaths: [saved.relativePath],
            taxonomy: taxonomy,
            language: .zhHans,
            now: archiveDate
        )
        let archivedItem = try #require(archiveResult.items.first)

        let legacyJSON = """
        [
          {
            "timestamp": "2027-01-20T02:00:00Z",
            "items": [
              {
                "originalPath": "\(archivedItem.originalPath)",
                "archivedPath": "\(archivedItem.archivedPath)",
                "title": "\(archivedItem.title)"
              }
            ],
            "attachments": [],
            "failures": []
          }
        ]
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decodedEntries = try decoder.decode([ArchiveLogEntry].self, from: Data(legacyJSON.utf8))
        #expect(decodedEntries.count == 1)
        let legacyEntry = decodedEntries[0]
        #expect(legacyEntry.reason == nil)

        let restoreStore = MemoryStore(rootDirectory: root, now: { restoreDate }, timeZone: utcPlus8)
        let restored = try restoreStore.restoreArchivedRun(legacyEntry, taxonomy: taxonomy, language: .zhHans)
        #expect(restored.didRebuildIndex)
        #expect(restored.failures.isEmpty)
        #expect(restored.items.count == 1)

        let restoredMarkdown = try String(contentsOf: saved.fileURL, encoding: .utf8)
        let restoredNote = FrontMatterCodec.decode(restoredMarkdown)
        #expect(restoredNote.importance == .normal)
        #expect(restoredNote.expires == nil)
        #expect(Int(restoredNote.updated.timeIntervalSince1970) == Int(restoreDate.timeIntervalSince1970))
    }

    // MARK: - 8. Search Weighting & Filtering

    @Test("MemorySearch weights scores by importance, keeps title normal above body high, and filters search & recent")
    func searchWeightingAndFiltering() {
        let baseDate = makeDate(year: 2026, month: 12, day: 15, hour: 10)
        let earlierDate = makeDate(year: 2026, month: 12, day: 10, hour: 10)

        let bodyHigh = StoredMemoryEntry(
            relativePath: "研发/重要正文命中.md",
            categoryFolder: "研发",
            note: makeNote(title: "重要记录", category: "研发", created: baseDate, body: "正文包含关键字：索引架构", importance: .high)
        )
        let bodyNormal = StoredMemoryEntry(
            relativePath: "研发/普通正文命中.md",
            categoryFolder: "研发",
            note: makeNote(title: "普通记录", category: "研发", created: baseDate, body: "正文包含关键字：索引架构", importance: .normal)
        )
        let bodyLow = StoredMemoryEntry(
            relativePath: "研发/临时正文命中.md",
            categoryFolder: "研发",
            note: makeNote(title: "临时记录", category: "研发", created: baseDate, body: "正文包含关键字：索引架构", importance: .low, expires: "2027-01-14")
        )
        let titleNormal = StoredMemoryEntry(
            relativePath: "研发/索引架构指南.md",
            categoryFolder: "研发",
            note: makeNote(title: "索引架构指南", category: "研发", created: earlierDate, body: "正文不含该词", importance: .normal)
        )

        let entries = [bodyLow, bodyNormal, bodyHigh, titleNormal]

        // Order: titleNormal (100*100/100=100) > bodyHigh (10*150/100=15) > bodyNormal (10*100/100=10) > bodyLow (10*70/100=7)
        let ranked = MemorySearch.search(MemorySearchQuery(text: "索引架构", limit: 10), in: entries)
        #expect(ranked.map(\.title) == ["索引架构指南", "重要记录", "普通记录", "临时记录"])
        #expect(ranked[0].importance == .normal)
        #expect(ranked[1].importance == .high)
        #expect(ranked[3].importance == .low)
        #expect(ranked[3].expires == "2027-01-14")

        // Tie-breaking at identical weighted score (30 == 30): higher importance beats newer created date
        let tieHighOlder = StoredMemoryEntry(
            relativePath: "研发/同分重要旧.md",
            categoryFolder: "研发",
            note: makeNote(title: "同分重要旧", category: "研发", summary: "包含同分词", created: earlierDate, body: "无", importance: .high)
        )
        let tieNormalNewer = StoredMemoryEntry(
            relativePath: "研发/同分普通新.md",
            categoryFolder: "研发",
            note: makeNote(title: "同分普通新", category: "研发", summary: "包含同分词", created: baseDate, body: "包含同分词", importance: .normal)
        )
        let tied = MemorySearch.search(MemorySearchQuery(text: "同分词", limit: 10), in: [tieNormalNewer, tieHighOlder])
        #expect(tied.map(\.score) == [30, 30])
        #expect(tied.map(\.title) == ["同分重要旧", "同分普通新"])

        // Filter search by importance
        let highOnly = MemorySearch.search(MemorySearchQuery(text: "索引架构", limit: 10, importance: .high), in: entries)
        #expect(highOnly.map(\.title) == ["重要记录"])

        let lowOnly = MemorySearch.search(MemorySearchQuery(text: "索引架构", limit: 10, importance: .low), in: entries)
        #expect(lowOnly.map(\.title) == ["临时记录"])

        // Filter recent by importance
        let recentHigh = MemorySearch.recent(limit: 10, category: nil, importance: .high, in: entries)
        #expect(recentHigh.map(\.title) == ["重要记录"])
        #expect(recentHigh[0].importance == .high)

        let recentLow = MemorySearch.recent(limit: 10, category: nil, importance: .low, in: entries)
        #expect(recentLow.map(\.title) == ["临时记录"])
        #expect(recentLow[0].expires == "2027-01-14")
    }

    // MARK: - 9. IndexBuilder & AGENTS.md

    @Test("IndexBuilder renders Important section capped at 20, marks high/low rows, keeps all-normal identical, and updates AGENTS.md")
    func indexBuilderAndAgentsDocumentation() throws {
        let root = try makeTempDir("knot-idx-imp")
        defer { try? FileManager.default.removeItem(at: root) }

        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let builder = IndexBuilder(rootDirectory: root, timeZone: utcPlus8)

        // 1. All normal -> output has no ★ section and no suffixes
        let normalEntry = StoredMemoryEntry(
            relativePath: "工作/普通条目.md",
            categoryFolder: "工作",
            note: makeNote(title: "普通条目", category: "工作", tags: ["周会"], summary: "普通摘要", created: makeDate(day: 15), importance: .normal)
        )
        let normalIndex = builder.renderIndex(entries: [normalEntry], taxonomy: taxonomy, language: .zhHans)
        #expect(!normalIndex.contains("★"))
        #expect(!normalIndex.contains("临时"))
        #expect(normalIndex == """
        # 记忆索引（INDEX）

        ## 工作

        - 2026-12-15 [普通条目](工作/普通条目.md) #周会 — 普通摘要

        """)

        // 2. 25 high entries + 1 low entry -> Important section appears before categories and lists at most 20 newest high entries
        var mixedEntries: [StoredMemoryEntry] = []
        for idx in 1...25 {
            let date = makeDate(year: 2026, month: 12, day: idx, hour: 12)
            let cat = idx % 2 == 0 ? "研发" : "工作"
            let title = String(format: "重要-%02d", idx)
            mixedEntries.append(StoredMemoryEntry(
                relativePath: "\(cat)/\(title).md",
                categoryFolder: cat,
                note: makeNote(title: title, category: cat, created: date, importance: .high)
            ))
        }
        mixedEntries.append(StoredMemoryEntry(
            relativePath: "生活/快递码.md",
            categoryFolder: "生活",
            note: makeNote(title: "快递码", category: "生活", summary: "3号柜", created: makeDate(day: 18), importance: .low, expires: "2027-01-17")
        ))

        let zhIndex = builder.renderIndex(entries: mixedEntries, taxonomy: taxonomy, language: .zhHans)
        let importantHeaderRange = try #require(zhIndex.range(of: "## ★ 重要记忆"))
        let firstCategoryRange = try #require(zhIndex.range(of: "## 工作"))
        #expect(importantHeaderRange.lowerBound < firstCategoryRange.lowerBound)

        let importantBlock = String(zhIndex[importantHeaderRange.upperBound..<firstCategoryRange.lowerBound])
        let importantRows = importantBlock.components(separatedBy: "\n").filter { $0.hasPrefix("- ") }
        #expect(importantRows.count == 20)
        #expect(importantRows.first?.contains("[★ 重要-25]") == true)
        #expect(importantRows.last?.contains("[★ 重要-06]") == true)
        #expect(zhIndex.contains("- 2026-12-18 [快递码](生活/快递码.md) — 3号柜（临时，2027-01-17 到期）"))

        // English rendering
        let enIndex = builder.renderIndex(entries: mixedEntries, taxonomy: Taxonomy.defaultTaxonomy(for: .en), language: .en)
        #expect(enIndex.contains("## ★ Important"))
        #expect(enIndex.contains(" (temporary, expires 2027-01-17)"))

        // AGENTS.md managed block includes importance, expires, ★ 重要记忆, .knot/archive, and English Summary update
        let agents = builder.renderAgentsManagedBlock(taxonomy: taxonomy, language: .zhHans)
        #expect(agents.contains("`importance`"))
        #expect(agents.contains("`expires`"))
        #expect(agents.contains("★ 重要记忆"))
        #expect(agents.contains(".knot/archive"))
        #expect(agents.contains("★ Important"))
        #expect(!agents.contains("privacy"))
    }

    // MARK: - 10. Prompt, Parser, FallbackDraftBuilder, Reducer

    @Test("PromptBuilder includes rule 8, omits low option when allowTemporary is false, and parser/reducer clamp importance")
    func promptParserAndReducerImportance() throws {
        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let date = makeDate()

        let promptAllow = PromptBuilder.buildSystemPrompt(context: PromptContext(
            rawInput: "测试",
            taxonomy: taxonomy,
            currentDate: date,
            timeZone: utcPlus8,
            allowTemporary: true
        ))
        #expect(promptAllow.contains("8. 重要性"))
        #expect(promptAllow.contains("`low`"))
        #expect(promptAllow.contains(#""importance":"normal""#))

        let promptDisallow = PromptBuilder.buildSystemPrompt(context: PromptContext(
            rawInput: "测试",
            taxonomy: taxonomy,
            currentDate: date,
            timeZone: utcPlus8,
            allowTemporary: false
        ))
        #expect(promptDisallow.contains("8. 重要性"))
        #expect(!promptDisallow.contains("`low`"))
        #expect(!promptDisallow.lowercased().contains("low"))

        // ResponseParser parses valid/missing/invalid importance
        let parsedHigh = try ResponseParser.parseModelText(
            #"{"action":"draft","title":"架构决策","category":"研发","tags":[],"summary":"摘要","importance":"HIGH","body":"正文"}"#
        )
        if case .draft(let payload) = parsedHigh {
            #expect(payload.importance == .high)
        } else {
            Issue.record("Expected draft")
        }

        let parsedLow = try ResponseParser.parseModelText(
            #"{"action":"draft","title":"取件码","category":"生活","tags":[],"summary":"摘要","importance":"low","body":"1234"}"#
        )
        guard case .draft(let lowPayload) = parsedLow else {
            Issue.record("Expected draft")
            return
        }
        #expect(lowPayload.importance == .low)

        let parsedInvalid = try ResponseParser.parseModelText(
            #"{"action":"draft","title":"无效级别","category":"工作","tags":[],"summary":"摘要","importance":"critical","body":"正文"}"#
        )
        if case .draft(let payload) = parsedInvalid {
            #expect(payload.importance == .normal)
        } else {
            Issue.record("Expected draft")
        }

        // FallbackDraftBuilder clamps low -> normal when allowTemporary == false
        let clampedDraft = FallbackDraftBuilder.buildOrganizedDraft(
            payload: lowPayload,
            rawInput: "1234",
            taxonomy: taxonomy,
            modelName: "qwen",
            allowTemporary: false
        )
        #expect(clampedDraft.importance == .normal)

        let rawDraft = FallbackDraftBuilder.buildRawDraft(
            rawInput: "1234",
            inboxCategory: taxonomy.inboxName
        )
        #expect(rawDraft.importance == .normal)

        // KnotFlowReducer propagates allowTemporary to KnotLLMRequest and clamps draft payload
        let disallowPolicy = KnotFlowPolicy(
            taxonomy: taxonomy,
            modelName: "qwen",
            allowTemporary: false
        )
        var state = KnotFlowState.composing(ComposingContext(rawInput: "快递取件码 1234"))
        var effects: [KnotEffect] = []
        (state, effects) = KnotFlowReducer.reduce(state: state, event: .submitToAI, policy: disallowPolicy)
        guard case .thinking(let thinking) = state else {
            Issue.record("Expected thinking state")
            return
        }
        if case .callLLM(let req) = effects.first(where: {
            if case .callLLM = $0 { return true }
            return false
        }) {
            #expect(req.allowTemporary == false)
            let promptCtx = req.makePromptContext(taxonomy: taxonomy, currentDate: date, timeZone: utcPlus8)
            #expect(promptCtx.allowTemporary == false)
        } else {
            Issue.record("Expected .callLLM effect")
        }

        (state, _) = KnotFlowReducer.reduce(
            state: state,
            event: .llmSucceeded(requestID: thinking.requestID, action: .draft(lowPayload)),
            policy: disallowPolicy
        )
        if case .preview(let preview) = state {
            #expect(preview.draft.importance == .normal)
        } else {
            Issue.record("Expected preview state")
        }
    }

    // MARK: - 11. MCP Integration

    @Test("MCP remember defaults to normal (even overriding LLM suggestion), supports low with expires, and search_memories filters by importance")
    func mcpImportanceEndToEnd() async throws {
        let root = try makeTempDir("knot-mcp-imp")
        defer { try? FileManager.default.removeItem(at: root) }

        let llmLowDraft = try makeChatCompletionData(
            content: #"{"action":"draft","title":"模型建议临时","category":"生活","suggested_new_category":null,"tags":["快递"],"summary":"模型建议给 low","importance":"low","body":"今天下午去拿快递。"}"#
        )
        let transport = ImportanceMockLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 200, body: llmLowDraft))
        ])

        let appConfig = KnotConfig(
            baseURL: "http://127.0.0.1:8080/v1",
            modelName: "local-qwen",
            interfaceLanguage: .zhHans,
            temporaryRetentionDays: 14
        )
        let env = KnotMCPEnvironment(
            cliRootPath: root.path,
            environmentRootPath: nil,
            appConfigLoader: { appConfig }
        )
        let fixed = makeDate(year: 2026, month: 12, day: 15, hour: 15)
        let executor = KnotMCPToolExecutor(
            environment: env,
            llmClient: OpenAICompatibleClient(transport: transport),
            now: { fixed },
            timeZone: utcPlus8,
            randomHex: { "c001" }
        )
        let server = KnotMCPServer(toolExecutor: executor)

        // 1. tools/list exposes importance on remember and search_memories
        let listResp = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(1),
            "method": .string("tools/list"),
        ]))
        let tools = try #require(listResp["result"]?["tools"]?.arrayValue)
        let rememberSchema = try #require(tools.first { $0["name"]?.stringValue == "remember" })
        #expect(rememberSchema["inputSchema"]?["properties"]?["importance"] != nil)
        let searchSchema = try #require(tools.first { $0["name"]?.stringValue == "search_memories" })
        #expect(searchSchema["inputSchema"]?["properties"]?["importance"] != nil)

        // 2. remember without importance (with title) -> normal, no expires
        let rNormal = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(2),
            "method": .string("tools/call"),
            "params": .object([
                "name": .string("remember"),
                "arguments": .object([
                    "title": .string("常规配置说明"),
                    "category": .string("研发"),
                    "content": .string("共享关键词：gateway-port，默认 8080。"),
                ]),
            ]),
        ]))
        #expect(rNormal["result"]?["isError"] == nil)
        let normalFile = try String(contentsOf: root.appendingPathComponent("研发/常规配置说明.md"), encoding: .utf8)
        #expect(normalFile.contains("importance: normal"))
        #expect(!normalFile.contains("expires:"))

        // 3. remember without importance (content-only via LLM returning low) -> overridden to normal
        let rLLM = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(3),
            "method": .string("tools/call"),
            "params": .object([
                "name": .string("remember"),
                "arguments": .object([
                    "content": .string("今天下午去拿快递"),
                    "force_draft": .bool(true),
                ]),
            ]),
        ]))
        #expect(rLLM["result"]?["isError"] == nil)
        let llmFile = try String(contentsOf: root.appendingPathComponent("生活/模型建议临时.md"), encoding: .utf8)
        #expect(llmFile.contains("importance: normal"))
        #expect(!llmFile.contains("expires:"))

        // 4. remember with importance: "low" -> writes importance: low and expires using config's 14 days (2026-12-29)
        let rLow = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(4),
            "method": .string("tools/call"),
            "params": .object([
                "name": .string("remember"),
                "arguments": .object([
                    "title": .string("临时端口测试"),
                    "category": .string("研发"),
                    "importance": .string("low"),
                    "content": .string("共享关键词：gateway-port，临时调试端口 9090。"),
                ]),
            ]),
        ]))
        #expect(rLow["result"]?["isError"] == nil)
        let lowFile = try String(contentsOf: root.appendingPathComponent("研发/临时端口测试.md"), encoding: .utf8)
        #expect(lowFile.contains("importance: low"))
        #expect(lowFile.contains("expires: 2026-12-29"))

        // 5. remember with importance: "high"
        let rHigh = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(5),
            "method": .string("tools/call"),
            "params": .object([
                "name": .string("remember"),
                "arguments": .object([
                    "title": .string("生产网关规范"),
                    "category": .string("研发"),
                    "importance": .string("high"),
                    "content": .string("共享关键词：gateway-port，生产强制走网关。"),
                ]),
            ]),
        ]))
        #expect(rHigh["result"]?["isError"] == nil)

        // 6. search_memories without filter returns importance & expires for low
        let searchAll = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(6),
            "method": .string("tools/call"),
            "params": .object([
                "name": .string("search_memories"),
                "arguments": .object([
                    "query": .string("gateway-port"),
                ]),
            ]),
        ]))
        let searchAllText = try #require(searchAll["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        #expect(searchAllText.contains("Importance: high"))
        #expect(searchAllText.contains("Importance: normal"))
        #expect(searchAllText.contains("Importance: low"))
        #expect(searchAllText.contains("Expires: 2026-12-29"))

        // 7. search_memories with importance filter
        let searchLow = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(7),
            "method": .string("tools/call"),
            "params": .object([
                "name": .string("search_memories"),
                "arguments": .object([
                    "query": .string("gateway-port"),
                    "importance": .string("low"),
                ]),
            ]),
        ]))
        let searchLowText = try #require(searchLow["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        #expect(searchLowText.contains("临时端口测试"))
        #expect(!searchLowText.contains("生产网关规范"))
        #expect(!searchLowText.contains("常规配置说明"))

        // 8. read_memory returns full file including frontmatter importance & expires
        let readLow = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(8),
            "method": .string("tools/call"),
            "params": .object([
                "name": .string("read_memory"),
                "arguments": .object([
                    "path": .string("研发/临时端口测试.md"),
                ]),
            ]),
        ]))
        #expect(readLow["result"]?["isError"] == nil)
        let readLowText = try #require(readLow["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        #expect(readLowText.contains("importance: low"))
        #expect(readLowText.contains("expires: 2026-12-29"))
    }

    @Test("Archive and restore move parenthesized image (1).png together with its memory")
    func archiveAndRestoreParenthesizedAttachment() throws {
        let root = try makeTempDir("knot-archive-parens")
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceDir = try makeTempDir("knot-archive-parens-src")
        defer { try? FileManager.default.removeItem(at: sourceDir) }

        let imageFile = sourceDir.appendingPathComponent("image (1).png")
        let imageData = Data([0x89, 0x50, 0x4E, 0x47, 0xAA, 0xBB])
        try imageData.write(to: imageFile)

        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let store = MemoryStore(rootDirectory: root, now: { makeDate() }, timeZone: utcPlus8, randomHex: { "e001" })
        let ref = try store.importAttachment(from: imageFile)
        #expect(ref.relativePath == "assets/2026-12/image (1).png")

        let saved = try store.saveAndRebuildIndex(
            draft: MemoryDraft(
                title: "含括号图片记录",
                category: "生活",
                body: "附带重复下载的图片。",
                rawInput: "测试",
                attachments: [ref],
                importance: .low
            ),
            taxonomy: taxonomy
        ).saved

        let archived = try store.archiveMemoriesAndRebuildIndex(
            relativePaths: [saved.relativePath],
            taxonomy: taxonomy,
            now: makeDate(year: 2027, month: 1, day: 20)
        )
        #expect(archived.failures.isEmpty)
        #expect(archived.items.count == 1)
        #expect(archived.attachments.count == 1)
        #expect(archived.attachments[0].from == "assets/2026-12/image (1).png")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(ref.relativePath).path))
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(archived.attachments[0].to).path))

        let restored = try store.restoreArchivedRun(archived, taxonomy: taxonomy)
        #expect(restored.failures.isEmpty)
        #expect(restored.items.count == 1)
        #expect(restored.attachments.count == 1)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(ref.relativePath).path))
        #expect(try Data(contentsOf: root.appendingPathComponent(ref.relativePath)) == imageData)
    }

    @Test("Archive succeeds when attachment move fails and backs up corrupt cleanup-log.json instead of overwriting")
    func archiveToleratesAttachmentFailureAndBacksUpCorruptLog() throws {
        let root = try makeTempDir("knot-archive-resilience")
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceDir = try makeTempDir("knot-archive-resilience-src")
        defer { try? FileManager.default.removeItem(at: sourceDir) }

        let imgFile = sourceDir.appendingPathComponent("pic.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: imgFile)

        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let store = MemoryStore(rootDirectory: root, now: { makeDate() }, timeZone: utcPlus8, randomHex: { "e002" })
        let ref = try store.importAttachment(from: imgFile)

        let saved = try store.saveAndRebuildIndex(
            draft: MemoryDraft(
                title: "归档韧性测试",
                category: "生活",
                body: "带附件的临时笔记",
                rawInput: "测试",
                attachments: [ref],
                importance: .low
            ),
            taxonomy: taxonomy
        ).saved

        // Block creating .knot/archive/assets/2026-12/ by placing a regular file at .knot/archive/assets
        let archiveAssetsBlocker = root.appendingPathComponent(".knot/archive/assets", isDirectory: false)
        try FileManager.default.createDirectory(
            at: archiveAssetsBlocker.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("blocker".utf8).write(to: archiveAssetsBlocker)

        // Write a corrupt cleanup-log.json to verify it is backed up rather than silently discarded
        let corruptLogContent = "{corrupt json"
        try corruptLogContent.write(to: store.cleanupLogFileURL, atomically: true, encoding: .utf8)

        let archiveTime = makeDate(year: 2027, month: 1, day: 20, hour: 12, minute: 34, second: 56)
        let result = try store.archiveMemoriesAndRebuildIndex(
            relativePaths: [saved.relativePath],
            taxonomy: taxonomy,
            now: archiveTime
        )

        #expect(result.items.count == 1)
        #expect(result.items[0].originalPath == saved.relativePath)
        #expect(result.failures.contains(where: { $0.originalPath == ref.relativePath }))
        #expect(result.logError == nil)

        // Corrupt log backed up to cleanup-log.corrupt-*.json, and new log is valid JSON
        let metaContents = try FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent(".knot", isDirectory: true),
            includingPropertiesForKeys: nil
        )
        let corruptBackups = metaContents.filter { $0.lastPathComponent.hasPrefix("cleanup-log.corrupt-") }
        #expect(corruptBackups.count == 1)
        #expect(try String(contentsOf: corruptBackups[0], encoding: .utf8) == corruptLogContent)

        let newLog = try store.loadCleanupLog()
        #expect(newLog.count == 1)
        #expect(newLog[0].items == result.items)
    }

    @Test("Cleanup plan protects transitive references, rich link formats, frontmatter refs, post-raw-record tasks, and enforces short-title boundaries")
    func cleanupPlanTransitiveRichRefsAndBoundaries() throws {
        let today = "2027-01-20"

        // 1. Open task in user-appended section after ## 原始记录 protects expired note A
        let protectedA = StoredMemoryEntry(
            relativePath: "生活/受保护A.md",
            categoryFolder: "生活",
            note: makeNote(
                title: "受保护A",
                body: """
                正文

                ## 原始记录

                > 原话

                ## 跟进

                - [ ] 待办事项
                参考 [[被链式引用B]]
                """,
                importance: .low,
                expires: "2027-01-01"
            )
        )

        // 2. Expired note B referenced only by protected A -> must ALSO be protected transitively
        let chainedB = StoredMemoryEntry(
            relativePath: "生活/被链式引用B.md",
            categoryFolder: "生活",
            note: makeNote(title: "被链式引用B", body: "无待办", importance: .low, expires: "2027-01-01")
        )

        // 3. Rich link formats & frontmatter references
        let headingRef = StoredMemoryEntry(
            relativePath: "研发/章节目标.md",
            categoryFolder: "研发",
            note: makeNote(title: "章节目标", body: "无", importance: .low, expires: "2027-01-01")
        )
        let blockRef = StoredMemoryEntry(
            relativePath: "研发/块目标.md",
            categoryFolder: "研发",
            note: makeNote(title: "块目标", body: "无", importance: .low, expires: "2027-01-01")
        )
        let folderRef = StoredMemoryEntry(
            relativePath: "研发/目录目标.md",
            categoryFolder: "研发",
            note: makeNote(title: "目录目标", body: "无", importance: .low, expires: "2027-01-01")
        )
        let aliasFolderRef = StoredMemoryEntry(
            relativePath: "研发/别名目录目标.md",
            categoryFolder: "研发",
            note: makeNote(title: "别名目录目标", body: "无", importance: .low, expires: "2027-01-01")
        )
        let mdExtRef = StoredMemoryEntry(
            relativePath: "研发/带后缀目标.md",
            categoryFolder: "研发",
            note: makeNote(title: "带后缀目标", body: "无", importance: .low, expires: "2027-01-01")
        )
        let percentRef = StoredMemoryEntry(
            relativePath: "研发/中文链接目标.md",
            categoryFolder: "研发",
            note: makeNote(title: "中文链接目标", body: "无", importance: .low, expires: "2027-01-01")
        )
        let frontMatterRef = StoredMemoryEntry(
            relativePath: "研发/文件头引用目标.md",
            categoryFolder: "研发",
            note: makeNote(title: "文件头引用目标", body: "无", importance: .low, expires: "2027-01-01")
        )

        // 4. Short title boundary: "会议" must NOT be protected by "周会议.md"
        let shortTitleNote = StoredMemoryEntry(
            relativePath: "工作/会议.md",
            categoryFolder: "工作",
            note: makeNote(title: "会议", body: "旧琐事", importance: .low, expires: "2027-01-01")
        )

        let encodedChinesePath = "研发/中文链接目标.md".addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
        let liveHub = StoredMemoryEntry(
            relativePath: "工作/总览.md",
            categoryFolder: "工作",
            note: makeNote(
                title: "总览",
                body: """
                [[章节目标#小节]]
                [[块目标^abc123]]
                [[研发/目录目标]]
                [[研发/别名目录目标|别名]]
                [[带后缀目标.md]]
                [中文](../\(encodedChinesePath))
                另见 周会议.md
                """,
                importance: .normal
            ),
            frontMatterText: """
            title: 总览
            related:
              - "[[文件头引用目标]]"
            """
        )

        let plan = TemporaryMemoryCleanup.plan(
            entries: [
                protectedA,
                chainedB,
                headingRef,
                blockRef,
                folderRef,
                aliasFolderRef,
                mdExtRef,
                percentRef,
                frontMatterRef,
                shortTitleNote,
                liveHub,
            ],
            today: today
        )

        // Only shortTitleNote ("会议.md") should be due; all others are protected
        #expect(plan.due.map(\.relativePath) == [shortTitleNote.relativePath])
        let reasons = Dictionary(uniqueKeysWithValues: plan.protected.map { ($0.entry.relativePath, $0.reason) })
        #expect(reasons[protectedA.relativePath] == .openTasks)
        #expect(reasons[chainedB.relativePath] == .referenced)
        #expect(reasons[headingRef.relativePath] == .referenced)
        #expect(reasons[blockRef.relativePath] == .referenced)
        #expect(reasons[folderRef.relativePath] == .referenced)
        #expect(reasons[aliasFolderRef.relativePath] == .referenced)
        #expect(reasons[mdExtRef.relativePath] == .referenced)
        #expect(reasons[percentRef.relativePath] == .referenced)
        #expect(reasons[frontMatterRef.relativePath] == .referenced)
    }

    @Test("Restoring an archive rewrites note links when an attachment collides and computes remaining(after:)")
    func restoreRewritesRenamedAttachmentLinksAndComputesRemaining() throws {
        let root = try makeTempDir("knot-restore-rename")
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceDir = try makeTempDir("knot-restore-rename-src")
        defer { try? FileManager.default.removeItem(at: sourceDir) }

        let shotFile = sourceDir.appendingPathComponent("截图.png")
        let originalImgData = Data([0x89, 0x50, 0x4E, 0x47, 0x11])
        try originalImgData.write(to: shotFile)

        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let store = MemoryStore(rootDirectory: root, now: { makeDate() }, timeZone: utcPlus8, randomHex: { "f001" })
        let ref = try store.importAttachment(from: shotFile)

        let saved = try store.saveAndRebuildIndex(
            draft: MemoryDraft(
                title: "截图笔记",
                category: "生活",
                body: "见下方截图。",
                rawInput: "测试",
                attachments: [ref],
                importance: .high
            ),
            taxonomy: taxonomy
        ).saved

        // Manual archive moves both note and attachment
        let archived = try store.archiveMemoriesAndRebuildIndex(
            relativePaths: [saved.relativePath],
            taxonomy: taxonomy,
            now: makeDate(year: 2027, month: 1, day: 10),
            reason: .manual
        )
        #expect(archived.items.count == 1)
        #expect(archived.attachments.count == 1)

        // Occupy original attachment path with a different file before restoring
        let occupyingData = Data([0x00, 0x01, 0x02])
        try occupyingData.write(to: root.appendingPathComponent(ref.relativePath))

        let restored = try store.restoreArchivedRun(archived, taxonomy: taxonomy)
        #expect(restored.failures.isEmpty)
        #expect(restored.attachments.count == 1)
        #expect(restored.attachments[0].to == "assets/2026-12/截图 (2).png")
        #expect(try Data(contentsOf: root.appendingPathComponent(ref.relativePath)) == occupyingData)
        #expect(try Data(contentsOf: root.appendingPathComponent("assets/2026-12/截图 (2).png")) == originalImgData)

        let restoredMarkdown = try String(contentsOf: saved.fileURL, encoding: .utf8)
        #expect(restoredMarkdown.contains("../assets/2026-12/截图%20%282%29.png"))
        #expect(!restoredMarkdown.contains("../assets/2026-12/截图.png"))

        // remaining(after:) returns nil when everything succeeded
        #expect(archived.remaining(after: restored) == nil)

        // remaining(after:) filters out restored & missing items, keeping failed-but-present items
        let run = ArchiveRunResult(
            timestamp: makeDate(),
            items: [
                ArchivedMemoryItem(originalPath: "工作/成功.md", archivedPath: ".knot/archive/工作/成功.md", title: "成功"),
                ArchivedMemoryItem(originalPath: "工作/缺失.md", archivedPath: ".knot/archive/工作/缺失.md", title: "缺失"),
                ArchivedMemoryItem(originalPath: "工作/权限失败.md", archivedPath: ".knot/archive/工作/权限失败.md", title: "权限失败"),
            ],
            attachments: [
                ArchivedAttachmentMove(from: "assets/2026-12/a.png", to: ".knot/archive/assets/2026-12/a.png"),
                ArchivedAttachmentMove(from: "assets/2026-12/b.png", to: ".knot/archive/assets/2026-12/b.png"),
            ],
            reason: .expired
        )
        let partialResult = RestoreResult(
            items: [
                RestoredMemoryItem(archivedPath: ".knot/archive/工作/成功.md", restoredPath: "工作/成功.md", title: "成功")
            ],
            attachments: [
                ArchivedAttachmentMove(from: ".knot/archive/assets/2026-12/a.png", to: "assets/2026-12/a.png")
            ],
            failures: [
                RestoreFailureItem(path: ".knot/archive/工作/缺失.md", reason: "not found", isMissing: true),
                RestoreFailureItem(path: ".knot/archive/工作/权限失败.md", reason: "permission denied", isMissing: false),
                RestoreFailureItem(path: ".knot/archive/assets/2026-12/b.png", reason: "disk error", isMissing: false),
            ]
        )
        let remaining = try #require(run.remaining(after: partialResult))
        #expect(remaining.items.map(\.archivedPath) == [".knot/archive/工作/权限失败.md"])
        #expect(remaining.attachments.map(\.to) == [".knot/archive/assets/2026-12/b.png"])
    }
}
