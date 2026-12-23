import Foundation
import KnotCore
import KnotMCPCore
import Testing

private final class MCPMockLLMTransport: LLMTransport, @unchecked Sendable {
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

@Suite("KnotMCP")
struct KnotMCPTests {
    private let utcPlus8 = TimeZone(secondsFromGMT: 8 * 3600)!

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("knot-mcp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func fixedDate() -> Date {
        var c = DateComponents()
        c.calendar = Calendar(identifier: .gregorian)
        c.timeZone = utcPlus8
        c.year = 2026
        c.month = 12
        c.day = 15
        c.hour = 15
        c.minute = 0
        c.second = 0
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

    private func makeServer(
        rootURL: URL?,
        appConfig: KnotConfig? = nil,
        transport: any LLMTransport = MCPMockLLMTransport(results: [])
    ) -> KnotMCPServer {
        let env = KnotMCPEnvironment(
            cliRootPath: rootURL?.path,
            environmentRootPath: nil,
            appConfigLoader: { appConfig }
        )
        let executor = KnotMCPToolExecutor(
            environment: env,
            llmClient: OpenAICompatibleClient(transport: transport),
            now: { fixedDate() },
            timeZone: utcPlus8,
            randomHex: { "1234" }
        )
        return KnotMCPServer(toolExecutor: executor)
    }

    private func sendJSON(_ server: KnotMCPServer, _ payload: JSONValue) async throws -> JSONValue {
        let raw = try payload.encodeCompactString()
        let responseText = try #require(await server.handleRequestString(raw))
        #expect(!responseText.contains("\n"))
        return try JSONValue.decode(from: responseText)
    }

    // MARK: - Protocol Layer

    @Test("Negotiates initialize protocolVersion, capabilities, serverInfo, ping, and notifications")
    func initializeVersionNegotiationAndCoreMethods() async throws {
        let server = makeServer(rootURL: nil)

        // 1. Supported version returned verbatim
        for version in ["2025-11-25", "2025-06-18", "2025-03-26"] {
            let resp = try await sendJSON(server, .object([
                "jsonrpc": .string("2.0"),
                "id": .int(1),
                "method": .string("initialize"),
                "params": .object(["protocolVersion": .string(version)]),
            ]))
            #expect(resp["result"]?["protocolVersion"]?.stringValue == version)
            #expect(resp["result"]?["capabilities"]?["tools"] == .object([:]))
            #expect(resp["result"]?["serverInfo"]?["name"]?.stringValue == "knot")
            #expect(resp["result"]?["serverInfo"]?["version"]?.stringValue == KnotMCPServer.serverVersion)
        }

        // 2. Unsupported version falls back to latest supported ("2025-11-25")
        let fallbackResp = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .string("init-old"),
            "method": .string("initialize"),
            "params": .object(["protocolVersion": .string("2024-11-05")]),
        ]))
        #expect(fallbackResp["id"]?.stringValue == "init-old")
        #expect(fallbackResp["result"]?["protocolVersion"]?.stringValue == "2025-11-25")

        // 3. notifications/initialized produces no response
        let notifRaw = try JSONValue.object([
            "jsonrpc": .string("2.0"),
            "method": .string("notifications/initialized"),
        ]).encodeCompactString()
        let notifResp = await server.handleRequestString(notifRaw)
        #expect(notifResp == nil)

        // 4. ping returns empty object
        let pingResp = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(2),
            "method": .string("ping"),
        ]))
        #expect(pingResp["result"] == .object([:]))
    }

    @Test("Returns -32601 for unknown method, -32602 for invalid params, and -32700 for invalid JSON")
    func protocolErrors() async throws {
        let server = makeServer(rootURL: nil)

        let unknownResp = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(99),
            "method": .string("resources/list"),
        ]))
        #expect(unknownResp["error"]?["code"]?.intValue == -32601)

        let badParamsResp = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(100),
            "method": .string("tools/call"),
            "params": .object(["arguments": .string("not-an-object")]),
        ]))
        #expect(badParamsResp["error"]?["code"]?.intValue == -32602)

        let parseErrRaw = try #require(await server.handleRequestString("{not valid json"))
        let parseErr = try JSONValue.decode(from: parseErrRaw)
        #expect(parseErr["error"]?["code"]?.intValue == -32700)
    }

    @Test("tools/list exposes all five tools with parameter schemas")
    func toolsListDefinitions() async throws {
        let server = makeServer(rootURL: nil)

        let resp = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(3),
            "method": .string("tools/list"),
        ]))

        let tools = try #require(resp["result"]?["tools"]?.arrayValue)
        let names = tools.compactMap { $0["name"]?.stringValue }
        #expect(names == ["remember", "update_memory", "search_memories", "read_memory", "list_categories"])

        let rememberTool = try #require(tools.first { $0["name"]?.stringValue == "remember" })
        let rememberProps = try #require(rememberTool["inputSchema"]?["properties"]?.objectValue)
        for key in ["content", "title", "category", "tags", "summary", "source", "qa", "force_draft"] {
            #expect(rememberProps[key] != nil)
        }
        #expect(rememberTool["inputSchema"]?["required"]?.arrayValue == [.string("content")])

        let searchTool = try #require(tools.first { $0["name"]?.stringValue == "search_memories" })
        let searchProps = try #require(searchTool["inputSchema"]?["properties"]?.objectValue)
        for key in ["query", "limit", "category"] {
            #expect(searchProps[key] != nil)
        }

        let readTool = try #require(tools.first { $0["name"]?.stringValue == "read_memory" })
        #expect(readTool["inputSchema"]?["properties"]?["path"] != nil)
    }

    // MARK: - Environment Resolution

    @Test("Resolves root directory in priority order: CLI --root > KNOT_ROOT > App config")
    func rootResolutionPriority() {
        let cliParsed = KnotMCPCLIArguments.parse(["knot-mcp", "--root", "/tmp/cli-vault"])
        #expect(cliParsed.rootPath == "/tmp/cli-vault")

        let cliEquals = KnotMCPCLIArguments.parse(["knot-mcp", "--root=/tmp/cli-eq"])
        #expect(cliEquals.rootPath == "/tmp/cli-eq")

        let appCfg = KnotConfig(rootDirectoryPath: "/tmp/app-vault")

        let envCLI = KnotMCPEnvironment(
            cliRootPath: "/tmp/cli-vault",
            environmentRootPath: "/tmp/env-vault",
            appConfigLoader: { appCfg }
        )
        #expect(envCLI.resolveRootDirectoryURL()?.path == "/tmp/cli-vault")

        let envVar = KnotMCPEnvironment(
            cliRootPath: nil,
            environmentRootPath: "/tmp/env-vault",
            appConfigLoader: { appCfg }
        )
        #expect(envVar.resolveRootDirectoryURL()?.path == "/tmp/env-vault")

        let envApp = KnotMCPEnvironment(
            cliRootPath: nil,
            environmentRootPath: "",
            appConfigLoader: { appCfg }
        )
        #expect(envApp.resolveRootDirectoryURL()?.path == "/tmp/app-vault")

        let envNone = KnotMCPEnvironment(
            cliRootPath: nil,
            environmentRootPath: nil,
            appConfigLoader: { nil }
        )
        #expect(envNone.resolveRootDirectoryURL() == nil)
    }

    @Test("Returns isError when memory root directory is not configured")
    func missingRootDirectoryReturnsToolError() async throws {
        let server = makeServer(rootURL: nil)

        let resp = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(10),
            "method": .string("tools/call"),
            "params": .object([
                "name": .string("list_categories"),
                "arguments": .object([:]),
            ]),
        ]))

        #expect(resp["error"] == nil)
        #expect(resp["result"]?["isError"]?.boolValue == true)
        let text = try #require(resp["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        #expect(text.contains("Knot Settings"))
    }

    // MARK: - remember Tool

    @Test("remember with title saves directly to matching category and falls back unknown category to Inbox")
    func rememberWithTitleAndCategoryFallback() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let server = makeServer(
            rootURL: root,
            appConfig: KnotConfig(interfaceLanguage: .zhHans)
        )

        // 1. Known category
        let resp1 = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(11),
            "method": .string("tools/call"),
            "params": .object([
                "name": .string("remember"),
                "arguments": .object([
                    "title": .string("本地服务端口约定"),
                    "category": .string("研发"),
                    "tags": .array([.string("端口"), .string("架构")]),
                    "summary": .string("记录默认监听端口约定"),
                    "content": .string("健康检查和主服务分别使用独立端口。"),
                    "source": .string("sample-code-agent"),
                ]),
            ]),
        ]))

        #expect(resp1["result"]?["isError"] == nil)
        let text1 = try #require(resp1["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        #expect(text1.contains("研发/本地服务端口约定.md"))
        #expect(text1.contains("Category: 研发"))

        let savedFile1 = root.appendingPathComponent("研发/本地服务端口约定.md")
        let markdown1 = try String(contentsOf: savedFile1, encoding: .utf8)
        #expect(markdown1.contains("status: organized"))
        #expect(markdown1.contains("source: sample-code-agent"))
        #expect(markdown1.contains("model: sample-code-agent"))
        #expect(markdown1.contains("健康检查和主服务分别使用独立端口。"))
        #expect(!markdown1.contains("## 原始记录"))

        // INDEX.md rebuilt automatically
        let indexText = try String(contentsOf: root.appendingPathComponent("INDEX.md"), encoding: .utf8)
        #expect(indexText.contains("本地服务端口约定"))

        // 2. Unknown category falls back to Inbox and reports it
        let resp2 = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(12),
            "method": .string("tools/call"),
            "params": .object([
                "name": .string("remember"),
                "arguments": .object([
                    "title": .string("未登记类目笔记"),
                    "category": .string("不存在类目"),
                    "content": .string("应落入收件箱。"),
                ]),
            ]),
        ]))

        #expect(resp2["result"]?["isError"] == nil)
        let text2 = try #require(resp2["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        #expect(text2.contains("收件箱/未登记类目笔记.md"))
        #expect(text2.contains("Inbox") || text2.contains("收件箱"))

        let savedFile2 = root.appendingPathComponent("收件箱/未登记类目笔记.md")
        let markdown2 = try String(contentsOf: savedFile2, encoding: .utf8)
        #expect(markdown2.contains("source: agent"))
        #expect(markdown2.contains("model: agent"))
    }

    @Test("remember with content-only handles LLM ask, QA follow-up draft, and HTTP 401 raw fallback")
    func rememberContentOnlyWithMockTransport() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let askBody = try makeChatCompletionData(
            content: #"{"action":"ask","questions":["预约的具体时间是几点？","哪家诊所？"]}"#
        )
        let draftBody = try makeChatCompletionData(
            content: #"{"action":"draft","title":"下周三洗牙预约","category":"生活","suggested_new_category":null,"tags":["洗牙","日程"],"summary":"下周三下午三点市中心诊所洗牙","body":"2026-12-23 下午三点在市中心诊所洗牙。"}"#
        )

        let transport = MCPMockLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 200, body: askBody)),
            .success(LLMHTTPResponse(statusCode: 200, body: draftBody)),
            .success(LLMHTTPResponse(statusCode: 401, body: Data("Unauthorized".utf8))),
        ])

        let appConfig = KnotConfig(
            baseURL: "http://127.0.0.1:8080/v1",
            modelName: "example-local-model",
            interfaceLanguage: .zhHans
        )
        let server = makeServer(rootURL: root, appConfig: appConfig, transport: transport)

        // 1. Model asks follow-up questions -> does NOT save yet
        let askResp = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(20),
            "method": .string("tools/call"),
            "params": .object([
                "name": .string("remember"),
                "arguments": .object([
                    "content": .string("下周三去洗牙"),
                    "source": .string("sample-client"),
                ]),
            ]),
        ]))
        #expect(askResp["result"]?["isError"] == nil)
        let askText = try #require(askResp["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        #expect(askText.contains("预约的具体时间是几点？"))
        #expect(askText.contains("qa"))
        #expect(try MemoryStore(rootDirectory: root).loadAllMemories().isEmpty)
        #expect(transport.recordedRequests.first?.headers["Authorization"] == nil)

        // 2. Follow-up call with qa -> model returns draft -> saved organized
        let draftResp = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(21),
            "method": .string("tools/call"),
            "params": .object([
                "name": .string("remember"),
                "arguments": .object([
                    "content": .string("下周三去洗牙"),
                    "source": .string("sample-client"),
                    "qa": .array([
                        .object([
                            "question": .string("预约的具体时间是几点？"),
                            "answer": .string("下午三点"),
                        ]),
                        .object([
                            "question": .string("哪家诊所？"),
                            "answer": .string("市中心诊所"),
                        ]),
                    ]),
                ]),
            ]),
        ]))
        #expect(draftResp["result"]?["isError"] == nil)
        let draftText = try #require(draftResp["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        #expect(draftText.contains("生活/下周三洗牙预约.md"))

        let organizedMarkdown = try String(
            contentsOf: root.appendingPathComponent("生活/下周三洗牙预约.md"),
            encoding: .utf8
        )
        #expect(organizedMarkdown.contains("status: organized"))
        #expect(organizedMarkdown.contains("model: example-local-model"))
        #expect(organizedMarkdown.contains("source: sample-client"))

        // 3. Model endpoint requires auth (HTTP 401) -> falls back to Inbox with status: raw
        let fallbackResp = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(22),
            "method": .string("tools/call"),
            "params": .object([
                "name": .string("remember"),
                "arguments": .object([
                    "content": .string("需要鉴权时兜底保存的原始记录"),
                ]),
            ]),
        ]))
        #expect(fallbackResp["result"]?["isError"] == nil)
        let fallbackText = try #require(fallbackResp["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        #expect(fallbackText.contains("status: raw"))
        #expect(fallbackText.contains("收件箱/"))
        #expect(fallbackText.contains("401"))

        let rawNotes = try MemoryStore(rootDirectory: root).loadAllMemories().filter { $0.note.status == .raw }
        #expect(rawNotes.count == 1)
        #expect(rawNotes[0].categoryFolder == "收件箱")
        #expect(rawNotes[0].note.model == nil)
    }

    // MARK: - search_memories, list_categories, and read_memory security

    @Test("search_memories, list_categories, and read_memory work end-to-end and block path escape attempts")
    func searchListAndReadMemorySecurity() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let outsideDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: outsideDir) }

        let outsideSecret = outsideDir.appendingPathComponent("outside.md")
        try "secret outside vault".write(to: outsideSecret, atomically: true, encoding: .utf8)

        let server = makeServer(
            rootURL: root,
            appConfig: KnotConfig(interfaceLanguage: .zhHans)
        )

        // Create a note via remember
        _ = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(30),
            "method": .string("tools/call"),
            "params": .object([
                "name": .string("remember"),
                "arguments": .object([
                    "title": .string("牙科复查记录"),
                    "category": .string("生活"),
                    "tags": .array([.string("健康")]),
                    "content": .string("半年后复查洗牙情况。"),
                ]),
            ]),
        ]))

        // list_categories
        let catsResp = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(31),
            "method": .string("tools/call"),
            "params": .object(["name": .string("list_categories"), "arguments": .object([:])]),
        ]))
        let catsText = try #require(catsResp["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        #expect(catsText.contains("工作"))
        #expect(catsText.contains("收件箱"))

        // search_memories
        let searchResp = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(32),
            "method": .string("tools/call"),
            "params": .object([
                "name": .string("search_memories"),
                "arguments": .object([
                    "query": .string("洗牙"),
                    "limit": .int(10),
                ]),
            ]),
        ]))
        let searchText = try #require(searchResp["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        #expect(searchText.contains("生活/牙科复查记录.md"))
        #expect(searchText.contains("牙科复查记录"))

        // Valid read_memory
        let validRead = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(33),
            "method": .string("tools/call"),
            "params": .object([
                "name": .string("read_memory"),
                "arguments": .object(["path": .string("生活/牙科复查记录.md")]),
            ]),
        ]))
        #expect(validRead["result"]?["isError"] == nil)
        let readText = try #require(validRead["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        #expect(readText.contains("半年后复查洗牙情况。"))

        // Create a symlink inside root pointing outside root
        let escapeLink = root.appendingPathComponent("生活/escape.md")
        try FileManager.default.createSymbolicLink(at: escapeLink, withDestinationURL: outsideSecret)

        // Rejected paths: traversal, absolute, non-.md, symlink escape
        let forbiddenPaths = [
            "../outside.md",
            "生活/../../outside.md",
            outsideSecret.path,
            ".knot/taxonomy.json",
            "生活/escape.md",
        ]
        for (idx, badPath) in forbiddenPaths.enumerated() {
            let badResp = try await sendJSON(server, .object([
                "jsonrpc": .string("2.0"),
                "id": .int(Int64(40 + idx)),
                "method": .string("tools/call"),
                "params": .object([
                    "name": .string("read_memory"),
                    "arguments": .object(["path": .string(badPath)]),
                ]),
            ]))
            #expect(badResp["error"] == nil)
            #expect(badResp["result"]?["isError"]?.boolValue == true)
        }
    }

    @Test("All five MCP tools return an error and create nothing when the configured root folder does not exist")
    func missingConfiguredRootDirectoryErrorsWithoutCreatingFolder() async throws {
        let parent = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: parent) }

        let missingRoot = parent.appendingPathComponent("moved-or-renamed-vault", isDirectory: true)
        #expect(!FileManager.default.fileExists(atPath: missingRoot.path))
        #expect(!MemoryStore(rootDirectory: missingRoot).libraryExists)

        let server = makeServer(
            rootURL: missingRoot,
            appConfig: KnotConfig(rootDirectoryPath: missingRoot.path, interfaceLanguage: .zhHans)
        )

        let expectedError = "Memory folder not found at \(missingRoot.path). It may have been moved or renamed; open Knot Settings and choose it again."

        let calls: [(id: Int64, name: String, args: [String: JSONValue])] = [
            (101, "remember", ["title": .string("测试"), "content": .string("正文")]),
            (102, "search_memories", ["query": .string("测试")]),
            (103, "read_memory", ["path": .string("Work/note.md")]),
            (104, "list_categories", [:]),
            (105, "update_memory", ["path": .string("Work/note.md"), "append": .string("正文")]),
        ]

        for call in calls {
            let resp = try await sendJSON(server, .object([
                "jsonrpc": .string("2.0"),
                "id": .int(call.id),
                "method": .string("tools/call"),
                "params": .object([
                    "name": .string(call.name),
                    "arguments": .object(call.args),
                ]),
            ]))
            #expect(resp["error"] == nil)
            #expect(resp["result"]?["isError"]?.boolValue == true)
            let text = try #require(resp["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
            #expect(text == expectedError)
            #expect(!FileManager.default.fileExists(atPath: missingRoot.path))
        }
    }

    @Test("remember without title preserves caller category, tags, and summary on both organized and raw fallback paths, and read_memory allows ~category names")
    func rememberWithoutTitlePreservesMetadataAndTildeCategoryRead() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let draftBody = try makeChatCompletionData(
            content: #"{"action":"draft","title":"AI生成标题","category":"生活","suggested_new_category":"新建议","tags":["模型标签","重复标签"],"summary":"模型摘要","body":"整理后的正文。"}"#
        )
        let transport = MCPMockLLMTransport(results: [
            .success(LLMHTTPResponse(statusCode: 200, body: draftBody)),
            .success(LLMHTTPResponse(statusCode: 500, body: Data("Server Error".utf8))),
            .success(LLMHTTPResponse(statusCode: 500, body: Data("Server Error".utf8))),
        ])
        let appConfig = KnotConfig(
            baseURL: "http://127.0.0.1:8080/v1",
            modelName: "local-model",
            interfaceLanguage: .zhHans
        )
        let server = makeServer(rootURL: root, appConfig: appConfig, transport: transport)

        // 1. Organized without title: valid caller category, caller tags first + merged model tags, caller summary
        let orgResp = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(201),
            "method": .string("tools/call"),
            "params": .object([
                "name": .string("remember"),
                "arguments": .object([
                    "content": .string("一段待整理内容"),
                    "category": .string("研发"),
                    "tags": .array([.string("调用方标签"), .string("重复标签")]),
                    "summary": .string("调用方自定义摘要"),
                    "force_draft": .bool(true),
                ]),
            ]),
        ]))
        #expect(orgResp["result"]?["isError"] == nil)
        let orgNote = try MemoryStore(rootDirectory: root).loadMemory(relativePath: "研发/AI生成标题.md").note
        #expect(orgNote.category == "研发")
        #expect(orgNote.tags == ["调用方标签", "重复标签", "模型标签"])
        #expect(orgNote.summary == "调用方自定义摘要")

        // 2. Raw fallback with valid category -> keeps caller category, tags, summary
        let rawValidResp = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(202),
            "method": .string("tools/call"),
            "params": .object([
                "name": .string("remember"),
                "arguments": .object([
                    "content": .string("有效类目兜底保存"),
                    "category": .string("工作"),
                    "tags": .array([.string("兜底标签")]),
                    "summary": .string("兜底摘要"),
                ]),
            ]),
        ]))
        #expect(rawValidResp["result"]?["isError"] == nil)
        let rawValidNote = try MemoryStore(rootDirectory: root).loadMemory(relativePath: "工作/有效类目兜底保存.md").note
        #expect(rawValidNote.status == .raw)
        #expect(rawValidNote.category == "工作")
        #expect(rawValidNote.tags == ["兜底标签"])
        #expect(rawValidNote.summary == "兜底摘要")

        // 3. Raw fallback with invalid category -> falls back to Inbox while keeping tags & summary
        let rawInvalidResp = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(203),
            "method": .string("tools/call"),
            "params": .object([
                "name": .string("remember"),
                "arguments": .object([
                    "content": .string("无效类目兜底保存"),
                    "category": .string("不存在的类目"),
                    "tags": .array([.string("保留标签")]),
                    "summary": .string("保留摘要"),
                ]),
            ]),
        ]))
        #expect(rawInvalidResp["result"]?["isError"] == nil)
        let rawInvalidNote = try MemoryStore(rootDirectory: root).loadMemory(relativePath: "收件箱/无效类目兜底保存.md").note
        #expect(rawInvalidNote.status == .raw)
        #expect(rawInvalidNote.category == "收件箱")
        #expect(rawInvalidNote.tags == ["保留标签"])
        #expect(rawInvalidNote.summary == "保留摘要")

        // 4. read_memory allows category folders starting with `~` (e.g. `~暂存/笔记.md`) while still blocking `~/secret.md`
        let tildeDir = root.appendingPathComponent("~暂存", isDirectory: true)
        try FileManager.default.createDirectory(at: tildeDir, withIntermediateDirectories: true)
        try "暂存内容".write(to: tildeDir.appendingPathComponent("笔记.md"), atomically: true, encoding: .utf8)

        let allowedTilde = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(204),
            "method": .string("tools/call"),
            "params": .object([
                "name": .string("read_memory"),
                "arguments": .object(["path": .string("~暂存/笔记.md")]),
            ]),
        ]))
        #expect(allowedTilde["result"]?["isError"] == nil)
        #expect(allowedTilde["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue == "暂存内容")

        let blockedHome = try await sendJSON(server, .object([
            "jsonrpc": .string("2.0"),
            "id": .int(205),
            "method": .string("tools/call"),
            "params": .object([
                "name": .string("read_memory"),
                "arguments": .object(["path": .string("~/secret.md")]),
            ]),
        ]))
        #expect(blockedHome["result"]?["isError"]?.boolValue == true)
    }
}
