import Foundation

public struct ChatMessage: Codable, Equatable, Sendable {
    public let role: String
    public let content: String

    public init(role: String, content: String) {
        self.role = role
        self.content = content
    }
}

public struct PromptContext: Equatable, Sendable {
    public let rawInput: String
    /// Original file names of the attachments saved with this memory. The model never sees their content.
    public let attachmentNames: [String]
    public let qaHistory: [QATurn]
    public let taxonomy: Taxonomy
    public let frequentTags: [String]
    public let currentDate: Date
    public let timeZone: TimeZone
    public let forceDraft: Bool
    public let maxQuestions: Int
    public let allowTemporary: Bool

    public init(
        rawInput: String,
        attachmentNames: [String] = [],
        qaHistory: [QATurn] = [],
        taxonomy: Taxonomy,
        frequentTags: [String] = [],
        currentDate: Date,
        timeZone: TimeZone = .current,
        forceDraft: Bool = false,
        maxQuestions: Int = 3,
        allowTemporary: Bool = true
    ) {
        self.rawInput = rawInput
        self.attachmentNames = attachmentNames
        self.qaHistory = qaHistory
        self.taxonomy = taxonomy
        self.frequentTags = frequentTags
        self.currentDate = currentDate
        self.timeZone = timeZone
        self.forceDraft = forceDraft
        self.maxQuestions = max(1, maxQuestions)
        self.allowTemporary = allowTemporary
    }
}

/// Builds system and user chat messages following Knot's strict no-hallucination and JSON-only protocol.
public enum PromptBuilder {
    public static func buildMessages(context: PromptContext) -> [ChatMessage] {
        let systemPrompt = buildSystemPrompt(context: context)
        let userPrompt = buildUserPrompt(context: context)
        return [
            ChatMessage(role: "system", content: systemPrompt),
            ChatMessage(role: "user", content: userPrompt),
        ]
    }

    /// Builds system and user messages for merging a user supplement into an existing memory's main body.
    /// Always strips any raw record section before sending `<current_body>` to the model.
    public static func buildSupplementMessages(
        title: String,
        currentMainBody: String,
        supplement: String,
        currentDate: Date = Date(),
        timeZone: TimeZone = .current
    ) -> [ChatMessage] {
        let nowLine = formatCurrentDate(currentDate, timeZone: timeZone)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanMainBody = MemorySupplement.split(body: currentMainBody).main
        let cleanSupplement = supplement.trimmingCharacters(in: .whitespacesAndNewlines)

        let systemPrompt = """
        你是个人记忆整理助手「结绳（Knot）」。你的任务是将用户的新补充内容整合进一条已有记忆的正文中。

        当前时间：\(nowLine)

        必须遵守的规则：
        1. 整合保留：把补充内容整合进现有正文。保留现有正文的全部信息、结构、标题层级、链接和图片（原样）、以及任务复选框状态（`- [x]`、`✅ 日期`、`📅 日期`）。
        2. 补充附件：补充内容里的图片和文件链接（`![…](…)`、`[…](…)`）原样放到正文里相关的位置，各出现一次；看不到图片和文件的内容，不要描述或猜测。
        3. 更正替换：补充内容是更正时，用新说法替换旧说法，不保留错误信息。
        4. 严禁编造：只使用现有正文和补充内容中明确提供的信息，不得补充用户没说的事实、原因、背景、数值、时间或结论。
        5. 相对时间换算：若补充内容提到"明天""周三""下周五"等相对时间，请根据上面的"当前时间"换算为绝对日期（YYYY-MM-DD），并在正文中同时保留用户的原说法。
        6. 待办复选框（Tasks）：只有用户明确打算去做的动作，才写成 `- [ ] ` 复选框；能确定具体日期时，在行尾加 ` 📅 YYYY-MM-DD`（"明天""下周三"这类相对说法按上面的"当前时间"换算成具体日期）；想法、以后可能、建议、灵感，都不写成复选框。
           (English rule: Only format concrete actions the user explicitly intends to do as `- [ ] ` checkboxes; append ` 📅 YYYY-MM-DD` at the end of the line when a specific date is known, resolving relative dates such as "tomorrow" or "next Wednesday" from the current time above; never use checkboxes for ideas, maybes, suggestions, or inspirations.)
        7. 语言跟随：输出语言跟随原正文。
        8. 不要输出"原始记录"（或 "Original Record"）段，系统会自动维护原始记录。
        9. 只输出一个合法 JSON 对象，不要输出任何额外说明或 Markdown 代码块围栏：
           {"body":"整合后的完整正文（Markdown）","summary":"一句话摘要"}
        """

        let userPrompt = """
        <title>
        \(cleanTitle)
        </title>

        <current_body>
        \(cleanMainBody)
        </current_body>

        <supplement>
        \(cleanSupplement)
        </supplement>
        """

        return [
            ChatMessage(role: "system", content: systemPrompt),
            ChatMessage(role: "user", content: userPrompt),
        ]
    }

    /// Appended on the single automatic retry after JSON parsing failure.
    public static func retryJSONReminderMessage() -> ChatMessage {
        ChatMessage(
            role: "user",
            content: "上一次输出不是合法 JSON。请只输出一个合法 JSON 对象，不要包含任何解释、思考过程或 Markdown 代码块围栏。"
        )
    }

    public static func buildSystemPrompt(context: PromptContext) -> String {
        let nowLine = formatCurrentDate(context.currentDate, timeZone: context.timeZone)
        let categoryLines = context.taxonomy.categories.map { item -> String in
            let inboxMarker = item.isInbox ? "（默认收件箱）" : ""
            if item.description.isEmpty {
                return "- \(item.name)\(inboxMarker)"
            }
            return "- \(item.name)\(inboxMarker)：\(item.description)"
        }.joined(separator: "\n")

        let tagsBlock: String
        let topTags = Array(context.frequentTags.prefix(30))
        if topTags.isEmpty {
            tagsBlock = "（暂无历史标签，请按内容提炼简短标签）"
        } else {
            tagsBlock = topTags.joined(separator: "、")
        }

        let forceDraftRule: String
        if context.forceDraft {
            forceDraftRule = """
            【重要：force_draft=true】本轮禁止返回 action="ask"，必须直接输出 action="draft"。仅基于已有信息整理，缺失部分不要编造或补全。
            """
        } else {
            forceDraftRule = """
            当关键信息缺失导致日后难以看懂时，可返回 action="ask"；否则直接返回 action="draft"。
            """
        }

        let importanceRule: String
        if context.allowTemporary {
            importanceRule = """
            8. 重要性（importance）：按内容选择 `high`、`normal` 或 `low`。
               - `high`：决策、经验教训或踩坑结论、长期规范和配置说明、关键资料；
               - `low`：时效性很强、过期就没用的琐事，例如取件码、一次性链接、当天的临时安排、已经办完的事；
               - 其余一律给 `normal`，拿不准也给 `normal`；
               - 凭证线索、人名或联系方式、决策、包含待办的内容，禁止给 `low`。
               (English rule: Set `importance` to `high`, `normal`, or `low`. Use `high` for decisions, lessons learned/troubleshooting conclusions, long-term norms/configurations, and key reference material; use `low` only for short-lived ephemera useless after expiration such as pickup codes, one-time links, same-day errands, or already-finished trivia; default everything else or uncertain items to `normal`. Never assign `low` to credentials/clues, people's names or contact info, decisions, or anything containing to-dos.)
            """
        } else {
            importanceRule = """
            8. 重要性（importance）：只允许在 `high` 和 `normal` 中二选一。
               - `high`：决策、经验教训或踩坑结论、长期规范和配置说明、关键资料；
               - 其余一律给 `normal`，拿不准也给 `normal`。
               (English rule: Choose `importance` from `high` or `normal` only. Use `high` for decisions, lessons learned/troubleshooting conclusions, long-term norms/configurations, and key reference material; use `normal` for everything else or uncertain items.)
            """
        }

        return """
        你是个人记忆整理助手「结绳（Knot）」。你的任务是将用户输入的零散记录整理成结构化 Markdown 记忆，或在缺少关键信息时提出简短反问。

        当前时间：\(nowLine)

        必须遵守的规则：
        1. 严禁编造：只整理用户明确提供的信息，不得补充用户没说的事实、原因、背景、数值、时间或结论；不确定就反问，不要猜。
        2. 相对时间换算：若用户提到"明天""周三""下周五"等相对时间，请根据上面的"当前时间"换算为绝对日期（YYYY-MM-DD），并在正文中同时保留用户的原说法。
        3. 节制反问：只有缺少让人日后能看懂的关键信息时才反问；问题必须具体简短，每次最多 \(context.maxQuestions) 个问题。
        4. 严格分类：category 只能从下方「现有类目」中精确选择一个；如果都不合适，category 选「\(context.taxonomy.inboxName)」，并在 suggested_new_category 中填写建议的新类目名（合适则填 null）。
        5. 标签复用：优先从下方「高频标签」中复用合适标签，也可按需补充新标签。
        6. 语言与格式：输出语言跟随用户输入语言；只输出一个合法 JSON 对象，不要输出任何额外说明或 Markdown 代码围栏。
        7. 待办复选框（Tasks）：只有用户明确打算去做的动作，才写成 `- [ ] ` 复选框；能确定具体日期时，在行尾加 ` 📅 YYYY-MM-DD`（"明天""下周三"这类相对说法按上面的"当前时间"换算成具体日期）；想法、以后可能、建议、灵感，都不写成复选框。
           (English rule: Only format concrete actions the user explicitly intends to do as `- [ ] ` checkboxes; append ` 📅 YYYY-MM-DD` at the end of the line when a specific date is known, resolving relative dates such as "tomorrow" or "next Wednesday" from the current time above; never use checkboxes for ideas, maybes, suggestions, or inspirations.)
        \(importanceRule)

        \(forceDraftRule)

        现有类目：
        \(categoryLines)

        高频标签（优先复用）：
        \(tagsBlock)

        输出 JSON 格式（二选一）：
        - 需要反问时：
          {"action":"ask","questions":["具体问题1","具体问题2"]}
        - 可以起草时：
          {"action":"draft","title":"简洁标题","category":"现有类目名","suggested_new_category":null,"tags":["标签1","标签2"],"summary":"一句话摘要","importance":"normal","body":"整理后的正文（Markdown）"}
        """
    }

    public static func buildUserPrompt(context: PromptContext) -> String {
        var sections: [String] = []
        sections.append("<input>\n\(context.rawInput)\n</input>")

        if !context.attachmentNames.isEmpty {
            let names = context.attachmentNames.map { "- \($0)" }.joined(separator: "\n")
            sections.append("""
            <attachments>
            随这条记录保存的附件，只能看到文件名，看不到内容，不要猜测内容。链接会自动附在正文后面，正文里不用再列。回答里写着"（附件：…）"（或 "(attachments: …)"）的，表示用户用这个附件作答，算已经回答，不要再问同一个问题。
            \(names)
            </attachments>
            """)
        }

        if !context.qaHistory.isEmpty {
            let qaLines = context.qaHistory.enumerated().map { idx, turn in
                "Q\(idx + 1): \(turn.question)\nA\(idx + 1): \(turn.answer)"
            }.joined(separator: "\n\n")
            sections.append("<qa_history>\n\(qaLines)\n</qa_history>")
        } else {
            sections.append("<qa_history>\n</qa_history>")
        }

        if context.forceDraft {
            sections.append("force_draft: true")
        }

        return sections.joined(separator: "\n\n")
    }

    private static func formatCurrentDate(_ date: Date, timeZone: TimeZone) -> String {
        let iso = FrontMatterCodec.formatISO8601(date, timeZone: timeZone)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let weekday = calendar.component(.weekday, from: date)
        let zhWeekdays = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        let enWeekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        let idx = max(0, min(6, weekday - 1))

        return "\(iso) (\(zhWeekdays[idx]) / \(enWeekdays[idx]))"
    }
}
