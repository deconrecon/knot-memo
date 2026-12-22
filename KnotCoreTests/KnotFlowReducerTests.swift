import Foundation
import KnotCore
import Testing

@Suite("KnotFlowReducer")
struct KnotFlowReducerTests {
    private func makePolicy(maxGrillRounds: Int = 2) -> KnotFlowPolicy {
        KnotFlowPolicy(
            maxGrillRounds: maxGrillRounds,
            maxQuestionsPerRound: 3,
            taxonomy: .defaultTaxonomy(for: .zhHans),
            modelName: "sample-model"
        )
    }

    @Test("Direct draft flow: composing -> thinking -> preview -> saving -> composing")
    func directDraftFlow() {
        let policy = makePolicy(maxGrillRounds: 2)
        var state = KnotFlowState.initial

        (state, _) = KnotFlowReducer.reduce(state: state, event: .updateInput("今天确定了接口超时设为 120 秒。"), policy: policy)

        var effects: [KnotEffect] = []
        (state, effects) = KnotFlowReducer.reduce(state: state, event: .submitToAI, policy: policy)
        #expect(effects.contains(.persist))
        guard case .thinking(let thinking) = state else {
            Issue.record("Expected thinking state")
            return
        }
        #expect(thinking.round == 1)
        #expect(thinking.forceDraft == false)
        #expect(effects.contains(.callLLM(KnotLLMRequest(
            requestID: thinking.requestID,
            round: 1,
            rawInput: "今天确定了接口超时设为 120 秒。",
            qaHistory: [],
            forceDraft: false
        ))))

        let payload = DraftPayload(
            title: "接口超时默认 120 秒",
            category: "研发",
            suggestedNewCategory: nil,
            tags: ["配置"],
            summary: "将默认超时定为 120 秒",
            body: "接口请求超时默认设为 120 秒。"
        )
        (state, effects) = KnotFlowReducer.reduce(
            state: state,
            event: .llmSucceeded(requestID: thinking.requestID, action: .draft(payload)),
            policy: policy
        )
        guard case .preview(let preview) = state else {
            Issue.record("Expected preview state")
            return
        }
        #expect(preview.isFallback == false)
        #expect(preview.draft.title == "接口超时默认 120 秒")
        #expect(preview.draft.model == "sample-model")
        #expect(preview.draft.status == .organized)

        (state, effects) = KnotFlowReducer.reduce(state: state, event: .confirmSave, policy: policy)
        #expect(effects.contains(.save(preview.draft)))

        (state, effects) = KnotFlowReducer.reduce(
            state: state,
            event: .saveSucceeded(relativePath: "研发/接口超时默认 120 秒.md"),
            policy: policy
        )
        #expect(effects.contains(.notifySaved(relativePath: "研发/接口超时默认 120 秒.md")))
        if case .composing(let composing) = state {
            #expect(composing.rawInput.isEmpty)
        } else {
            Issue.record("Expected reset to composing after saveSucceeded")
        }
    }

    @Test("Grilling then drafting: truncates to 3 questions and preserves QA history")
    func grillThenDraftFlow() {
        let policy = makePolicy(maxGrillRounds: 2)
        var state = KnotFlowState.composing(ComposingContext(rawInput: "周三 牙医"))
        var effects: [KnotEffect] = []

        (state, _) = KnotFlowReducer.reduce(state: state, event: .submitToAI, policy: policy)
        guard case .thinking(let t1) = state else {
            Issue.record("Expected thinking round 1")
            return
        }

        // Model returns 5 questions -> reducer caps to 3
        (state, _) = KnotFlowReducer.reduce(
            state: state,
            event: .llmSucceeded(requestID: t1.requestID, action: .ask(questions: ["几点？", "哪家诊所？", "做什么项目？", "多问1", "多问2"])),
            policy: policy
        )
        guard case .grilling(let grill) = state else {
            Issue.record("Expected grilling state")
            return
        }
        #expect(grill.round == 1)
        #expect(grill.questions.count == 3)

        (state, _) = KnotFlowReducer.reduce(state: state, event: .updateAnswer(index: 0, text: "下午三点"), policy: policy)
        (state, _) = KnotFlowReducer.reduce(state: state, event: .updateAnswer(index: 1, text: "市中心诊所"), policy: policy)
        (state, effects) = KnotFlowReducer.reduce(state: state, event: .submitAnswers, policy: policy)

        guard case .thinking(let t2) = state else {
            Issue.record("Expected thinking round 2")
            return
        }
        #expect(t2.round == 2)
        #expect(t2.forceDraft == false)
        #expect(t2.qaHistory.count == 2)
        #expect(effects.contains(.callLLM(KnotLLMRequest(
            requestID: t2.requestID,
            round: 2,
            rawInput: "周三 牙医",
            qaHistory: t2.qaHistory,
            forceDraft: false
        ))))

        let payload = DraftPayload(
            title: "牙医预约",
            category: "生活",
            suggestedNewCategory: "健康",
            tags: ["日程"],
            summary: "周三下午三点市中心诊所看牙",
            body: "周三下午三点在市中心诊所看牙。"
        )
        (state, _) = KnotFlowReducer.reduce(
            state: state,
            event: .llmSucceeded(requestID: t2.requestID, action: .draft(payload)),
            policy: policy
        )
        guard case .preview(let preview) = state else {
            Issue.record("Expected preview state")
            return
        }
        #expect(preview.draft.model == "sample-model")
        #expect(preview.draft.suggestedNewCategory == "健康")

        // Accepting suggested category emits .createCategory and clears suggestion
        (state, effects) = KnotFlowReducer.reduce(state: state, event: .acceptSuggestedCategory, policy: policy)
        #expect(effects.contains(.createCategory(name: "健康")))
        if case .preview(let updated) = state {
            #expect(updated.draft.category == "健康")
            #expect(updated.draft.suggestedNewCategory == nil)
        } else {
            Issue.record("Expected preview state after accepting suggestion")
        }
    }

    @Test("Skip grilling forces draft immediately")
    func skipGrillingForcesDraft() {
        let policy = makePolicy(maxGrillRounds: 3)
        var state = KnotFlowState.composing(ComposingContext(rawInput: "买咖啡豆"))
        (state, _) = KnotFlowReducer.reduce(state: state, event: .submitToAI, policy: policy)
        guard case .thinking(let t1) = state else { return }

        (state, _) = KnotFlowReducer.reduce(
            state: state,
            event: .llmSucceeded(requestID: t1.requestID, action: .ask(questions: ["买哪种烘焙度？"])),
            policy: policy
        )
        (state, _) = KnotFlowReducer.reduce(state: state, event: .updateAnswer(index: 0, text: "中深烘"), policy: policy)

        var effects: [KnotEffect] = []
        (state, effects) = KnotFlowReducer.reduce(state: state, event: .skipGrilling, policy: policy)
        guard case .thinking(let t2) = state else {
            Issue.record("Expected thinking state with forceDraft=true")
            return
        }
        #expect(t2.forceDraft == true)
        #expect(t2.qaHistory == [QATurn(question: "买哪种烘焙度？", answer: "中深烘")])
        #expect(effects.contains(.callLLM(KnotLLMRequest(
            requestID: t2.requestID,
            round: 2,
            rawInput: "买咖啡豆",
            qaHistory: t2.qaHistory,
            forceDraft: true
        ))))
    }

    @Test("Max grill rounds cap: maxGrillRounds=0 and round-limit fallback when model still returns ask")
    func maxRoundsCapAndAskFallback() {
        // Case 1: maxGrillRounds == 0 -> immediate forceDraft=true
        let zeroPolicy = makePolicy(maxGrillRounds: 0)
        var s0 = KnotFlowState.composing(ComposingContext(rawInput: "极简输入"))
        (s0, _) = KnotFlowReducer.reduce(state: s0, event: .submitToAI, policy: zeroPolicy)
        guard case .thinking(let t0) = s0 else {
            Issue.record("Expected thinking state")
            return
        }
        #expect(t0.forceDraft == true)

        // If model STILL returns ask despite forceDraft=true, fall back to raw draft preview
        (s0, _) = KnotFlowReducer.reduce(
            state: s0,
            event: .llmSucceeded(requestID: t0.requestID, action: .ask(questions: ["能多说点吗？"])),
            policy: zeroPolicy
        )
        guard case .preview(let p0) = s0 else {
            Issue.record("Expected fallback preview")
            return
        }
        #expect(p0.isFallback == true)
        #expect(p0.draft.category == "收件箱")
        #expect(p0.draft.body.contains("极简输入"))

        // Case 2: maxGrillRounds == 1 -> round 1 asks, round 2 sets forceDraft=true, ask -> fallback raw + QA
        let onePolicy = makePolicy(maxGrillRounds: 1)
        var s1 = KnotFlowState.composing(ComposingContext(rawInput: "周四开会"))
        (s1, _) = KnotFlowReducer.reduce(state: s1, event: .submitToAI, policy: onePolicy)
        guard case .thinking(let r1) = s1 else { return }
        (s1, _) = KnotFlowReducer.reduce(state: s1, event: .llmSucceeded(requestID: r1.requestID, action: .ask(questions: ["主题？"])), policy: onePolicy)
        (s1, _) = KnotFlowReducer.reduce(state: s1, event: .updateAnswer(index: 0, text: "方案评审"), policy: onePolicy)
        (s1, _) = KnotFlowReducer.reduce(state: s1, event: .submitAnswers, policy: onePolicy)
        guard case .thinking(let r2) = s1 else { return }
        #expect(r2.forceDraft == true)

        (s1, _) = KnotFlowReducer.reduce(state: s1, event: .llmSucceeded(requestID: r2.requestID, action: .ask(questions: ["还想问"])), policy: onePolicy)
        guard case .preview(let p1) = s1 else {
            Issue.record("Expected fallback preview after round cap")
            return
        }
        #expect(p1.isFallback == true)
        #expect(p1.draft.body.contains("周四开会"))
        #expect(p1.draft.body.contains("方案评审"))
    }

    @Test("Cancel thinking returns to composing, ignores stale responses, and supports cancel-and-save-raw")
    func cancelAndStaleResponseGuard() {
        let policy = makePolicy()
        var state = KnotFlowState.composing(ComposingContext(rawInput: "待取消内容"))
        var effects: [KnotEffect] = []

        (state, _) = KnotFlowReducer.reduce(state: state, event: .submitToAI, policy: policy)
        guard case .thinking(let t1) = state else { return }

        (state, effects) = KnotFlowReducer.reduce(state: state, event: .cancelThinking, policy: policy)
        #expect(effects.contains(.cancelRequest(requestID: t1.requestID)))
        guard case .composing(let comp) = state else {
            Issue.record("Expected composing after cancel")
            return
        }
        #expect(comp.rawInput == "待取消内容")

        // Submit again -> gets a newer requestID
        (state, _) = KnotFlowReducer.reduce(state: state, event: .submitToAI, policy: policy)
        guard case .thinking(let t2) = state else { return }
        #expect(t2.requestID > t1.requestID)

        // Late response from cancelled t1 must be ignored
        let (afterStale, staleEffects) = KnotFlowReducer.reduce(
            state: state,
            event: .llmSucceeded(requestID: t1.requestID, action: .ask(questions: ["过期问题"])),
            policy: policy
        )
        #expect(afterStale == state)
        #expect(staleEffects.isEmpty)

        // Cancel and save raw emits both .cancelRequest and .save
        let (savingState, saveRawEffects) = KnotFlowReducer.reduce(state: state, event: .cancelAndSaveRaw, policy: policy)
        #expect(saveRawEffects.contains(.cancelRequest(requestID: t2.requestID)))
        if case .saving(let saving) = savingState {
            #expect(saving.draft.status == .raw)
            #expect(saving.draft.model == nil)
            #expect(saveRawEffects.contains(.save(saving.draft)))
        } else {
            Issue.record("Expected saving state")
        }
    }

    @Test("LLM failures (timeout, HTTP 507, invalid JSON) fall back to raw draft preview")
    func llmFailuresFallBackToPreview() {
        let policy = makePolicy()
        let errors: [LLMError] = [
            .timeout,
            .httpError(statusCode: 507, message: "Out of memory"),
            .invalidJSON(rawOutput: "not json"),
        ]

        for error in errors {
            var state = KnotFlowState.composing(ComposingContext(rawInput: "模型失败兜底内容"))
            (state, _) = KnotFlowReducer.reduce(state: state, event: .submitToAI, policy: policy)
            guard case .thinking(let t) = state else { continue }

            let (next, effects) = KnotFlowReducer.reduce(
                state: state,
                event: .llmFailed(requestID: t.requestID, error: error),
                policy: policy
            )
            #expect(effects.contains(.persist))
            if case .preview(let preview) = next {
                #expect(preview.isFallback == true)
                #expect(preview.draft.category == "收件箱")
                #expect(preview.draft.status == .raw)
                #expect(preview.draft.model == nil)
                #expect(preview.draft.body == "模型失败兜底内容")
            } else {
                Issue.record("Expected fallback preview for error \(error)")
            }
        }
    }

    @Test("State serializes cleanly to JSON and recovers transient thinking state after crash")
    func persistenceAndRecovery() throws {
        let thinking = KnotFlowState.thinking(ThinkingContext(
            requestID: 3,
            round: 2,
            rawInput: "未完成输入",
            qaHistory: [QATurn(question: "Q", answer: "A")],
            forceDraft: false
        ))

        let data = try JSONEncoder().encode(thinking)
        let decoded = try JSONDecoder().decode(KnotFlowState.self, from: data)
        #expect(decoded == thinking)

        let recovered = decoded.recoveredAfterRelaunch()
        if case .composing(let comp) = recovered {
            #expect(comp.rawInput == "未完成输入")
            #expect(comp.lastRequestID == 3)
        } else {
            Issue.record("Expected thinking state to recover into composing")
        }
    }

    @Test("Grilling state supports backToInput preserving raw input and attachments")
    func grillingBackToInputPreservesRawInputAndAttachments() {
        let policy = makePolicy(maxGrillRounds: 2)
        let attachment = AttachmentRef(relativePath: "assets/2026-12/note.png", originalFilename: "note.png")
        var state = KnotFlowState.composing(ComposingContext(rawInput: "周三牙医", attachments: [attachment]))

        (state, _) = KnotFlowReducer.reduce(state: state, event: .submitToAI, policy: policy)
        guard case .thinking(let t1) = state else {
            Issue.record("Expected thinking state")
            return
        }

        (state, _) = KnotFlowReducer.reduce(
            state: state,
            event: .llmSucceeded(requestID: t1.requestID, action: .ask(questions: ["具体几点？"])),
            policy: policy
        )
        guard case .grilling = state else {
            Issue.record("Expected grilling state")
            return
        }

        let (returned, effects) = KnotFlowReducer.reduce(state: state, event: .backToInput, policy: policy)
        #expect(effects == [.persist])
        if case .composing(let composing) = returned {
            #expect(composing.rawInput == "周三牙医")
            #expect(composing.attachments == [attachment])
            #expect(composing.lastRequestID == t1.requestID)
        } else {
            Issue.record("Expected composing state after backToInput from grilling")
        }
    }

    @Test("Removing attachment or discarding emits deleteAttachments side effect")
    func removeAttachmentAndDiscardEmitCleanupEffects() {
        let policy = makePolicy()
        let a1 = AttachmentRef(relativePath: "assets/2026-12/a1.png", originalFilename: "a1.png")
        let a2 = AttachmentRef(relativePath: "assets/2026-12/a2.pdf", originalFilename: "a2.pdf")

        // 1. Removing an attached file in composing emits .deleteAttachments([a1])
        var state = KnotFlowState.composing(ComposingContext(rawInput: "草稿", attachments: [a1, a2]))
        var effects: [KnotEffect] = []
        (state, effects) = KnotFlowReducer.reduce(state: state, event: .removeAttachment(a1), policy: policy)
        #expect(effects.contains(.persist))
        #expect(effects.contains(.deleteAttachments([a1])))
        if case .composing(let comp) = state {
            #expect(comp.attachments == [a2])
        } else {
            Issue.record("Expected composing state")
        }

        // Removing a non-existent attachment does not emit .deleteAttachments
        let (_, noopEffects) = KnotFlowReducer.reduce(state: state, event: .removeAttachment(a1), policy: policy)
        #expect(!noopEffects.contains(.deleteAttachments([a1])))

        // 2. Discarding during thinking cancels active request AND cleans up attachments
        (state, _) = KnotFlowReducer.reduce(state: state, event: .submitToAI, policy: policy)
        guard case .thinking(let t1) = state else {
            Issue.record("Expected thinking state")
            return
        }
        (state, effects) = KnotFlowReducer.reduce(state: state, event: .discard, policy: policy)
        #expect(effects.contains(.cancelRequest(requestID: t1.requestID)))
        #expect(effects.contains(.deleteAttachments([a2])))
        #expect(effects.contains(.persist))
        if case .composing(let empty) = state {
            #expect(empty.rawInput.isEmpty)
            #expect(empty.attachments.isEmpty)
        } else {
            Issue.record("Expected empty composing after discard")
        }

        // 3. Discarding without attachments does not emit .deleteAttachments
        let (_, emptyDiscardEffects) = KnotFlowReducer.reduce(state: state, event: .discard, policy: policy)
        #expect(emptyDiscardEffects == [.persist])
    }

    @Test("English policy uses English Q/A prefixes and default title in raw fallback drafts")
    func englishPolicyRawFallbackFormatting() {
        let policy = KnotFlowPolicy(
            maxGrillRounds: 1,
            taxonomy: .defaultTaxonomy(for: .en),
            modelName: "sample-model",
            language: .en
        )
        var state = KnotFlowState.composing(ComposingContext(rawInput: "Dentist Wed"))
        (state, _) = KnotFlowReducer.reduce(state: state, event: .submitToAI, policy: policy)
        guard case .thinking(let t1) = state else { return }

        (state, _) = KnotFlowReducer.reduce(
            state: state,
            event: .llmSucceeded(requestID: t1.requestID, action: .ask(questions: ["What time?"])),
            policy: policy
        )
        (state, _) = KnotFlowReducer.reduce(state: state, event: .updateAnswer(index: 0, text: "3 PM"), policy: policy)
        (state, _) = KnotFlowReducer.reduce(state: state, event: .saveRaw, policy: policy)

        if case .saving(let saving) = state {
            #expect(saving.draft.category == "Inbox")
            #expect(saving.draft.body.contains("- Q: What time?\n  A: 3 PM"))
            #expect(!saving.draft.body.contains("问："))
        } else {
            Issue.record("Expected saving state")
        }
    }

    @Test("Matching .cancelled and .outputTruncated LLM errors enter fallback preview, and .discard is ignored while .saving")
    func cancelledFallbackAndIgnoreDiscardWhileSaving() {
        let policy = makePolicy()

        // 1. Current request receiving .cancelled enters fallback preview with reason "cancelled"
        var state = KnotFlowState.composing(ComposingContext(rawInput: "测试取消兜底"))
        (state, _) = KnotFlowReducer.reduce(state: state, event: .submitToAI, policy: policy)
        guard case .thinking(let t1) = state else {
            Issue.record("Expected thinking state")
            return
        }
        let (afterCancelErr, cancelEffects) = KnotFlowReducer.reduce(
            state: state,
            event: .llmFailed(requestID: t1.requestID, error: .cancelled),
            policy: policy
        )
        #expect(cancelEffects == [.persist])
        if case .preview(let preview) = afterCancelErr {
            #expect(preview.isFallback == true)
            #expect(preview.fallbackReason == "cancelled")
            #expect(preview.draft.body == "测试取消兜底")
        } else {
            Issue.record("Expected fallback preview on matching .cancelled error")
        }

        // 2. .outputTruncated maps to fallbackReason "output_truncated"
        let (afterTruncatedErr, _) = KnotFlowReducer.reduce(
            state: state,
            event: .llmFailed(requestID: t1.requestID, error: .outputTruncated),
            policy: policy
        )
        if case .preview(let preview) = afterTruncatedErr {
            #expect(preview.isFallback == true)
            #expect(preview.fallbackReason == "output_truncated")
        } else {
            Issue.record("Expected fallback preview on .outputTruncated error")
        }

        // 3. .discard while .saving is ignored so attachments are not deleted before save completes
        let att = AttachmentRef(relativePath: "assets/2026-12/keep.png", originalFilename: "keep.png")
        let draft = MemoryDraft(
            title: "保存中的记忆",
            category: "工作",
            body: "正文",
            rawInput: "正文",
            attachments: [att]
        )
        let savingState = KnotFlowState.saving(SavingContext(draft: draft, previousPreview: nil, lastRequestID: 1))
        let (afterDiscard, discardEffects) = KnotFlowReducer.reduce(
            state: savingState,
            event: .discard,
            policy: policy
        )
        #expect(afterDiscard == savingState)
        #expect(discardEffects.isEmpty)
    }

    @Test("setAttachments replaces attachment list with persist-only effect across active states and is ignored while saving")
    func setAttachmentsAcrossStates() {
        let policy = makePolicy()
        let oldRef = AttachmentRef(relativePath: "assets/2026-12/old.png", originalFilename: "photo.png")
        let newRef1 = AttachmentRef(relativePath: "assets/2026-12/photo-2.png", originalFilename: "photo.png")
        let newRef2 = AttachmentRef(relativePath: "assets/2026-12/doc.pdf", originalFilename: "doc.pdf")
        let replacement = [newRef1, newRef2]

        // 1. composing
        let composing = KnotFlowState.composing(ComposingContext(rawInput: "草稿", attachments: [oldRef]))
        let (afterComposing, composingEffects) = KnotFlowReducer.reduce(
            state: composing,
            event: .setAttachments(replacement),
            policy: policy
        )
        #expect(composingEffects == [.persist])
        if case .composing(let ctx) = afterComposing {
            #expect(ctx.attachments == replacement)
        } else {
            Issue.record("Expected composing state")
        }

        // 2. thinking
        let thinking = KnotFlowState.thinking(ThinkingContext(
            requestID: 1,
            round: 1,
            rawInput: "草稿",
            attachments: [oldRef]
        ))
        let (afterThinking, thinkingEffects) = KnotFlowReducer.reduce(
            state: thinking,
            event: .setAttachments(replacement),
            policy: policy
        )
        #expect(thinkingEffects == [.persist])
        if case .thinking(let ctx) = afterThinking {
            #expect(ctx.attachments == replacement)
        } else {
            Issue.record("Expected thinking state")
        }

        // 3. grilling
        let grilling = KnotFlowState.grilling(GrillingContext(
            round: 1,
            rawInput: "草稿",
            attachments: [oldRef],
            questions: [GrillQuestion(id: "r1-q1", prompt: "补充细节？")],
            answers: [""],
            lastRequestID: 1
        ))
        let (afterGrilling, grillingEffects) = KnotFlowReducer.reduce(
            state: grilling,
            event: .setAttachments(replacement),
            policy: policy
        )
        #expect(grillingEffects == [.persist])
        if case .grilling(let ctx) = afterGrilling {
            #expect(ctx.attachments == replacement)
        } else {
            Issue.record("Expected grilling state")
        }

        // 4. preview (updates both ctx.attachments and ctx.draft.attachments; confirmSave carries new attachments)
        let draft = MemoryDraft(
            title: "带附件的记忆",
            category: "工作",
            body: "正文",
            rawInput: "草稿",
            attachments: [oldRef]
        )
        let preview = KnotFlowState.preview(PreviewContext(
            draft: draft,
            isFallback: false,
            rawInput: "草稿",
            attachments: [oldRef],
            lastRequestID: 1
        ))
        let (afterPreview, previewEffects) = KnotFlowReducer.reduce(
            state: preview,
            event: .setAttachments(replacement),
            policy: policy
        )
        #expect(previewEffects == [.persist])
        if case .preview(let ctx) = afterPreview {
            #expect(ctx.attachments == replacement)
            #expect(ctx.draft.attachments == replacement)
        } else {
            Issue.record("Expected preview state")
        }

        let (savingAfterConfirm, confirmEffects) = KnotFlowReducer.reduce(
            state: afterPreview,
            event: .confirmSave,
            policy: policy
        )
        if case .saving(let savingCtx) = savingAfterConfirm {
            #expect(savingCtx.draft.attachments == replacement)
            #expect(confirmEffects.contains(.save(savingCtx.draft)))
        } else {
            Issue.record("Expected saving state after confirmSave")
        }

        // 5. saving (ignored)
        let (afterSaving, savingEffects) = KnotFlowReducer.reduce(
            state: savingAfterConfirm,
            event: .setAttachments([oldRef]),
            policy: policy
        )
        #expect(afterSaving == savingAfterConfirm)
        #expect(savingEffects.isEmpty)
    }

    @Test("The model is told the attachment names, so a file without text is not an empty note")
    func attachmentNamesReachThePrompt() throws {
        let policy = KnotFlowPolicy(taxonomy: .defaultTaxonomy(for: .zhHans), modelName: "m", language: .zhHans)
        let ref = AttachmentRef(relativePath: "assets/2026-12/合同-2.pdf", originalFilename: "合同.pdf")
        let (_, effects) = KnotFlowReducer.reduce(
            state: .composing(ComposingContext(attachments: [ref])),
            event: .submitToAI,
            policy: policy
        )
        let request = try #require(effects.lazy.compactMap { effect -> KnotLLMRequest? in
            if case .callLLM(let request) = effect { return request }
            return nil
        }.first)
        let prompt = PromptBuilder.buildUserPrompt(context: request.makePromptContext(taxonomy: policy.taxonomy))
        #expect(prompt.contains("<attachments>") && prompt.contains("- 合同.pdf\n"))

        let plain = KnotLLMRequest(requestID: 1, round: 1, rawInput: "只有文字")
        #expect(!PromptBuilder.buildUserPrompt(context: plain.makePromptContext(taxonomy: policy.taxonomy)).contains("<attachments>"))
    }
}
