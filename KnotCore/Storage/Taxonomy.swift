import Foundation

public enum TaxonomyError: Error, Equatable, Sendable {
    case invalidName
    case duplicateCategory(String)
    case limitExceeded(max: Int)
    case cannotRemoveInbox
    case categoryNotFound(String)
    case unreadable(String)
}

public struct CategoryItem: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String { name }
    public var name: String
    public var description: String
    public var isInbox: Bool

    public init(name: String, description: String, isInbox: Bool = false) {
        self.name = name
        self.description = description
        self.isInbox = isInbox
    }

    private enum CodingKeys: String, CodingKey {
        case name
        case description
        case isInbox
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try container.decode(String.self, forKey: .name)
        self.description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.isInbox = try container.decodeIfPresent(Bool.self, forKey: .isInbox) ?? false
    }
}

/// Manages the registered category taxonomy stored in `.knot/taxonomy.json`.
public struct Taxonomy: Codable, Equatable, Sendable {
    public static let maxCategories = 15

    public var categories: [CategoryItem]

    public init(categories: [CategoryItem]) {
        self.categories = categories
    }

    public static func defaultTaxonomy(for language: ResolvedLanguage) -> Taxonomy {
        switch language {
        case .zhHans:
            return Taxonomy(categories: [
                CategoryItem(name: L10n.categoryWork.rawValue, description: "日常工作事项、项目推进、会议与协作记录"),
                CategoryItem(name: L10n.categoryResearch.rawValue, description: "技术方案、架构设计、实验与开发笔记"),
                CategoryItem(name: L10n.categoryGotchas.rawValue, description: "问题排查、报错根因与避坑经验"),
                CategoryItem(name: L10n.categoryIdeas.rawValue, description: "灵感、待验证的想法与思考片段"),
                CategoryItem(name: L10n.categoryReference.rawValue, description: "工具用法、命令、链接与速查资料"),
                CategoryItem(name: L10n.categoryLife.rawValue, description: "个人事务、日程提醒与日常生活记录"),
                CategoryItem(name: L10n.categoryInbox.rawValue, description: "暂时无法归类或待后续整理的内容", isInbox: true),
            ])
        case .en:
            return Taxonomy(categories: [
                CategoryItem(name: L10n.categoryWork.englishText, description: "Daily work tasks, projects, meetings, and collaboration notes"),
                CategoryItem(name: L10n.categoryResearch.englishText, description: "Technical designs, architecture, experiments, and engineering notes"),
                CategoryItem(name: L10n.categoryGotchas.englishText, description: "Troubleshooting, root causes, and lessons learned"),
                CategoryItem(name: L10n.categoryIdeas.englishText, description: "Insights, hypotheses, and rough thoughts"),
                CategoryItem(name: L10n.categoryReference.englishText, description: "Tools, commands, links, and quick-lookup material"),
                CategoryItem(name: L10n.categoryLife.englishText, description: "Personal errands, schedules, and everyday notes"),
                CategoryItem(name: L10n.categoryInbox.englishText, description: "Uncategorized items or notes awaiting triage", isInbox: true),
            ])
        }
    }

    public var inboxName: String {
        if let marked = categories.first(where: { $0.isInbox }) {
            return marked.name
        }
        if let fallback = categories.first(where: {
            $0.name == L10n.categoryInbox.rawValue || $0.name.lowercased() == "inbox"
        }) {
            return fallback.name
        }
        return categories.last?.name ?? L10n.categoryInbox.rawValue
    }

    public var categoryNames: [String] {
        categories.map(\.name)
    }

    public func contains(name: String) -> Bool {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return false }
        return categories.contains { $0.name.lowercased() == normalized }
    }

    /// Resolves a proposed category to an existing registered category, falling back to Inbox.
    public func resolveCategory(_ proposed: String?) -> String {
        guard let raw = proposed?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return inboxName
        }
        if let exact = categories.first(where: { $0.name == raw }) {
            return exact.name
        }
        let lower = raw.lowercased()
        if let insensitive = categories.first(where: { $0.name.lowercased() == lower }) {
            return insensitive.name
        }
        return inboxName
    }

    public mutating func addCategory(name: String, description: String = "") throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidCategoryName(trimmed) else {
            throw TaxonomyError.invalidName
        }
        if contains(name: trimmed) {
            throw TaxonomyError.duplicateCategory(trimmed)
        }
        if categories.count >= Self.maxCategories {
            throw TaxonomyError.limitExceeded(max: Self.maxCategories)
        }

        let item = CategoryItem(
            name: trimmed,
            description: description.trimmingCharacters(in: .whitespacesAndNewlines),
            isInbox: false
        )
        if let inboxIndex = categories.firstIndex(where: { $0.isInbox }) {
            categories.insert(item, at: inboxIndex)
        } else {
            categories.append(item)
        }
    }

    public mutating func removeCategory(name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = categories.firstIndex(where: { $0.name == trimmed }) else {
            throw TaxonomyError.categoryNotFound(trimmed)
        }
        if categories[index].isInbox || categories[index].name == inboxName {
            throw TaxonomyError.cannotRemoveInbox
        }
        categories.remove(at: index)
    }

    public mutating func updateDescription(for name: String, description: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = categories.firstIndex(where: { $0.name == trimmed }) else {
            throw TaxonomyError.categoryNotFound(trimmed)
        }
        categories[index].description = description.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func isValidCategoryName(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        if name == "." || name == ".." || name.hasPrefix(".") {
            return false
        }
        if name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "assets" {
            return false
        }
        let forbidden: [Character] = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|", "\n", "\r", "\0"]
        return !name.contains(where: { forbidden.contains($0) })
    }
}

/// Persists and loads `.knot/taxonomy.json` under the memory root directory.
public final class TaxonomyStore: @unchecked Sendable {
    public let rootDirectory: URL
    private let fileManager: FileManager

    public init(rootDirectory: URL, fileManager: FileManager = .default) {
        self.rootDirectory = rootDirectory
        self.fileManager = fileManager
    }

    public var taxonomyFileURL: URL {
        rootDirectory
            .appendingPathComponent(".knot", isDirectory: true)
            .appendingPathComponent("taxonomy.json", isDirectory: false)
    }

    public func loadOrCreate(defaultLanguage: ResolvedLanguage = .zhHans) throws -> Taxonomy {
        if fileManager.fileExists(atPath: taxonomyFileURL.path) {
            let loaded: Taxonomy
            do {
                let data = try Data(contentsOf: taxonomyFileURL)
                let decoder = JSONDecoder()
                loaded = try decoder.decode(Taxonomy.self, from: data)
            } catch {
                throw TaxonomyError.unreadable(error.localizedDescription)
            }
            if !loaded.categories.isEmpty {
                return loaded
            }
        }

        let created = Taxonomy.defaultTaxonomy(for: defaultLanguage)
        try save(created)
        return created
    }

    /// Reads the latest taxonomy from disk, applies `mutate`, and saves, all under the library lock.
    /// Throws `TaxonomyError.unreadable` instead of overwriting when an existing file can't be decoded.
    public func update(
        defaultLanguage: ResolvedLanguage = .zhHans,
        _ mutate: (inout Taxonomy) throws -> Void
    ) throws -> Taxonomy {
        let lock = KnotFileLock(rootDirectory: rootDirectory, fileManager: fileManager)
        return try lock.withLock {
            var taxonomy: Taxonomy
            if fileManager.fileExists(atPath: taxonomyFileURL.path) {
                let loaded: Taxonomy
                do {
                    let data = try Data(contentsOf: taxonomyFileURL)
                    let decoder = JSONDecoder()
                    loaded = try decoder.decode(Taxonomy.self, from: data)
                } catch {
                    throw TaxonomyError.unreadable(error.localizedDescription)
                }
                taxonomy = loaded.categories.isEmpty
                    ? Taxonomy.defaultTaxonomy(for: defaultLanguage)
                    : loaded
            } else {
                taxonomy = Taxonomy.defaultTaxonomy(for: defaultLanguage)
            }

            try mutate(&taxonomy)
            try save(taxonomy)
            return taxonomy
        }
    }

    public func save(_ taxonomy: Taxonomy) throws {
        let metaDir = taxonomyFileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: metaDir, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(taxonomy)
        try data.write(to: taxonomyFileURL, options: .atomic)
    }
}
