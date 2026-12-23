import Foundation
import KnotCore

public struct MCPToolResult: Equatable, Sendable {
    public let text: String
    public let isError: Bool
    /// Further text items sent after `text`, so that `text` can stay a file's exact content.
    public let additionalTexts: [String]

    public init(text: String, isError: Bool = false, additionalTexts: [String] = []) {
        self.text = text
        self.isError = isError
        self.additionalTexts = additionalTexts
    }

    public func toJSONValue() -> JSONValue {
        var obj: [String: JSONValue] = [
            "content": .array(([text] + additionalTexts).map { item in
                .object([
                    "type": .string("text"),
                    "text": .string(item),
                ])
            })
        ]
        if isError {
            obj["isError"] = .bool(true)
        }
        return .object(obj)
    }
}

/// Implements the five Knot MCP tools (`remember`, `update_memory`, `search_memories`, `read_memory`,
/// `list_categories`).
public final class KnotMCPToolExecutor: @unchecked Sendable {
    public static let defaultSearchLimit = 10
    public static let maxSearchLimit = 50
    public static let defaultCallerSource = "agent"

    public static let knownToolNames: Set<String> = [
        "remember",
        "update_memory",
        "search_memories",
        "read_memory",
        "list_categories",
    ]

    private let environment: KnotMCPEnvironment
    private let llmClient: OpenAICompatibleClient
    private let fileManager: FileManager
    private let now: @Sendable () -> Date
    private let timeZone: TimeZone
    private let randomHex: @Sendable () -> String

    public init(
        environment: KnotMCPEnvironment = KnotMCPEnvironment(),
        llmClient: OpenAICompatibleClient = OpenAICompatibleClient(),
        fileManager: FileManager = .default,
        now: @escaping @Sendable () -> Date = { Date() },
        timeZone: TimeZone = .current,
        randomHex: @escaping @Sendable () -> String = MemoryStore.defaultRandomHex
    ) {
        self.environment = environment
        self.llmClient = llmClient
        self.fileManager = fileManager
        self.now = now
        self.timeZone = timeZone
        self.randomHex = randomHex
    }

    /// MCP `tools/list` schema definitions.
    public static var toolDefinitions: [JSONValue] {
        [
            .object([
                "name": .string("remember"),
                "description": .string(
                    "Save a memory note into the Knot vault. Use when the user asks to remember something or when a durable fact, decision, troubleshooting lesson, or idea should be persisted. Provide 'title' (and optionally 'category', 'tags', 'summary') when you have already organized the note to save it directly; omit 'title' to let Knot's configured model organize 'content' or return follow-up questions. Search first: when the user wants to add to or correct an existing memory, use update_memory instead of saving another one."
                ),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "content": .object([
                            "type": .string("string"),
                            "description": .string("Markdown body of the memory note, or raw user input when omitting 'title'."),
                        ]),
                        "title": .object([
                            "type": .string("string"),
                            "description": .string("Concise title. When provided, saves directly as an organized note without calling Knot's model. Refused if the category already has a memory with this title."),
                        ]),
                        "category": .object([
                            "type": .string("string"),
                            "description": .string("Category name from list_categories. Unknown categories fall back to Inbox."),
                        ]),
                        "tags": .object([
                            "type": .string("array"),
                            "items": .object(["type": .string("string")]),
                            "description": .string("Optional list of tags."),
                        ]),
                        "summary": .object([
                            "type": .string("string"),
                            "description": .string("Optional one-line summary for INDEX.md."),
                        ]),
                        "importance": .object([
                            "type": .string("string"),
                            "enum": .array([.string("high"), .string("normal"), .string("low")]),
                            "description": .string("Optional importance level: 'high', 'normal' (default), or 'low' (temporary; will be archived after expiration)."),
                        ]),
                        "source": .object([
                            "type": .string("string"),
                            "description": .string("Caller identifier (e.g. 'claude-code'). Defaults to the MCP client's name, or 'agent' if it gave none."),
                        ]),
                        "qa": .object([
                            "type": .string("array"),
                            "items": .object([
                                "type": .string("object"),
                                "properties": .object([
                                    "question": .object(["type": .string("string")]),
                                    "answer": .object(["type": .string("string")]),
                                ]),
                                "required": .array([.string("question"), .string("answer")]),
                            ]),
                            "description": .string("Follow-up question/answer pairs collected from the user after a previous remember call returned questions."),
                        ]),
                        "force_draft": .object([
                            "type": .string("boolean"),
                            "description": .string("When true and 'title' is omitted, forces Knot's model to draft immediately without asking follow-up questions."),
                        ]),
                    ]),
                    "required": .array([.string("content")]),
                ]),
            ]),
            .object([
                "name": .string("update_memory"),
                "description": .string(
                    "Change an existing memory in the Knot vault. Use it only when the user asks to change, correct, extend or tick off something in a saved memory; the one exception is correcting a memory you saved yourself earlier in this same conversation. Call read_memory first. Prefer 'edits' for small changes, use 'append' to add text at the end, and use 'content' only to rewrite the whole body. The user's original words (the '## 原始记录' / '## Original Record' section) are read-only. Knot keeps the previous version and the user can restore it in the app, so never edit memory files directly."
                ),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "path": .object([
                            "type": .string("string"),
                            "description": .string("Relative path of the memory, as returned by search_memories."),
                        ]),
                        "edits": .object([
                            "type": .string("array"),
                            "items": .object([
                                "type": .string("object"),
                                "properties": .object([
                                    "old_text": .object([
                                        "type": .string("string"),
                                        "description": .string("Text copied exactly from read_memory, line breaks included. It must occur exactly once in the body; include more surrounding text if needed. Front matter is not part of the body."),
                                    ]),
                                    "new_text": .object([
                                        "type": .string("string"),
                                        "description": .string("Replacement text. An empty string deletes old_text."),
                                    ]),
                                ]),
                                "required": .array([.string("old_text"), .string("new_text")]),
                            ]),
                            "description": .string("Exact replacements in the body; either all are applied or none. To tick off a to-do, replace '- [ ] task' with '- [x] task ✅ YYYY-MM-DD'."),
                        ]),
                        "append": .object([
                            "type": .string("string"),
                            "description": .string("Text added at the end of the body, before the original record. Can be combined with edits."),
                        ]),
                        "content": .object([
                            "type": .string("string"),
                            "description": .string("Whole new body, without front matter or the original record section, keeping every local image and file link. Requires 'revision'; cannot be combined with edits or append."),
                        ]),
                        "title": .object([
                            "type": .string("string"),
                            "description": .string("New title. The file name stays the same, so links keep working."),
                        ]),
                        "tags": .object([
                            "type": .string("array"),
                            "items": .object(["type": .string("string")]),
                            "description": .string("Replaces all tags; an empty array removes them."),
                        ]),
                        "summary": .object([
                            "type": .string("string"),
                            "description": .string("One-line summary. If your change makes the current one wrong, give a new one in the same call."),
                        ]),
                        "importance": .object([
                            "type": .string("string"),
                            "enum": .array([.string("high"), .string("normal"), .string("low")]),
                            "description": .string("New importance level: 'high', 'normal', or 'low' (temporary)."),
                        ]),
                        "revision": .object([
                            "type": .string("string"),
                            "description": .string("Revision returned by read_memory or the last update_memory. Required with 'content'; whenever given, the call is refused if the file has changed since."),
                        ]),
                    ]),
                    "required": .array([.string("path")]),
                ]),
            ]),
            .object([
                "name": .string("search_memories"),
                "description": .string(
                    "Search saved memories in the Knot vault by keywords. Space-separated terms use AND matching, case-insensitive, with Chinese substring support. Use this before answering questions about past decisions/notes or before saving to avoid duplicates."
                ),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "query": .object([
                            "type": .string("string"),
                            "description": .string("Search keywords separated by whitespace (all terms must match)."),
                        ]),
                        "limit": .object([
                            "type": .string("integer"),
                            "description": .string("Maximum number of results to return (default 10, max 50)."),
                        ]),
                        "category": .object([
                            "type": .string("string"),
                            "description": .string("Optional category name to restrict search results."),
                        ]),
                        "importance": .object([
                            "type": .string("string"),
                            "enum": .array([.string("high"), .string("normal"), .string("low")]),
                            "description": .string("Optional importance filter: 'high', 'normal', or 'low'."),
                        ]),
                    ]),
                    "required": .array([.string("query")]),
                ]),
            ]),
            .object([
                "name": .string("read_memory"),
                "description": .string(
                    "Read the full Markdown content of a memory file by its relative path under the Knot memory root (typically returned by search_memories). Only .md files inside the memory root are permitted. For a memory, a second text item gives its revision for update_memory."
                ),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "path": .object([
                            "type": .string("string"),
                            "description": .string("Relative path to a .md file under the memory root (e.g. 'Work/note.md')."),
                        ]),
                    ]),
                    "required": .array([.string("path")]),
                ]),
            ]),
            .object([
                "name": .string("list_categories"),
                "description": .string(
                    "List all configured memory categories and their descriptions in the Knot vault. Use before calling remember with a category or filtering search_memories by category."
                ),
                "inputSchema": .object([
                    "type": .string("object"),
                    "properties": .object([:]),
                ]),
            ]),
        ]
    }

    public func callTool(
        name: String,
        arguments: [String: JSONValue],
        clientName: String? = nil
    ) async -> MCPToolResult {
        let actor = MemoryHistoryContext.sanitizedActor(clientName, fallback: Self.defaultCallerSource)
        switch name {
        case "remember":
            return await handleRemember(arguments: arguments, defaultSource: actor)
        case "update_memory":
            return handleUpdateMemory(arguments: arguments, actor: actor)
        case "search_memories":
            return handleSearchMemories(arguments: arguments)
        case "read_memory":
            return handleReadMemory(arguments: arguments)
        case "list_categories":
            return handleListCategories()
        default:
            return MCPToolResult(
                text: "Unknown tool '\(name)'. Call tools/list to inspect available tools.",
                isError: true
            )
        }
    }

    // MARK: - Tool Implementations

    private func handleRemember(arguments: [String: JSONValue], defaultSource: String) async -> MCPToolResult {
        let rootURL: URL
        switch resolveExistingRootDirectory() {
        case .success(let url):
            rootURL = url
        case .failure(let errorResult):
            return errorResult
        }

        guard let rawContent = arguments["content"]?.stringValue else {
            return MCPToolResult(
                text: "Missing required string parameter 'content'. Provide the Markdown content or raw text to remember.",
                isError: true
            )
        }
        let content = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else {
            return MCPToolResult(
                text: "Parameter 'content' must not be empty.",
                isError: true
            )
        }

        let callerSource: String
        if let rawSource = arguments["source"] {
            guard let sourceString = rawSource.stringValue else {
                return MCPToolResult(
                    text: "Parameter 'source' must be a string (e.g. 'claude-code').",
                    isError: true
                )
            }
            let trimmedSource = sourceString.trimmingCharacters(in: .whitespacesAndNewlines)
            callerSource = trimmedSource.isEmpty ? defaultSource : trimmedSource
        } else {
            callerSource = defaultSource
        }

        let title: String?
        if let rawTitle = arguments["title"], !rawTitle.isNull {
            guard let titleStr = rawTitle.stringValue else {
                return MCPToolResult(text: "Parameter 'title' must be a string.", isError: true)
            }
            let trimmed = titleStr.trimmingCharacters(in: .whitespacesAndNewlines)
            title = trimmed.isEmpty ? nil : trimmed
        } else {
            title = nil
        }

        let requestedCategory: String?
        if let rawCategory = arguments["category"], !rawCategory.isNull {
            guard let categoryStr = rawCategory.stringValue else {
                return MCPToolResult(text: "Parameter 'category' must be a string.", isError: true)
            }
            let trimmed = categoryStr.trimmingCharacters(in: .whitespacesAndNewlines)
            requestedCategory = trimmed.isEmpty ? nil : trimmed
        } else {
            requestedCategory = nil
        }

        let tags: [String]
        if let rawTags = arguments["tags"], !rawTags.isNull {
            guard let items = rawTags.arrayValue else {
                return MCPToolResult(text: "Parameter 'tags' must be an array of strings.", isError: true)
            }
            var parsedTags: [String] = []
            for item in items {
                guard let tagStr = item.stringValue else {
                    return MCPToolResult(text: "Every item in 'tags' must be a string.", isError: true)
                }
                let trimmed = tagStr.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    parsedTags.append(trimmed)
                }
            }
            tags = parsedTags
        } else {
            tags = []
        }

        let summary: String?
        if let rawSummary = arguments["summary"], !rawSummary.isNull {
            guard let summaryStr = rawSummary.stringValue else {
                return MCPToolResult(text: "Parameter 'summary' must be a string.", isError: true)
            }
            let trimmed = summaryStr.trimmingCharacters(in: .whitespacesAndNewlines)
            summary = trimmed.isEmpty ? nil : trimmed
        } else {
            summary = nil
        }

        let forceDraft: Bool
        if let rawForce = arguments["force_draft"], !rawForce.isNull {
            guard let boolVal = rawForce.boolValue else {
                return MCPToolResult(text: "Parameter 'force_draft' must be a boolean.", isError: true)
            }
            forceDraft = boolVal
        } else {
            forceDraft = false
        }

        let requestedImportance: MemoryImportance?
        switch parseImportanceParameter(arguments["importance"]) {
        case .success(let parsed):
            requestedImportance = parsed
        case .failure(let errorResult):
            return errorResult
        }
        let effectiveImportance = requestedImportance ?? .normal

        let qaTurns: [QATurn]
        if let rawQA = arguments["qa"], !rawQA.isNull {
            guard let items = rawQA.arrayValue else {
                return MCPToolResult(
                    text: "Parameter 'qa' must be an array of {question, answer} objects.",
                    isError: true
                )
            }
            var parsedQA: [QATurn] = []
            for item in items {
                guard let obj = item.objectValue,
                      let q = obj["question"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                      let a = obj["answer"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) else {
                    return MCPToolResult(
                        text: "Each item in 'qa' must be an object with string 'question' and 'answer' fields.",
                        isError: true
                    )
                }
                if !q.isEmpty && !a.isEmpty {
                    parsedQA.append(QATurn(question: q, answer: a))
                }
            }
            qaTurns = parsedQA
        } else {
            qaTurns = []
        }

        let language = environment.resolveLanguage()
        let taxonomy: Taxonomy
        do {
            taxonomy = try TaxonomyStore(rootDirectory: rootURL, fileManager: fileManager)
                .loadOrCreate(defaultLanguage: language)
        } catch {
            return MCPToolResult(
                text: "Failed to load categories from \(rootURL.path)/.knot/taxonomy.json: \(error.localizedDescription). Verify folder permissions.",
                isError: true
            )
        }

        let store = makeMemoryStore(rootURL: rootURL)
        let appConfig = environment.loadAppConfig()
        let retentionDays = appConfig?.clampedTemporaryRetentionDays ?? MemoryImportancePolicy.defaultRetentionDays

        // Branch A: Caller provided a title -> treat as already organized by the calling agent.
        if let providedTitle = title {
            let resolvedCategory = taxonomy.resolveCategory(requestedCategory)
            let unknownCategoryFallback = requestedCategory.map { !taxonomy.contains(name: $0) } ?? false
            let effectiveSummary = summary ?? FallbackDraftBuilder.deriveSummary(from: content)

            let draft = MemoryDraft(
                title: providedTitle,
                category: resolvedCategory,
                suggestedNewCategory: nil,
                tags: tags,
                summary: effectiveSummary,
                body: content,
                rawInput: "",
                qaHistory: [],
                status: .organized,
                model: callerSource,
                attachments: [],
                importance: effectiveImportance
            )

            do {
                let outcome = try store.saveAndRebuildIndex(
                    draft: draft,
                    taxonomy: taxonomy,
                    language: language,
                    source: callerSource,
                    includeRawRecord: false,
                    retentionDays: retentionDays,
                    onExistingTitle: .refuse
                )
                var lines: [String] = [
                    "Saved memory.",
                    "Path: \(outcome.saved.relativePath)",
                    "Category: \(outcome.saved.note.category)",
                ]
                if unknownCategoryFallback, let req = requestedCategory {
                    lines.append("Note: category '\(req)' is not in Knot's taxonomy; saved to Inbox ('\(outcome.saved.note.category)'). Call list_categories to see valid categories.")
                }
                if let indexError = outcome.indexError {
                    lines.append("Warning: memory file was saved, but rebuilding INDEX.md/AGENTS.md failed: \(indexError.localizedDescription)")
                }
                return MCPToolResult(text: lines.joined(separator: "\n"), isError: false)
            } catch MemorySaveError.titleExists(let relativePath, let existingTitle) {
                return MCPToolResult(
                    text: [
                        "Nothing was saved: '\(existingTitle)' already exists in this category.",
                        "Path: \(relativePath)",
                        "If this belongs to that memory, call read_memory and then update_memory. If it is a different memory, call remember again with a more specific title. If you cannot tell, ask the user.",
                    ].joined(separator: "\n"),
                    isError: true
                )
            } catch {
                return MCPToolResult(
                    text: "Failed to save memory under \(rootURL.path): \(error.localizedDescription). Check disk space and directory permissions.",
                    isError: true
                )
            }
        }

        // Branch B: Only content provided -> use Knot's configured LLM (never reading Keychain).
        guard let config = appConfig, config.isConfiguredForLLM else {
            return saveRawFallback(
                store: store,
                content: content,
                qaTurns: qaTurns,
                requestedCategory: requestedCategory,
                tags: tags,
                summary: summary,
                taxonomy: taxonomy,
                language: language,
                callerSource: callerSource,
                importance: effectiveImportance,
                retentionDays: retentionDays,
                reason: "Knot model endpoint or model name is not configured in Knot Settings."
            )
        }

        let frequentTags = (try? store.topTags(limit: 30)) ?? []
        let promptContext = PromptContext(
            rawInput: content,
            qaHistory: qaTurns,
            taxonomy: taxonomy,
            frequentTags: frequentTags,
            currentDate: now(),
            timeZone: timeZone,
            forceDraft: forceDraft,
            maxQuestions: 3,
            allowTemporary: config.allowAITemporary
        )

        do {
            // Never read the macOS Keychain from knot-mcp; endpoints requiring an API key are treated as unavailable.
            let action = try await llmClient.complete(context: promptContext, config: config, apiKey: nil)
            switch action {
            case .ask(let questions):
                let cleanedQuestions = questions
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if !forceDraft && !cleanedQuestions.isEmpty {
                    var lines: [String] = [
                        "Needs clarification before saving. Please confirm with the user and call remember again with 'qa' ([{\"question\": ..., \"answer\": ...}]) (or pass force_draft: true to save without further questions).",
                        "Questions:",
                    ]
                    for (idx, q) in cleanedQuestions.enumerated() {
                        lines.append("\(idx + 1). \(q)")
                    }
                    return MCPToolResult(text: lines.joined(separator: "\n"), isError: false)
                }
                return saveRawFallback(
                    store: store,
                    content: content,
                    qaTurns: qaTurns,
                    requestedCategory: requestedCategory,
                    tags: tags,
                    summary: summary,
                    taxonomy: taxonomy,
                    language: language,
                    callerSource: callerSource,
                    importance: effectiveImportance,
                    retentionDays: retentionDays,
                    reason: "Model returned follow-up questions despite force_draft=true."
                )

            case .draft(let payload):
                let modelName = config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
                var draft = FallbackDraftBuilder.buildOrganizedDraft(
                    payload: payload,
                    rawInput: content,
                    qaHistory: qaTurns,
                    attachments: [],
                    taxonomy: taxonomy,
                    modelName: modelName,
                    language: language,
                    allowTemporary: config.allowAITemporary
                )
                // Preserve caller-supplied category (when valid), tags (caller first, deduplicated), and summary.
                if let req = requestedCategory, taxonomy.contains(name: req) {
                    draft.category = taxonomy.resolveCategory(req)
                    draft.suggestedNewCategory = nil
                }
                if !tags.isEmpty {
                    draft.tags = Self.mergeTags(callerTags: tags, modelTags: draft.tags)
                }
                if let summary {
                    draft.summary = summary
                }
                // MCP callers control importance explicitly; omitting it always defaults to .normal.
                draft.importance = effectiveImportance
                let outcome = try store.saveAndRebuildIndex(
                    draft: draft,
                    taxonomy: taxonomy,
                    language: language,
                    source: callerSource,
                    includeRawRecord: true,
                    retentionDays: retentionDays
                )
                var lines: [String] = [
                    "Saved organized memory.",
                    "Path: \(outcome.saved.relativePath)",
                    "Category: \(outcome.saved.note.category)",
                ]
                if let suggested = draft.suggestedNewCategory {
                    lines.append("Suggested new category: \(suggested) (not created automatically).")
                }
                if let indexError = outcome.indexError {
                    lines.append("Warning: memory file was saved, but rebuilding INDEX.md/AGENTS.md failed: \(indexError.localizedDescription)")
                }
                return MCPToolResult(text: lines.joined(separator: "\n"), isError: false)
            }
        } catch let llmError as LLMError {
            return saveRawFallback(
                store: store,
                content: content,
                qaTurns: qaTurns,
                requestedCategory: requestedCategory,
                tags: tags,
                summary: summary,
                taxonomy: taxonomy,
                language: language,
                callerSource: callerSource,
                importance: effectiveImportance,
                retentionDays: retentionDays,
                reason: describeLLMError(llmError)
            )
        } catch {
            return saveRawFallback(
                store: store,
                content: content,
                qaTurns: qaTurns,
                requestedCategory: requestedCategory,
                tags: tags,
                summary: summary,
                taxonomy: taxonomy,
                language: language,
                callerSource: callerSource,
                importance: effectiveImportance,
                retentionDays: retentionDays,
                reason: error.localizedDescription
            )
        }
    }

    private func saveRawFallback(
        store: MemoryStore,
        content: String,
        qaTurns: [QATurn],
        requestedCategory: String?,
        tags: [String],
        summary: String?,
        taxonomy: Taxonomy,
        language: ResolvedLanguage,
        callerSource: String,
        importance: MemoryImportance,
        retentionDays: Int,
        reason: String
    ) -> MCPToolResult {
        let resolvedCategory: String
        if let req = requestedCategory, taxonomy.contains(name: req) {
            resolvedCategory = taxonomy.resolveCategory(req)
        } else {
            resolvedCategory = taxonomy.inboxName
        }

        var rawDraft = FallbackDraftBuilder.buildRawDraft(
            rawInput: content,
            qaHistory: qaTurns,
            attachments: [],
            inboxCategory: resolvedCategory,
            language: language
        )
        if !tags.isEmpty {
            rawDraft.tags = Self.mergeTags(callerTags: tags, modelTags: [])
        }
        if let summary {
            rawDraft.summary = summary
        }
        rawDraft.importance = importance
        do {
            let outcome = try store.saveAndRebuildIndex(
                draft: rawDraft,
                taxonomy: taxonomy,
                language: language,
                source: callerSource,
                includeRawRecord: false,
                retentionDays: retentionDays
            )
            let savedHeader = resolvedCategory == taxonomy.inboxName
                ? "Saved raw memory to Inbox (status: raw)."
                : "Saved raw memory (status: raw)."
            var lines: [String] = [
                savedHeader,
                "Path: \(outcome.saved.relativePath)",
                "Category: \(outcome.saved.note.category)",
                "Reason: \(reason)",
            ]
            if let indexError = outcome.indexError {
                lines.append("Warning: memory file was saved, but rebuilding INDEX.md/AGENTS.md failed: \(indexError.localizedDescription)")
            }
            return MCPToolResult(text: lines.joined(separator: "\n"), isError: false)
        } catch {
            return MCPToolResult(
                text: "Model unavailable (\(reason)) and fallback save failed: \(error.localizedDescription).",
                isError: true
            )
        }
    }

    private static func mergeTags(callerTags: [String], modelTags: [String]) -> [String] {
        var seen: Set<String> = []
        var merged: [String] = []
        for raw in callerTags + modelTags {
            var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while cleaned.hasPrefix("#") {
                cleaned.removeFirst()
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }
            if seen.insert(cleaned.lowercased()).inserted {
                merged.append(cleaned)
            }
        }
        return merged
    }

    private func handleSearchMemories(arguments: [String: JSONValue]) -> MCPToolResult {
        let rootURL: URL
        switch resolveExistingRootDirectory() {
        case .success(let url):
            rootURL = url
        case .failure(let errorResult):
            return errorResult
        }

        guard let rawQuery = arguments["query"]?.stringValue else {
            return MCPToolResult(
                text: "Missing required string parameter 'query'.",
                isError: true
            )
        }
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return MCPToolResult(
                text: "Parameter 'query' must not be empty.",
                isError: true
            )
        }

        var limit = Self.defaultSearchLimit
        if let rawLimit = arguments["limit"], !rawLimit.isNull {
            guard let parsedLimit = rawLimit.intValue else {
                return MCPToolResult(
                    text: "Parameter 'limit' must be an integer between 1 and \(Self.maxSearchLimit).",
                    isError: true
                )
            }
            limit = min(max(parsedLimit, 1), Self.maxSearchLimit)
        }

        let category: String?
        if let rawCategory = arguments["category"], !rawCategory.isNull {
            guard let catStr = rawCategory.stringValue else {
                return MCPToolResult(text: "Parameter 'category' must be a string.", isError: true)
            }
            let trimmed = catStr.trimmingCharacters(in: .whitespacesAndNewlines)
            category = trimmed.isEmpty ? nil : trimmed
        } else {
            category = nil
        }

        let importanceFilter: MemoryImportance?
        switch parseImportanceParameter(arguments["importance"]) {
        case .success(let parsed):
            importanceFilter = parsed
        case .failure(let errorResult):
            return errorResult
        }

        let store = makeMemoryStore(rootURL: rootURL)
        let searcher = MemorySearch(store: store)
        do {
            let results = try searcher.search(
                query: query,
                limit: limit,
                category: category,
                importance: importanceFilter
            )
            if results.isEmpty {
                var scopeParts: [String] = []
                if let category {
                    scopeParts.append("in category '\(category)'")
                }
                if let importanceFilter {
                    scopeParts.append("with importance '\(importanceFilter.rawValue)'")
                }
                let scope = scopeParts.isEmpty ? "" : " " + scopeParts.joined(separator: " ")
                return MCPToolResult(text: "No memories matched '\(query)'\(scope).", isError: false)
            }

            let dateFormatter = DateFormatter()
            dateFormatter.locale = Locale(identifier: "en_US_POSIX")
            dateFormatter.timeZone = timeZone
            dateFormatter.dateFormat = "yyyy-MM-dd"

            var blocks: [String] = ["Found \(results.count) memory result(s):"]
            for (idx, item) in results.enumerated() {
                let dateText = dateFormatter.string(from: item.created)
                let tagsText = item.tags.isEmpty ? "(none)" : item.tags.map { "#\($0)" }.joined(separator: " ")
                var metaParts: [String] = [
                    "Category: \(item.category)",
                    "Importance: \(item.importance.rawValue)",
                ]
                if item.importance == .low,
                   let expires = item.expires?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !expires.isEmpty {
                    metaParts.append("Expires: \(expires)")
                }
                metaParts.append("Date: \(dateText)")
                metaParts.append("Tags: \(tagsText)")
                var entryLines: [String] = [
                    "\(idx + 1). [\(item.title)](\(item.relativePath))",
                    "   \(metaParts.joined(separator: " | "))",
                ]
                if !item.snippet.isEmpty {
                    entryLines.append("   Snippet: \(item.snippet)")
                }
                blocks.append(entryLines.joined(separator: "\n"))
            }
            return MCPToolResult(text: blocks.joined(separator: "\n"), isError: false)
        } catch {
            return MCPToolResult(
                text: "Failed to search memories under \(rootURL.path): \(error.localizedDescription).",
                isError: true
            )
        }
    }

    private func handleReadMemory(arguments: [String: JSONValue]) -> MCPToolResult {
        let rootURL: URL
        switch resolveExistingRootDirectory() {
        case .success(let url):
            rootURL = url
        case .failure(let errorResult):
            return errorResult
        }

        guard let rawPath = arguments["path"]?.stringValue else {
            return MCPToolResult(
                text: "Missing required string parameter 'path'. Pass a relative .md path from search_memories.",
                isError: true
            )
        }
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return MCPToolResult(
                text: "Parameter 'path' must not be empty.",
                isError: true
            )
        }

        let resolvedTarget: URL
        switch resolveMarkdownPath(trimmed, rootURL: rootURL) {
        case .success(let url):
            resolvedTarget = url
        case .failure(let errorResult):
            return errorResult
        }

        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: resolvedTarget.path, isDirectory: &isDir), !isDir.boolValue else {
            return MCPToolResult(
                text: "Memory file not found at '\(trimmed)'. Use search_memories to verify the relative path.",
                isError: true
            )
        }

        do {
            // One read, so the revision describes exactly the text returned.
            let data = try Data(contentsOf: resolvedTarget)
            let content = try String(data: data, encoding: .utf8)
                ?? String(contentsOf: resolvedTarget, encoding: .utf8)
            let revisionNote = MemoryStore.isMemoryRelativePath(trimmed)
                ? ["Revision: \(MemoryStore.revision(of: data)) (not part of the file; pass it to update_memory as 'revision')"]
                : []
            return MCPToolResult(text: content, additionalTexts: revisionNote)
        } catch {
            return MCPToolResult(
                text: "Failed to read '\(trimmed)': \(error.localizedDescription).",
                isError: true
            )
        }
    }

    /// Shared path checks: a relative `.md` path that stays inside the memory root. Returns the
    /// symlink-resolved file URL, which may not exist.
    private func resolveMarkdownPath(_ trimmed: String, rootURL: URL) -> Result<URL, MCPToolResult> {
        let pathSegments = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        if trimmed.hasPrefix("/") || pathSegments.first == "~" || trimmed.contains("\\") || trimmed.contains("\0") {
            return .failure(MCPToolResult(
                text: "Invalid path '\(trimmed)': absolute paths, '~', and backslashes are not allowed. Use a relative path inside the memory root (e.g. 'Work/note.md').",
                isError: true
            ))
        }

        if pathSegments.contains("..") {
            return .failure(MCPToolResult(
                text: "Invalid path '\(trimmed)': parent directory traversal ('..') is not allowed.",
                isError: true
            ))
        }

        let candidateURL = rootURL.appendingPathComponent(trimmed, isDirectory: false)
        guard candidateURL.pathExtension.lowercased() == "md" else {
            return .failure(MCPToolResult(
                text: "Invalid path '\(trimmed)': only Markdown (.md) files inside the memory root can be read.",
                isError: true
            ))
        }

        let canonicalRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
        let rootPrefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"

        // Check for symlink escape even if the symlink target does not exist.
        if let attrs = try? fileManager.attributesOfItem(atPath: candidateURL.path),
           let fileType = attrs[.type] as? FileAttributeType,
           fileType == .typeSymbolicLink,
           let linkDest = try? fileManager.destinationOfSymbolicLink(atPath: candidateURL.path) {
            let destURL: URL
            if linkDest.hasPrefix("/") {
                destURL = URL(fileURLWithPath: linkDest)
            } else {
                destURL = candidateURL.deletingLastPathComponent().appendingPathComponent(linkDest)
            }
            let resolvedDest = destURL.resolvingSymlinksInPath().standardizedFileURL
            if !resolvedDest.path.hasPrefix(rootPrefix) {
                return .failure(MCPToolResult(
                    text: "Access denied: '\(trimmed)' is a symbolic link pointing outside the Knot memory root.",
                    isError: true
                ))
            }
            if resolvedDest.pathExtension.lowercased() != "md" {
                return .failure(MCPToolResult(
                    text: "Access denied: '\(trimmed)' resolves to a non-Markdown file.",
                    isError: true
                ))
            }
        }

        let resolvedTarget = candidateURL.resolvingSymlinksInPath().standardizedFileURL
        guard resolvedTarget.path.hasPrefix(rootPrefix) else {
            return .failure(MCPToolResult(
                text: "Access denied: '\(trimmed)' resolves outside the Knot memory root.",
                isError: true
            ))
        }
        guard resolvedTarget.pathExtension.lowercased() == "md" else {
            return .failure(MCPToolResult(
                text: "Access denied: '\(trimmed)' resolves to a non-Markdown file.",
                isError: true
            ))
        }

        return .success(resolvedTarget)
    }

    // MARK: - update_memory

    private static let updateParameters = [
        "path", "edits", "append", "content", "title", "tags", "summary", "importance", "revision",
    ]

    private func handleUpdateMemory(arguments: [String: JSONValue], actor: String) -> MCPToolResult {
        let rootURL: URL
        switch resolveExistingRootDirectory() {
        case .success(let url):
            rootURL = url
        case .failure(let errorResult):
            return errorResult
        }

        let update: MemoryAgentUpdate
        switch parseUpdate(arguments: arguments, actor: actor) {
        case .success(let parsed):
            update = parsed
        case .failure(let errorResult):
            return errorResult
        }
        let path = update.relativePath

        let target: URL
        switch resolveMarkdownPath(path, rootURL: rootURL) {
        case .success(let url):
            target = url
        case .failure(let errorResult):
            return refusal(errorResult.text)
        }
        guard MemoryStore.isMemoryRelativePath(path) else {
            return refusal("Invalid path '\(path)': only memory files (<category>/<file>.md) can be updated. Use a path returned by search_memories.")
        }
        // Writing would replace a symbolic link with a regular file.
        let candidate = rootURL.appendingPathComponent(path, isDirectory: false)
        if (try? candidate.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
            let canonicalRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
            let realPath = String(target.path.dropFirst(canonicalRoot.count + 1))
            let advice = MemoryStore.isMemoryRelativePath(realPath)
                ? "Use the path of the real file, '\(realPath)'."
                : "Use search_memories to find the memory's real path."
            return refusal("Invalid path '\(path)': it is a symbolic link. \(advice)")
        }

        let language = environment.resolveLanguage()
        let retentionDays = environment.loadAppConfig()?.clampedTemporaryRetentionDays
            ?? MemoryImportancePolicy.defaultRetentionDays
        do {
            let taxonomy = try TaxonomyStore(rootDirectory: rootURL, fileManager: fileManager)
                .loadOrCreate(defaultLanguage: language)
            let outcome = try makeMemoryStore(rootURL: rootURL).updateMemoryFromAgentAndRebuildIndex(
                update,
                retentionDays: retentionDays,
                taxonomy: taxonomy,
                language: language
            )
            var lines: [String]
            if outcome.changedFields.isEmpty {
                lines = ["No changes: the memory already has this content.", "Path: \(outcome.relativePath)"]
            } else {
                lines = [
                    "Updated memory.",
                    "Path: \(outcome.relativePath)",
                    "Changed: \(outcome.changedFields.map(\.rawValue).joined(separator: ", "))",
                ]
                if outcome.keptPreviousVersion {
                    lines.append("Previous version kept; the user can restore it in Knot.")
                }
            }
            lines.append("Revision: \(outcome.revision)")
            if let indexError = outcome.indexError {
                lines.append("Warning: memory file was saved, but rebuilding INDEX.md/AGENTS.md failed: \(indexError.localizedDescription)")
            }
            return MCPToolResult(text: lines.joined(separator: "\n"))
        } catch MemoryTrashError.notFound {
            return refusal("Memory file not found at '\(path)'. Use search_memories to find its current path.")
        } catch let error as MemoryUpdateError {
            return refusal(error.localizedDescription)
        } catch let error as MemoryBodyEditError {
            return refusal(error.localizedDescription)
        } catch {
            return refusal("Failed to update '\(path)': \(error.localizedDescription).")
        }
    }

    /// Checks parameter names and types. What the change means for the file is checked by `MemoryStore`.
    private func parseUpdate(
        arguments: [String: JSONValue],
        actor: String
    ) -> Result<MemoryAgentUpdate, MCPToolResult> {
        let given = arguments.filter { !$0.value.isNull }
        let supported = Self.updateParameters.joined(separator: ", ")

        if given["category"] != nil {
            return .failure(refusal("update_memory cannot change the category; ask the user to do that in Knot. Remove 'category' and call again."))
        }
        let unknown = given.keys.filter { !Self.updateParameters.contains($0) }.sorted()
        if !unknown.isEmpty {
            return .failure(refusal("Unknown parameter(s): \(unknown.joined(separator: ", ")). Supported: \(supported)."))
        }
        for key in ["path", "append", "content", "title", "summary", "revision"] {
            if let value = given[key], value.stringValue == nil {
                return .failure(refusal("Parameter '\(key)' must be a string."))
            }
        }
        for key in ["append", "content"] {
            if let value = given[key]?.stringValue,
               value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .failure(refusal("Parameter '\(key)' is blank. Give the text, or leave the parameter out."))
            }
        }

        let path = given["path"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !path.isEmpty else {
            return .failure(refusal("Missing required string parameter 'path'. Pass a relative .md path from search_memories."))
        }

        var edits: [MemoryTextEdit] = []
        if let rawEdits = given["edits"] {
            guard let items = rawEdits.arrayValue else {
                return .failure(refusal("Parameter 'edits' must be an array of {old_text, new_text} objects."))
            }
            for (index, item) in items.enumerated() {
                guard let oldText = item["old_text"]?.stringValue,
                      let newText = item["new_text"]?.stringValue else {
                    return .failure(refusal("edits[\(index + 1)] must be an object with string 'old_text' and 'new_text' fields."))
                }
                edits.append(MemoryTextEdit(oldText: oldText, newText: newText))
            }
        }

        var tags: [String]?
        if let rawTags = given["tags"] {
            guard let items = rawTags.arrayValue, items.allSatisfy({ $0.stringValue != nil }) else {
                return .failure(refusal("Parameter 'tags' must be an array of strings."))
            }
            tags = items.compactMap(\.stringValue)
        }

        let importance: MemoryImportance?
        switch parseImportanceParameter(given["importance"]) {
        case .success(let parsed):
            importance = parsed
        case .failure(let errorResult):
            return .failure(refusal(errorResult.text))
        }

        let revision = given["revision"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let update = MemoryAgentUpdate(
            relativePath: path,
            edits: edits,
            append: given["append"]?.stringValue,
            content: given["content"]?.stringValue,
            title: given["title"]?.stringValue,
            tags: tags,
            summary: given["summary"]?.stringValue,
            importance: importance,
            expectedRevision: revision?.isEmpty == false ? revision : nil,
            actor: actor
        )
        guard !update.edits.isEmpty || update.append != nil || update.content != nil || update.title != nil
            || update.tags != nil || update.summary != nil || update.importance != nil else {
            return .failure(refusal("Nothing to change was given. Pass at least one of: edits, append, content, title, tags, summary, importance."))
        }
        return .success(update)
    }

    /// Every refused update ends the same way, so the caller knows the file is untouched.
    private func refusal(_ reason: String) -> MCPToolResult {
        let suffix = "Nothing was changed."
        return MCPToolResult(text: reason.hasSuffix(suffix) ? reason : "\(reason) \(suffix)", isError: true)
    }

    private func handleListCategories() -> MCPToolResult {
        let rootURL: URL
        switch resolveExistingRootDirectory() {
        case .success(let url):
            rootURL = url
        case .failure(let errorResult):
            return errorResult
        }

        let language = environment.resolveLanguage()
        do {
            let taxonomy = try TaxonomyStore(rootDirectory: rootURL, fileManager: fileManager)
                .loadOrCreate(defaultLanguage: language)
            let lines = taxonomy.categories.map { item -> String in
                let inboxTag = item.isInbox ? " [Inbox]" : ""
                if item.description.isEmpty {
                    return "- \(item.name)\(inboxTag)"
                }
                return "- \(item.name)\(inboxTag): \(item.description)"
            }
            return MCPToolResult(text: lines.joined(separator: "\n"), isError: false)
        } catch {
            return MCPToolResult(
                text: "Failed to load categories under \(rootURL.path): \(error.localizedDescription).",
                isError: true
            )
        }
    }

    // MARK: - Helpers

    // Returns a tool-level error result (not thrown) when the parameter is invalid.
    private func parseImportanceParameter(_ raw: JSONValue?) -> Result<MemoryImportance?, MCPToolResult> {
        guard let raw, !raw.isNull else {
            return .success(nil)
        }
        guard let impStr = raw.stringValue else {
            return .failure(MCPToolResult(
                text: "Parameter 'importance' must be a string ('high', 'normal', or 'low').",
                isError: true
            ))
        }
        let trimmed = impStr.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty {
            return .success(nil)
        }
        guard let parsed = MemoryImportance(rawValue: trimmed) else {
            return .failure(MCPToolResult(
                text: "Invalid parameter 'importance' ('\(impStr)'). Allowed values are 'high', 'normal', or 'low'.",
                isError: true
            ))
        }
        return .success(parsed)
    }

    private func makeMemoryStore(rootURL: URL) -> MemoryStore {
        MemoryStore(
            rootDirectory: rootURL,
            fileManager: fileManager,
            now: now,
            timeZone: timeZone,
            randomHex: randomHex
        )
    }

    private func resolveExistingRootDirectory() -> Result<URL, MCPToolResult> {
        guard let rootURL = environment.resolveRootDirectoryURL() else {
            return .failure(missingRootDirectoryResult())
        }
        let store = makeMemoryStore(rootURL: rootURL)
        guard store.libraryExists else {
            return .failure(MCPToolResult(
                text: "Memory folder not found at \(rootURL.path). It may have been moved or renamed; open Knot Settings and choose it again.",
                isError: true
            ))
        }
        return .success(rootURL)
    }

    private func missingRootDirectoryResult() -> MCPToolResult {
        MCPToolResult(
            text: "Memory root folder is not configured. Please open Knot Settings and select a memory folder first, or pass --root <path> / set the KNOT_ROOT environment variable.",
            isError: true
        )
    }

    private func describeLLMError(_ error: LLMError) -> String {
        switch error {
        case .invalidBaseURL:
            return "Invalid model API base URL in Knot Settings."
        case .missingModel:
            return "Model name is not configured in Knot Settings."
        case .timeout:
            return "Model request timed out."
        case .cancelled:
            return "Model request was cancelled."
        case .networkError(let detail):
            return "Model service unreachable (\(detail))."
        case .httpError(let statusCode, _):
            if statusCode == 401 || statusCode == 403 {
                return "Model endpoint requires authentication (HTTP \(statusCode)); knot-mcp does not read the macOS Keychain."
            }
            return "Model endpoint returned HTTP \(statusCode)."
        case .emptyResponse:
            return "Model returned an empty response."
        case .invalidJSON:
            return "Model response could not be parsed as valid JSON."
        case .outputTruncated:
            return "Model output was cut off (max_tokens reached)."
        case .emptyModelList:
            return "Model list is empty."
        }
    }
}

// Lets parameter parsers carry a ready-to-return tool error through `Result`.
extension MCPToolResult: Error {}
