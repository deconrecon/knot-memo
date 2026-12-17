import Foundation

/// User-selectable interface language preference.
public enum AppLanguage: String, Codable, CaseIterable, Sendable, Equatable {
    case system
    case zhHans = "zh-Hans"
    case en
}

/// Concrete language used for rendering UI strings and default taxonomy.
public enum ResolvedLanguage: String, Codable, CaseIterable, Sendable, Equatable {
    case zhHans = "zh-Hans"
    case en

    public static func resolve(
        _ language: AppLanguage,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> ResolvedLanguage {
        switch language {
        case .zhHans:
            return .zhHans
        case .en:
            return .en
        case .system:
            for code in preferredLanguages {
                let lower = code.lowercased()
                if lower.hasPrefix("zh") {
                    return .zhHans
                }
                if lower.hasPrefix("en") {
                    return .en
                }
            }
            return .zhHans
        }
    }

    public var localeIdentifier: String {
        switch self {
        case .zhHans:
            return "zh_Hans"
        case .en:
            return "en_US"
        }
    }
}

/// Localized strings for Knot. `rawValue` is the Simplified Chinese source text.
public enum L10n: String, CaseIterable, Sendable {
    // App identity
    case appName = "结绳"

    // Composing
    case inputPlaceholder = "记下想法、事项或要点…"
    case submitToAI = "交给 AI 整理"
    case saveRaw = "直接保存原文"
    case discard = "丢弃"
    case cancel = "取消"
    case cancelAndSaveRaw = "取消并保存原文"

    // Thinking
    case thinkingStatus = "正在整理…"
    case thinkingRoundStatus = "正在整理（第 %d 轮）…"

    // Grilling
    case grillingTitle = "补充几个细节"
    case originalInput = "原始输入"
    case answerPlaceholder = "输入回答…"
    case submitAnswers = "提交回答"
    case skipGrilling = "不用问了，直接起草"

    // Preview
    case previewTitleLabel = "标题"
    case previewCategoryLabel = "类目"
    case previewTagsLabel = "标签"
    case previewSummaryLabel = "摘要"
    case previewBodyLabel = "正文"
    case saveNote = "保存"
    case regenerate = "重新生成"
    case backToInput = "← 改输入"
    case createSuggestedCategory = "+ 新建类目 %@"
    case fallbackBanner = "模型不可用，已改为保存原文"
    case savedToast = "已存入 %@"
    case untitledNote = "未命名记忆"

    // Menu bar
    case menuNewNote = "新建记忆"
    case menuOpenFolder = "打开记忆目录"
    case menuSettings = "设置…"
    case menuQuit = "退出结绳"

    // Settings
    case settingsTitle = "结绳设置"
    case settingsRootDirectory = "记忆根目录"
    case settingsChooseFolder = "选择文件夹…"
    case settingsCategories = "类目管理"
    case settingsAddCategory = "添加类目"
    case settingsBaseURL = "接口地址"
    case settingsModelName = "模型名称"
    case settingsAPIKey = "API 密钥"
    case settingsDisableThinking = "关闭模型思考"
    case settingsTimeoutSeconds = "请求超时（秒）"
    case settingsMaxGrillRounds = "反问轮数上限"
    case settingsHotkey = "主快捷键"
    case settingsTranscriptionLanguage = "听写语言"
    case settingsInterfaceLanguage = "界面语言"
    case settingsLanguageSystem = "跟随系统"
    case settingsAppearance = "外观"
    case settingsAppearanceLight = "浅色"
    case settingsAppearanceDark = "深色"
    case settingsEnableDictation = "语音输入"
    case settingsEnableDictationHint = "开启后面板显示麦克风按钮，⌃⇧空格开始听写"
    case settingsLanguageZhHans = "简体中文"
    case settingsLanguageEn = "English"
    case settingsLaunchAtLogin = "开机自启"
    case settingsEnableLegacyAgentMode = "启用上游 Agent 模式"
    case settingsTestConnection = "测试连接"

    // Errors & notices
    case errorMissingRootDirectory = "请先在设置中选择记忆根目录"
    case errorMissingBaseURL = "请先在设置中配置模型接口地址"
    case errorEmptyInput = "请输入内容后再保存"
    case errorSaveFailed = "保存失败：%@"
    case errorCategoryLimitReached = "类目数量已达上限（最多 %d 个）"
    case errorNetworkTimeout = "模型请求超时"
    case errorModelUnavailable = "无法连接到模型服务"
    case errorHTTPStatus = "模型接口返回错误（HTTP %d）"
    case errorInvalidModelResponse = "模型返回格式无法解析"
    case errorEmptyModelList = "接口返回的模型列表为空"

    // Default categories
    case categoryWork = "工作"
    case categoryResearch = "研发"
    case categoryGotchas = "踩坑"
    case categoryIdeas = "想法"
    case categoryReference = "资料"
    case categoryLife = "生活"
    case categoryInbox = "收件箱"

    // Markdown note & index headings
    case noteRawRecordHeading = "原始记录"
    case noteSupplementLabel = "补充"
    case noteQuestionPrefix = "问："
    case noteAnswerPrefix = "答："
    case indexHeading = "记忆索引（INDEX）"
    case indexEmptyPlaceholder = "_暂无记忆条目。_"
    case agentsHeading = "结绳记忆库说明（Knot Memory Vault）"

    // Menu bar & panel UI
    case menuRebuildIndex = "重建索引"
    case menuAgentCapture = "新建提醒事项 / 日历 (⌃⌥Space)"
    case statusListening = "正在听写…"
    case statusFinalizingDictation = "正在完成听写…"
    case statusHoldEscToDiscard = "长按 Esc 丢弃"
    case statusDropFilesHere = "松开以添加附件"
    case statusSaving = "正在保存…"
    case hintComposingShortcuts = "⌘↩ AI 整理 · ⌘⇧↩ 直接存"
    case hintComposingNoLLM = "未配置接口 · ⌘⇧↩ 直接存"
    case hintGrillingShortcuts = "⌘↩ 提交 · ⌘K 直接起草 · ⌘⇧↩ 直接存"
    case hintPreviewShortcuts = "⌘↩ 保存 · ⌘R 重新生成"
    case hintClickToRevealInFinder = "点击在访达中显示"
    case actionOpenSettings = "前往设置"
    case actionRevealInFinder = "在访达中显示"
    case tagsPlaceholder = "用逗号分隔，例如：工具, 方案"
    case summaryPlaceholder = "一句话摘要（可选）"
    case titlePlaceholder = "输入标题…"
    case fallbackBannerWithReason = "模型不可用（%@），已改为保存原文"
    case fallbackReasonForceDraftAsk = "模型未直接起草"
    case fallbackReasonMissingModel = "未配置模型名称"
    case fallbackReasonInvalidBaseURL = "接口地址无效"
    case dictationHelp = "语音听写 (⌃⇧Space)"
    case attachmentsSectionTitle = "附件"
    case removeAttachmentHelp = "移除附件"
    case agentModeBanner = "Agent 模式：提醒事项 / 日历"
    case switchToKnotMode = "切回结绳"
    case switchToAgentMode = "Agent"
    case errorMissingModelName = "请先在设置中填写模型名称"
    case errorAttachmentImportFailed = "导入附件失败：%@"

    // Settings UI details
    case settingsSectionStorage = "存储与类目"
    case settingsSectionModel = "模型"
    case settingsSectionBehavior = "行为与快捷键"
    case settingsSectionGeneral = "通用"
    case settingsRootNotSet = "未选择文件夹"
    case settingsOpenFolder = "打开记忆文件夹"
    case settingsIndexRebuilt = "索引已重建（%d 条记忆）"
    case settingsIndexRebuildFailed = "重建索引失败：%@"
    case settingsCategoryNamePlaceholder = "类目名称"
    case settingsCategoryDescPlaceholder = "一句话说明（帮助 AI 分类）"
    case settingsCategoryDelete = "删除"
    case settingsCategoryInboxTag = "默认收件箱"
    case settingsCategoryCount = "已设 %d / %d 个类目"
    case settingsCategoryInvalidName = "类目名称不合法（不能包含路径符号或以点开头）"
    case settingsCategoryDuplicate = "已存在同名类目"
    case settingsBaseURLPlaceholder = "例如：http://127.0.0.1:8080/v1"
    case settingsModelNamePlaceholder = "例如：qwen-model"
    case settingsFetchModels = "获取模型"
    case settingsModelsFetchedCount = "已获取 %d 个模型"
    case settingsFetchModelsFailed = "获取模型失败：%@"
    case settingsManualModelInput = "手动输入"
    case settingsModelSelectPlaceholder = "请选择模型"
    case settingsAPIKeyPlaceholder = "可留空（免鉴权接口）"
    case settingsClearAPIKey = "清除密钥"
    case settingsTestingConnection = "正在测试连接…"
    case settingsConnectionSuccess = "连接成功（耗时 %@ 秒）"
    case settingsConnectionFailed = "连接失败：%@"
    case settingsGrillRoundsNever = "0（从不反问）"
    case settingsGrillRoundsOne = "1 轮"
    case settingsGrillRoundsCount = "%d 轮"
    case settingsHotkeyCtrlOptK = "⌃⌥K（默认）"
    case settingsHotkeyCtrlSpace = "⌃Space"
    case settingsHotkeyOptSpace = "⌥Space"
    case settingsHotkeyCmdShiftK = "⌘⇧K"
    case settingsDictationFollowInterface = "跟随界面语言"
    case settingsDictationZhCN = "中文 (zh-CN)"
    case settingsDictationEnUS = "English (en-US)"
    case settingsAgentModeHint = "开启后注册 ⌃⌥Space 快捷键，并在菜单栏显示提醒事项 / 日历入口"
    case settingsSecondsUnit = "秒"

    // Unified panel layout & themes (C2)
    case modeCapture = "记"
    case actionOrganizeShort = "AI 整理"
    case actionSaveRawShort = "直接存"
    case statusOrganizing = "整理中…"
    case actionSaveRawDirect = "不等了，直接存"
    case actionHideContinue = "收起，后台继续"
    case labelOriginalShort = "原话"
    case grillingProgress = "第 %d / %d 题"
    case actionNextQuestion = "下一题"
    case actionOrganizeNow = "就这样整理"
    case suggestedCategoryChip = "新类目：%@"
    case actionRecordNote = "记下"
    case addTagPlaceholder = "添加标签…"
    case hintInlineEdit = "点标题或正文直接改"
    case removeTagHelp = "删除标签"
    case bodyPlaceholder = "输入正文…"
    case statusSavingShort = "保存中…"
    case settingsTheme = "主题"
    case settingsThemePaper = "素笺"
    case settingsThemeRuler = "绳尺"
    case settingsThemeClear = "澄明"
    case settingsThemePaperDesc = "暖白纸面，朱砂点睛"
    case settingsThemeRulerDesc = "纯白细线，黑色按钮"
    case settingsThemeClearDesc = "系统毛玻璃与白卡"

    // Model tooltip & thinking mode (C2b)
    case modelNotConfigured = "未设置模型"
    case settingsThinking = "思考"
    case settingsThinkingHint = "关最快；浅、中、深越往后越慢、越仔细。部分模型会忽略。"
    case thinkingModeOff = "关"
    case thinkingModeAuto = "自动"
    case thinkingModeLow = "浅"
    case thinkingModeMedium = "中"
    case thinkingModeHigh = "深"

    // Settings redesign (C2c)
    case settingsTabLibrary = "记忆库"
    case settingsTabAI = "AI"
    case settingsTabAdvanced = "高级"
    case settingsColorScheme = "深浅"
    case settingsSectionUsage = "使用"
    case settingsSummonKnot = "唤起结绳"
    case settingsSummonKnotHint = "在任何地方按下，打开记录面板"
    case settingsLaunchAtLoginLabel = "开机时启动"
    case settingsStorageLocation = "存放位置"
    case settingsStorageLocationHint = "每条记忆是一份 Markdown 文件，按类目放在子文件夹里"
    case settingsChangeFolder = "更改…"
    case settingsOpenInFinder = "在 Finder 中打开"
    case settingsNoFolderSelected = "还没选文件夹"
    case settingsCategoryDefaultTag = "默认"
    case settingsCategoryConfirmDelete = "确定删除？"
    case settingsAddCategoryPlus = "＋ 添加类目"
    case settingsCategoryFootnote = "AI 按每个类目的说明来归类；分不出来的放进收件箱。点说明文字直接改。"
    case settingsSectionConnection = "连接"
    case settingsSectionOrganize = "整理"
    case settingsSecretKey = "密钥"
    case settingsSecretKeyPlaceholder = "可留空"
    case settingsClearShort = "清除"
    case settingsManualModelInputEllipsis = "手动输入…"
    case settingsDone = "完成"
    case settingsRefreshModelsHelp = "重新获取模型列表"
    case settingsTestingShort = "正在测试…"
    case settingsConnectedElapsed = "已连通，用时 %@ 秒"
    case settingsMaxFollowUps = "最多反问"
    case settingsMaxFollowUpsHint = "信息不够时，AI 先问你几个问题再整理"
    case settingsFollowUpsNone = "不问"
    case settingsRequestTimeout = "请求超时"
    case settingsTimeoutValue = "%d 秒"
    case settingsRebuildAction = "重建"
    case settingsRebuildIndexHint = "INDEX.md 或 AGENTS.md 不对时用"
    case settingsLegacyAgentMode = "上游 Agent 模式"
    case settingsSectionMCP = "给其他 Agent 用（MCP）"
    case settingsMCPCommand = "命令"
    case settingsMCPCommandHint = "在 Claude Code 等工具里添加这条命令，它们就能读写结绳"
    case settingsMCPNotInBuild = "当前构建里没有 knot-mcp"
    case settingsCopy = "复制"
    case settingsCopied = "已复制"

    // Find mode (C3)
    case modeFind = "找"
    case findSearchPlaceholder = "搜标题、标签、正文…"
    case findResultCount = "%d 条"
    case findRecentCount = "最近 %d 条"
    case findCategoryAll = "全部"
    case findMetaCreatedAt = "记于 %@"
    case findActionOpen = "打开"
    case findActionCopyBody = "复制正文"
    case findActionCopyPath = "复制路径给 Agent"
    case findActionBackToCapture = "回到记"
    case findCreateNoteAction = "把“%@”记成新记忆"
    case findEmptyVaultMessage = "记忆库里还没有内容，先去记一条吧"
    case findSlowLoadingHint = "正在读取记忆库。如果系统询问文件夹访问权限，请点“允许”"
    case findEmptyCategoryMessage = "这个类目下还没有记忆"
    case findNoRootDirectoryMessage = "还没选记忆库文件夹"
    case findCopiedBody = "已复制正文"
    case findCopiedPath = "已复制路径"
    case findLoadFailed = "读取记忆失败：%@"

    // Find mode deletion (C4)
    case findDeletedToast = "已移到废纸篓"
    case findDeletedIndexFailedToast = "已移到废纸篓，但索引更新失败"
    case findDeleteFailed = "删除失败：%@"

    // Todos, editing, context menu, and pin (C6)
    case findCategoryTodos = "待办"
    case findTodoCount = "%d 条待办"
    case findEmptyTodosMessage = "目前没有未完成的待办"
    case findTodoRowCount = "%d 项待办"
    case findTodoRowDueFuture = "%d 项待办 · %@ 到期"
    case findTodoRowOverdue = "已过期 · %@"
    case findTodoRowDueToday = "今天到期"
    case findTodoRowAllDone = "全部完成"
    case findActionEdit = "编辑"
    case findActionMoveToTrashEllipsis = "移到废纸篓…"
    case findActionMoveToTrash = "移到废纸篓"
    case findDeleteConfirmPrompt = "把「%@」移到废纸篓？"
    case findEditDiscardConfirmHint = "再按一次 Esc 放弃修改"
    case findEditSavedToast = "已保存"
    case findEditSavedIndexFailedToast = "已保存，但索引更新失败"
    case findChangedOnDiskReloaded = "文件已在别处修改，已重新载入"
    case findEditChangedOnDiskError = "文件已在别处修改，未保存。请先复制你的修改，再重新打开"
    case panelPinHelp = "置顶：点别处不收起"
    case panelUnpinHelp = "取消置顶"

    // Supplement memory in Find mode (C8)
    case findActionSupplementPlus = "＋ 补充"
    case findActionSupplementEllipsis = "补充…"
    case findSupplementPlaceholder = "补充或更正点什么，AI 会整合进这条记忆"
    case findSupplementSubmitAI = "交给 AI 整合"
    case findSupplementAppendDirect = "直接追加"
    case findSupplementWorking = "AI 正在整合…"
    case findSupplementDiscardConfirmHint = "再按一次 Esc 放弃补充"
    case findSupplementMergedToast = "AI 已整合补充，检查后 ⌘S 保存"
    case findSupplementAppendedToast = "已追加"
    case findSupplementAppendedIndexFailedToast = "已追加，但索引更新失败"

    /// English translation for every case. Switch is exhaustive so missing translations fail compilation.
    public var englishText: String {
        switch self {
        case .appName: return "Knot"

        case .inputPlaceholder: return "Jot down a thought, task, or key point..."
        case .submitToAI: return "Organize with AI"
        case .saveRaw: return "Save Original Text"
        case .discard: return "Discard"
        case .cancel: return "Cancel"
        case .cancelAndSaveRaw: return "Cancel and Save Original"

        case .thinkingStatus: return "Organizing..."
        case .thinkingRoundStatus: return "Organizing (Round %d)..."

        case .grillingTitle: return "A few quick details"
        case .originalInput: return "Original Input"
        case .answerPlaceholder: return "Type your answer..."
        case .submitAnswers: return "Submit Answers"
        case .skipGrilling: return "Skip & Draft Now"

        case .previewTitleLabel: return "Title"
        case .previewCategoryLabel: return "Category"
        case .previewTagsLabel: return "Tags"
        case .previewSummaryLabel: return "Summary"
        case .previewBodyLabel: return "Body"
        case .saveNote: return "Save"
        case .regenerate: return "Regenerate"
        case .backToInput: return "← Edit Input"
        case .createSuggestedCategory: return "+ Create Category %@"
        case .fallbackBanner: return "Model unavailable, saving original text"
        case .savedToast: return "Saved to %@"
        case .untitledNote: return "Untitled Memory"

        case .menuNewNote: return "New Memory"
        case .menuOpenFolder: return "Open Memory Folder"
        case .menuSettings: return "Settings..."
        case .menuQuit: return "Quit Knot"

        case .settingsTitle: return "Knot Settings"
        case .settingsRootDirectory: return "Memory Root Folder"
        case .settingsChooseFolder: return "Choose Folder..."
        case .settingsCategories: return "Categories"
        case .settingsAddCategory: return "Add Category"
        case .settingsBaseURL: return "API Base URL"
        case .settingsModelName: return "Model Name"
        case .settingsAPIKey: return "API Key"
        case .settingsDisableThinking: return "Disable Model Thinking"
        case .settingsTimeoutSeconds: return "Request Timeout (seconds)"
        case .settingsMaxGrillRounds: return "Max Follow-up Rounds"
        case .settingsHotkey: return "Primary Shortcut"
        case .settingsTranscriptionLanguage: return "Dictation Language"
        case .settingsInterfaceLanguage: return "Interface Language"
        case .settingsLanguageSystem: return "Follow System"
        case .settingsAppearance: return "Appearance"
        case .settingsAppearanceLight: return "Light"
        case .settingsAppearanceDark: return "Dark"
        case .settingsEnableDictation: return "Voice Input"
        case .settingsEnableDictationHint: return "Shows the microphone button in the panel; ⌃⇧Space starts dictation"
        case .settingsLanguageZhHans: return "简体中文"
        case .settingsLanguageEn: return "English"
        case .settingsLaunchAtLogin: return "Launch at Login"
        case .settingsEnableLegacyAgentMode: return "Enable Legacy Agent Mode"
        case .settingsTestConnection: return "Test Connection"

        case .errorMissingRootDirectory: return "Please select a memory root folder in Settings first"
        case .errorMissingBaseURL: return "Please configure the model API base URL in Settings first"
        case .errorEmptyInput: return "Please enter some content before saving"
        case .errorSaveFailed: return "Save failed: %@"
        case .errorCategoryLimitReached: return "Category limit reached (max %d)"
        case .errorNetworkTimeout: return "Model request timed out"
        case .errorModelUnavailable: return "Unable to connect to model service"
        case .errorHTTPStatus: return "Model API returned an error (HTTP %d)"
        case .errorInvalidModelResponse: return "Could not parse model response"
        case .errorEmptyModelList: return "Model list returned by API is empty"

        case .categoryWork: return "Work"
        case .categoryResearch: return "Research"
        case .categoryGotchas: return "Gotchas"
        case .categoryIdeas: return "Ideas"
        case .categoryReference: return "Reference"
        case .categoryLife: return "Life"
        case .categoryInbox: return "Inbox"

        case .noteRawRecordHeading: return "Original Record"
        case .noteSupplementLabel: return "Supplement"
        case .noteQuestionPrefix: return "Q: "
        case .noteAnswerPrefix: return "A: "
        case .indexHeading: return "Memory Index (INDEX)"
        case .indexEmptyPlaceholder: return "_No memories yet._"
        case .agentsHeading: return "Knot Memory Vault Guide"

        case .menuRebuildIndex: return "Rebuild Index"
        case .menuAgentCapture: return "New Reminder / Calendar (⌃⌥Space)"
        case .statusListening: return "Listening..."
        case .statusFinalizingDictation: return "Finalizing dictation..."
        case .statusHoldEscToDiscard: return "Hold Esc to discard"
        case .statusDropFilesHere: return "Drop files to attach"
        case .statusSaving: return "Saving..."
        case .hintComposingShortcuts: return "⌘↩ AI Organize · ⌘⇧↩ Just Save"
        case .hintComposingNoLLM: return "No endpoint · ⌘⇧↩ Just Save"
        case .hintGrillingShortcuts: return "⌘↩ Submit · ⌘K Draft · ⌘⇧↩ Just Save"
        case .hintPreviewShortcuts: return "⌘↩ Save · ⌘R Regenerate"
        case .hintClickToRevealInFinder: return "Click to reveal in Finder"
        case .actionOpenSettings: return "Open Settings"
        case .actionRevealInFinder: return "Reveal in Finder"
        case .tagsPlaceholder: return "Comma-separated, e.g. tools, plan"
        case .summaryPlaceholder: return "One-line summary (optional)"
        case .titlePlaceholder: return "Enter title..."
        case .fallbackBannerWithReason: return "Model unavailable (%@), saving original text"
        case .fallbackReasonForceDraftAsk: return "Model did not produce a draft"
        case .fallbackReasonMissingModel: return "Model name not configured"
        case .fallbackReasonInvalidBaseURL: return "Invalid API base URL"
        case .dictationHelp: return "Voice Dictation (⌃⇧Space)"
        case .attachmentsSectionTitle: return "Attachments"
        case .removeAttachmentHelp: return "Remove attachment"
        case .agentModeBanner: return "Agent Mode: Reminders / Calendar"
        case .switchToKnotMode: return "Switch to Knot"
        case .switchToAgentMode: return "Agent"
        case .errorMissingModelName: return "Please configure the model name in Settings first"
        case .errorAttachmentImportFailed: return "Failed to import attachment: %@"

        case .settingsSectionStorage: return "Storage & Categories"
        case .settingsSectionModel: return "Model"
        case .settingsSectionBehavior: return "Behavior & Shortcuts"
        case .settingsSectionGeneral: return "General"
        case .settingsRootNotSet: return "No folder selected"
        case .settingsOpenFolder: return "Open Memory Folder"
        case .settingsIndexRebuilt: return "Index rebuilt (%d memories)"
        case .settingsIndexRebuildFailed: return "Failed to rebuild index: %@"
        case .settingsCategoryNamePlaceholder: return "Category name"
        case .settingsCategoryDescPlaceholder: return "Short description (helps AI classify)"
        case .settingsCategoryDelete: return "Delete"
        case .settingsCategoryInboxTag: return "Default Inbox"
        case .settingsCategoryCount: return "%d / %d categories"
        case .settingsCategoryInvalidName: return "Invalid category name (cannot contain path characters or start with a dot)"
        case .settingsCategoryDuplicate: return "Category already exists"
        case .settingsBaseURLPlaceholder: return "e.g. http://127.0.0.1:8080/v1"
        case .settingsModelNamePlaceholder: return "e.g. qwen-model"
        case .settingsFetchModels: return "Fetch Models"
        case .settingsModelsFetchedCount: return "Fetched %d models"
        case .settingsFetchModelsFailed: return "Failed to fetch models: %@"
        case .settingsManualModelInput: return "Manual Input"
        case .settingsModelSelectPlaceholder: return "Select a model"
        case .settingsAPIKeyPlaceholder: return "Optional (if no key required)"
        case .settingsClearAPIKey: return "Clear Key"
        case .settingsTestingConnection: return "Testing connection..."
        case .settingsConnectionSuccess: return "Connected (%@s)"
        case .settingsConnectionFailed: return "Connection failed: %@"
        case .settingsGrillRoundsNever: return "0 (Never ask)"
        case .settingsGrillRoundsOne: return "1 round"
        case .settingsGrillRoundsCount: return "%d rounds"
        case .settingsHotkeyCtrlOptK: return "⌃⌥K (Default)"
        case .settingsHotkeyCtrlSpace: return "⌃Space"
        case .settingsHotkeyOptSpace: return "⌥Space"
        case .settingsHotkeyCmdShiftK: return "⌘⇧K"
        case .settingsDictationFollowInterface: return "Follow Interface Language"
        case .settingsDictationZhCN: return "Chinese (zh-CN)"
        case .settingsDictationEnUS: return "English (en-US)"
        case .settingsAgentModeHint: return "Registers ⌃⌥Space and shows Reminders / Calendar in the menu bar when enabled"
        case .settingsSecondsUnit: return "sec"

        case .modeCapture: return "Note"
        case .actionOrganizeShort: return "AI Organize"
        case .actionSaveRawShort: return "Just Save"
        case .statusOrganizing: return "Organizing..."
        case .actionSaveRawDirect: return "Skip AI, Save"
        case .actionHideContinue: return "Hide, run in background"
        case .labelOriginalShort: return "Input"
        case .grillingProgress: return "Q %d / %d"
        case .actionNextQuestion: return "Next"
        case .actionOrganizeNow: return "Organize now"
        case .suggestedCategoryChip: return "New: %@"
        case .actionRecordNote: return "Save"
        case .addTagPlaceholder: return "Add tag..."
        case .hintInlineEdit: return "Click title or body to edit"
        case .removeTagHelp: return "Remove tag"
        case .bodyPlaceholder: return "Write body..."
        case .statusSavingShort: return "Saving..."
        case .settingsTheme: return "Theme"
        case .settingsThemePaper: return "Paper"
        case .settingsThemeRuler: return "Ruler"
        case .settingsThemeClear: return "Clear"
        case .settingsThemePaperDesc: return "Warm paper with vermilion accent"
        case .settingsThemeRulerDesc: return "Crisp white, hairlines, black button"
        case .settingsThemeClearDesc: return "System glass and white cards"

        case .modelNotConfigured: return "No model configured"
        case .settingsThinking: return "Thinking"
        case .settingsThinkingHint: return "Off is fastest; Low, Medium, and High are progressively slower and more thorough. Some models ignore this."
        case .thinkingModeOff: return "Off"
        case .thinkingModeAuto: return "Auto"
        case .thinkingModeLow: return "Low"
        case .thinkingModeMedium: return "Medium"
        case .thinkingModeHigh: return "High"

        case .settingsTabLibrary: return "Library"
        case .settingsTabAI: return "AI"
        case .settingsTabAdvanced: return "Advanced"
        case .settingsColorScheme: return "Color Mode"
        case .settingsSectionUsage: return "Usage"
        case .settingsSummonKnot: return "Open Knot"
        case .settingsSummonKnotHint: return "Press anywhere to open the capture panel"
        case .settingsLaunchAtLoginLabel: return "Launch at Login"
        case .settingsStorageLocation: return "Location"
        case .settingsStorageLocationHint: return "Each memory is a Markdown file stored in category subfolders"
        case .settingsChangeFolder: return "Change..."
        case .settingsOpenInFinder: return "Open in Finder"
        case .settingsNoFolderSelected: return "No folder selected"
        case .settingsCategoryDefaultTag: return "Default"
        case .settingsCategoryConfirmDelete: return "Delete?"
        case .settingsAddCategoryPlus: return "+ Add Category"
        case .settingsCategoryFootnote: return "AI files notes by each category's description; uncategorized items go to Inbox. Click a description to edit."
        case .settingsSectionConnection: return "Connection"
        case .settingsSectionOrganize: return "Organizing"
        case .settingsSecretKey: return "API Key"
        case .settingsSecretKeyPlaceholder: return "Optional"
        case .settingsClearShort: return "Clear"
        case .settingsManualModelInputEllipsis: return "Enter Manually..."
        case .settingsDone: return "Done"
        case .settingsRefreshModelsHelp: return "Refresh model list"
        case .settingsTestingShort: return "Testing..."
        case .settingsConnectedElapsed: return "Connected in %@s"
        case .settingsMaxFollowUps: return "Max Follow-ups"
        case .settingsMaxFollowUpsHint: return "Ask a few clarifying questions when details are missing"
        case .settingsFollowUpsNone: return "Off"
        case .settingsRequestTimeout: return "Request Timeout"
        case .settingsTimeoutValue: return "%d sec"
        case .settingsRebuildAction: return "Rebuild"
        case .settingsRebuildIndexHint: return "Use when INDEX.md or AGENTS.md is out of sync"
        case .settingsLegacyAgentMode: return "Legacy Agent Mode"
        case .settingsSectionMCP: return "For Other Agents (MCP)"
        case .settingsMCPCommand: return "Command"
        case .settingsMCPCommandHint: return "Add this command in Claude Code or other tools so they can read and write Knot"
        case .settingsMCPNotInBuild: return "knot-mcp is not included in this build"
        case .settingsCopy: return "Copy"
        case .settingsCopied: return "Copied"

        case .modeFind: return "Find"
        case .findSearchPlaceholder: return "Search titles, tags, body..."
        case .findResultCount: return "%d results"
        case .findRecentCount: return "Recent %d"
        case .findCategoryAll: return "All"
        case .findMetaCreatedAt: return "Saved %@"
        case .findActionOpen: return "Open"
        case .findActionCopyBody: return "Copy body"
        case .findActionCopyPath: return "Copy path for Agent"
        case .findActionBackToCapture: return "Back to Note"
        case .findCreateNoteAction: return "Save “%@” as new memory"
        case .findEmptyVaultMessage: return "No memories yet — capture your first one"
        case .findSlowLoadingHint: return "Reading your memory library. If macOS asks for folder access, click Allow"
        case .findEmptyCategoryMessage: return "No memories in this category yet"
        case .findNoRootDirectoryMessage: return "No memory folder selected yet"
        case .findCopiedBody: return "Copied body"
        case .findCopiedPath: return "Copied path"
        case .findLoadFailed: return "Failed to load memories: %@"

        case .findDeletedToast: return "Moved to Trash"
        case .findDeletedIndexFailedToast: return "Moved to Trash, but failed to update index"
        case .findDeleteFailed: return "Delete failed: %@"

        case .findCategoryTodos: return "To-Dos"
        case .findTodoCount: return "%d to-dos"
        case .findEmptyTodosMessage: return "No open to-dos"
        case .findTodoRowCount: return "%d open"
        case .findTodoRowDueFuture: return "%d open · due %@"
        case .findTodoRowOverdue: return "Overdue · %@"
        case .findTodoRowDueToday: return "Due today"
        case .findTodoRowAllDone: return "All done"
        case .findActionEdit: return "Edit"
        case .findActionMoveToTrashEllipsis: return "Move to Trash..."
        case .findActionMoveToTrash: return "Move to Trash"
        case .findDeleteConfirmPrompt: return "Move “%@” to Trash?"
        case .findEditDiscardConfirmHint: return "Press Esc again to discard changes"
        case .findEditSavedToast: return "Saved"
        case .findEditSavedIndexFailedToast: return "Saved, but failed to update index"
        case .findChangedOnDiskReloaded: return "File changed elsewhere, reloaded"
        case .findEditChangedOnDiskError: return "File changed elsewhere and was not saved. Copy your changes and reopen"
        case .panelPinHelp: return "Pin: stay open when clicking outside"
        case .panelUnpinHelp: return "Unpin"

        case .findActionSupplementPlus: return "+ Supplement"
        case .findActionSupplementEllipsis: return "Supplement..."
        case .findSupplementPlaceholder: return "Add or correct something; AI will merge it into this memory"
        case .findSupplementSubmitAI: return "Merge with AI"
        case .findSupplementAppendDirect: return "Append directly"
        case .findSupplementWorking: return "AI is merging..."
        case .findSupplementDiscardConfirmHint: return "Press Esc again to discard supplement"
        case .findSupplementMergedToast: return "AI merged your supplement — review and press ⌘S to save"
        case .findSupplementAppendedToast: return "Appended"
        case .findSupplementAppendedIndexFailedToast: return "Appended, but failed to update index"
        }
    }

    public func text(_ language: ResolvedLanguage) -> String {
        switch language {
        case .zhHans:
            return rawValue
        case .en:
            return englishText
        }
    }

    public func text(
        for preference: AppLanguage,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        text(ResolvedLanguage.resolve(preference, preferredLanguages: preferredLanguages))
    }

    public func formatted(_ language: ResolvedLanguage, _ args: CVarArg...) -> String {
        let template = text(language)
        return String(format: template, locale: Locale(identifier: language.localeIdentifier), arguments: args)
    }

    public func formatted(
        for preference: AppLanguage,
        preferredLanguages: [String] = Locale.preferredLanguages,
        _ args: CVarArg...
    ) -> String {
        let resolved = ResolvedLanguage.resolve(preference, preferredLanguages: preferredLanguages)
        let template = text(resolved)
        return String(format: template, locale: Locale(identifier: resolved.localeIdentifier), arguments: args)
    }
}
