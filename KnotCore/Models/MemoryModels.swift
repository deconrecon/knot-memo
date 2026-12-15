import Foundation

public enum MemoryStatus: String, Codable, Equatable, Sendable {
    case organized
    case raw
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

    public init(relativePath: String, originalFilename: String) {
        self.relativePath = relativePath
        self.originalFilename = originalFilename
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
        attachments: [AttachmentRef] = []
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
