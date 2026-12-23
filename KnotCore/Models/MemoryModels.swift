import Foundation

public enum MemoryStatus: String, Codable, Equatable, Sendable {
    case organized
    case raw
}

public enum MemoryImportance: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case high
    case normal
    case low

    public init(frontMatterValue: String?) {
        guard let raw = frontMatterValue?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
              let parsed = MemoryImportance(rawValue: raw) else {
            self = .normal
            return
        }
        self = parsed
    }

    public var sortRank: Int {
        switch self {
        case .high: return 2
        case .normal: return 1
        case .low: return 0
        }
    }

    public var searchMultiplierPercent: Int {
        switch self {
        case .high: return 150
        case .normal: return 100
        case .low: return 70
        }
    }

    public func clamped(allowTemporary: Bool) -> MemoryImportance {
        if !allowTemporary && self == .low {
            return .normal
        }
        return self
    }
}

public struct GrillQuestion: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let prompt: String

    public init(id: String, prompt: String) {
        self.id = id
        self.prompt = prompt
    }
}

public struct QATurn: Codable, Equatable, Hashable, Sendable {
    public let question: String
    public let answer: String

    public init(question: String, answer: String) {
        self.question = question
        self.answer = answer
    }
}

public struct AttachmentRef: Codable, Equatable, Hashable, Sendable {
    /// Relative path under the memory root directory (e.g. `assets/2026-12/photo.png`).
    public let relativePath: String
    public let originalFilename: String
    /// The follow-up question this file answers.
    public var questionID: String?

    public init(relativePath: String, originalFilename: String, questionID: String? = nil) {
        self.relativePath = relativePath
        self.originalFilename = originalFilename
        self.questionID = questionID
    }

    public var isImage: Bool {
        let ext = (originalFilename as NSString).pathExtension.lowercased()
        return ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp"].contains(ext)
    }
}

/// Editable draft produced by the LLM or fallback builder before saving to disk.
public struct MemoryDraft: Codable, Equatable, Sendable {
    public var title: String
    public var category: String
    public var suggestedNewCategory: String?
    public var tags: [String]
    public var summary: String
    public var body: String
    public var rawInput: String
    public var qaHistory: [QATurn]
    public var status: MemoryStatus
    public var model: String?
    public var attachments: [AttachmentRef]
    public var importance: MemoryImportance

    public init(
        title: String,
        category: String,
        suggestedNewCategory: String? = nil,
        tags: [String] = [],
        summary: String = "",
        body: String,
        rawInput: String,
        qaHistory: [QATurn] = [],
        status: MemoryStatus = .organized,
        model: String? = nil,
        attachments: [AttachmentRef] = [],
        importance: MemoryImportance = .normal
    ) {
        self.title = title
        self.category = category
        self.suggestedNewCategory = suggestedNewCategory
        self.tags = tags
        self.summary = summary
        self.body = body
        self.rawInput = rawInput
        self.qaHistory = qaHistory
        self.status = status
        self.model = model
        self.attachments = attachments
        self.importance = importance
    }

    private enum CodingKeys: String, CodingKey {
        case title
        case category
        case suggestedNewCategory
        case tags
        case summary
        case body
        case rawInput
        case qaHistory
        case status
        case model
        case attachments
        case importance
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try container.decode(String.self, forKey: .title)
        self.category = try container.decode(String.self, forKey: .category)
        self.suggestedNewCategory = try container.decodeIfPresent(String.self, forKey: .suggestedNewCategory)
        self.tags = try container.decode([String].self, forKey: .tags)
        self.summary = try container.decode(String.self, forKey: .summary)
        self.body = try container.decode(String.self, forKey: .body)
        self.rawInput = try container.decode(String.self, forKey: .rawInput)
        self.qaHistory = try container.decode([QATurn].self, forKey: .qaHistory)
        self.status = try container.decode(MemoryStatus.self, forKey: .status)
        self.model = try container.decodeIfPresent(String.self, forKey: .model)
        self.attachments = try container.decode([AttachmentRef].self, forKey: .attachments)
        self.importance = (try? container.decodeIfPresent(MemoryImportance.self, forKey: .importance)) ?? .normal
    }
}

/// Persisted Markdown memory note with YAML frontmatter and body content.
public struct MemoryNote: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var category: String
    public var tags: [String]
    public var summary: String
    public var created: Date
    public var updated: Date
    public var status: MemoryStatus
    public var model: String?
    public var source: String
    public var body: String
    /// Preserves unknown scalar frontmatter fields added by manual editing.
    public var extraFields: [String: String]

    public init(
        id: String,
        title: String,
        category: String,
        tags: [String] = [],
        summary: String = "",
        created: Date,
        updated: Date? = nil,
        status: MemoryStatus = .organized,
        model: String? = nil,
        source: String = "knot",
        body: String = "",
        extraFields: [String: String] = [:]
    ) {
        self.id = id
        self.title = title
        self.category = category
        self.tags = tags
        self.summary = summary
        self.created = created
        self.updated = updated ?? created
        self.status = status
        self.model = model
        self.source = source
        self.body = body
        self.extraFields = extraFields
    }
}

public extension MemoryNote {
    var importance: MemoryImportance {
        get { MemoryImportance(frontMatterValue: extraFields["importance"]) }
        set { extraFields["importance"] = newValue.rawValue }
    }

    var expires: String? {
        get { extraFields["expires"] }
        set {
            if let value = newValue {
                extraFields["expires"] = value
            } else {
                extraFields.removeValue(forKey: "expires")
            }
        }
    }
}
