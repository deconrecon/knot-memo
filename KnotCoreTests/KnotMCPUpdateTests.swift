import Foundation
import KnotCore
import KnotMCPCore
import Testing

@Suite("KnotMCP update_memory")
struct KnotMCPUpdateTests {
    private let zone = TimeZone(secondsFromGMT: 8 * 3600)!
    private let path = "工作/示例.md"

    /// A hand-written style note with an original record at the end.
    private let note = """
    ---
    id: knot-test-0001
    title: 示例
    category: 工作
    tags: [a]
    summary: 摘要
    created: 2026-12-01T10:00:00+08:00
    updated: 2026-12-01T10:00:00+08:00
    status: organized
    source: knot
    ---

    第一行
    重复 重复
    - [ ] 待办事项
    ![图](../assets/2026-12/a.png)

    ## 原始记录

    > 原话内容

    """

    private func makeVault() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("knot-mcp-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func write(_ text: String, to relativePath: String, in root: URL) throws {
        let url = root.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func read(_ relativePath: String, in root: URL) throws -> String {
        try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
    }

    private func makeServer(_ root: URL) -> KnotMCPServer {
        let environment = KnotMCPEnvironment(
            cliRootPath: root.path,
            environmentRootPath: nil,
            appConfigLoader: { KnotConfig(interfaceLanguage: .zhHans) }
        )
        return KnotMCPServer(toolExecutor: KnotMCPToolExecutor(environment: environment, timeZone: zone))
    }

    private func send(_ server: KnotMCPServer, _ method: String, _ params: JSONValue) async throws -> JSONValue {
        let request = JSONValue.object([
            "jsonrpc": .string("2.0"), "id": .int(1), "method": .string(method), "params": params,
        ])
        let raw = try #require(await server.handleRequestString(try request.encodeCompactString()))
        return try #require(try JSONValue.decode(from: raw)["result"])
    }

    private func call(
        _ server: KnotMCPServer,
        _ name: String,
        _ arguments: [String: JSONValue]
    ) async throws -> (texts: [String], isError: Bool) {
        let result = try await send(server, "tools/call", .object([
            "name": .string(name), "arguments": .object(arguments),
        ]))
        let texts = (result["content"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }
        return (texts, result["isError"]?.boolValue == true)
    }

    private func edit(_ old: String, _ new: String) -> JSONValue {
        .array([.object(["old_text": .string(old), "new_text": .string(new)])])
    }

    private func revision(in text: String) throws -> String {
        let line = try #require(text.components(separatedBy: "\n").first { $0.hasPrefix("Revision: ") })
        return String(line.dropFirst("Revision: ".count).prefix(12))
    }

    private func versions(_ root: URL, id: String = "knot-test-0001", path: String? = nil) -> [MemoryHistoryVersion] {
        MemoryStore(rootDirectory: root).historyVersions(noteID: id, relativePath: path ?? self.path)
    }

    private func hasHistory(_ root: URL) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(".knot/history").path)
    }

    @Test("tools/list exposes update_memory with all parameters and only path required")
    func schema() async throws {
        let root = try makeVault()
        defer { try? FileManager.default.removeItem(at: root) }
        let result = try await send(makeServer(root), "tools/list", .object([:]))
        let tools = try #require(result["tools"]?.arrayValue)
        #expect(tools.count == 5)
        let tool = try #require(tools.first { $0["name"]?.stringValue == "update_memory" })
        let properties = try #require(tool["inputSchema"]?["properties"]?.objectValue)
        #expect(Set(properties.keys) == [
            "path", "edits", "append", "content", "title", "tags", "summary", "importance", "revision",
        ])
        #expect(tool["inputSchema"]?["required"]?.arrayValue == [.string("path")])
        #expect(properties["edits"]?["items"]?["required"]?.arrayValue == [.string("old_text"), .string("new_text")])
    }

    @Test("The client name from initialize labels remember and kept versions", arguments: [
        (nil, "agent"),
        ("", "agent"),
        ("claude-code", "claude-code"),
        ("My Client/v 2", "my-client-v-2"),
    ] as [(String?, String)])
    func clientName(name: String?, expected: String) async throws {
        let root = try makeVault()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(note, to: path, in: root)
        let server = makeServer(root)
        if let name {
            _ = try await send(server, "initialize", .object(["clientInfo": .object(["name": .string(name)])]))
        }

        _ = try await call(server, "remember", [
            "title": .string("新记忆"), "category": .string("工作"), "content": .string("正文"),
        ])
        let saved = try MemoryStore(rootDirectory: root).loadMemory(relativePath: "工作/新记忆.md").note
        #expect(saved.source == expected)

        let updated = try await call(server, "update_memory", ["path": .string(path), "append": .string("新增")])
        #expect(!updated.isError)
        #expect(versions(root).map(\.actor) == [expected])
    }

    @Test("read_memory adds a revision for memories only")
    func readRevision() async throws {
        let root = try makeVault()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(note, to: path, in: root)
        try write("index", to: "INDEX.md", in: root)
        let server = makeServer(root)

        let memory = try await call(server, "read_memory", ["path": .string(path)])
        let expected = MemoryStore.revision(of: Data(note.utf8))
        #expect(memory.texts == [
            note, "Revision: \(expected) (not part of the file; pass it to update_memory as 'revision')",
        ])
        let index = try await call(server, "read_memory", ["path": .string("INDEX.md")])
        #expect(index.texts == ["index"])
    }

    @Test("edits, append and content return the revision that the next read reports")
    func updateRoundTrip() async throws {
        let root = try makeVault()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(note, to: path, in: root)
        let server = makeServer(root)

        var current = try revision(in: try await call(server, "read_memory", ["path": .string(path)]).texts[1])
        let changes: [[String: JSONValue]] = [
            ["edits": edit("第一行", "改过的第一行"), "summary": .string("新摘要")],
            ["append": .string("追加的一行")],
            ["content": .string("整篇新正文\n![图](../assets/2026-12/a.png)")],
        ]
        for (index, change) in changes.enumerated() {
            var arguments = change
            arguments["path"] = .string(path)
            arguments["revision"] = .string(current)
            let result = try await call(server, "update_memory", arguments)
            #expect(!result.isError, "\(result.texts)")
            #expect(result.texts[0].hasPrefix(
                "Updated memory.\nPath: \(path)\nChanged: \(index == 0 ? "body, summary" : "body")\nPrevious version kept"
            ))
            current = try revision(in: result.texts[0])
            let reread = try await call(server, "read_memory", ["path": .string(path)])
            #expect(try revision(in: reread.texts[1]) == current)
        }
        let final = try read(path, in: root)
        #expect(final.contains("整篇新正文"))
        #expect(final.contains("## 原始记录\n\n> 原话内容"))
        #expect(versions(root).count == 3)

        let same = try await call(server, "update_memory", ["path": .string(path), "summary": .string("新摘要")])
        #expect(!same.isError)
        #expect(same.texts == ["No changes: the memory already has this content.\nPath: \(path)\nRevision: \(current)"])

        let level = try await call(server, "update_memory", ["path": .string(path), "importance": .string("high")])
        #expect(level.texts[0].contains("Changed: importance\nRevision: "))
        #expect(versions(root).count == 3)
    }

    @Test("Refused updates say why and leave the file and history untouched")
    func refusals() async throws {
        let root = try makeVault()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(note, to: path, in: root)
        try write(note + "\n## 后记\n\n内容\n", to: "工作/后记.md", in: root)
        try write("---\nstatus: raw\n---\n\n原话\n", to: "工作/原话.md", in: root)
        let server = makeServer(root)
        let stale = MemoryStore.revision(of: Data("old".utf8))
        let fresh = MemoryStore.revision(of: Data(note.utf8))

        // (arguments besides the default path, expected fragment of the reason)
        let cases: [([String: JSONValue], String)] = [
            ([:], "Nothing to change"),
            (["edits": .array([])], "Nothing to change"),
            (["title": .null], "Nothing to change"),
            (["path": .null, "append": .string("x")], "Missing required"),
            (["path": .int(1)], "'path' must be a string"),
            (["append": .int(1)], "'append' must be a string"),
            (["content": .bool(true)], "'content' must be a string"),
            (["title": .int(1)], "'title' must be a string"),
            (["summary": .int(1)], "'summary' must be a string"),
            (["revision": .int(1)], "'revision' must be a string"),
            (["edits": .string("x")], "'edits' must be an array"),
            (["edits": .array([.object(["old_text": .string("第一行"), "new_text": .string("a")]), .string("x")])], "edits[2]"),
            (["edits": .array([.object(["old_text": .string("第一行")])])], "edits[1]"),
            (["append": .string("  \n")], "'append' is blank"),
            (["content": .string(" ")], "'content' is blank"),
            (["tags": .string("a")], "'tags' must be an array"),
            (["tags": .array([.int(1)])], "'tags' must be an array"),
            (["importance": .string("urgent")], "Invalid parameter 'importance'"),
            (["importance": .int(1)], "'importance' must be a string"),
            (["category": .string("生活")], "cannot change the category"),
            (["body": .string("x")], "Unknown parameter(s): body"),
            (["content": .string("x"), "append": .string("y"), "revision": .string(fresh)], "cannot be combined"),
            (["content": .string("x"), "edits": edit("第一行", "a"), "revision": .string(fresh)], "cannot be combined"),
            (["content": .string("x")], "needs the revision"),
            (["append": .string("x"), "revision": .string(stale)], "changed since it was read"),
            (["edits": edit("", "a")], "old_text is empty"),
            (["edits": edit("没有这句", "a")], "was not found"),
            (["edits": edit("重复", "a")], "appears 2 times"),
            (["edits": edit("原话内容", "a")], "only appears in the original record"),
            (["edits": .array([
                .object(["old_text": .string("第一行"), "new_text": .string("a")]),
                .object(["old_text": .string("一行"), "new_text": .string("b")]),
            ])], "touch the same text"),
            (["append": .string("## Original Record\n\nx")], "alter the original record"),
            (["content": .string("---\ntitle: x\n---\n正文"), "revision": .string(fresh)], "starts with front matter"),
            (["content": .string("## 原始记录\n\nx"), "revision": .string(fresh)], "contains an original record"),
            (["content": .string("没有图"), "revision": .string(fresh)], "drops these attachment links"),
            (["title": .string("  ")], "title cannot be empty"),
            (["path": .string("工作/没有.md"), "append": .string("x")], "Use search_memories"),
            (["path": .string("工作/原话.md"), "append": .string("```")], "unclosed code block"),
            (["path": .string("工作/原话.md"), "edits": edit("原话", "")], "would be empty"),
            (
                [
                    "path": .string("工作/后记.md"), "content": .string("x"),
                    "revision": .string(MemoryStore.revision(of: Data((note + "\n## 后记\n\n内容\n").utf8))),
                ],
                "other sections after the original record"
            ),
        ]
        let files = [path, "工作/后记.md", "工作/原话.md"]
        let before = try files.map { try read($0, in: root) }
        for (extra, reason) in cases {
            let arguments = ["path": .string(path)].merging(extra) { _, new in new }
            let result = try await call(server, "update_memory", arguments)
            #expect(result.isError, "\(reason)")
            #expect(result.texts[0].contains(reason), "\(result.texts)")
            #expect(result.texts[0].hasSuffix("Nothing was changed."), "\(result.texts)")
        }
        #expect(try files.map { try read($0, in: root) } == before)
        #expect(!hasHistory(root))

        // The previous version cannot be kept when something else occupies its folder.
        try write("x", to: ".knot/history", in: root)
        let blocked = try await call(server, "update_memory", ["path": .string(path), "append": .string("x")])
        #expect(blocked.isError)
        #expect(blocked.texts[0].contains("could not be kept"))
        #expect(blocked.texts[0].hasSuffix("Nothing was changed."))
        #expect(try read(path, in: root) == note)
    }

    @Test("Paths that are not a memory file inside the root are refused")
    func forbiddenPaths() async throws {
        let root = try makeVault()
        let outside = try makeVault()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        let files = [path, "INDEX.md", "AGENTS.md", ".knot/history/x/old.md", "assets/note.md"]
        for file in files {
            try write(note, to: file, in: root)
        }
        try write(note, to: "secret.md", in: outside)
        for (link, destination) in [("工作/外链.md", outside.appendingPathComponent("secret.md")),
                                    ("工作/内链.md", root.appendingPathComponent(path))] {
            try FileManager.default.createSymbolicLink(
                at: root.appendingPathComponent(link), withDestinationURL: destination
            )
        }
        let server = makeServer(root)

        for bad in [
            "../secret.md", "工作/../../secret.md", outside.appendingPathComponent("secret.md").path, "~/secret.md",
            "INDEX.md", "AGENTS.md", ".knot/history/x/old.md", "assets/note.md", "工作/外链.md", "工作/内链.md",
        ] {
            let result = try await call(server, "update_memory", ["path": .string(bad), "append": .string("x")])
            #expect(result.isError, "\(bad)")
            #expect(result.texts[0].hasSuffix("Nothing was changed."), "\(result.texts)")
        }
        let linked = try await call(server, "update_memory", ["path": .string("工作/内链.md"), "append": .string("x")])
        #expect(linked.texts[0].contains("the real file, '\(path)'"), "\(linked.texts)")
        for file in files {
            #expect(try read(file, in: root) == note, "\(file)")
        }
        #expect(try read("secret.md", in: outside) == note)
        #expect(versions(root).isEmpty)
    }

    @Test("remember refuses a title already used in the same category when the caller gives the title")
    func rememberDuplicateTitle() async throws {
        let root = try makeVault()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(note, to: path, in: root)
        let server = makeServer(root)
        func count() throws -> Int { try MemoryStore(rootDirectory: root).loadAllMemories().count }

        let refused = try await call(server, "remember", [
            "title": .string("示例"), "category": .string("工作"), "content": .string("另一段"),
        ])
        #expect(refused.isError)
        #expect(refused.texts[0].hasPrefix(
            "Nothing was saved: '示例' already exists in this category.\nPath: \(path)\n"
        ))
        #expect(try count() == 1)

        let elsewhere = try await call(server, "remember", [
            "title": .string("示例"), "category": .string("生活"), "content": .string("另一段"),
        ])
        #expect(!elsewhere.isError)
        #expect(try count() == 2)

        // Without a title Knot names the note itself and still adds a suffix.
        for _ in 0..<2 {
            let saved = try await call(server, "remember", ["content": .string("同一句话")])
            #expect(!saved.isError)
        }
        #expect(try count() == 4)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("收件箱/同一句话 (2).md").path))
    }

    @Test("Ten concurrent updates of one memory are all kept")
    func concurrentUpdates() async throws {
        let root = try makeVault()
        defer { try? FileManager.default.removeItem(at: root) }
        let body = (0..<10).map { "- 项目\($0) 旧" }.joined(separator: "\n")
        try write("---\nid: knot-test-0001\ntitle: 示例\n---\n\n\(body)\n", to: path, in: root)
        let server = makeServer(root)

        try await withThrowingTaskGroup(of: Bool.self) { group in
            for index in 0..<10 {
                group.addTask {
                    try await call(server, "update_memory", [
                        "path": .string(path), "edits": edit("项目\(index) 旧", "项目\(index) 新"),
                    ]).isError
                }
            }
            for try await isError in group {
                #expect(!isError)
            }
        }
        let text = try read(path, in: root)
        for index in 0..<10 {
            #expect(text.contains("项目\(index) 新"))
        }
    }

    @Test("Ticking a to-do through edits marks it done with its date")
    func tickTask() async throws {
        let root = try makeVault()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(note, to: path, in: root)
        let result = try await call(makeServer(root), "update_memory", [
            "path": .string(path), "edits": edit("- [ ] 待办事项", "- [x] 待办事项 ✅ 2026-12-22"),
        ])
        #expect(!result.isError)
        let saved = try MemoryStore(rootDirectory: root).loadMemory(relativePath: path).note
        let task = try #require(MemoryTasks.parse(body: saved.body).first)
        #expect(task.isDone)
        #expect(task.doneDate == "2026-12-22")
    }

    @Test("AGENTS.md and the setup prompt mention update_memory")
    func documentation() {
        let builder = IndexBuilder(rootDirectory: FileManager.default.temporaryDirectory)
        let agents = builder.renderAgentsManagedBlock(taxonomy: Taxonomy(categories: []))
        #expect(agents.contains("`update_memory`"))
        #expect(agents.contains("`.knot/history/`"))
        for language in [ResolvedLanguage.zhHans, .en] {
            let prompt = MCPSetupPrompt.text(commandPath: "/usr/local/bin/knot-mcp", language: language)
            for tool in KnotMCPToolExecutor.knownToolNames {
                #expect(prompt.contains(tool))
            }
        }
    }
}
