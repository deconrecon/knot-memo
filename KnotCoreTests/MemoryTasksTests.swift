import Foundation
import KnotCore
import Testing

@Suite("MemoryTasks & MemoryStore Update")
struct MemoryTasksTests {
    private let utcPlus8 = TimeZone(secondsFromGMT: 8 * 3600)!

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("knot-tasks-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func fixedDate(day: Int = 15, hour: Int = 10, minute: Int = 0) -> Date {
        var c = DateComponents()
        c.calendar = Calendar(identifier: .gregorian)
        c.timeZone = utcPlus8
        c.year = 2026
        c.month = 12
        c.day = day
        c.hour = hour
        c.minute = minute
        c.second = 0
        return c.date!
    }

    @Test("Parses checkboxes while skipping fenced code blocks and Chinese/English raw record sections")
    func parseSkipsCodeBlocksAndRawRecord() {
        let bodyZH = """
        项目收尾清单：

        - [ ] 提交接口变更说明 📅 2026-12-18
          * [X] 核对配置项 ✅ 2026-12-15
        + [x] 预约常规体检 📅 2026-12-20 ✅ 2026-12-16

        ```markdown
        - [ ] 代码块里的示例待办 📅 2026-12-19
        - [x] 代码块里已勾待办
        ```

        - [ ] 整理周报要点

        ## 原始记录

        > - [ ] 原话里的复选框不应被解析
        - [ ] 原始记录里的列表复选框也不应被解析
        """

        let tasks = MemoryTasks.parse(body: bodyZH)
        #expect(tasks.count == 4)

        #expect(tasks[0] == MemoryTask(
            index: 0,
            lineIndex: 2,
            text: "提交接口变更说明",
            isDone: false,
            due: "2026-12-18",
            doneDate: nil
        ))
        #expect(tasks[1] == MemoryTask(
            index: 1,
            lineIndex: 3,
            text: "核对配置项",
            isDone: true,
            due: nil,
            doneDate: "2026-12-15"
        ))
        #expect(tasks[2] == MemoryTask(
            index: 2,
            lineIndex: 4,
            text: "预约常规体检",
            isDone: true,
            due: "2026-12-20",
            doneDate: "2026-12-16"
        ))
        #expect(tasks[3] == MemoryTask(
            index: 3,
            lineIndex: 11,
            text: "整理周报要点",
            isDone: false,
            due: nil,
            doneDate: nil
        ))

        let bodyEN = """
        - [ ] Prepare release checklist 📅 2026-12-22

        ## Original Record

        - [ ] Should be ignored after English heading
        """
        let enTasks = MemoryTasks.parse(body: bodyEN)
        #expect(enTasks.count == 1)
        #expect(enTasks[0].text == "Prepare release checklist")
        #expect(enTasks[0].due == "2026-12-22")
    }

    @Test("Toggling updates checkbox and ✅ date without changing any other bytes, and rejects mismatched text")
    func togglingAndValidation() throws {
        let original = "前置说明\r\n- [ ] 联系诊所改时间 📅 2026-12-18\r\n- [x] 已完成事项 ✅ 2026-12-10\r\n\r\n## 原始记录\r\n\r\n> - [ ] 原话保留"

        // Check task 0 -> adds ✅ today and keeps CRLF + every other byte untouched
        let checked = try MemoryTasks.toggling(
            body: original,
            taskIndex: 0,
            expectedText: "联系诊所改时间",
            done: true,
            today: "2026-12-16"
        )
        #expect(checked == "前置说明\r\n- [x] 联系诊所改时间 📅 2026-12-18 ✅ 2026-12-16\r\n- [x] 已完成事项 ✅ 2026-12-10\r\n\r\n## 原始记录\r\n\r\n> - [ ] 原话保留")

        // Checking an already-dated task does not duplicate ✅
        let checkedAgain = try MemoryTasks.toggling(
            body: checked,
            taskIndex: 0,
            expectedText: "联系诊所改时间",
            done: true,
            today: "2026-12-17"
        )
        #expect(checkedAgain == checked)

        // Unchecking task 0 restores original byte-for-byte
        let unchecked = try MemoryTasks.toggling(
            body: checked,
            taskIndex: 0,
            expectedText: "联系诊所改时间",
            done: false,
            today: "2026-12-16"
        )
        #expect(unchecked == original)

        // Mismatched expectedText throws MemoryTaskError.taskChanged
        #expect(throws: MemoryTaskError.taskChanged) {
            _ = try MemoryTasks.toggling(
                body: original,
                taskIndex: 0,
                expectedText: "不同的任务描述",
                done: true,
                today: "2026-12-16"
            )
        }

        // Out-of-bounds taskIndex throws MemoryTaskError.taskChanged
        #expect(throws: MemoryTaskError.taskChanged) {
            _ = try MemoryTasks.toggling(
                body: original,
                taskIndex: 5,
                expectedText: "联系诊所改时间",
                done: true,
                today: "2026-12-16"
            )
        }
    }

    @Test("updateMemoryAndRebuildIndex updates title, body, updated, and INDEX.md while preserving id, created, and filename")
    func updateMemoryPreservesMetadataAndRebuildsIndex() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let createdTime = fixedDate(day: 15, hour: 9, minute: 0)
        let updatedTime = fixedDate(day: 16, hour: 11, minute: 30)

        let creatorStore = MemoryStore(
            rootDirectory: root,
            now: { createdTime },
            timeZone: utcPlus8,
            randomHex: { "ab12" }
        )
        let saved = try creatorStore.saveAndRebuildIndex(
            draft: MemoryDraft(
                title: "旧标题示例",
                category: "工作",
                tags: ["排期"],
                summary: "原始摘要",
                body: "- [ ] 完成方案初稿 📅 2026-12-18",
                rawInput: "周四前完成方案初稿"
            ),
            taxonomy: taxonomy,
            language: .zhHans
        ).saved

        let loadedBefore = try #require(try creatorStore.loadAllMemories().first)

        let editorStore = MemoryStore(
            rootDirectory: root,
            now: { updatedTime },
            timeZone: utcPlus8,
            randomHex: { "cd34" }
        )
        let newBody = "- [ ] 完成方案初稿并同步评审 📅 2026-12-19\n\n## 原始记录\n\n> 周四前完成方案初稿"
        let updated = try editorStore.updateMemoryAndRebuildIndex(
            relativePath: saved.relativePath,
            expectedBody: loadedBefore.note.body,
            newTitle: "新标题示例",
            newBody: newBody,
            taxonomy: taxonomy,
            language: .zhHans
        )

        #expect(updated.didRebuildIndex)
        #expect(updated.relativePath == saved.relativePath)
        #expect(updated.fileURL == saved.fileURL)
        #expect(updated.note.id == saved.note.id)
        #expect(Int(updated.note.created.timeIntervalSince1970) == Int(createdTime.timeIntervalSince1970))
        #expect(Int(updated.note.updated.timeIntervalSince1970) == Int(updatedTime.timeIntervalSince1970))
        #expect(updated.note.title == "新标题示例")
        #expect(updated.note.body == newBody)

        // Blank newTitle preserves the existing title
        let loadedAfterFirst = try #require(try editorStore.loadAllMemories().first)
        let keptTitle = try editorStore.updateMemoryAndRebuildIndex(
            relativePath: saved.relativePath,
            expectedBody: loadedAfterFirst.note.body,
            newTitle: "   ",
            newBody: loadedAfterFirst.note.body,
            taxonomy: taxonomy,
            language: .zhHans
        )
        #expect(keptTitle.note.title == "新标题示例")

        // INDEX.md reflects the updated title
        let indexContent = try String(
            contentsOf: root.appendingPathComponent("INDEX.md", isDirectory: false),
            encoding: .utf8
        )
        #expect(indexContent.contains("新标题示例"))
        #expect(!indexContent.contains("[旧标题示例]")) // the link path keeps the old filename by design
    }

    @Test("updateMemoryAndRebuildIndex throws changedOnDisk when disk body differs from expectedBody")
    func updateMemoryThrowsChangedOnDisk() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let store = MemoryStore(
            rootDirectory: root,
            now: { fixedDate(day: 15, hour: 9) },
            timeZone: utcPlus8,
            randomHex: { "ee01" }
        )

        let saved = try store.saveAndRebuildIndex(
            draft: MemoryDraft(
                title: "并发测试笔记",
                category: "研发",
                body: "第一版正文",
                rawInput: "第一版正文",
                status: .raw
            ),
            taxonomy: taxonomy,
            language: .zhHans
        ).saved

        let snapshotEntry = try #require(try store.loadAllMemories().first)

        // Simulate an external edit on disk
        let externalContent = try String(contentsOf: saved.fileURL, encoding: .utf8)
            .replacingOccurrences(of: "第一版正文", with: "外部工具修改后的正文")
        try externalContent.write(to: saved.fileURL, atomically: true, encoding: .utf8)

        #expect(throws: MemoryUpdateError.changedOnDisk) {
            _ = try store.updateMemoryAndRebuildIndex(
                relativePath: saved.relativePath,
                expectedBody: snapshotEntry.note.body,
                newTitle: "并发测试笔记",
                newBody: "本地编辑正文",
                taxonomy: taxonomy,
                language: .zhHans
            )
        }
    }

    @Test("toggleTaskAndRebuildIndex toggles task using store time zone and rebuilds INDEX.md")
    func toggleTaskThroughStore() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let store = MemoryStore(
            rootDirectory: root,
            now: { fixedDate(day: 16, hour: 8, minute: 30) },
            timeZone: utcPlus8,
            randomHex: { "ff02" }
        )

        let saved = try store.saveAndRebuildIndex(
            draft: MemoryDraft(
                title: "日常待办示例",
                category: "生活",
                body: "- [ ] 更换净水器滤芯 📅 2026-12-16",
                rawInput: "今天换滤芯",
                status: .raw
            ),
            taxonomy: taxonomy,
            language: .zhHans
        ).saved

        let checkedResult = try store.toggleTaskAndRebuildIndex(
            relativePath: saved.relativePath,
            taskIndex: 0,
            expectedText: "更换净水器滤芯",
            done: true,
            taxonomy: taxonomy,
            language: .zhHans
        )
        #expect(checkedResult.didRebuildIndex)
        #expect(checkedResult.note.body.contains("- [x] 更换净水器滤芯 📅 2026-12-16 ✅ 2026-12-16"))

        let uncheckedResult = try store.toggleTaskAndRebuildIndex(
            relativePath: saved.relativePath,
            taskIndex: 0,
            expectedText: "更换净水器滤芯",
            done: false,
            taxonomy: taxonomy,
            language: .zhHans
        )
        #expect(uncheckedResult.didRebuildIndex)
        #expect(uncheckedResult.note.body.contains("- [ ] 更换净水器滤芯 📅 2026-12-16"))
        #expect(!uncheckedResult.note.body.contains("✅"))
    }

    @Test("PromptBuilder system prompt includes task checkbox and due date rules")
    func promptBuilderIncludesTaskRules() {
        let context = PromptContext(
            rawInput: "下周三下午去诊所洗牙",
            taxonomy: Taxonomy.defaultTaxonomy(for: .zhHans),
            currentDate: fixedDate(day: 16, hour: 9),
            timeZone: utcPlus8
        )
        let systemPrompt = PromptBuilder.buildSystemPrompt(context: context)
        #expect(systemPrompt.contains("- [ ]"))
        #expect(systemPrompt.contains("📅"))
    }

    @Test("MarkdownFenceTracker handles tildes, 4-backtick outer fences, inline backticks, and indentation")
    func markdownFenceTrackerRules() {
        var tracker = MarkdownFenceTracker()

        // Inline ```json``` on one line must NOT open a fence
        #expect(tracker.consume("```json```") == .text)
        #expect(tracker.consume("普通文本") == .text)

        // Tilde fence ~~~ ignores backticks inside and closes on ~~~
        #expect(tracker.consume("~~~swift") == .fenceDelimiter)
        #expect(tracker.consume("```") == .code)
        #expect(tracker.consume("let x = 1") == .code)
        #expect(tracker.consume("~~~  ") == .fenceDelimiter)
        #expect(tracker.consume("回到正文") == .text)

        // 4 backticks wrapping 3 backticks
        #expect(tracker.consume("  ````markdown") == .fenceDelimiter)
        #expect(tracker.consume("  ```swift") == .code)
        #expect(tracker.consume("  - [ ] 围栏内不算待办") == .code)
        #expect(tracker.consume("  ```") == .code)
        #expect(tracker.consume("  ````") == .fenceDelimiter)
        #expect(tracker.consume("围栏外文本") == .text)
    }

    @Test("MemoryTasks parses and toggles tasks in user sections appended after ## 原始记录")
    func tasksAfterRawRecordSectionAreParsedAndToggled() throws {
        let body = """
        - [ ] 原始正文待办

        ## 原始记录

        > - [ ] 原话里的待办不解析
        ### 子标题仍属原始记录
        - [ ] 子标题里的待办也不解析

        ## 后续跟进

        - [ ] 跟进待办事项 📅 2026-12-20
        """

        let tasks = MemoryTasks.parse(body: body)
        #expect(tasks.count == 2)
        #expect(tasks[0].index == 0)
        #expect(tasks[0].lineIndex == 0)
        #expect(tasks[0].text == "原始正文待办")
        #expect(tasks[1].index == 1)
        #expect(tasks[1].lineIndex == 10)
        #expect(tasks[1].text == "跟进待办事项")
        #expect(tasks[1].due == "2026-12-20")

        let toggled = try MemoryTasks.toggling(
            body: body,
            taskIndex: 1,
            expectedText: "跟进待办事项",
            done: true,
            today: "2026-12-16"
        )
        #expect(toggled.contains("- [x] 跟进待办事项 📅 2026-12-20 ✅ 2026-12-16"))
        #expect(toggled.contains("> - [ ] 原话里的待办不解析"))
    }
}
