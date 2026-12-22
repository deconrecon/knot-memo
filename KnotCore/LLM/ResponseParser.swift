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
    /// `reasoning_content` / `reasoning` only when not truncated) and parses it into an `LLMResponseAction`.
    public static func parseChatCompletionResponse(
        _ data: Data,
        maxQuestions: Int = 3
    ) throws -> LLMResponseAction {
        let extracted = try extractCompletionMessage(from: data)
        let isTruncated = extracted.finishReason == "length"

        if let content = extracted.content {
            if isTruncated {
                if let action = parseContentStrictWithoutThinkingFallback(
                    content,
                    maxQuestions: maxQuestions
                ) {
                    return action
                }
                throw LLMError.outputTruncated
            }
            return try parseModelText(content, maxQuestions: maxQuestions)
        }

        if isTruncated {
            throw LLMError.outputTruncated
        }

        if let reasoning = extracted.reasoning {
            if let action = parseFromThinkingText(reasoning, maxQuestions: maxQuestions) {
                return action
            }
            // Do not echo thinking text back as an assistant reply on retry.
            throw LLMError.invalidJSON(rawOutput: "")
        }

        throw LLMError.emptyResponse
    }

    /// Extracts assistant text from an OpenAI chat completion payload and parses it into a `SupplementResult`.
    public static func parseSupplementResponse(_ data: Data) throws -> SupplementResult {
        let extracted = try extractCompletionMessage(from: data)
        let isTruncated = extracted.finishReason == "length"

        if let content = extracted.content {
            if isTruncated {
                if let result = parseSupplementContentStrictWithoutThinkingFallback(content) {
                    return result
                }
                throw LLMError.outputTruncated
            }
            return try parseSupplementModelText(content)
        }

        if isTruncated {
            throw LLMError.outputTruncated
        }

        if let reasoning = extracted.reasoning {
            if let result = parseSupplementFromThinkingText(reasoning) {
                return result
            }
            throw LLMError.invalidJSON(rawOutput: "")
        }

        throw LLMError.emptyResponse
    }

    /// Parses raw model output for a supplement merge request into a `SupplementResult`.
    /// Throws `LLMError.invalidJSON` if no valid object with a non-empty `body` is found.
    public static func parseSupplementModelText(_ rawText: String) throws -> SupplementResult {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LLMError.emptyResponse
        }

        let strippedThink = stripThinkBlocks(trimmed)
        if let result = tryParseSupplementCandidates(from: strippedThink) {
            return result
        }
        let strippedFences = stripCodeFenceLines(strippedThink)
        if strippedFences != strippedThink,
           let result = tryParseSupplementCandidates(from: strippedFences) {
            return result
        }

        // Unclosed <think> or thinking-only output: fall back strictly (last JSON object, requiring body AND summary).
        if strippedThink != trimmed {
            if let result = parseSupplementFromThinkingText(trimmed) {
                return result
            }
            let nonThinking = strippedThink.trimmingCharacters(in: .whitespacesAndNewlines)
            throw LLMError.invalidJSON(rawOutput: nonThinking.isEmpty ? "" : nonThinking)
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

    /// Parses raw model output with full fault tolerance:
    /// strips leading `<think>...</think>` blocks, extracts top-level `{...}` with string-escape-aware
    /// brace balancing, removes trailing commas, escapes bare control chars inside strings on retry,
    /// falls back to stripping code fences only when needed, and fills defaults.
    public static func parseModelText(
        _ rawText: String,
        maxQuestions: Int = 3
    ) throws -> LLMResponseAction {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LLMError.emptyResponse
        }

        let strippedThink = stripThinkBlocks(trimmed)
        if let action = tryParseCandidates(from: strippedThink, maxQuestions: maxQuestions) {
            return action
        }
        let strippedFences = stripCodeFenceLines(strippedThink)
        if strippedFences != strippedThink,
           let action = tryParseCandidates(from: strippedFences, maxQuestions: maxQuestions) {
            return action
        }

        // Fallback: if an unclosed `<think>` swallowed the JSON object, scan thinking text strictly
        // (last complete JSON object only, requiring an explicit `action` field).
        if strippedThink != trimmed {
            if let action = parseFromThinkingText(trimmed, maxQuestions: maxQuestions) {
                return action
            }
            let nonThinking = strippedThink.trimmingCharacters(in: .whitespacesAndNewlines)
            throw LLMError.invalidJSON(rawOutput: nonThinking.isEmpty ? "" : nonThinking)
        }

        throw LLMError.invalidJSON(rawOutput: rawText)
    }

    // MARK: - Completion Extraction & Strict Thinking Helpers

    private struct ExtractedCompletionMessage {
        let content: String?
        let reasoning: String?
        let finishReason: String?
    }

    private static func extractCompletionMessage(from data: Data) throws -> ExtractedCompletionMessage {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any] else {
            let preview = String(data: data, encoding: .utf8) ?? ""
            throw LLMError.invalidJSON(rawOutput: preview)
        }

        let finishReason = (firstChoice["finish_reason"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        let content: String?
        if let rawContent = message["content"] as? String,
           !rawContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            content = rawContent
        } else {
            content = nil
        }

        let reasoning: String?
        if let rc = message["reasoning_content"] as? String,
           !rc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            reasoning = rc
        } else if let r = message["reasoning"] as? String,
                  !r.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            reasoning = r
        } else {
            reasoning = nil
        }

        return ExtractedCompletionMessage(
            content: content,
            reasoning: reasoning,
            finishReason: finishReason
        )
    }

    private static func parseContentStrictWithoutThinkingFallback(
        _ rawText: String,
        maxQuestions: Int
    ) -> LLMResponseAction? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let strippedThink = stripThinkBlocks(trimmed)
        if let action = tryParseCandidates(from: strippedThink, maxQuestions: maxQuestions) {
            return action
        }
        let strippedFences = stripCodeFenceLines(strippedThink)
        if strippedFences != strippedThink {
            return tryParseCandidates(from: strippedFences, maxQuestions: maxQuestions)
        }
        return nil
    }

    private static func parseSupplementContentStrictWithoutThinkingFallback(
        _ rawText: String
    ) -> SupplementResult? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let strippedThink = stripThinkBlocks(trimmed)
        if let result = tryParseSupplementCandidates(from: strippedThink) {
            return result
        }
        let strippedFences = stripCodeFenceLines(strippedThink)
        if strippedFences != strippedThink {
            return tryParseSupplementCandidates(from: strippedFences)
        }
        return nil
    }

    private static func parseFromThinkingText(
        _ text: String,
        maxQuestions: Int
    ) -> LLMResponseAction? {
        if let action = tryParseLastCandidateStrictly(from: text, maxQuestions: maxQuestions) {
            return action
        }
        let strippedFences = stripCodeFenceLines(text)
        if strippedFences != text {
            return tryParseLastCandidateStrictly(from: strippedFences, maxQuestions: maxQuestions)
        }
        return nil
    }

    private static func parseSupplementFromThinkingText(_ text: String) -> SupplementResult? {
        if let result = tryParseLastSupplementCandidateStrictly(from: text) {
            return result
        }
        let strippedFences = stripCodeFenceLines(text)
        if strippedFences != text {
            return tryParseLastSupplementCandidateStrictly(from: strippedFences)
        }
        return nil
    }

    private static func tryParseLastCandidateStrictly(
        from text: String,
        maxQuestions: Int
    ) -> LLMResponseAction? {
        let candidates = extractTopLevelJSONObjects(from: text)
        guard let last = candidates.last,
              let dict = parseJSONObject(last) else {
            return nil
        }
        return decodeAction(from: dict, maxQuestions: maxQuestions, requireExplicitAction: true)
    }

    private static func tryParseLastSupplementCandidateStrictly(from text: String) -> SupplementResult? {
        let candidates = extractTopLevelJSONObjects(from: text)
        guard let last = candidates.last,
              let dict = parseJSONObject(last) else {
            return nil
        }
        let body = stringValue(dict["body"])
        let summary = stringValue(dict["summary"])
        guard !body.isEmpty && !summary.isEmpty else {
            return nil
        }
        return SupplementResult(body: body, summary: summary)
    }

    // MARK: - Cleaning & Extraction Helpers

    static func stripThinkBlocks(_ text: String) -> String {
        var result = text

        // Only strip <think> blocks that begin before the first `{` so `<think>...</think>` inside
        // JSON string values is preserved verbatim.
        while let openRange = result.range(of: "<think>", options: .caseInsensitive) {
            if let firstBrace = result.firstIndex(of: "{"), openRange.lowerBound > firstBrace {
                break
            }
            if let closeRange = result.range(
                of: "</think>",
                options: .caseInsensitive,
                range: openRange.upperBound..<result.endIndex
            ) {
                result.removeSubrange(openRange.lowerBound..<closeRange.upperBound)
            } else {
                // Unclosed <think> before JSON: remove from <think> to end.
                result.removeSubrange(openRange.lowerBound..<result.endIndex)
                break
            }
        }

        // Handle stray closing </think> with no opening tag only if no JSON object started before it.
        if let orphanClose = result.range(of: "</think>", options: .caseInsensitive) {
            let prefix = result[result.startIndex..<orphanClose.lowerBound]
            if !containsJSONObjectStart(prefix) {
                result.removeSubrange(result.startIndex..<orphanClose.upperBound)
            }
        }

        return result
    }

    private static func containsJSONObjectStart(_ text: Substring) -> Bool {
        var idx = text.startIndex
        while idx < text.endIndex {
            if text[idx] == "{" {
                var look = text.index(after: idx)
                while look < text.endIndex {
                    let ch = text[look]
                    if ch == " " || ch == "\t" || ch == "\n" || ch == "\r" {
                        look = text.index(after: look)
                    } else {
                        break
                    }
                }
                if look < text.endIndex && text[look] == "\"" {
                    return true
                }
            }
            idx = text.index(after: idx)
        }
        return false
    }

    static func escapeControlCharsInStrings(in json: String) -> String {
        let scalars = Array(json.unicodeScalars)
        var out = String.UnicodeScalarView()
        out.reserveCapacity(scalars.count + 16)

        var inString = false
        var escaped = false

        for sc in scalars {
            if inString {
                if escaped {
                    out.append(sc)
                    escaped = false
                    continue
                }
                if sc == "\\" {
                    out.append(sc)
                    escaped = true
                    continue
                }
                if sc == "\"" {
                    out.append(sc)
                    inString = false
                    continue
                }
                switch sc {
                case "\n":
                    out.append("\\")
                    out.append("n")
                case "\r":
                    out.append("\\")
                    out.append("r")
                case "\t":
                    out.append("\\")
                    out.append("t")
                default:
                    out.append(sc)
                }
            } else {
                if sc == "\"" {
                    inString = true
                }
                out.append(sc)
            }
        }
        return String(out)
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

    private static func parseJSONObject(_ candidate: String) -> [String: Any]? {
        let cleaned = removeTrailingCommas(in: candidate)
        if let data = cleaned.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return dict
        }
        let escaped = escapeControlCharsInStrings(in: cleaned)
        if escaped != cleaned,
           let data = escaped.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return dict
        }
        return nil
    }

    private static func tryParseCandidates(from text: String, maxQuestions: Int) -> LLMResponseAction? {
        let candidates = extractTopLevelJSONObjects(from: text)
        for candidate in candidates {
            guard let dict = parseJSONObject(candidate) else {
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
            guard let dict = parseJSONObject(candidate) else {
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

    private static func decodeAction(
        from dict: [String: Any],
        maxQuestions: Int,
        requireExplicitAction: Bool = false
    ) -> LLMResponseAction? {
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

        if requireExplicitAction {
            return nil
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
