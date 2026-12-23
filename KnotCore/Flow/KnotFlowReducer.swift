import Foundation

public struct KnotFlowPolicy: Equatable, Sendable {
    public var maxGrillRounds: Int
    public var maxQuestionsPerRound: Int
    public var taxonomy: Taxonomy
    public var modelName: String
    public var defaultUntitledTitle: String
    public var language: ResolvedLanguage
    public var allowTemporary: Bool

    public init(
        maxGrillRounds: Int = KnotConfig.defaultMaxGrillRounds,
        maxQuestionsPerRound: Int = 3,
        taxonomy: Taxonomy = .defaultTaxonomy(for: .zhHans),
        modelName: String = "",
        defaultUntitledTitle: String? = nil,
        language: ResolvedLanguage = .zhHans,
        allowTemporary: Bool = true
    ) {
        self.maxGrillRounds = min(max(maxGrillRounds, KnotConfig.minGrillRounds), KnotConfig.maxGrillRoundsLimit)
        self.maxQuestionsPerRound = max(maxQuestionsPerRound, 1)
        self.taxonomy = taxonomy
        self.modelName = modelName
        self.language = language
        self.defaultUntitledTitle = defaultUntitledTitle ?? L10n.untitledNote.text(language)
        self.allowTemporary = allowTemporary
    }
}

public struct ComposingContext: Codable, Equatable, Sendable {
    public var rawInput: String
    public var attachments: [AttachmentRef]
    public var lastRequestID: Int

    public init(
        rawInput: String = "",
        attachments: [AttachmentRef] = [],
        lastRequestID: Int = 0
    ) {
        self.rawInput = rawInput
        self.attachments = attachments
        self.lastRequestID = lastRequestID
    }
}

public struct ThinkingContext: Codable, Equatable, Sendable {
    public let requestID: Int
    public let round: Int
    public let rawInput: String
    public var attachments: [AttachmentRef]
    public let qaHistory: [QATurn]
    public let forceDraft: Bool

    public init(
        requestID: Int,
        round: Int,
        rawInput: String,
        attachments: [AttachmentRef] = [],
        qaHistory: [QATurn] = [],
        forceDraft: Bool = false
    ) {
        self.requestID = requestID
        self.round = round
        self.rawInput = rawInput
        self.attachments = attachments
        self.qaHistory = qaHistory
        self.forceDraft = forceDraft
    }
}

public struct GrillingContext: Codable, Equatable, Sendable {
    public let round: Int
    public let rawInput: String
    public var attachments: [AttachmentRef]
    public let qaHistory: [QATurn]
    public let questions: [GrillQuestion]
    public var answers: [String]
    public let lastRequestID: Int

    public init(
        round: Int,
        rawInput: String,
        attachments: [AttachmentRef] = [],
        qaHistory: [QATurn] = [],
        questions: [GrillQuestion],
        answers: [String],
        lastRequestID: Int
    ) {
        self.round = round
        self.rawInput = rawInput
        self.attachments = attachments
        self.qaHistory = qaHistory
        self.questions = questions
        self.answers = answers
        self.lastRequestID = lastRequestID
    }
}

public struct PreviewContext: Codable, Equatable, Sendable {
    public var draft: MemoryDraft
    public let isFallback: Bool
    public let fallbackReason: String?
    public var lastSaveError: String?
    public let rawInput: String
    public var attachments: [AttachmentRef]
    public let qaHistory: [QATurn]
    public let lastRequestID: Int

    public init(
        draft: MemoryDraft,
        isFallback: Bool,
        fallbackReason: String? = nil,
        lastSaveError: String? = nil,
        rawInput: String,
        attachments: [AttachmentRef] = [],
        qaHistory: [QATurn] = [],
        lastRequestID: Int = 0
    ) {
        self.draft = draft
        self.isFallback = isFallback
        self.fallbackReason = fallbackReason
        self.lastSaveError = lastSaveError
        self.rawInput = rawInput
        self.attachments = attachments
        self.qaHistory = qaHistory
        self.lastRequestID = lastRequestID
    }
}

public struct SavingContext: Codable, Equatable, Sendable {
    public let draft: MemoryDraft
    public let previousPreview: PreviewContext?
    public let lastRequestID: Int

    public init(
        draft: MemoryDraft,
        previousPreview: PreviewContext? = nil,
        lastRequestID: Int = 0
    ) {
        self.draft = draft
        self.previousPreview = previousPreview
        self.lastRequestID = lastRequestID
    }
}

public enum KnotFlowState: Codable, Equatable, Sendable {
    case composing(ComposingContext)
    case thinking(ThinkingContext)
    case grilling(GrillingContext)
    case preview(PreviewContext)
    case saving(SavingContext)

    public static var initial: KnotFlowState {
        .composing(ComposingContext())
    }

    public var lastRequestID: Int {
        switch self {
        case .composing(let ctx): return ctx.lastRequestID
        case .thinking(let ctx): return ctx.requestID
        case .grilling(let ctx): return ctx.lastRequestID
        case .preview(let ctx): return ctx.lastRequestID
        case .saving(let ctx): return ctx.lastRequestID
        }
    }

    public var currentAttachments: [AttachmentRef] {
        switch self {
        case .composing(let ctx): return ctx.attachments
        case .thinking(let ctx): return ctx.attachments
        case .grilling(let ctx): return ctx.attachments
        case .preview(let ctx): return ctx.attachments
        case .saving(let ctx): return ctx.draft.attachments
        }
    }

    /// Sanitizes transient states (`.thinking` / `.saving`) when restoring from `pending-knot.json` after restart.
    public func recoveredAfterRelaunch() -> KnotFlowState {
        switch self {
        case .thinking(let ctx):
            return .composing(ComposingContext(
                rawInput: ctx.rawInput,
                attachments: ctx.attachments,
                lastRequestID: ctx.requestID
            ))
        case .saving(let ctx):
            if let prev = ctx.previousPreview {
                return .preview(prev)
            }
            return .composing(ComposingContext(
                rawInput: ctx.draft.rawInput,
                attachments: ctx.draft.attachments,
                lastRequestID: ctx.lastRequestID
            ))
        case .composing, .grilling, .preview:
            return self
        }
    }
}

public struct KnotLLMRequest: Codable, Equatable, Sendable {
    public let requestID: Int
    public let round: Int
    public let rawInput: String
    public let attachmentNames: [String]
    public let qaHistory: [QATurn]
    public let forceDraft: Bool
    public let allowTemporary: Bool

    public init(
        requestID: Int,
        round: Int,
        rawInput: String,
        attachmentNames: [String] = [],
        qaHistory: [QATurn] = [],
        forceDraft: Bool = false,
        allowTemporary: Bool = true
    ) {
        self.requestID = requestID
        self.round = round
        self.rawInput = rawInput
        self.attachmentNames = attachmentNames
        self.qaHistory = qaHistory
        self.forceDraft = forceDraft
        self.allowTemporary = allowTemporary
    }

    private enum CodingKeys: String, CodingKey {
        case requestID
        case round
        case rawInput
        case attachmentNames
        case qaHistory
        case forceDraft
        case allowTemporary
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.requestID = try container.decode(Int.self, forKey: .requestID)
        self.round = try container.decode(Int.self, forKey: .round)
        self.rawInput = try container.decode(String.self, forKey: .rawInput)
        self.attachmentNames = try container.decodeIfPresent([String].self, forKey: .attachmentNames) ?? []
        self.qaHistory = try container.decode([QATurn].self, forKey: .qaHistory)
        self.forceDraft = try container.decode(Bool.self, forKey: .forceDraft)
        self.allowTemporary = (try? container.decodeIfPresent(Bool.self, forKey: .allowTemporary)) ?? true
    }

    /// Builds a `PromptContext` from this request, propagating `allowTemporary`.
    public func makePromptContext(
        taxonomy: Taxonomy,
        frequentTags: [String] = [],
        currentDate: Date = Date(),
        timeZone: TimeZone = .current,
        maxQuestions: Int = 3
    ) -> PromptContext {
        PromptContext(
            rawInput: rawInput,
            attachmentNames: attachmentNames,
            qaHistory: qaHistory,
            taxonomy: taxonomy,
            frequentTags: frequentTags,
            currentDate: currentDate,
            timeZone: timeZone,
            forceDraft: forceDraft,
            maxQuestions: maxQuestions,
            allowTemporary: allowTemporary
        )
    }
}

public enum KnotFlowEvent: Equatable, Sendable {
    // Composing
    case updateInput(String)
    case addAttachment(AttachmentRef)
    case removeAttachment(AttachmentRef)
    case submitToAI
    case saveRaw

    // Thinking
    case cancelThinking
    case cancelAndSaveRaw
    case llmSucceeded(requestID: Int, action: LLMResponseAction)
    case llmFailed(requestID: Int, error: LLMError)

    // Grilling
    case updateAnswer(index: Int, text: String)
    case submitAnswers
    case skipGrilling

    // Preview
    case updateDraft(MemoryDraft)
    case acceptSuggestedCategory
    case regenerate
    case backToInput
    case confirmSave

    // Persistence / Save results
    case saveSucceeded(relativePath: String)
    case saveFailed(message: String)

    // Global
    case setAttachments([AttachmentRef])
    case discard
}

public enum KnotEffect: Equatable, Sendable {
    case callLLM(KnotLLMRequest)
    case cancelRequest(requestID: Int)
    case save(MemoryDraft)
    case createCategory(name: String)
    case deleteAttachments([AttachmentRef])
    case persist
    case notifySaved(relativePath: String)
}

/// Pure, IO-free state machine reducer for the Knot capture panel.
public enum KnotFlowReducer {
    public static func reduce(
        state: KnotFlowState,
        event: KnotFlowEvent,
        policy: KnotFlowPolicy
    ) -> (KnotFlowState, [KnotEffect]) {
        if case .setAttachments(let attachments) = event {
            switch state {
            case .composing(var ctx):
                ctx.attachments = attachments
                return (.composing(ctx), [.persist])
            case .thinking(var ctx):
                ctx.attachments = attachments
                return (.thinking(ctx), [.persist])
            case .grilling(var ctx):
                ctx.attachments = attachments
                return (.grilling(ctx), [.persist])
            case .preview(var ctx):
                ctx.attachments = attachments
                ctx.draft.attachments = attachments
                return (.preview(ctx), [.persist])
            case .saving:
                return (state, [])
            }
        }

        if case .discard = event {
            if case .saving = state {
                return (state, [])
            }
            let orphanCandidates = state.currentAttachments
            var effects: [KnotEffect] = []
            switch state {
            case .thinking(let ctx):
                effects.append(.cancelRequest(requestID: ctx.requestID))
                if !orphanCandidates.isEmpty {
                    effects.append(.deleteAttachments(orphanCandidates))
                }
                effects.append(.persist)
                let next = KnotFlowState.composing(ComposingContext(lastRequestID: ctx.requestID))
                return (next, effects)
            default:
                if !orphanCandidates.isEmpty {
                    effects.append(.deleteAttachments(orphanCandidates))
                }
                effects.append(.persist)
                let next = KnotFlowState.composing(ComposingContext(lastRequestID: state.lastRequestID))
                return (next, effects)
            }
        }

        switch state {
        case .composing(var ctx):
            switch event {
            case .updateInput(let text):
                ctx.rawInput = text
                return (.composing(ctx), [.persist])

            case .addAttachment(let ref):
                if !ctx.attachments.contains(ref) {
                    ctx.attachments.append(ref)
                }
                return (.composing(ctx), [.persist])

            case .removeAttachment(let ref):
                let existed = ctx.attachments.contains(ref)
                ctx.attachments.removeAll { $0 == ref }
                var effects: [KnotEffect] = [.persist]
                if existed {
                    effects.append(.deleteAttachments([ref]))
                }
                return (.composing(ctx), effects)

            case .submitToAI:
                let hasContent = !ctx.rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !ctx.attachments.isEmpty
                guard hasContent else {
                    return (state, [])
                }
                // Question ids start over at r1-q1, so files must not stay tied to earlier questions.
                let attachments = ctx.attachments.map {
                    AttachmentRef(relativePath: $0.relativePath, originalFilename: $0.originalFilename)
                }
                let reqID = ctx.lastRequestID + 1
                let forceDraft = (policy.maxGrillRounds == 0)
                let thinking = ThinkingContext(
                    requestID: reqID,
                    round: 1,
                    rawInput: ctx.rawInput,
                    attachments: attachments,
                    qaHistory: [],
                    forceDraft: forceDraft
                )
                let req = KnotLLMRequest(
                    requestID: reqID,
                    round: 1,
                    rawInput: ctx.rawInput,
                    attachmentNames: attachments.map(\.originalFilename),
                    qaHistory: [],
                    forceDraft: forceDraft,
                    allowTemporary: policy.allowTemporary
                )
                return (.thinking(thinking), [.persist, .callLLM(req)])

            case .saveRaw:
                let hasContent = !ctx.rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !ctx.attachments.isEmpty
                guard hasContent else {
                    return (state, [])
                }
                let rawDraft = FallbackDraftBuilder.buildRawDraft(
                    rawInput: ctx.rawInput,
                    qaHistory: [],
                    attachments: ctx.attachments,
                    inboxCategory: policy.taxonomy.inboxName,
                    defaultTitle: policy.defaultUntitledTitle,
                    language: policy.language
                )
                let saving = SavingContext(
                    draft: rawDraft,
                    previousPreview: nil,
                    lastRequestID: ctx.lastRequestID
                )
                return (.saving(saving), [.persist, .save(rawDraft)])

            default:
                return (state, [])
            }

        case .thinking(let ctx):
            switch event {
            case .cancelThinking:
                let composing = ComposingContext(
                    rawInput: ctx.rawInput,
                    attachments: ctx.attachments,
                    lastRequestID: ctx.requestID
                )
                return (.composing(composing), [.cancelRequest(requestID: ctx.requestID), .persist])

            case .cancelAndSaveRaw, .saveRaw:
                let rawDraft = FallbackDraftBuilder.buildRawDraft(
                    rawInput: ctx.rawInput,
                    qaHistory: ctx.qaHistory,
                    attachments: ctx.attachments,
                    inboxCategory: policy.taxonomy.inboxName,
                    defaultTitle: policy.defaultUntitledTitle,
                    language: policy.language
                )
                let saving = SavingContext(
                    draft: rawDraft,
                    previousPreview: nil,
                    lastRequestID: ctx.requestID
                )
                return (.saving(saving), [.cancelRequest(requestID: ctx.requestID), .persist, .save(rawDraft)])

            case .llmSucceeded(let requestID, let action):
                guard requestID == ctx.requestID else {
                    return (state, [])
                }
                switch action {
                case .ask(let rawQuestions):
                    let trimmedQuestions = rawQuestions
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                        .prefix(policy.maxQuestionsPerRound)

                    if ctx.forceDraft || ctx.round > policy.maxGrillRounds || trimmedQuestions.isEmpty {
                        let fallback = FallbackDraftBuilder.buildRawDraft(
                            rawInput: ctx.rawInput,
                            qaHistory: ctx.qaHistory,
                            attachments: ctx.attachments,
                            inboxCategory: policy.taxonomy.inboxName,
                            defaultTitle: policy.defaultUntitledTitle,
                            language: policy.language
                        )
                        let preview = PreviewContext(
                            draft: fallback,
                            isFallback: true,
                            fallbackReason: "force_draft_returned_ask",
                            rawInput: ctx.rawInput,
                            attachments: ctx.attachments,
                            qaHistory: ctx.qaHistory,
                            lastRequestID: ctx.requestID
                        )
                        return (.preview(preview), [.persist])
                    }

                    let questions = trimmedQuestions.enumerated().map { idx, text in
                        GrillQuestion(id: "r\(ctx.round)-q\(idx + 1)", prompt: text)
                    }
                    let grilling = GrillingContext(
                        round: ctx.round,
                        rawInput: ctx.rawInput,
                        attachments: ctx.attachments,
                        qaHistory: ctx.qaHistory,
                        questions: questions,
                        answers: Array(repeating: "", count: questions.count),
                        lastRequestID: ctx.requestID
                    )
                    return (.grilling(grilling), [.persist])

                case .draft(let payload):
                    let organized = FallbackDraftBuilder.buildOrganizedDraft(
                        payload: payload,
                        rawInput: ctx.rawInput,
                        qaHistory: ctx.qaHistory,
                        attachments: ctx.attachments,
                        taxonomy: policy.taxonomy,
                        modelName: policy.modelName,
                        defaultTitle: policy.defaultUntitledTitle,
                        language: policy.language,
                        allowTemporary: policy.allowTemporary
                    )
                    let preview = PreviewContext(
                        draft: organized,
                        isFallback: false,
                        fallbackReason: nil,
                        rawInput: ctx.rawInput,
                        attachments: ctx.attachments,
                        qaHistory: ctx.qaHistory,
                        lastRequestID: ctx.requestID
                    )
                    return (.preview(preview), [.persist])
                }

            case .llmFailed(let requestID, let error):
                guard requestID == ctx.requestID else {
                    return (state, [])
                }
                let fallback = FallbackDraftBuilder.buildRawDraft(
                    rawInput: ctx.rawInput,
                    qaHistory: ctx.qaHistory,
                    attachments: ctx.attachments,
                    inboxCategory: policy.taxonomy.inboxName,
                    defaultTitle: policy.defaultUntitledTitle,
                    language: policy.language
                )
                let preview = PreviewContext(
                    draft: fallback,
                    isFallback: true,
                    fallbackReason: describeFallbackError(error),
                    rawInput: ctx.rawInput,
                    attachments: ctx.attachments,
                    qaHistory: ctx.qaHistory,
                    lastRequestID: ctx.requestID
                )
                return (.preview(preview), [.persist])

            default:
                return (state, [])
            }

        case .grilling(var ctx):
            switch event {
            case .updateAnswer(let index, let text):
                guard ctx.answers.indices.contains(index) else {
                    return (state, [])
                }
                ctx.answers[index] = text
                return (.grilling(ctx), [.persist])

            case .addAttachment(let ref):
                if !ctx.attachments.contains(ref) {
                    ctx.attachments.append(ref)
                }
                return (.grilling(ctx), [.persist])

            case .removeAttachment(let ref):
                let existed = ctx.attachments.contains(ref)
                ctx.attachments.removeAll { $0 == ref }
                var effects: [KnotEffect] = [.persist]
                if existed {
                    effects.append(.deleteAttachments([ref]))
                }
                return (.grilling(ctx), effects)

            case .submitAnswers:
                let newTurns = collectAnsweredTurns(
                    questions: ctx.questions,
                    answers: ctx.answers,
                    attachments: ctx.attachments,
                    language: policy.language
                )
                let mergedQA = ctx.qaHistory + newTurns
                let nextRound = ctx.round + 1
                let reqID = ctx.lastRequestID + 1
                let forceDraft = (ctx.round >= policy.maxGrillRounds) || newTurns.isEmpty
                let thinking = ThinkingContext(
                    requestID: reqID,
                    round: nextRound,
                    rawInput: ctx.rawInput,
                    attachments: ctx.attachments,
                    qaHistory: mergedQA,
                    forceDraft: forceDraft
                )
                let req = KnotLLMRequest(
                    requestID: reqID,
                    round: nextRound,
                    rawInput: ctx.rawInput,
                    attachmentNames: ctx.attachments.map(\.originalFilename),
                    qaHistory: mergedQA,
                    forceDraft: forceDraft,
                    allowTemporary: policy.allowTemporary
                )
                return (.thinking(thinking), [.persist, .callLLM(req)])

            case .skipGrilling:
                let partialTurns = collectAnsweredTurns(
                    questions: ctx.questions,
                    answers: ctx.answers,
                    attachments: ctx.attachments,
                    language: policy.language
                )
                let mergedQA = ctx.qaHistory + partialTurns
                let nextRound = ctx.round + 1
                let reqID = ctx.lastRequestID + 1
                let thinking = ThinkingContext(
                    requestID: reqID,
                    round: nextRound,
                    rawInput: ctx.rawInput,
                    attachments: ctx.attachments,
                    qaHistory: mergedQA,
                    forceDraft: true
                )
                let req = KnotLLMRequest(
                    requestID: reqID,
                    round: nextRound,
                    rawInput: ctx.rawInput,
                    attachmentNames: ctx.attachments.map(\.originalFilename),
                    qaHistory: mergedQA,
                    forceDraft: true,
                    allowTemporary: policy.allowTemporary
                )
                return (.thinking(thinking), [.persist, .callLLM(req)])

            case .saveRaw:
                let partialTurns = collectAnsweredTurns(
                    questions: ctx.questions,
                    answers: ctx.answers,
                    attachments: ctx.attachments,
                    language: policy.language
                )
                let mergedQA = ctx.qaHistory + partialTurns
                let rawDraft = FallbackDraftBuilder.buildRawDraft(
                    rawInput: ctx.rawInput,
                    qaHistory: mergedQA,
                    attachments: ctx.attachments,
                    inboxCategory: policy.taxonomy.inboxName,
                    defaultTitle: policy.defaultUntitledTitle,
                    language: policy.language
                )
                let saving = SavingContext(
                    draft: rawDraft,
                    previousPreview: nil,
                    lastRequestID: ctx.lastRequestID
                )
                return (.saving(saving), [.persist, .save(rawDraft)])

            case .backToInput:
                let composing = ComposingContext(
                    rawInput: ctx.rawInput,
                    attachments: ctx.attachments,
                    lastRequestID: ctx.lastRequestID
                )
                return (.composing(composing), [.persist])

            default:
                return (state, [])
            }

        case .preview(var ctx):
            switch event {
            case .addAttachment(let ref):
                if !ctx.attachments.contains(ref) {
                    ctx.attachments.append(ref)
                }
                ctx.draft.attachments = ctx.attachments
                return (.preview(ctx), [.persist])

            case .removeAttachment(let ref):
                let existed = ctx.attachments.contains(ref)
                ctx.attachments.removeAll { $0 == ref }
                ctx.draft.attachments = ctx.attachments
                var effects: [KnotEffect] = [.persist]
                if existed {
                    effects.append(.deleteAttachments([ref]))
                }
                return (.preview(ctx), effects)

            case .updateDraft(var draft):
                draft.attachments = ctx.attachments
                ctx.draft = draft
                ctx.lastSaveError = nil
                return (.preview(ctx), [.persist])

            case .acceptSuggestedCategory:
                guard let suggested = ctx.draft.suggestedNewCategory?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                      !suggested.isEmpty,
                      Taxonomy.isValidCategoryName(suggested) else {
                    return (state, [])
                }
                ctx.draft.category = suggested
                ctx.draft.suggestedNewCategory = nil
                return (.preview(ctx), [.createCategory(name: suggested), .persist])

            case .regenerate:
                let reqID = ctx.lastRequestID + 1
                let thinking = ThinkingContext(
                    requestID: reqID,
                    round: 1,
                    rawInput: ctx.rawInput,
                    attachments: ctx.attachments,
                    qaHistory: ctx.qaHistory,
                    forceDraft: true
                )
                let req = KnotLLMRequest(
                    requestID: reqID,
                    round: 1,
                    rawInput: ctx.rawInput,
                    attachmentNames: ctx.attachments.map(\.originalFilename),
                    qaHistory: ctx.qaHistory,
                    forceDraft: true,
                    allowTemporary: policy.allowTemporary
                )
                return (.thinking(thinking), [.persist, .callLLM(req)])

            case .backToInput:
                let composing = ComposingContext(
                    rawInput: ctx.rawInput,
                    attachments: ctx.attachments,
                    lastRequestID: ctx.lastRequestID
                )
                return (.composing(composing), [.persist])

            case .confirmSave:
                let saving = SavingContext(
                    draft: ctx.draft,
                    previousPreview: ctx,
                    lastRequestID: ctx.lastRequestID
                )
                return (.saving(saving), [.persist, .save(ctx.draft)])

            default:
                return (state, [])
            }

        case .saving(let ctx):
            switch event {
            case .saveSucceeded(let relativePath):
                let next = KnotFlowState.composing(ComposingContext(lastRequestID: ctx.lastRequestID))
                return (next, [.persist, .notifySaved(relativePath: relativePath)])

            case .saveFailed(let message):
                if var prev = ctx.previousPreview {
                    prev.lastSaveError = message
                    return (.preview(prev), [.persist])
                }
                let fallbackPreview = PreviewContext(
                    draft: ctx.draft,
                    isFallback: true,
                    fallbackReason: nil,
                    lastSaveError: message,
                    rawInput: ctx.draft.rawInput,
                    attachments: ctx.draft.attachments,
                    qaHistory: ctx.draft.qaHistory,
                    lastRequestID: ctx.lastRequestID
                )
                return (.preview(fallbackPreview), [.persist])

            default:
                return (state, [])
            }
        }
    }

    private static func collectAnsweredTurns(
        questions: [GrillQuestion],
        answers: [String],
        attachments: [AttachmentRef],
        language: ResolvedLanguage
    ) -> [QATurn] {
        var turns: [QATurn] = []
        for (idx, question) in questions.enumerated() {
            let text = idx < answers.count
                ? answers[idx].trimmingCharacters(in: .whitespacesAndNewlines)
                : ""
            let questionAttachments = attachments.filter { $0.questionID == question.id }
            let answer = AttachmentLinks.naming(questionAttachments, after: text, language: language)
            if !answer.isEmpty {
                turns.append(QATurn(question: question.prompt, answer: answer))
            }
        }
        return turns
    }

    private static func describeFallbackError(_ error: LLMError) -> String {
        switch error {
        case .timeout:
            return "timeout"
        case .httpError(let statusCode, _):
            return "http_\(statusCode)"
        case .invalidJSON:
            return "invalid_json"
        case .outputTruncated:
            return "output_truncated"
        case .emptyResponse:
            return "empty_response"
        case .emptyModelList:
            return "empty_model_list"
        case .networkError:
            return "network_error"
        case .invalidBaseURL:
            return "invalid_base_url"
        case .missingModel:
            return "missing_model"
        case .cancelled:
            return "cancelled"
        }
    }
}
