import Foundation

/// Builds and maintains `INDEX.md` (full rebuild) and `AGENTS.md` (marker-bounded section).
public final class IndexBuilder: @unchecked Sendable {
    public static let beginMarker = "<!-- knot:begin -->"
    public static let endMarker = "<!-- knot:end -->"

    public let rootDirectory: URL
    private let fileManager: FileManager
    public let timeZone: TimeZone

    public init(
        rootDirectory: URL,
        fileManager: FileManager = .default,
        timeZone: TimeZone = .current
    ) {
        self.rootDirectory = rootDirectory
        self.fileManager = fileManager
        self.timeZone = timeZone
    }

    public var indexFileURL: URL {
        rootDirectory.appendingPathComponent("INDEX.md", isDirectory: false)
    }

    public var agentsFileURL: URL {
        rootDirectory.appendingPathComponent("AGENTS.md", isDirectory: false)
    }

    /// Rebuilds both `INDEX.md` and the managed block of `AGENTS.md` using preloaded entries.
    public func rebuildAll(
        entries: [StoredMemoryEntry],
        taxonomy: Taxonomy,
        language: ResolvedLanguage = .zhHans
    ) throws {
        try writeIndex(entries: entries, taxonomy: taxonomy, language: language)
        try updateAgentsFile(taxonomy: taxonomy, language: language)
    }

    /// Rebuilds both `INDEX.md` and the managed block of `AGENTS.md`.
    public func rebuildAll(
        store: MemoryStore,
        taxonomy: Taxonomy,
        language: ResolvedLanguage = .zhHans
    ) throws {
        let entries = try store.loadAllMemories()
        try rebuildAll(entries: entries, taxonomy: taxonomy, language: language)
    }

    public func writeIndex(
        entries: [StoredMemoryEntry],
        taxonomy: Taxonomy,
        language: ResolvedLanguage = .zhHans
    ) throws {
        try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        let content = renderIndex(entries: entries, taxonomy: taxonomy, language: language)
        if fileManager.fileExists(atPath: indexFileURL.path),
           let existing = try? String(contentsOf: indexFileURL, encoding: .utf8),
           existing == content {
            return
        }
        try content.write(to: indexFileURL, atomically: true, encoding: .utf8)
    }

    public func updateAgentsFile(
        taxonomy: Taxonomy,
        language: ResolvedLanguage = .zhHans
    ) throws {
        try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        let existing: String?
        if fileManager.fileExists(atPath: agentsFileURL.path) {
            existing = try String(contentsOf: agentsFileURL, encoding: .utf8)
        } else {
            existing = nil
        }
        let managed = renderAgentsManagedBlock(taxonomy: taxonomy, language: language)
        let merged = Self.mergeAgentsContent(existing: existing, managedBlock: managed)
        if existing == merged {
            return
        }
        try merged.write(to: agentsFileURL, atomically: true, encoding: .utf8)
    }

    // MARK: - Pure Rendering

    /// Renders `INDEX.md`: grouped by category (taxonomy order first), newest to oldest within each group.
    public func renderIndex(
        entries: [StoredMemoryEntry],
        taxonomy: Taxonomy,
        language: ResolvedLanguage = .zhHans
    ) -> String {
        var lines: [String] = ["# \(L10n.indexHeading.text(language))", ""]

        if entries.isEmpty {
            lines.append(L10n.indexEmptyPlaceholder.text(language))
            return lines.joined(separator: "\n") + "\n"
        }

        var grouped: [String: [StoredMemoryEntry]] = [:]
        for entry in entries {
            let groupKey = entry.categoryFolder
            grouped[groupKey, default: []].append(entry)
        }

        // Order categories: registered taxonomy order first, then any extra folders alphabetically.
        var orderedCategories: [String] = []
        var seen: Set<String> = []
        for cat in taxonomy.categories {
            if grouped[cat.name] != nil {
                orderedCategories.append(cat.name)
                seen.insert(cat.name)
            }
        }
        for folder in grouped.keys.sorted() where !seen.contains(folder) {
            orderedCategories.append(folder)
        }

        let importantEntries = entries
            .filter { $0.note.importance == .high }
            .sorted { lhs, rhs in
                if lhs.note.created != rhs.note.created {
                    return lhs.note.created > rhs.note.created
                }
                return lhs.relativePath > rhs.relativePath
            }
            .prefix(20)

        if !importantEntries.isEmpty {
            lines.append("## \(L10n.indexImportantHeading.text(language))")
            lines.append("")
            for item in importantEntries {
                lines.append(renderIndexRow(for: item, language: language))
            }
            lines.append("")
        }

        for category in orderedCategories {
            guard let items = grouped[category], !items.isEmpty else { continue }
            lines.append("## \(category)")
            lines.append("")

            let sortedItems = items.sorted { lhs, rhs in
                if lhs.note.created != rhs.note.created {
                    return lhs.note.created > rhs.note.created
                }
                return lhs.relativePath > rhs.relativePath
            }

            for item in sortedItems {
                lines.append(renderIndexRow(for: item, language: language))
            }

            lines.append("")
        }

        return lines.joined(separator: "\n")
    }

    private func renderIndexRow(
        for item: StoredMemoryEntry,
        language: ResolvedLanguage
    ) -> String {
        let dateText = FrontMatterCodec.formatLocalDate(item.note.created, timeZone: timeZone)
        let linkPath = AttachmentLinks.encodePath(item.relativePath)
        let safeTitle = item.note.title
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let escapedTitle = AttachmentLinks.escapeLinkText(safeTitle)
        let displayTitle = item.note.importance == .high ? "★ \(escapedTitle)" : escapedTitle

        var row = "- \(dateText) [\(displayTitle)](\(linkPath))"

        if !item.note.tags.isEmpty {
            let tagsText = item.note.tags.map { "#\($0)" }.joined(separator: " ")
            row += " \(tagsText)"
        }

        let summaryText = item.note.summary
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !summaryText.isEmpty {
            row += " — \(summaryText)"
        }

        if item.note.importance == .low {
            if let expires = item.note.expires?.trimmingCharacters(in: .whitespacesAndNewlines), !expires.isEmpty {
                row += L10n.indexTemporaryExpiresSuffix.formatted(language, expires)
            } else {
                row += L10n.indexTemporarySuffix.text(language)
            }
        }

        return row
    }

    public func renderAgentsManagedBlock(
        taxonomy: Taxonomy,
        language: ResolvedLanguage = .zhHans
    ) -> String {
        let categoryList = taxonomy.categories.map { item -> String in
            if item.description.isEmpty {
                return "- `\(item.name)/`"
            }
            return "- `\(item.name)/`：\(item.description)"
        }.joined(separator: "\n")

        let heading = L10n.agentsHeading.text(language)
        return """
        # \(heading)

        ## 这是什么
        本目录由「结绳（Knot）」维护，用于存放用户的个人记忆。每条记忆对应一个独立的 Markdown 文件，按类目存放在各自的子目录中。

        ## 目录结构
        - `INDEX.md`：全部记忆的总目录，按类目分组、按时间从新到旧排列。
        - `.knot/taxonomy.json`：类目表（名称与说明）。
        - `assets/YYYY-MM/`：记忆附带的图片或文件附件。
        - `<类目>/标题.md`：单条记忆文件。

        当前类目：
        \(categoryList)

        ## Frontmatter 字段说明
        - `id`：唯一标识（如 `knot-20261215-142301-7f3a`）
        - `title`：记忆标题
        - `category`：所属类目（与所在子目录名一致）
        - `tags`：标签列表
        - `summary`：一句话摘要（供 `INDEX.md` 快速检索）
        - `created` / `updated`：创建与更新时间（ISO 8601）
        - `status`：`organized` 表示已由 AI 整理并经用户确认；`raw` 表示原样保存、未经 AI 整理
        - `model`：参与整理的模型名称（`raw` 记录可为空）
        - `source`：来源：`knot`，或写入它的 Agent 名称（如 `claude-code`）
        - `importance`：重要程度，取值为 `high`（重要记忆）、`normal`（普通记忆，默认）或 `low`（临时记忆）
        - `expires`：临时记忆的到期日期（`YYYY-MM-DD`，仅 `importance: low` 时存在）

        ## 两步查找法（推荐）
        1. **先定位**：先读取 `INDEX.md`，按类目、标题、标签和摘要筛选候选文件；或直接对各子目录的 frontmatter（`tags`/`title`/`category`）做关键词检索。
        2. **再细读**：只打开命中的具体 Markdown 文件（同时留意文末 `## 原始记录` / `## Original Record` 中的原话与问答），避免一次性扫描全部文件浪费上下文。
        3. **参考优先级**：优先参考 `INDEX.md` 顶部的 `★ 重要记忆` 与 `importance: high` 条目；不要把 `importance: low` 的临时记忆当作长期事实；忽略 `.knot/archive/`（那里是到期归档的临时记忆）和 `.knot/history/`（记忆的旧版）。

        ## 权限约束
        - **默认只读**：外部 AI Agent 对本记忆库默认只有只读权限。除非用户明确指令，禁止新建、修改、重命名或删除此目录下的任何记忆文件或索引文件。
        - **新增记忆**：已接入 knot-mcp 的 Agent 需要新增记忆时，用 knot-mcp 的 `remember` 工具，不要直接新建文件；未接入的仍按默认只读处理。
        - **修改记忆**：用户要求修改、补充或勾掉某条记忆里的内容时，已接入 knot-mcp 的 Agent 用 `update_memory` 工具，不要直接改文件；它会留旧版，用户能在结绳里恢复。用户没有要求就不要改，唯一的例外是更正自己在同一次会话里刚存的记忆。`## 原始记录` 是用户原话，不要改。

        ---

        **English Summary**: This directory is a personal memory vault maintained by Knot. Each memory is a standalone Markdown file organized into category subfolders with YAML frontmatter (`id`, `title`, `category`, `tags`, `summary`, `created`, `updated`, `status`, `model`, `source`, `importance`, `expires`). Use a two-step lookup: read `INDEX.md` (or grep frontmatter) first, then open only matching notes (including the `## Original Record` / `## 原始记录` section). Note `status` (`organized` vs `raw`). Prioritize `★ Important` (`importance: high`) notes, do not treat temporary notes (`importance: low`, with `expires`) as long-term facts, and ignore `.knot/archive/` (archived expired temporary memories) and `.knot/history/` (previous versions of memories). Treat this directory as **read-only by default** unless the user explicitly asks you to modify it. Agents connected to knot-mcp should use its `remember` tool to add new memories rather than creating files directly. When the user asks to change, extend or tick off something in a memory, use `update_memory` instead of editing the file; it keeps the previous version, which the user can restore in Knot. Do not change memories unasked, except to correct one you saved earlier in the same conversation, and leave `## Original Record` / `## 原始记录` (the user's own words) as it is. Agents without knot-mcp remain read-only by default.
        """
    }

    /// Replaces only the region between `<!-- knot:begin -->` and `<!-- knot:end -->`.
    /// Preserves all user content outside the markers, or creates the block if absent.
    public static func mergeAgentsContent(existing: String?, managedBlock: String) -> String {
        let wrapped = "\(beginMarker)\n\(managedBlock)\n\(endMarker)"

        guard let existing, !existing.isEmpty else {
            return wrapped + "\n"
        }

        var searchStart = existing.startIndex
        while searchStart < existing.endIndex,
              let endRange = existing.range(of: endMarker, range: searchStart..<existing.endIndex) {
            if let beginRange = existing.range(
                of: beginMarker,
                options: .backwards,
                range: existing.startIndex..<endRange.lowerBound
            ) {
                let prefix = existing[..<beginRange.lowerBound]
                let suffix = existing[endRange.upperBound...]
                return String(prefix) + wrapped + String(suffix)
            }
            searchStart = endRange.upperBound
        }

        // Existing file has no valid marker pair: preserve everything and append managed block.
        if existing.hasSuffix("\n\n") {
            return existing + wrapped + "\n"
        } else if existing.hasSuffix("\n") {
            return existing + "\n" + wrapped + "\n"
        } else {
            return existing + "\n\n" + wrapped + "\n"
        }
    }
}
