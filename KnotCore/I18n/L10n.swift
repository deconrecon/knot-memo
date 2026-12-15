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
    case saveRaw = "原样保存"
    case discard = "丢弃"
    case cancel = "取消"
    case cancelAndSaveRaw = "取消并原样保存"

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
    case fallbackBanner = "模型不可用，已转为原样草稿"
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
    case hintComposingShortcuts = "⌘↩ 交给 AI · ⌘⇧↩ 原样保存"
    case hintComposingNoLLM = "未配置接口 · ⌘⇧↩ 原样保存"
    case hintGrillingShortcuts = "⌘↩ 提交 · ⌘K 直接起草 · ⌘⇧↩ 原样保存"
    case hintPreviewShortcuts = "⌘↩ 保存 · ⌘R 重新生成"
    case hintClickToRevealInFinder = "点击在访达中显示"
    case actionOpenSettings = "前往设置"
    case actionRevealInFinder = "在访达中显示"
    case tagsPlaceholder = "用逗号分隔，例如：工具, 方案"
    case summaryPlaceholder = "一句话摘要（可选）"
    case titlePlaceholder = "输入标题…"
    case fallbackBannerWithReason = "模型不可用（%@），已转为原样草稿"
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

    /// English translation for every case. Switch is exhaustive so missing translations fail compilation.
    public var englishText: String {
        switch self {
        case .appName: return "Knot"

        case .inputPlaceholder: return "Jot down a thought, task, or key point..."
        case .submitToAI: return "Organize with AI"
        case .saveRaw: return "Save Raw"
        case .discard: return "Discard"
        case .cancel: return "Cancel"
        case .cancelAndSaveRaw: return "Cancel & Save Raw"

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
        case .fallbackBanner: return "Model unavailable; switched to raw draft"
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
        case .hintComposingShortcuts: return "⌘↩ AI · ⌘⇧↩ Save Raw"
        case .hintComposingNoLLM: return "No API URL · ⌘⇧↩ Save Raw"
        case .hintGrillingShortcuts: return "⌘↩ Submit · ⌘K Draft · ⌘⇧↩ Save Raw"
        case .hintPreviewShortcuts: return "⌘↩ Save · ⌘R Regenerate"
        case .hintClickToRevealInFinder: return "Click to reveal in Finder"
        case .actionOpenSettings: return "Open Settings"
        case .actionRevealInFinder: return "Reveal in Finder"
        case .tagsPlaceholder: return "Comma-separated, e.g. tools, plan"
        case .summaryPlaceholder: return "One-line summary (optional)"
        case .titlePlaceholder: return "Enter title..."
        case .fallbackBannerWithReason: return "Model unavailable (%@); switched to raw draft"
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
