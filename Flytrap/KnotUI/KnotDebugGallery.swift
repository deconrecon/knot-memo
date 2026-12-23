import AppKit
import Darwin
import Foundation
import KnotCore
import SwiftUI

/// Offscreen UI gallery renderer for visual inspection.
/// Activated when `KNOT_DEBUG_GALLERY_DIR` is set at launch: renders all themes × appearances × states
/// plus menu bar icon variants at 2× into PNG files using isolated temporary storage, without showing
/// UI, touching the real memory vault, or issuing network requests.
@MainActor
enum KnotDebugGallery {
    static var outputDirectory: URL? {
        guard let raw = ProcessInfo.processInfo.environment["KNOT_DEBUG_GALLERY_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: raw, isDirectory: true)
    }

    private struct SampleCase {
        let index: Int
        let slug: String
        let state: KnotFlowState
        let textInput: String
        let fixedThinkingElapsed: Double?
        let forcedGrillingFocusIndex: Int?
        let forceShowModelTooltip: Bool
        let isPanelPinned: Bool
        let toastMessage: String?
        let toastIsError: Bool
        let showOpenSettingsHint: Bool
        var cleanupPendingConfirmation: [StoredMemoryEntry] = []
        var cleanupLastRun: ArchiveRunResult? = nil
        var cleanupShowUndoNotice: Bool = false
    }

    private struct FindSampleCase {
        let index: Int
        let slug: String
        let query: String
        let selectedCategory: String?
        let showsTodosOnly: Bool
        let debugTodayString: String?
        let results: [MemorySearchResult]
        let selectedIndex: Int
        let editState: KnotFindController.EditState?
        let supplementState: KnotFindController.SupplementState?
        let pendingDeletePath: String?
        // KNOT-HOOK: history samples read their own library
        var snapshot: [StoredMemoryEntry]? = nil
        var historyDates: [String: Date] = [:]
        var historyState: KnotFindController.HistoryState? = nil
    }

    static func runAndExit(to outputDir: URL) -> Never {
        run(to: outputDir)
        Darwin.exit(0)
    }

    static func run(to outputDir: URL) {
        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        KnotAppIconRenderer.writeIconset(to: outputDir.appendingPathComponent("Knot.iconset", isDirectory: true))

        let suiteName = "app.knotmemo.gallery.\(UUID().uuidString)"
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("knot-gallery-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        defer {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempRoot)
        }

        let isolatedDefaults = UserDefaults(suiteName: suiteName) ?? UserDefaults()
        let settings = KnotSettingsStore(
            defaults: isolatedDefaults,
            keychain: InMemoryKeychainStore()
        )
        var baseConfig = KnotConfig(
            rootDirectoryPath: tempRoot.path,
            baseURL: "http://127.0.0.1:8080/v1",
            modelName: "sample-model",
            interfaceLanguage: .zhHans,
            appearance: .light,
            theme: .paper,
            enableDictation: false
        )
        settings.config = baseConfig

        let controller = KnotFlowController(
            settingsStore: settings,
            persistenceURL: tempRoot.appendingPathComponent("pending-gallery.json", isDirectory: false)
        )
        let findController = KnotFindController(
            settingsStore: settings,
            observeSettings: false
        )
        let cleanupController = KnotCleanupController(
            settingsStore: settings,
            findController: findController
        )

        let findTempRoot = tempRoot.appendingPathComponent("find-vault", isDirectory: true)
        try? FileManager.default.createDirectory(at: findTempRoot, withIntermediateDirectories: true)
        let findEntries = populateFindSampleVault(at: findTempRoot)
        let historyRoot = tempRoot.appendingPathComponent("history-vault", isDirectory: true)
        try? FileManager.default.createDirectory(at: historyRoot, withIntermediateDirectories: true)
        let findSamples = makeRichSamples(at: tempRoot.appendingPathComponent("rich-vault", isDirectory: true))

        let samples = makeSamples(settings: settings, rootDirectory: tempRoot)
        let themes: [(AppTheme, String)] = [
            (.paper, "paper"),
            (.ruler, "ruler"),
            (.clear, "clear"),
        ]
        let appearances: [(AppAppearance, NSAppearance.Name, ColorScheme, String)] = [
            (.light, .aqua, .light, "light"),
            (.dark, .darkAqua, .dark, "dark"),
        ]

        for (themeKind, themeSlug) in themes {
            for (appAppearance, nsAppearanceName, colorScheme, appearanceSlug) in appearances {
                guard let nsAppearance = NSAppearance(named: nsAppearanceName) else { continue }
                NSApp.appearance = nsAppearance

                baseConfig.rootDirectoryPath = tempRoot.path
                baseConfig.theme = themeKind
                baseConfig.appearance = appAppearance
                settings.config = baseConfig

                findController.applyDebugGalleryState(isActive: false)

                for sample in samples {
                    controller.applyDebugGalleryState(
                        sample.state,
                        toastMessage: sample.toastMessage,
                        toastIsError: sample.toastIsError,
                        showOpenSettingsHint: sample.showOpenSettingsHint,
                        grillingFocusedIndex: sample.forcedGrillingFocusIndex ?? 0
                    )
                    cleanupController.applyDebugGalleryState(
                        pendingConfirmation: sample.cleanupPendingConfirmation,
                        lastRun: sample.cleanupLastRun,
                        showUndoNotice: sample.cleanupShowUndoNotice
                    )

                    let rootView = KnotPanelShellView(
                        controller: controller,
                        findController: findController,
                        cleanupController: cleanupController,
                        settings: settings,
                        textInput: .constant(sample.textInput),
                        isPanelPinned: sample.isPanelPinned,
                        fixedThinkingElapsed: sample.fixedThinkingElapsed,
                        forcedGrillingFocusIndex: sample.forcedGrillingFocusIndex,
                        forceShowModelTooltip: sample.forceShowModelTooltip
                    )
                    .environment(\.colorScheme, colorScheme)
                    .environment(\.knotSolidGlassFallback, true)

                    let filename = "\(themeSlug)-\(appearanceSlug)-\(sample.index)-\(sample.slug).png"
                    let fileURL = outputDir.appendingPathComponent(filename, isDirectory: false)
                    renderSwiftUIView(
                        rootView,
                        width: KnotPanelShellView.panelWidth,
                        appearance: nsAppearance,
                        to: fileURL
                    )
                }

                // Find mode gallery: 10-find-results .. 15-find-delete-confirm (680pt wide)
                baseConfig.rootDirectoryPath = findTempRoot.path
                settings.config = baseConfig
                controller.applyDebugGalleryState(.composing(ComposingContext(rawInput: "")))
                cleanupController.applyDebugGalleryState()

                for findSample in findSamples {
                    findController.applyDebugGalleryState(
                        isActive: true,
                        query: findSample.query,
                        selectedCategory: findSample.selectedCategory,
                        showsTodosOnly: findSample.showsTodosOnly,
                        debugTodayString: findSample.debugTodayString,
                        snapshot: findSample.snapshot ?? findEntries,
                        results: findSample.results,
                        selectedIndex: findSample.selectedIndex,
                        editState: findSample.editState,
                        supplementState: findSample.supplementState,
                        pendingDeletePath: findSample.pendingDeletePath,
                        historyDates: findSample.historyDates,
                        historyState: findSample.historyState
                    )

                    let rootView = KnotPanelShellView(
                        controller: controller,
                        findController: findController,
                        cleanupController: cleanupController,
                        settings: settings,
                        textInput: .constant("")
                    )
                    .environment(\.colorScheme, colorScheme)
                    .environment(\.knotSolidGlassFallback, true)

                    let filename = "\(themeSlug)-\(appearanceSlug)-\(findSample.index)-\(findSample.slug).png"
                    let fileURL = outputDir.appendingPathComponent(filename, isDirectory: false)
                    renderSwiftUIView(
                        rootView,
                        width: KnotPanelShellView.findPanelWidth,
                        appearance: nsAppearance,
                        to: fileURL
                    )
                }
            }
        }

        renderMenuBarSamples(to: outputDir)

        // Settings window gallery: 3 themes × 2 appearances × 4 tabs = 24 PNGs at actual window height.
        var settingsConfig = baseConfig
        settingsConfig.modelName = "local-model-8b"
        for (themeKind, themeSlug) in themes {
            for (appAppearance, nsAppearanceName, colorScheme, appearanceSlug) in appearances {
                guard let nsAppearance = NSAppearance(named: nsAppearanceName) else { continue }
                NSApp.appearance = nsAppearance
                settingsConfig.theme = themeKind
                settingsConfig.appearance = appAppearance
                settings.config = settingsConfig

                for tab in KnotSettingsTab.allCases {
                    let preview = KnotSettingsDebugPreview(
                        tab: tab,
                        forcedHoveredCategoryName: tab == .library ? L10n.categoryResearch.text(.zhHans) : nil,
                        forcedConnectionSuccessElapsed: tab == .ai ? "1.2" : nil,
                        sampleModels: tab == .ai ? ["local-model-8b", "local-model-32b"] : [],
                        displayRootPathOverride: "~/Documents/Knot/Vault",
                        displayMCPPathOverride: "/Applications/Knot.app/Contents/MacOS/knot-mcp",
                        displayLaunchAtLoginOverride: true
                    )
                    let windowState = KnotSettingsWindowState(selectedTab: tab)
                    let settingsView = KnotSettingsView(
                        settings: settings,
                        controller: controller,
                        windowState: windowState,
                        debugPreview: preview
                    )
                    .environment(\.colorScheme, colorScheme)

                    renderSwiftUIView(
                        settingsView,
                        width: KnotSettingsView.windowWidth,
                        appearance: nsAppearance,
                        to: outputDir.appendingPathComponent(
                            "settings-\(themeSlug)-\(appearanceSlug)-\(tab.slug).png",
                            isDirectory: false
                        ),
                        maxHeight: KnotSettingsView.maxWindowHeight
                    )
                }
            }
        }
    }

    // MARK: - Sample Data (Generic Examples Only)

    private static func makeSamples(settings: KnotSettingsStore, rootDirectory: URL) -> [SampleCase] {
        let composingEmpty = SampleCase(
            index: 1,
            slug: "composing-empty",
            state: .composing(ComposingContext(rawInput: "")),
            textInput: "",
            fixedThinkingElapsed: nil,
            forcedGrillingFocusIndex: nil,
            forceShowModelTooltip: false,
            isPanelPinned: false,
            toastMessage: nil,
            toastIsError: false,
            showOpenSettingsHint: false
        )

        let sampleSentence = "下周三下午三点去市中心诊所洗牙"
        let composingText = SampleCase(
            index: 2,
            slug: "composing-text",
            state: .composing(ComposingContext(rawInput: sampleSentence)),
            textInput: sampleSentence,
            fixedThinkingElapsed: nil,
            forcedGrillingFocusIndex: nil,
            forceShowModelTooltip: false,
            isPanelPinned: false,
            toastMessage: nil,
            toastIsError: false,
            showOpenSettingsHint: false
        )

        let thinking = SampleCase(
            index: 3,
            slug: "thinking",
            state: .thinking(ThinkingContext(
                requestID: 1,
                round: 1,
                rawInput: "周三 牙医"
            )),
            textInput: "周三 牙医",
            fixedThinkingElapsed: 4.2,
            forcedGrillingFocusIndex: nil,
            forceShowModelTooltip: false,
            isPanelPinned: false,
            toastMessage: nil,
            toastIsError: false,
            showOpenSettingsHint: false
        )

        let grilling = SampleCase(
            index: 4,
            slug: "grilling",
            state: .grilling(GrillingContext(
                round: 1,
                rawInput: "周三 牙医",
                questions: [
                    GrillQuestion(id: "r1-q1", prompt: "具体几点去？"),
                    GrillQuestion(id: "r1-q2", prompt: "去哪家诊所、做什么项目？"),
                    GrillQuestion(id: "r1-q3", prompt: "需要提前准备什么吗？"),
                ],
                answers: ["下午三点", "", ""],
                lastRequestID: 1
            )),
            textInput: "",
            fixedThinkingElapsed: nil,
            forcedGrillingFocusIndex: 1,
            forceShowModelTooltip: false,
            isPanelPinned: false,
            toastMessage: nil,
            toastIsError: false,
            showOpenSettingsHint: false
        )

        let previewDraft = MemoryDraft(
            title: "2026-12-23 洗牙",
            category: L10n.categoryLife.text(.zhHans),
            suggestedNewCategory: nil,
            tags: ["牙医", "日程"],
            summary: "下周三下午三点市中心诊所洗牙",
            body: "已预约 2026-12-23（周三）下午 3:00 在市中心诊所洗牙，提前 10 分钟到达前台登记。",
            rawInput: "周三 牙医",
            qaHistory: [QATurn(question: "具体几点去？", answer: "下午三点")],
            status: .organized,
            model: "sample-model"
        )
        let preview = SampleCase(
            index: 5,
            slug: "preview",
            state: .preview(KnotCore.PreviewContext(
                draft: previewDraft,
                isFallback: false,
                rawInput: "周三 牙医",
                lastRequestID: 2
            )),
            textInput: "",
            fixedThinkingElapsed: nil,
            forcedGrillingFocusIndex: nil,
            forceShowModelTooltip: false,
            isPanelPinned: false,
            toastMessage: nil,
            toastIsError: false,
            showOpenSettingsHint: false
        )

        let fallbackDraft = MemoryDraft(
            title: "周三 牙医",
            category: L10n.categoryInbox.text(.zhHans),
            suggestedNewCategory: nil,
            tags: [],
            summary: "",
            body: "周三 牙医",
            rawInput: "周三 牙医",
            status: .raw,
            model: nil
        )
        let previewFallback = SampleCase(
            index: 6,
            slug: "preview-fallback",
            state: .preview(KnotCore.PreviewContext(
                draft: fallbackDraft,
                isFallback: true,
                fallbackReason: "timeout",
                rawInput: "周三 牙医",
                lastRequestID: 3
            )),
            textInput: "",
            fixedThinkingElapsed: nil,
            forcedGrillingFocusIndex: nil,
            forceShowModelTooltip: false,
            isPanelPinned: false,
            toastMessage: nil,
            toastIsError: false,
            showOpenSettingsHint: false
        )

        let toastError = SampleCase(
            index: 7,
            slug: "toast-error",
            state: .composing(ComposingContext(rawInput: "周三 牙医")),
            textInput: "周三 牙医",
            fixedThinkingElapsed: nil,
            forcedGrillingFocusIndex: nil,
            forceShowModelTooltip: false,
            isPanelPinned: false,
            toastMessage: settings.t(.errorModelUnavailable),
            toastIsError: true,
            showOpenSettingsHint: true
        )

        let sampleStore = MemoryStore(rootDirectory: rootDirectory)
        var imageAttachments: [AttachmentRef] = []
        let swatchColors: [NSColor] = [
            NSColor(knotHex: 0xC2452D),
            NSColor(knotHex: 0x3B6E8C),
        ]
        for color in swatchColors {
            if let png = makeSolidColorPNG(width: 64, height: 64, color: color),
               let ref = try? sampleStore.importAttachment(data: png, fileExtension: "png") {
                imageAttachments.append(ref)
            }
        }
        let imageSentence = "周三诊所预约确认截图已附上"
        let composingImage = SampleCase(
            index: 8,
            slug: "composing-image",
            state: .composing(ComposingContext(rawInput: imageSentence, attachments: imageAttachments)),
            textInput: imageSentence,
            fixedThinkingElapsed: nil,
            forcedGrillingFocusIndex: nil,
            forceShowModelTooltip: false,
            isPanelPinned: false,
            toastMessage: nil,
            toastIsError: false,
            showOpenSettingsHint: false
        )

        let modelHover = SampleCase(
            index: 9,
            slug: "model-hover",
            state: .composing(ComposingContext(rawInput: sampleSentence)),
            textInput: sampleSentence,
            fixedThinkingElapsed: nil,
            forcedGrillingFocusIndex: nil,
            forceShowModelTooltip: true,
            isPanelPinned: false,
            toastMessage: nil,
            toastIsError: false,
            showOpenSettingsHint: false
        )

        // KNOT-HOOK: Capture mode with pinned panel button active
        let capturePinned = SampleCase(
            index: 16,
            slug: "capture-pinned",
            state: .composing(ComposingContext(rawInput: sampleSentence)),
            textInput: sampleSentence,
            fixedThinkingElapsed: nil,
            forcedGrillingFocusIndex: nil,
            forceShowModelTooltip: false,
            isPanelPinned: true,
            toastMessage: nil,
            toastIsError: false,
            showOpenSettingsHint: false
        )

        // KNOT-HOOK: Temporary cleanup confirmation banner (6 expired items -> 5 listed + overflow line)
        let inboxName = L10n.categoryInbox.text(.zhHans)
        let cleanupSampleDate = makeGalleryDate(day: 1, hour: 10, minute: 0)
        let cleanupTitles = [
            "驿站取件码 38-2-104",
            "临时会议室 Wi-Fi 密码",
            "下午外卖满减链接",
            "快递柜开柜码 7492",
            "一次性测试账号说明",
            "周五拼车群临时通知",
        ]
        let cleanupEntries: [StoredMemoryEntry] = cleanupTitles.enumerated().map { idx, title in
            var note = MemoryNote(
                id: "knot-20261201-10000\(idx)-c12\(idx)",
                title: title,
                category: inboxName,
                created: cleanupSampleDate,
                body: title
            )
            note.importance = .low
            note.expires = "2026-12-15"
            return StoredMemoryEntry(
                relativePath: "\(inboxName)/2026-12-01-\(idx + 1).md",
                categoryFolder: inboxName,
                note: note
            )
        }
        let cleanupConfirm = SampleCase(
            index: 19,
            slug: "cleanup-confirm",
            state: .composing(ComposingContext(rawInput: "")),
            textInput: "",
            fixedThinkingElapsed: nil,
            forcedGrillingFocusIndex: nil,
            forceShowModelTooltip: false,
            isPanelPinned: false,
            toastMessage: nil,
            toastIsError: false,
            showOpenSettingsHint: false,
            cleanupPendingConfirmation: cleanupEntries
        )

        // KNOT-HOOK: Temporary cleanup post-archive undo banner
        let sampleArchiveRun = ArchiveRunResult(
            timestamp: makeGalleryDate(day: 18, hour: 9, minute: 0),
            items: [
                ArchivedMemoryItem(
                    originalPath: "\(inboxName)/2026-12-01-1.md",
                    archivedPath: ".knot/archive/\(inboxName)/2026-12-01-1.md",
                    title: cleanupTitles[0]
                ),
                ArchivedMemoryItem(
                    originalPath: "\(inboxName)/2026-12-01-2.md",
                    archivedPath: ".knot/archive/\(inboxName)/2026-12-01-2.md",
                    title: cleanupTitles[1]
                ),
            ]
        )
        let cleanupUndo = SampleCase(
            index: 20,
            slug: "cleanup-undo",
            state: .composing(ComposingContext(rawInput: "")),
            textInput: "",
            fixedThinkingElapsed: nil,
            forcedGrillingFocusIndex: nil,
            forceShowModelTooltip: false,
            isPanelPinned: false,
            toastMessage: nil,
            toastIsError: false,
            showOpenSettingsHint: false,
            cleanupLastRun: sampleArchiveRun,
            cleanupShowUndoNotice: true
        )

        return [
            composingEmpty,
            composingText,
            thinking,
            grilling,
            preview,
            previewFallback,
            toastError,
            composingImage,
            modelHover,
            capturePinned,
            cleanupConfirm,
            cleanupUndo,
        ]
    }

    nonisolated private static func makeGalleryDate(month: Int = 12, day: Int, hour: Int, minute: Int = 0) -> Date {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = .current
        components.year = 2026
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = 0
        return components.date ?? Date()
    }

    private static func populateFindSampleVault(at rootDirectory: URL) -> [StoredMemoryEntry] {
        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        let assetStore = MemoryStore(
            rootDirectory: rootDirectory,
            now: { makeGalleryDate(day: 15, hour: 15, minute: 0) },
            randomHex: { "10a1" }
        )

        var dentalAttachments: [AttachmentRef] = []
        if let png = makeSolidColorPNG(width: 96, height: 96, color: NSColor(knotHex: 0x3B6E8C)),
           let ref = try? assetStore.importAttachment(data: png, fileExtension: "png") {
            dentalAttachments.append(ref)
        }

        struct SeedMemory {
            let date: Date
            let hex: String
            let draft: MemoryDraft
        }

        let seeds: [SeedMemory] = [
            SeedMemory(
                date: makeGalleryDate(day: 15, hour: 15, minute: 0),
                hex: "a001",
                draft: MemoryDraft(
                    title: "2026-12-23 洗牙",
                    category: L10n.categoryLife.text(.zhHans),
                    tags: ["牙医", "日程"],
                    summary: "下周三下午三点，小区门口诊所洗牙",
                    body: """
                    **时间**：2026-12-23（周三）15:00
                    **地点**：小区门口那家诊所
                    **事项**：洗牙

                    - 提前 10 分钟到前台登记
                    - 记得带医保卡
                    """,
                    rawInput: "周三 牙医",
                    qaHistory: [
                        QATurn(question: "几点、去哪家？", answer: "下午三点，小区门口那家")
                    ],
                    status: .organized,
                    model: "sample-model",
                    attachments: dentalAttachments
                )
            ),
            SeedMemory(
                date: makeGalleryDate(day: 14, hour: 17, minute: 30),
                hex: "a002",
                draft: MemoryDraft(
                    title: "季度复盘会纪要",
                    category: L10n.categoryWork.text(.zhHans),
                    tags: ["复盘", "排期"],
                    summary: "整理了 Q4 交付节奏与下季度三项重点目标",
                    body: """
                    ### 重点结论

                    - 核心工具链已完成第一阶段验收
                    - 下季度优先降低构建耗时并补齐自动化测试
                    """,
                    rawInput: "季度复盘结论",
                    status: .organized,
                    model: "sample-model"
                )
            ),
            SeedMemory(
                date: makeGalleryDate(day: 14, hour: 11, minute: 15),
                hex: "a003",
                draft: MemoryDraft(
                    title: "Swift 并发任务取消备忘",
                    category: L10n.categoryResearch.text(.zhHans),
                    tags: ["Swift", "并发"],
                    summary: "防抖检索时在 sleep 后和后台计算返回前都要检查取消状态",
                    body: """
                    在输入防抖场景里，每次新任务启动前先取消旧 `Task`，并在 `Task.sleep` 之后以及结果回到主线程前检查 `Task.isCancelled`。
                    """,
                    rawInput: "swift task cancel",
                    status: .organized,
                    model: "sample-model"
                )
            ),
            SeedMemory(
                date: makeGalleryDate(day: 13, hour: 18, minute: 20),
                hex: "a004",
                draft: MemoryDraft(
                    title: "本地缓存路径权限排查",
                    category: L10n.categoryGotchas.text(.zhHans),
                    tags: ["排查", "权限"],
                    summary: "沙盒外目录未先创建父路径会导致原子写入直接失败",
                    body: "写入缓存文件前务必先 `createDirectory(withIntermediateDirectories: true)`，否则 `.atomic` 写入会报目录不存在。",
                    rawInput: "缓存目录写入失败",
                    status: .organized,
                    model: "sample-model"
                )
            ),
            SeedMemory(
                date: makeGalleryDate(day: 12, hour: 20, minute: 10),
                hex: "a005",
                draft: MemoryDraft(
                    title: "洗牙后的护牙注意事项",
                    category: L10n.categoryLife.text(.zhHans),
                    tags: ["牙医", "健康"],
                    summary: "洗牙后两天内少喝深色饮品，换用软毛牙刷",
                    body: """
                    - 洗牙后 48 小时内减少咖啡、浓茶等深色饮料
                    - 牙龈轻微敏感属正常现象，用温水漱口即可
                    """,
                    rawInput: "洗牙后注意点",
                    status: .organized,
                    model: "sample-model"
                )
            ),
            SeedMemory(
                date: makeGalleryDate(day: 11, hour: 14, minute: 45),
                hex: "a006",
                draft: MemoryDraft(
                    title: "周末阅读清单思路",
                    category: L10n.categoryIdeas.text(.zhHans),
                    tags: ["阅读", "灵感"],
                    summary: "把长文章按主题拆成 15 分钟卡片，周末集中消化",
                    body: "每次读完只记三条可落地的结论，避免摘抄过长之后再也不翻。",
                    rawInput: "书单拆卡片",
                    status: .organized,
                    model: "sample-model"
                )
            ),
            SeedMemory(
                date: makeGalleryDate(day: 10, hour: 16, minute: 0),
                hex: "a007",
                draft: MemoryDraft(
                    title: "常用终端快捷键参考",
                    category: L10n.categoryReference.text(.zhHans),
                    tags: ["效率", "快捷键"],
                    summary: "Control+A/E 跳行首尾，Control+R 反向搜索历史命令",
                    body: """
                    - `Ctrl+A` / `Ctrl+E`：跳到行首或行尾
                    - `Ctrl+R`：反向检索历史命令
                    - `Ctrl+W`：删除光标前一个词
                    """,
                    rawInput: "终端快捷键",
                    status: .organized,
                    model: "sample-model"
                )
            ),
            SeedMemory(
                date: makeGalleryDate(day: 9, hour: 19, minute: 10),
                hex: "a008",
                draft: MemoryDraft(
                    title: "净水器滤芯型号记录",
                    category: L10n.categoryLife.text(.zhHans),
                    tags: ["居家"],
                    summary: "前置复合滤芯型号 CF-200，每半年更换一次",
                    body: "记录一下家里净水器滤芯型号，下次换季提醒时直接按型号补货。",
                    rawInput: "净水器滤芯 CF-200",
                    status: .organized,
                    model: "sample-model"
                )
            ),
            SeedMemory(
                date: makeGalleryDate(day: 8, hour: 9, minute: 30),
                hex: "a009",
                draft: MemoryDraft(
                    title: "年度体检与口腔检查计划",
                    category: L10n.categoryLife.text(.zhHans),
                    tags: ["体检", "计划"],
                    summary: "年底前安排常规体检，顺便做一次口腔检查和洗牙",
                    body: "把常规体检和年底洗牙排在同一周，请半天假一次办完。",
                    rawInput: "年底体检顺便洗牙",
                    status: .organized,
                    model: "sample-model"
                )
            ),
            SeedMemory(
                date: makeGalleryDate(day: 7, hour: 8, minute: 45),
                hex: "a010",
                draft: MemoryDraft(
                    title: "临时随手记：补货浅烘咖啡豆",
                    category: L10n.categoryInbox.text(.zhHans),
                    tags: [],
                    summary: "",
                    body: "家里咖啡豆快喝完了，周末顺路买一袋 250g 浅烘豆。",
                    rawInput: "买咖啡豆",
                    status: .raw,
                    model: nil
                )
            ),
            // KNOT-HOOK: generic To-Do samples (overdue, due today, no due date) for 13-find-todos
            SeedMemory(
                date: makeGalleryDate(day: 6, hour: 15, minute: 0),
                hex: "a011",
                draft: MemoryDraft(
                    title: "版本发布前核对清单",
                    category: L10n.categoryWork.text(.zhHans),
                    tags: ["发布", "清单"],
                    summary: "上线前逐项核对构建说明和接口文档",
                    body: """
                    - [x] 整理上周构建变更说明 ✅ 2026-12-13
                    - [ ] 核对发布说明与接口示例 📅 2026-12-14
                    """,
                    rawInput: "发布前记得核对说明和接口示例",
                    status: .organized,
                    model: "sample-model"
                )
            ),
            SeedMemory(
                date: makeGalleryDate(day: 5, hour: 11, minute: 20),
                hex: "a012",
                draft: MemoryDraft(
                    title: "年底账单与报销整理",
                    category: L10n.categoryWork.text(.zhHans),
                    tags: ["报销", "日程"],
                    summary: "今天内把电子发票导出并提交报销申请",
                    body: """
                    - [ ] 导出本月差旅电子发票 📅 2026-12-16
                    - [ ] 提交费用报销申请 📅 2026-12-16
                    """,
                    rawInput: "今天整理差旅发票并报销",
                    status: .organized,
                    model: "sample-model"
                )
            ),
            SeedMemory(
                date: makeGalleryDate(day: 4, hour: 18, minute: 0),
                hex: "a013",
                draft: MemoryDraft(
                    title: "常用脚本与工具整理",
                    category: L10n.categoryReference.text(.zhHans),
                    tags: ["效率", "脚本"],
                    summary: "抽空补齐本地备份脚本说明和命令行速查表",
                    body: """
                    - [ ] 补充本地备份脚本使用说明
                    - [ ] 整理命令行速查清单
                    """,
                    rawInput: "有空整理下本地备份脚本和命令行速查",
                    status: .organized,
                    model: "sample-model"
                )
            ),
        ]

        for seed in seeds {
            let store = MemoryStore(
                rootDirectory: rootDirectory,
                now: { seed.date },
                randomHex: { seed.hex }
            )
            _ = try? store.save(draft: seed.draft, taxonomy: taxonomy, language: .zhHans)
        }

        let loader = MemoryStore(rootDirectory: rootDirectory)
        return (try? loader.loadAllMemories()) ?? []
    }


    private static func makeRichSamples(at root: URL) -> [FindSampleCase] {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        var images = ""
        let assets = MemoryStore(rootDirectory: root, now: { makeGalleryDate(day: 15, hour: 15) }, randomHex: { "10a1" })
        for n in 0..<7 {
            if let png = makeSolidColorPNG(width: 120 + n * 10, height: 90, color: NSColor(knotHex: 0x3B6E8C + UInt32(n) * 0x101000)),
               let ref = try? assets.importAttachment(data: png, fileExtension: "png") {
                images += "![](../\(ref.relativePath))\n"
            }
        }
        let bodies: [String] = [
            "## 标题 heading with `code`\n\n这是一段比较长的正文，用来看换行位置是否一致：里面有 English words、数字 2026-12-23、全角标点（括号）、“引号”，还有 [一个链接](https://example.com) 和《书名号》。\n第二行 **加粗 bold** 和 *italic 斜体* 以及 ~~删掉~~。\n\n### 小标题\n紧跟的一段。",
            "- 第一项\n  - 嵌套的第二级，这一项写得长一些，让它折到第二行，看看悬挂缩进是不是对齐文字\n1. 有序一\n2. 有序二\n  缩进的续行\n> 引用的一段话，也写长一点让它折行，看看左边的竖线高度对不对。\n> 第二条引用\n\n```\nlet a = 1\n\nfunc 测试() { print(\"a very long line that has to wrap around the code block width\") }\n```\n\n代码之后。",
            "- [x] 做完的事项 ✅ 2026-12-13\n- [ ] 一条很长的没有日期的待办事项，需要折到第二行才能显示完整，看看行距和复选框的位置\n- [ ] 将来 📅 2027-01-05\n- [ ] 今天 📅 2026-12-16\n  - [ ] 嵌套过期 📅 2026-12-01\n- [x] 完成且有日期 📅 2026-12-01 ✅ 2026-12-13\n\n后面的正文",
            "只有一行正文。\n" + images + "\n## 原始记录\n> 原话\n- 问：什么\n  答：那个\n## 后续\n后续内容。",
            images,
            "符号行 ☐ ℃ ★ → ① ≤\n下一行 🎉 ✅\n\n```\ncode\n```",
        ]
        let paths: [String] = bodies.enumerated().compactMap { index, body in
            let store = MemoryStore(rootDirectory: root, now: { makeGalleryDate(day: 14 - index, hour: 10) }, randomHex: { "c00\(index)" })
            return try? store.save(
                draft: MemoryDraft(title: index == 1 ? "一个特别长的标题，长到一行放不下需要折到第二行显示出来" : "样例 \(index)",
                                   category: L10n.categoryWork.text(.zhHans), tags: ["样例"], summary: "样例", body: body,
                                   rawInput: "样例", status: .organized),
                taxonomy: taxonomy, language: .zhHans
            ).relativePath
        }
        let empty = try? MemoryStore(rootDirectory: root, now: { makeGalleryDate(day: 2, hour: 10) }, randomHex: { "c100" }).save(
            draft: MemoryDraft(title: "空正文", category: L10n.categoryWork.text(.zhHans), summary: "样例", body: "", rawInput: "", status: .organized),
            taxonomy: taxonomy, language: .zhHans)
        let longLine = "这一行很长很长，需要在差异视图里折成两行甚至三行才能放得下，前面相同后面不同：保留 7 天 and some English words at the end."
        let old = try? MemoryStore(rootDirectory: root, now: { makeGalleryDate(day: 1, hour: 10) }, randomHex: { "c101" }).save(
            draft: MemoryDraft(title: "差异样例旧标题", category: L10n.categoryWork.text(.zhHans), tags: ["甲"], summary: "旧摘要", body: longLine + "\n\n不变一\n不变二\n不变三\n不变四\n不变五\n末行旧", rawInput: "", status: .organized),
            taxonomy: taxonomy, language: .zhHans)
        var history: KnotFindController.HistoryState? = nil
        if let old, let note = try? MemoryStore(rootDirectory: root).loadMemory(relativePath: old.relativePath).note {
            _ = try? MemoryStore(rootDirectory: root, now: { makeGalleryDate(day: 3, hour: 10) }, randomHex: { "c102" }).updateMemoryAndRebuildIndex(
                relativePath: old.relativePath, expectedBody: note.body, newTitle: "差异样例新标题",
                newBody: note.body.replacingOccurrences(of: "保留 7 天", with: "保留 30 天").replacingOccurrences(of: "末行旧", with: "末行新"),
                taxonomy: taxonomy, language: .zhHans, history: MemoryHistoryContext(action: .edit))
            history = try? KnotFindController.readHistory(rootURL: root, relativePath: old.relativePath).1
        }
        let entries = (try? MemoryStore(rootDirectory: root).loadAllMemories()) ?? []
        let results = MemorySearch.recent(limit: 8, category: nil, in: entries)
        return (paths + [empty?.relativePath, old?.relativePath].compactMap { $0 }).enumerated().map { index, path in
            FindSampleCase(index: 40 + index, slug: "rich", query: "", selectedCategory: nil, showsTodosOnly: false,
                           debugTodayString: "2026-12-16", results: results,
                           selectedIndex: results.firstIndex { $0.relativePath == path } ?? 0,
                           editState: nil, supplementState: nil, pendingDeletePath: nil, snapshot: entries,
                           historyState: path == old?.relativePath ? history : nil)
        }
    }

    private static func makeFindSamples(entries: [StoredMemoryEntry]) -> [FindSampleCase] {
        let resultsDental = MemorySearch.search(
            MemorySearchQuery(text: "洗牙", limit: KnotFindController.maxSearchResults),
            in: entries
        )
        let resultsRecent = MemorySearch.recent(
            limit: KnotFindController.recentResultsLimit,
            category: nil,
            in: entries
        )
        let resultsEmpty = MemorySearch.search(
            MemorySearchQuery(text: "8000 端口", limit: KnotFindController.maxSearchResults),
            in: entries
        )
        let resultsTodos = KnotFindController.todoResults(
            query: "",
            in: entries,
            limit: KnotFindController.maxSearchResults
        )

        let firstRecentPath = resultsRecent.first?.relativePath
        let firstRecentEntry = firstRecentPath.flatMap { path in
            entries.first(where: { $0.relativePath == path })
        }
        let sampleEditState: KnotFindController.EditState? = firstRecentEntry.map { entry in
            KnotFindController.EditState(
                relativePath: entry.relativePath,
                originalTitle: entry.note.title,
                originalBody: entry.note.body,
                title: entry.note.title + "（已改）",
                body: entry.note.body + "\n- [ ] 确认诊所停车位置 📅 2026-12-23"
            )
        }
        let sampleSupplementInputText = "补充：改到周四下午两点，顺便让医生检查一下智齿情况。"
        let sampleSupplementInput: KnotFindController.SupplementState? = firstRecentEntry.map { entry in
            KnotFindController.SupplementState(
                relativePath: entry.relativePath,
                originalTitle: entry.note.title,
                originalBody: entry.note.body,
                originalStatus: entry.note.status,
                input: sampleSupplementInputText,
                isWorking: false
            )
        }
        let sampleSupplementWorking: KnotFindController.SupplementState? = firstRecentEntry.map { entry in
            KnotFindController.SupplementState(
                relativePath: entry.relativePath,
                originalTitle: entry.note.title,
                originalBody: entry.note.body,
                originalStatus: entry.note.status,
                input: sampleSupplementInputText,
                isWorking: true
            )
        }

        return [
            FindSampleCase(
                index: 10,
                slug: "find-results",
                query: "洗牙",
                selectedCategory: nil,
                showsTodosOnly: false,
                debugTodayString: nil,
                results: resultsDental,
                selectedIndex: 0,
                editState: nil,
                supplementState: nil,
                pendingDeletePath: nil
            ),
            FindSampleCase(
                index: 11,
                slug: "find-recent",
                query: "",
                selectedCategory: nil,
                showsTodosOnly: false,
                debugTodayString: nil,
                results: resultsRecent,
                selectedIndex: 0,
                editState: nil,
                supplementState: nil,
                pendingDeletePath: nil
            ),
            FindSampleCase(
                index: 12,
                slug: "find-empty",
                query: "8000 端口",
                selectedCategory: nil,
                showsTodosOnly: false,
                debugTodayString: nil,
                results: resultsEmpty,
                selectedIndex: 0,
                editState: nil,
                supplementState: nil,
                pendingDeletePath: nil
            ),
            // KNOT-HOOK: To-Do view (overdue, due today, no due date; preview shows checked + unchecked)
            FindSampleCase(
                index: 13,
                slug: "find-todos",
                query: "",
                selectedCategory: nil,
                showsTodosOnly: true,
                debugTodayString: "2026-12-16",
                results: resultsTodos,
                selectedIndex: 0,
                editState: nil,
                supplementState: nil,
                pendingDeletePath: nil
            ),
            // KNOT-HOOK: Find inline editor with unsaved changes
            FindSampleCase(
                index: 14,
                slug: "find-editing",
                query: "",
                selectedCategory: nil,
                showsTodosOnly: false,
                debugTodayString: nil,
                results: resultsRecent,
                selectedIndex: 0,
                editState: sampleEditState,
                supplementState: nil,
                pendingDeletePath: nil
            ),
            // KNOT-HOOK: Find footer delete confirmation bar
            FindSampleCase(
                index: 15,
                slug: "find-delete-confirm",
                query: "",
                selectedCategory: nil,
                showsTodosOnly: false,
                debugTodayString: nil,
                results: resultsRecent,
                selectedIndex: 0,
                editState: nil,
                supplementState: nil,
                pendingDeletePath: firstRecentPath
            ),
            // KNOT-HOOK: Find supplement mode with user input
            FindSampleCase(
                index: 17,
                slug: "find-supplement-input",
                query: "",
                selectedCategory: nil,
                showsTodosOnly: false,
                debugTodayString: nil,
                results: resultsRecent,
                selectedIndex: 0,
                editState: nil,
                supplementState: sampleSupplementInput,
                pendingDeletePath: nil
            ),
            // KNOT-HOOK: Find supplement mode while AI is merging
            FindSampleCase(
                index: 18,
                slug: "find-supplement-working",
                query: "",
                selectedCategory: nil,
                showsTodosOnly: false,
                debugTodayString: nil,
                results: resultsRecent,
                selectedIndex: 0,
                editState: nil,
                supplementState: sampleSupplementWorking,
                pendingDeletePath: nil
            ),
        ]
    }

    // KNOT-HOOK: 19-find-history / 20-find-changed, over real `.knot/history/` files
    private static func makeHistorySamples(at rootDirectory: URL) -> [FindSampleCase] {
        let taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        func store(_ date: Date, _ hex: String = "b001") -> MemoryStore {
            MemoryStore(rootDirectory: rootDirectory, now: { date }, randomHex: { hex })
        }
        func body(keepDays: Int, extra: String = "") -> String {
            """
            ## 步骤

            - 停止写入，导出当前数据
            - 在新机器上导入并核对条数
            - 切换域名指向，观察一天

            ## 备份

            每天备份一次，保留 \(keepDays) 天。
            旧机器两周后下线。
            \(extra)
            """
        }
        let others: [(String, String, String)] = [
            ("b002", "周会纪要模板", "按结论、待办、风险三段记录。"),
            ("b003", "常用终端快捷键参考", "`Ctrl+R` 反向检索历史命令。"),
        ]
        for (index, other) in others.enumerated() {
            _ = try? store(makeGalleryDate(month: 11, day: 12 - index, hour: 10), other.0).save(
                draft: MemoryDraft(
                    title: other.1,
                    category: L10n.categoryWork.text(.zhHans),
                    summary: other.2,
                    body: other.2,
                    rawInput: other.2,
                    status: .organized
                ),
                taxonomy: taxonomy,
                language: .zhHans
            )
        }
        guard let saved = try? store(makeGalleryDate(month: 11, day: 20, hour: 10)).save(
            draft: MemoryDraft(
                title: "服务器迁移步骤",
                category: L10n.categoryResearch.text(.zhHans),
                tags: ["样例"],
                summary: "迁移前导出数据，切换后观察一天",
                body: body(keepDays: 3),
                rawInput: "服务器迁移",
                status: .organized
            ),
            taxonomy: taxonomy,
            language: .zhHans
        ) else {
            return []
        }
        let path = saved.relativePath

        let changes: [(Date, MemoryHistoryContext, String)] = [
            (makeGalleryDate(day: 18, hour: 16, minute: 20), MemoryHistoryContext(action: .supplement), body(keepDays: 14)),
            (makeGalleryDate(day: 20, hour: 9, minute: 31), MemoryHistoryContext(action: .edit), body(keepDays: 7)),
            (
                makeGalleryDate(day: 21, hour: 14, minute: 5),
                MemoryHistoryContext(action: .update, actor: "claude-code"),
                body(keepDays: 30, extra: "\n## 待办\n\n- [ ] 确认备份可以恢复")
            ),
        ]
        for (date, context, newBody) in changes {
            guard let current = try? store(date).loadMemory(relativePath: path) else { return [] }
            _ = try? store(date).updateMemoryAndRebuildIndex(
                relativePath: path,
                expectedBody: current.note.body,
                newTitle: nil,
                newBody: newBody,
                taxonomy: taxonomy,
                language: .zhHans,
                history: context
            )
        }

        let loader = MemoryStore(rootDirectory: rootDirectory)
        let entries = (try? loader.loadAllMemories()) ?? []
        let results = MemorySearch.recent(limit: KnotFindController.recentResultsLimit, category: nil, in: entries)
        let history = try? KnotFindController.readHistory(rootURL: rootDirectory, relativePath: path).1
        return [(19, "find-history", history), (20, "find-changed", nil)].map { index, slug, state in
            FindSampleCase(
                index: index,
                slug: slug,
                query: "",
                selectedCategory: nil,
                showsTodosOnly: false,
                debugTodayString: "2026-12-21",
                results: results,
                selectedIndex: results.firstIndex { $0.relativePath == path } ?? 0,
                editState: nil,
                supplementState: nil,
                pendingDeletePath: nil,
                snapshot: entries,
                historyDates: loader.latestHistoryDates(for: entries),
                historyState: state
            )
        }
    }

    private static func makeSolidColorPNG(width: Int, height: Int, color: NSColor) -> Data? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }
        rep.size = NSSize(width: width, height: height)

        NSGraphicsContext.saveGraphicsState()
        if let context = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = context
            color.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        return rep.representation(using: .png, properties: [:])
    }

    // MARK: - Offscreen 2× PNG Rendering

    private static func renderSwiftUIView<V: View>(
        _ view: V,
        width: CGFloat,
        appearance: NSAppearance,
        to url: URL,
        fixedHeight: CGFloat? = nil,
        maxHeight: CGFloat = KnotPanelShellView.maxPanelHeight
    ) {
        let hostingView = NSHostingView(rootView: view)
        hostingView.appearance = appearance
        hostingView.frame = NSRect(x: 0, y: 0, width: width, height: 120)

        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: width, height: 120),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = appearance
        window.isReleasedWhenClosed = false
        window.contentView = hostingView

        appearance.performAsCurrentDrawingAppearance {
            hostingView.layoutSubtreeIfNeeded()
            let fitted = hostingView.fittingSize
            let targetHeight = fixedHeight ?? min(max(ceil(fitted.height), 60), maxHeight)
            let targetSize = NSSize(width: width, height: targetHeight)

            window.setContentSize(targetSize)
            hostingView.frame = NSRect(origin: .zero, size: targetSize)
            hostingView.layoutSubtreeIfNeeded()

            let scale: CGFloat = 2.0
            let pixelWidth = max(1, Int(ceil(targetSize.width * scale)))
            let pixelHeight = max(1, Int(ceil(targetSize.height * scale)))

            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixelWidth,
                pixelsHigh: pixelHeight,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else {
                return
            }
            rep.size = targetSize
            hostingView.cacheDisplay(in: hostingView.bounds, to: rep)

            if let pngData = rep.representation(using: .png, properties: [:]) {
                try? pngData.write(to: url, options: .atomic)
            }
        }
        window.close()
    }

    private static func renderMenuBarSamples(to outputDir: URL) {
        let variants: [(isDark: Bool, appearanceSlug: String, bgHex: UInt32, fgColor: NSColor)] = [
            (false, "light", 0xECECEC, NSColor(knotHex: 0x1D1D1F)),
            (true, "dark", 0x1E1E1E, NSColor(knotHex: 0xF5F5F7)),
        ]
        let states: [(pending: Bool, slug: String)] = [
            (false, "normal"),
            (true, "pending"),
        ]

        let canvasSize = NSSize(width: 88, height: 28)
        let scale: CGFloat = 2.0

        for variant in variants {
            for state in states {
                let pixelWidth = Int(canvasSize.width * scale)
                let pixelHeight = Int(canvasSize.height * scale)
                guard let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: pixelWidth,
                    pixelsHigh: pixelHeight,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ) else {
                    continue
                }
                rep.size = canvasSize

                NSGraphicsContext.saveGraphicsState()
                if let context = NSGraphicsContext(bitmapImageRep: rep) {
                    NSGraphicsContext.current = context
                    NSColor(knotHex: variant.bgHex).setFill()
                    NSRect(origin: .zero, size: canvasSize).fill()

                    let icon = KnotMark.image(
                        variant: .menuBar,
                        size: 18,
                        isTemplate: false,
                        tintColor: variant.fgColor,
                        showPendingDot: state.pending
                    )
                    let iconOrigin = NSPoint(
                        x: (canvasSize.width - 18) / 2,
                        y: (canvasSize.height - 18) / 2
                    )
                    icon.draw(in: NSRect(origin: iconOrigin, size: NSSize(width: 18, height: 18)))
                }
                NSGraphicsContext.restoreGraphicsState()

                let fileURL = outputDir.appendingPathComponent(
                    "menubar-\(variant.appearanceSlug)-\(state.slug).png",
                    isDirectory: false
                )
                if let pngData = rep.representation(using: .png, properties: [:]) {
                    try? pngData.write(to: fileURL, options: .atomic)
                }
            }
        }
    }
}
