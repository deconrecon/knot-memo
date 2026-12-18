import Foundation
import Testing
@testable import KnotCore

/// End-to-end acceptance run against a live OpenAI-compatible model.
/// Drives `KnotFlowReducer` exactly like the panel controller does, answering
/// grill questions from a script, and saves the results into a real memory root.
///
/// Skipped unless `KNOT_ACCEPT_ROOT`, `KNOT_LLM_BASE_URL` and `KNOT_LLM_MODEL` are set.
/// Set `KNOT_LLM_DISABLE_THINKING=1` to disable model thinking (`chat_template_kwargs.enable_thinking=false`).
/// Never point `KNOT_ACCEPT_ROOT` at a vault you care about: it writes notes, INDEX.md and AGENTS.md.
@Suite("Live flow acceptance")
struct LiveFlowAcceptanceTests {
    /// One scripted capture: the raw input and, per grill round, the answer typed into the first box.
    struct Script {
        let input: String
        let roundAnswers: [String]
    }

    static let scripts: [Script] = [
        Script(input: "周三 牙医", roundAnswers: ["下周三下午三点洗牙，在小区门口那家诊所"]),
        Script(input: "备用钥匙放在门口第二个花盆底下", roundAnswers: []),
        Script(input: "那个参数调小就收敛了", roundAnswers: ["训练脚本里的学习率，从 1e-3 调到 3e-4 后损失不再震荡"]),
        Script(input: "快递到了，驿站取件码 38-2-104", roundAnswers: []),
    ]

    @Test(
        "Drive the full flow against a live model (skipped unless KNOT_ACCEPT_ROOT is set)",
        .enabled(if: ProcessInfo.processInfo.environment["KNOT_ACCEPT_ROOT"] != nil)
    )
    func liveFlow() async throws {
        let env = ProcessInfo.processInfo.environment
        let root = URL(fileURLWithPath: try #require(env["KNOT_ACCEPT_ROOT"]), isDirectory: true)
        let disableThinking = env["KNOT_LLM_DISABLE_THINKING"] == "1"
        let config = KnotConfig(
            rootDirectoryPath: root.path,
            baseURL: try #require(env["KNOT_LLM_BASE_URL"]),
            modelName: try #require(env["KNOT_LLM_MODEL"]),
            thinkingMode: disableThinking ? .off : .auto,
            timeoutSeconds: 180
        )
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let taxonomy = try TaxonomyStore(rootDirectory: root).loadOrCreate(defaultLanguage: .zhHans)
        let policy = KnotFlowPolicy(
            taxonomy: taxonomy,
            modelName: config.modelName,
            language: .zhHans
        )
        let store = MemoryStore(rootDirectory: root)
        let client = OpenAICompatibleClient()

        for script in Self.scripts {
            var state = KnotFlowState.initial
            var queue: [KnotEffect] = []
            func apply(_ event: KnotFlowEvent) {
                let (next, effects) = KnotFlowReducer.reduce(state: state, event: event, policy: policy)
                state = next
                queue.append(contentsOf: effects)
            }

            print("ACCEPT| 输入：\(script.input)")
            apply(.updateInput(script.input))
            apply(.submitToAI)
            var roundIndex = 0
            var saved = false

            for _ in 0..<20 {
                while !queue.isEmpty {
                    switch queue.removeFirst() {
                    case .callLLM(let request):
                        let context = PromptContext(
                            rawInput: request.rawInput,
                            qaHistory: request.qaHistory,
                            taxonomy: taxonomy,
                            frequentTags: (try? store.topTags(limit: 30)) ?? [],
                            currentDate: Date(),
                            forceDraft: request.forceDraft,
                            maxQuestions: 3
                        )
                        let started = Date()
                        do {
                            let action = try await client.complete(context: context, config: config, apiKey: nil)
                            print(String(
                                format: "ACCEPT|   第 %d 轮模型调用 %.1f 秒%@",
                                request.round,
                                Date().timeIntervalSince(started),
                                request.forceDraft ? "（要求直接起草）" : ""
                            ))
                            apply(.llmSucceeded(requestID: request.requestID, action: action))
                        } catch let error as LLMError {
                            print("ACCEPT|   模型出错：\(error)")
                            apply(.llmFailed(requestID: request.requestID, error: error))
                        }
                    case .save(let draft):
                        let result = try store.save(draft: draft, taxonomy: taxonomy, language: .zhHans)
                        try IndexBuilder(rootDirectory: root).rebuildAll(store: store, taxonomy: taxonomy, language: .zhHans)
                        print("ACCEPT|   已存入：\(result.relativePath)")
                        saved = true
                        apply(.saveSucceeded(relativePath: result.relativePath))
                    default:
                        break
                    }
                }

                switch state {
                case .grilling(let grilling):
                    let answer = roundIndex < script.roundAnswers.count ? script.roundAnswers[roundIndex] : ""
                    roundIndex += 1
                    for (index, question) in grilling.questions.enumerated() {
                        let text = index == 0 ? answer : ""
                        print("ACCEPT|   问：\(question.prompt)  → 答：\(text.isEmpty ? "（空）" : text)")
                        apply(.updateAnswer(index: index, text: text))
                    }
                    apply(.submitAnswers)
                case .preview(let preview):
                    let fallback = preview.isFallback ? "（兜底草稿：\(preview.fallbackReason ?? "")）" : ""
                    print("ACCEPT|   草稿\(fallback)：[\(preview.draft.category)] \(preview.draft.title)  标签：\(preview.draft.tags.joined(separator: "、"))")
                    apply(.confirmSave)
                case .composing:
                    break
                case .thinking, .saving:
                    if queue.isEmpty { Issue.record("流程卡在 \(state)") }
                }
                if saved, case .composing = state { break }
            }
            #expect(saved, "「\(script.input)」没有存下来")
        }
    }
}
