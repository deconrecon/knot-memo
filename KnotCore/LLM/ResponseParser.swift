import Foundation

public struct DraftPayload: Equatable, Sendable {
    public let title: String
    public let category: String
    public let suggestedNewCategory: String?
    public let tags: [String]
    public let summary: String
    public let body: String
    public let importance: MemoryImportance

    public init(
        title: String,
        category: String,
        suggestedNewCategory: String? = nil,
        tags: [String] = [],
        summary: String = "",
        body: String = "",
        importance: MemoryImportance = .normal
    ) {
        self.title = title
        self.category = category
        self.suggestedNewCategory = suggestedNewCategory
        self.tags = tags
        self.summary = summary
        self.body = body
        self.importance = importance
    }
}

public enum LLMResponseAction: Equatable, Sendable {
    case ask(questions: [String])
    case draft(DraftPayload)
}

public struct SupplementResult: Equatable, Sendable {
    public let body: String
    public let summary: String

    public init(body: String, summary: String = "") {
        self.body = body
        self.summary = summary
    }
}

/// Fault-tolerant parser for OpenAI-compatible chat completion JSON responses.
public enum ResponseParser {
    /// Extracts assistant text from an OpenAI chat completion payload (`content`, falling back to
    /// `reasoning_content` / `reasoning`) and parses it into an `LLMResponseAction`.
    public static func parseChatCompletionResponse(
        _ data: Data,
        maxQuestions: Int = 3
    ) throws -> LLMResponseAction {
        let rawText = try extractAssistantText(from: data)
        return try parseModelText(rawText, maxQuestions: maxQuestions)
    }

    /// Extracts assistant text from an OpenAI chat completion payload and parses it into a `SupplementResult`.
    public static func parseSupplementResponse(_ data: Data) throws -> SupplementResult {
        let rawText = try extractAssistantText(from: data)
        return try parseSupplementModelText(rawText)
    }

    /// Parses raw model output for a supplement merge request into a `SupplementResult`.
    /// Throws `LLMError.invalidJSON` if no valid object with a non-empty `body` is found.
    public static func parseSupplementModelText(_ rawText: String) throws -> SupplementResult {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LLMError.emptyResponse
        }

        let strippedThink = stripThinkBlocks(trimmed)
        let primaryText = stripCodeFenceLines(strippedThink)

        if let result = tryParseSupplementCandidates(from: primaryText) {
            return result
        }

        if strippedThink != trimmed {
            let fallbackText = stripCodeFenceLines(trimmed)
            if let result = tryParseSupplementCandidates(from: fallbackText) {
                return result
            }
        }

        throw LLMError.invalidJSON(rawOutput: rawText)
    }

    /// Parses OpenAI-compatible `{"data":[{"id":"..."}]}` or `{"models":[{"id":"..."}|{"name":"..."}]}`
    /// model list payloads, returning trimmed, deduplicated names sorted with `localizedStandardCompare`.
    public static func parseModelListResponse(_ data: Data) throws -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let preview = String(data: data, encoding: .utf8) ?? ""
            throw LLMError.invalidJSON(rawOutput: preview)
        }

        let rawItems: [Any]
        if let dataArray = root["data"] as? [Any] {
            rawItems = dataArray
        } else if let modelsArray = root["models"] as? [Any] {
            rawItems = modelsArray
        } else {
            let preview = String(data: data, encoding: .utf8) ?? ""
            throw LLMError.invalidJSON(rawOutput: preview)
        }

        var seen: Set<String> = []
        var models: [String] = []
        for item in rawItems {
            guard let dict = item as? [String: Any] else { continue }
            let candidate: String?
            if let id = dict["id"] as? String {
                let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    candidate = trimmed
                } else if let name = dict["name"] as? String {
                    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    candidate = trimmedName.isEmpty ? nil : trimmedName
                } else {
                    candidate = nil
                }
            } else if let name = dict["name"] as? String {
                let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                candidate = trimmedName.isEmpty ? nil : trimmedName
            } else {
                candidate = nil
            }

            if let value = candidate, !seen.contains(value) {
                seen.insert(value)
                models.append(value)
            }
        }

        guard !models.isEmpty else {
            throw LLMError.emptyModelList
        }

        return models.sorted { lhs, rhs in
            let order = lhs.localizedStandardCompare(rhs)
            if order != .orderedSame {
                return order == .orderedAscending
            }
            return lhs < rhs
        }
    }

    public static func extractAssistantText(from data: Data) throws -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any] else {
            let preview = String(data: data, encoding: .utf8) ?? ""
            throw LLMError.invalidJSON(rawOutput: preview)
        }

        if let content = message["content"] as? String,
           !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return content
        }
        if let reasoningContent = message["reasoning_content"] as? String,
           !reasoningContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return reasoningContent
        }
        if let reasoning = message["reasoning"] as? String,
           !reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return reasoning
        }
        throw LLMError.emptyResponse
    }

    /// Parses raw model output with full fault tolerance:
    /// strips `<think>...</think>` (including unclosed), removes code fences, extracts top-level
    /// `{...}` with string-escape-aware brace balancing, removes trailing commas, and fills defaults.
    public static func parseModelText(
        _ rawText: String,
        maxQuestions: Int = 3
    ) throws -> LLMResponseAction {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LLMError.emptyResponse
        }

        let strippedThink = stripThinkBlocks(trimmed)
        let primaryText = stripCodeFenceLines(strippedThink)

        if let action = tryParseCandidates(from: primaryText, maxQuestions: maxQuestions) {
            return action
        }

        // Fallback: if an unclosed `<think>` swallowed the JSON object, try scanning raw text.
        if strippedThink != trimmed {
            let fallbackText = stripCodeFenceLines(trimmed)
            if let action = tryParseCandidates(from: fallbackText, maxQuestions: maxQuestions) {
                return action
            }
        }

        throw LLMError.invalidJSON(rawOutput: rawText)
    }

    // MARK: - Cleaning & Extraction Helpers

    static func stripThinkBlocks(_ text: String) -> String {
        var result = text

        // Remove all complete <think>...</think> blocks (case-insensitive).
        while let openRange = result.range(of: "<think>", options: .caseInsensitive) {
            if let closeRange = result.range(
                of: "</think>",
                options: .caseInsensitive,
                range: openRange.upperBound..<result.endIndex
            ) {
                result.removeSubrange(openRange.lowerBound..<closeRange.upperBound)
            } else {
                // Unclosed <think>: remove from <think> to end.
                result.removeSubrange(openRange.lowerBound..<result.endIndex)
                break
            }
        }

        // Handle stray closing </think> with no opening tag.
        if let orphanClose = result.range(of: "</think>", options: .caseInsensitive) {
            result.removeSubrange(result.startIndex..<orphanClose.upperBound)
        }

        return result
    }

    static func stripCodeFenceLines(_ text: String) -> String {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        let kept = lines.filter { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("```") else { return true }
            let afterTicks = t.dropFirst(3)
            // Fence delimiter line: only ``` followed by optional language token without spaces/braces.
            return afterTicks.contains("{") || afterTicks.contains("}") || afterTicks.contains("\"")
        }
        return kept.joined(separator: "\n")
    }

    static func extractTopLevelJSONObjects(from text: String) -> [String] {
        let scalars = Array(text.unicodeScalars)
        var objects: [String] = []

        var depth = 0
        var inString = false
        var escaped = false
        var startIndex: Int?

        for i in 0..<scalars.count {
            let sc = scalars[i]
            if depth == 0 {
                if sc == "{" {
                    depth = 1
                    startIndex = i
                    inString = false
                    escaped = false
                }
                continue
            }

            if inString {
                if escaped {
                    escaped = false
                } else if sc == "\\" {
                    escaped = true
                } else if sc == "\"" {
                    inString = false
                }
            } else {
                if sc == "\"" {
                    inString = true
                } else if sc == "{" {
                    depth += 1
                } else if sc == "}" {
                    depth -= 1
                    if depth == 0, let start = startIndex {
                        let slice = String(String.UnicodeScalarView(scalars[start...i]))
                        objects.append(slice)
                        startIndex = nil
                    }
                }
            }
        }

        return objects
    }

    static func removeTrailingCommas(in json: String) -> String {
        let scalars = Array(json.unicodeScalars)
        var out = String.UnicodeScalarView()
        out.reserveCapacity(scalars.count)

        var inString = false
        var escaped = false

        var i = 0
        while i < scalars.count {
            let sc = scalars[i]
            if inString {
                out.append(sc)
                if escaped {
                    escaped = false
                } else if sc == "\\" {
                    escaped = true
                } else if sc == "\"" {
                    inString = false
                }
                i += 1
                continue
            }

            if sc == "\"" {
                inString = true
                out.append(sc)
                i += 1
                continue
            }

            if sc == "," {
                var lookahead = i + 1
                while lookahead < scalars.count {
                    let next = scalars[lookahead]
                    if next == " " || next == "\t" || next == "\n" || next == "\r" {
                        lookahead += 1
                    } else {
                        break
                    }
                }
                if lookahead < scalars.count && (scalars[lookahead] == "}" || scalars[lookahead] == "]") {
                    i += 1
                    continue
                }
            }

            out.append(sc)
            i += 1
        }

        return String(out)
    }

    // MARK: - Decoding

    private static func tryParseCandidates(from text: String, maxQuestions: Int) -> LLMResponseAction? {
        let candidates = extractTopLevelJSONObjects(from: text)
        for candidate in candidates {
            let cleaned = removeTrailingCommas(in: candidate)
            guard let data = cleaned.data(using: .utf8),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            if let action = decodeAction(from: dict, maxQuestions: maxQuestions) {
                return action
            }
        }
        return nil
    }

    private static func tryParseSupplementCandidates(from text: String) -> SupplementResult? {
        let candidates = extractTopLevelJSONObjects(from: text)
        for candidate in candidates {
            let cleaned = removeTrailingCommas(in: candidate)
            guard let data = cleaned.data(using: .utf8),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            let body = stringValue(dict["body"])
            guard !body.isEmpty else {
                continue
            }
            let summary = stringValue(dict["summary"])
            return SupplementResult(body: body, summary: summary)
        }
        return nil
    }

    private static func decodeAction(from dict: [String: Any], maxQuestions: Int) -> LLMResponseAction? {
        let rawAction = (dict["action"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        if rawAction == "ask" {
            let questions = extractQuestions(from: dict["questions"], limit: maxQuestions)
            guard !questions.isEmpty else { return nil }
            return .ask(questions: questions)
        }

        if rawAction == "draft" {
            return .draft(decodeDraftPayload(from: dict))
        }

        // Tolerate missing `action` if structure unambiguously identifies ask or draft.
        if rawAction == nil || rawAction?.isEmpty == true {
            let questions = extractQuestions(from: dict["questions"], limit: maxQuestions)
            if !questions.isEmpty {
                return .ask(questions: questions)
            }
            if dict["title"] != nil || dict["body"] != nil || dict["summary"] != nil {
                return .draft(decodeDraftPayload(from: dict))
            }
        }

        return nil
    }

    private static func extractQuestions(from raw: Any?, limit: Int) -> [String] {
        let cap = max(1, limit)
        var collected: [String] = []

        if let strings = raw as? [String] {
            collected = strings
        } else if let items = raw as? [Any] {
            for item in items {
                if let s = item as? String {
                    collected.append(s)
                } else if let obj = item as? [String: Any] {
                    if let q = obj["question"] as? String {
                        collected.append(q)
                    } else if let t = obj["text"] as? String {
                        collected.append(t)
                    } else if let p = obj["prompt"] as? String {
                        collected.append(p)
                    }
                }
            }
        } else if let single = raw as? String {
            collected = [single]
        }

        let cleaned = collected
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        return Array(cleaned.prefix(cap))
    }

    private static func decodeDraftPayload(from dict: [String: Any]) -> DraftPayload {
        let title = stringValue(dict["title"])
        let category = stringValue(dict["category"])

        let suggestedRaw = stringValue(dict["suggested_new_category"])
        let suggestedNewCategory: String? = (suggestedRaw.isEmpty || suggestedRaw.lowercased() == "null")
            ? nil
            : suggestedRaw

        let tags = extractTags(from: dict["tags"])
        let summary = stringValue(dict["summary"])
        let body = stringValue(dict["body"])
        let importance = MemoryImportance(frontMatterValue: dict["importance"] as? String)

        return DraftPayload(
            title: title,
            category: category,
            suggestedNewCategory: suggestedNewCategory,
            tags: tags,
            summary: summary,
            body: body,
            importance: importance
        )
    }

    private static func stringValue(_ raw: Any?) -> String {
        guard let raw, !(raw is NSNull) else { return "" }
        if let s = raw as? String {
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    private static func extractTags(from raw: Any?) -> [String] {
        var candidates: [String] = []
        if let list = raw as? [String] {
            candidates = list
        } else if let list = raw as? [Any] {
            candidates = list.compactMap { $0 as? String }
        } else if let single = raw as? String {
            candidates = single
                .replacingOccurrences(of: "，", with: ",")
                .components(separatedBy: ",")
        }

        var seen: Set<String> = []
        var result: [String] = []
        for item in candidates {
            var cleaned = item.trimmingCharacters(in: .whitespacesAndNewlines)
            while cleaned.hasPrefix("#") {
                cleaned.removeFirst()
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }
            let key = cleaned.lowercased()
            if !seen.contains(key) {
                seen.insert(key)
                result.append(cleaned)
            }
        }
        return result
    }
}
