import AppKit
import KnotCore
import SwiftUI

/// Optional overrides used exclusively by offscreen `KnotDebugGallery` captures so settings
/// screenshots stay deterministic and never perform network requests or touch UserDefaults.
struct KnotSettingsDebugPreview {
    var tab: KnotSettingsTab
    var forcedHoveredCategoryName: String? = nil
    var forcedConnectionSuccessElapsed: String? = nil
    var sampleModels: [String] = []
    var displayRootPathOverride: String? = nil
    var displayMCPPathOverride: String? = nil
    var displayLaunchAtLoginOverride: Bool? = nil
    var displayVersionOverride: String? = nil
}

private struct KnotSettingsBodyHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 {
            value = next
        }
    }
}

/// Redesigned top-icon-tab Knot settings view (Scheme A: General / Library / AI / Advanced).
struct KnotSettingsView: View {
    static let windowWidth: CGFloat = 600
    static let maxWindowHeight: CGFloat = 720
    static let tabBarHeight: CGFloat = 67

    @ObservedObject var settings: KnotSettingsStore
    @ObservedObject var controller: KnotFlowController
    @ObservedObject var windowState: KnotSettingsWindowState

    var debugPreview: KnotSettingsDebugPreview? = nil
    var onContentHeightChange: ((CGFloat) -> Void)? = nil

    @State private var baseURLText: String = ""
    @State private var apiKeyInput: String = ""
    @State private var apiKeySaveTask: Task<Void, Never>?
    @State private var apiKeySaveFailed: Bool = false
    @State private var isAPIKeyDirty: Bool = false
    @State private var suppressNextAPIKeyChange: Bool = false

    // Library / Categories
    @State private var isAddingCategory: Bool = false
    @State private var newCategoryName: String = ""
    @State private var newCategoryDescription: String = ""
    @State private var categoryErrorMessage: String?
    @State private var pendingDeleteCategoryName: String?
    @State private var pendingDeleteResetTask: Task<Void, Never>?

    // AI / Models & Connection
    @State private var fetchedModels: [String] = []
    @State private var modelListState: ModelListState = .idle
    @State private var showManualModelInput: Bool = false
    @State private var hasAutoFetchedModels: Bool = false
    @State private var fetchModelsTask: Task<Void, Never>?
    @State private var connectionState: ConnectionTestState = .idle
    @State private var connectionTestTask: Task<Void, Never>?

    // Advanced / Index & MCP
    @State private var isRebuildingIndex: Bool = false
    @State private var indexStatusMessage: String?
    @State private var indexStatusIsError: Bool = false
    @State private var mcpCopied: Bool = false
    @State private var mcpCopyResetTask: Task<Void, Never>?

    // Layout height measurement
    @State private var measuredBodyHeight: CGFloat = 0

    @FocusState private var focusedAddField: AddCategoryField?

    init(
        settings: KnotSettingsStore,
        controller: KnotFlowController,
        windowState: KnotSettingsWindowState,
        debugPreview: KnotSettingsDebugPreview? = nil,
        onContentHeightChange: ((CGFloat) -> Void)? = nil
    ) {
        self.settings = settings
        self.controller = controller
        self.windowState = windowState
        self.debugPreview = debugPreview
        self.onContentHeightChange = onContentHeightChange

        self._baseURLText = State(initialValue: settings.config.baseURL)
        self._apiKeyInput = State(initialValue: settings.apiKey)
        self._fetchedModels = State(initialValue: debugPreview?.sampleModels ?? [])
        if let sampleModels = debugPreview?.sampleModels, !sampleModels.isEmpty {
            self._modelListState = State(initialValue: .loaded(sampleModels.count))
        } else {
            self._modelListState = State(initialValue: .idle)
        }
        if let elapsed = debugPreview?.forcedConnectionSuccessElapsed {
            self._connectionState = State(initialValue: .success(elapsed))
        } else {
            self._connectionState = State(initialValue: .idle)
        }
    }

    private enum AddCategoryField: Hashable {
        case name
        case description
    }

    private enum ModelListState: Equatable {
        case idle
        case loading
        case loaded(Int)
        case failed(String)
    }

    private enum ConnectionTestState: Equatable {
        case idle
        case testing
        case success(String)
        case failed(String)
    }

    private static let timeoutPresets: [Int] = [30, 60, 90, 120, 180, 240, 300]

    private var theme: KnotTheme {
        KnotTheme.resolve(settings.config.theme)
    }

    private var activeTab: KnotSettingsTab {
        debugPreview?.tab ?? windowState.selectedTab
    }

    private var maxBodyHeight: CGFloat {
        Self.maxWindowHeight - Self.tabBarHeight
    }

    private var needsVerticalScroll: Bool {
        measuredBodyHeight > maxBodyHeight + 1
    }

    var body: some View {
        VStack(spacing: 0) {
            KnotSettingsTabBar(
                selectedTab: Binding(
                    get: { activeTab },
                    set: { newTab in
                        guard debugPreview == nil else { return }
                        selectTab(newTab)
                    }
                ),
                titleProvider: { tab in
                    settings.t(tab.titleKey)
                }
            )
            .frame(height: Self.tabBarHeight)

            if needsVerticalScroll {
                ScrollView(.vertical, showsIndicators: true) {
                    activeTabContent
                }
                .frame(height: maxBodyHeight)
            } else {
                activeTabContent
            }
        }
        .frame(width: Self.windowWidth)
        // KNOT-HOOK: keep content pinned to the top while the window animates its height. minHeight 0
        // stops the frame from growing to the content: when a taller tab appears before the window has
        // grown, the content must overflow at the bottom instead of being centred (clipped top and bottom).
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        .background(theme.settingsWindowBg)
        .ignoresSafeArea(.container, edges: .top)
        .environment(\.knotTheme, theme)
        .onPreferenceChange(KnotSettingsBodyHeightKey.self) { bodyHeight in
            guard bodyHeight > 0 else { return }
            measuredBodyHeight = bodyHeight
            let total = min(ceil(Self.tabBarHeight + bodyHeight), Self.maxWindowHeight)
            onContentHeightChange?(total)
        }
        .onAppear {
            syncInitialState()
        }
        .onDisappear {
            flushPendingAPIKeySave()
            fetchModelsTask?.cancel()
            fetchModelsTask = nil
            connectionTestTask?.cancel()
            connectionTestTask = nil
            pendingDeleteResetTask?.cancel()
            pendingDeleteResetTask = nil
            mcpCopyResetTask?.cancel()
            mcpCopyResetTask = nil
        }
        .onChange(of: settings.config.baseURL) { _, newValue in
            guard debugPreview == nil else { return }
            fetchModelsTask?.cancel()
            fetchModelsTask = nil
            connectionTestTask?.cancel()
            connectionTestTask = nil
            if baseURLText != newValue {
                baseURLText = newValue
                if modelListState != .idle { modelListState = .idle }
                if connectionState != .idle { connectionState = .idle }
            }
        }
        .onChange(of: settings.config.modelName) { _, _ in
            guard debugPreview == nil else { return }
            connectionTestTask?.cancel()
            connectionTestTask = nil
            if connectionState != .idle {
                connectionState = .idle
            }
        }
        .onChange(of: windowState.selectedTab) { oldTab, newTab in
            guard debugPreview == nil else { return }
            if oldTab == .ai && newTab != .ai {
                flushPendingAPIKeySave()
            }
            UserDefaults.standard.set(newTab.rawValue, forKey: KnotSettingsTab.lastTabDefaultsKey)
            cancelPendingDeleteConfirmation()
            if newTab != .library {
                cancelAddingCategory()
            }
            if newTab == .ai {
                autoFetchModelsIfNeeded()
            }
        }
    }

    private var activeTabContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            switch activeTab {
            case .general:
                generalTabContent
            case .library:
                libraryTabContent
            case .ai:
                aiTabContent
            case .advanced:
                advancedTabContent
            }
        }
        .padding(.top, 20)
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            GeometryReader { proxy in
                Color.clear
                    .preference(key: KnotSettingsBodyHeightKey.self, value: proxy.size.height)
            }
        )
        .id(activeTab)
    }

    // MARK: - Tab 1: General

    @ViewBuilder
    private var generalTabContent: some View {
        // Appearance theme cards
        VStack(alignment: .leading, spacing: 8) {
            Text(settings.t(.settingsAppearance))
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(theme.text2)
                .padding(.horizontal, 4)

            HStack(spacing: 10) {
                KnotSettingsThemeCard(
                    option: .paper,
                    title: settings.t(.settingsThemePaper),
                    description: settings.t(.settingsThemePaperDesc),
                    isSelected: settings.config.theme == .paper,
                    action: { settings.config.theme = .paper }
                )
                KnotSettingsThemeCard(
                    option: .ruler,
                    title: settings.t(.settingsThemeRuler),
                    description: settings.t(.settingsThemeRulerDesc),
                    isSelected: settings.config.theme == .ruler,
                    action: { settings.config.theme = .ruler }
                )
                KnotSettingsThemeCard(
                    option: .clear,
                    title: settings.t(.settingsThemeClear),
                    description: settings.t(.settingsThemeClearDesc),
                    isSelected: settings.config.theme == .clear,
                    action: { settings.config.theme = .clear }
                )
            }
        }

        // Color mode (System / Light / Dark)
        KnotSettingsGroup {
            KnotSettingsRow(title: settings.t(.settingsColorScheme)) {
                KnotSettingsSegmentedControl(
                    accessibilityLabel: settings.t(.settingsColorScheme),
                    options: [
                        KnotSettingsSegmentOption(value: AppAppearance.system, label: settings.t(.settingsLanguageSystem)),
                        KnotSettingsSegmentOption(value: AppAppearance.light, label: settings.t(.settingsAppearanceLight)),
                        KnotSettingsSegmentOption(value: AppAppearance.dark, label: settings.t(.settingsAppearanceDark)),
                    ],
                    selection: $settings.config.appearance
                )
            }
        }

        // Usage
        KnotSettingsGroup(title: settings.t(.settingsSectionUsage)) {
            KnotSettingsRow(
                title: settings.t(.settingsSummonKnot),
                showDivider: true,
                subtitle: {
                    KnotSettingsRowSubtitle(text: settings.t(.settingsSummonKnotHint))
                },
                control: {
                    KnotSettingsMenuTrigger(
                        accessibilityLabel: settings.t(.settingsSummonKnot),
                        accessibilityValue: hotkeyLabel(for: settings.config.primaryHotkey),
                        items: hotkeyMenuItems
                    ) {
                        KnotSettingsKeycapGroup(keys: hotkeyKeycaps(for: settings.config.primaryHotkey))
                    }
                }
            )

            KnotSettingsRow(
                title: settings.t(.settingsEnableDictation),
                showDivider: true,
                subtitle: {
                    KnotSettingsRowSubtitle(text: settings.t(.settingsEnableDictationHint))
                },
                control: {
                    KnotSettingsToggle(
                        accessibilityLabel: settings.t(.settingsEnableDictation),
                        isOn: $settings.config.enableDictation
                    )
                }
            )

            if settings.config.enableDictation {
                KnotSettingsRow(
                    title: settings.t(.settingsTranscriptionLanguage),
                    showDivider: true
                ) {
                    KnotSettingsPopUpButton(
                        title: dictationLanguageLabel(for: settings.config.transcriptionLanguage),
                        accessibilityLabel: settings.t(.settingsTranscriptionLanguage),
                        items: dictationLanguageMenuItems
                    )
                }
            }

            KnotSettingsRow(
                title: settings.t(.settingsInterfaceLanguage),
                showDivider: true
            ) {
                KnotSettingsPopUpButton(
                    title: interfaceLanguageLabel(for: settings.config.interfaceLanguage),
                    accessibilityLabel: settings.t(.settingsInterfaceLanguage),
                    items: interfaceLanguageMenuItems
                )
            }

            KnotSettingsRow(title: settings.t(.settingsLaunchAtLoginLabel)) {
                KnotSettingsToggle(
                    accessibilityLabel: settings.t(.settingsLaunchAtLoginLabel),
                    isOn: launchAtLoginBinding
                )
            }
        }

        // About
        KnotSettingsGroup(title: settings.t(.settingsSectionAbout)) {
            KnotSettingsRow(
                title: aboutRowTitle,
                subtitle: {
                    KnotSettingsRowSubtitle(text: settings.t(.aboutCredits))
                },
                control: {
                    KnotSettingsButton(title: settings.t(.aboutReleases)) {
                        NSWorkspace.shared.open(AppInfo.releasesURL)
                    }
                }
            )
        }
    }

    // MARK: - Tab 2: Library

    @ViewBuilder
    private var libraryTabContent: some View {
        // Storage location
        KnotSettingsGroup {
            KnotSettingsRow(
                title: settings.t(.settingsStorageLocation),
                subtitle: {
                    VStack(alignment: .leading, spacing: 2) {
                        if let pathText = displayedRootPath {
                            Text(verbatim: pathText)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundColor(theme.text)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else {
                            Text(settings.t(.settingsNoFolderSelected))
                                .font(.system(size: 11.5))
                                .foregroundColor(theme.text2)
                                .lineLimit(1)
                        }

                        if debugPreview == nil && settings.isLibraryMissing {
                            KnotSettingsRowSubtitle(
                                text: settings.t(.errorLibraryMissing),
                                isAccent: true
                            )
                        } else {
                            KnotSettingsRowSubtitle(text: settings.t(.settingsStorageLocationHint))
                        }
                    }
                },
                control: {
                    KnotSettingsButton(title: settings.t(.settingsChangeFolder)) {
                        chooseRootFolder()
                    }
                    KnotSettingsButton(
                        title: settings.t(.settingsOpenInFinder),
                        disabled: displayedRootPath == nil
                    ) {
                        controller.openRootFolderInFinder()
                    }
                }
            )
        }

        // Categories + footnote
        VStack(alignment: .leading, spacing: 0) {
            KnotSettingsGroup(
                title: settings.t(.previewCategoryLabel),
                trailingText: "\(settings.taxonomy.categories.count) / \(Taxonomy.maxCategories)"
            ) {
                ForEach(settings.taxonomy.categories) { item in
                    let isInbox = item.isInbox || item.name == settings.taxonomy.inboxName
                    KnotCategoryEditableRow(
                        item: item,
                        isInbox: isInbox,
                        defaultTagText: settings.t(.settingsCategoryDefaultTag),
                        descriptionPlaceholder: settings.t(.settingsCategoryDescPlaceholder),
                        deleteText: settings.t(.settingsCategoryDelete),
                        confirmDeleteText: settings.t(.settingsCategoryConfirmDelete),
                        isConfirmingDelete: pendingDeleteCategoryName == item.name,
                        forcedHovered: debugPreview?.forcedHoveredCategoryName == item.name,
                        onCommitDescription: { newDesc in
                            commitCategoryDescription(name: item.name, description: newDesc)
                        },
                        onTapDelete: {
                            handleCategoryDeleteTap(name: item.name)
                        }
                    )

                    KnotSettingsDivider()
                }

                addCategoryFooterRow
            }

            if let categoryErrorMessage {
                Text(categoryErrorMessage)
                    .font(.system(size: 11.5))
                    .foregroundColor(theme.accent)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                    .padding(.top, 6)
            }

            Text(settings.t(.settingsCategoryFootnote))
                .font(.system(size: 11.5))
                .lineSpacing(11.5 * 0.45)
                .foregroundColor(theme.text2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
                .padding(.top, 6)
        }

        // Temporary memories group
        KnotSettingsGroup(title: settings.t(.settingsSectionTemporary)) {
            KnotSettingsRow(
                title: settings.t(.settingsAutoArchiveTemporary),
                showDivider: true,
                subtitle: {
                    KnotSettingsRowSubtitle(text: settings.t(.settingsAutoArchiveTemporaryHint))
                },
                control: {
                    KnotSettingsToggle(
                        accessibilityLabel: settings.t(.settingsAutoArchiveTemporary),
                        isOn: $settings.config.autoArchiveTemporary
                    )
                }
            )

            KnotSettingsRow(
                title: settings.t(.settingsTemporaryRetentionDays),
                showDivider: true,
                subtitle: {
                    KnotSettingsRowSubtitle(text: settings.t(.settingsTemporaryRetentionDaysHint))
                },
                control: {
                    KnotSettingsPopUpButton(
                        title: settings.tf(.settingsDaysValue, settings.config.clampedTemporaryRetentionDays),
                        accessibilityLabel: settings.t(.settingsTemporaryRetentionDays),
                        items: retentionDaysMenuItems
                    )
                }
            )

            KnotSettingsRow(
                title: settings.t(.settingsAllowAITemporary),
                showDivider: true,
                control: {
                    KnotSettingsToggle(
                        accessibilityLabel: settings.t(.settingsAllowAITemporary),
                        isOn: $settings.config.allowAITemporary
                    )
                }
            )

            KnotSettingsRow(
                title: settings.t(.settingsArchiveFolder),
                control: {
                    KnotSettingsButton(
                        title: settings.t(.findActionOpen),
                        disabled: displayedRootPath == nil
                    ) {
                        openArchiveFolder()
                    }
                }
            )
        }
    }

    @ViewBuilder
    private var addCategoryFooterRow: some View {
        let isAtLimit = settings.taxonomy.categories.count >= Taxonomy.maxCategories

        if isAddingCategory && !isAtLimit {
            HStack(spacing: 8) {
                KnotSettingsTextField(
                    placeholder: settings.t(.settingsCategoryNamePlaceholder),
                    accessibilityLabel: settings.t(.settingsCategoryNamePlaceholder),
                    text: $newCategoryName,
                    onSubmit: { addCategory() }
                )
                .frame(width: 100)
                .focused($focusedAddField, equals: .name)
                .onExitCommand { cancelAddingCategory() }

                KnotSettingsTextField(
                    placeholder: settings.t(.settingsCategoryDescPlaceholder),
                    accessibilityLabel: settings.t(.settingsCategoryDescPlaceholder),
                    text: $newCategoryDescription,
                    onSubmit: { addCategory() }
                )
                .frame(maxWidth: .infinity)
                .focused($focusedAddField, equals: .description)
                .onExitCommand { cancelAddingCategory() }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 14)
            .onExitCommand { cancelAddingCategory() }
        } else {
            Button(action: {
                guard !isAtLimit else { return }
                categoryErrorMessage = nil
                isAddingCategory = true
                DispatchQueue.main.async {
                    focusedAddField = .name
                }
            }) {
                HStack(spacing: 6) {
                    Text(settings.t(.settingsAddCategoryPlus))
                        .font(.system(size: 12.5))
                        .foregroundColor(isAtLimit ? theme.text2 : theme.accent)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 9)
                .padding(.horizontal, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isAtLimit)
        }
    }

    // MARK: - Tab 3: AI

    @ViewBuilder
    private var aiTabContent: some View {
        // Connection group
        KnotSettingsGroup(title: settings.t(.settingsSectionConnection)) {
            KnotSettingsRow(
                title: settings.t(.settingsBaseURL),
                showDivider: true
            ) {
                KnotSettingsTextField(
                    placeholder: settings.t(.settingsBaseURLPlaceholder),
                    accessibilityLabel: settings.t(.settingsBaseURL),
                    text: $baseURLText,
                    isMonospaced: true
                )
                .frame(width: 280)
                .onChange(of: baseURLText) { _, newValue in
                    guard debugPreview == nil else { return }
                    if settings.config.baseURL != newValue {
                        fetchModelsTask?.cancel()
                        fetchModelsTask = nil
                        connectionTestTask?.cancel()
                        connectionTestTask = nil
                        settings.updateBaseURL(newValue)
                        connectionState = .idle
                        modelListState = .idle
                    }
                }
            }

            KnotSettingsRow(
                title: settings.t(.settingsSecretKey),
                showDivider: true,
                subtitle: {
                    if apiKeySaveFailed {
                        KnotSettingsRowSubtitle(
                            text: settings.t(.settingsKeychainSaveFailed),
                            isAccent: true
                        )
                    }
                },
                control: {
                    KnotSettingsSecureField(
                        placeholder: settings.t(.settingsSecretKeyPlaceholder),
                        accessibilityLabel: settings.t(.settingsSecretKey),
                        text: $apiKeyInput,
                        onFocusChange: { focused in
                            if !focused {
                                flushPendingAPIKeySave()
                            }
                        }
                    )
                    .frame(width: 280)
                    .onChange(of: apiKeyInput) { _, newValue in
                        guard debugPreview == nil else { return }
                        if suppressNextAPIKeyChange {
                            suppressNextAPIKeyChange = false
                            return
                        }
                        guard newValue != settings.apiKey else {
                            apiKeySaveTask?.cancel()
                            apiKeySaveTask = nil
                            isAPIKeyDirty = false
                            return
                        }
                        scheduleAPIKeySave()
                    }

                    if !apiKeyInput.isEmpty {
                        Button(action: {
                            clearAPIKeyAction()
                        }) {
                            Text(settings.t(.settingsClearShort))
                                .font(.system(size: 12))
                                .foregroundColor(theme.text2)
                        }
                        .buttonStyle(.plain)
                    }
                }
            )

            KnotSettingsRow(
                title: settings.t(.settingsSectionModel),
                showDivider: true,
                subtitle: {
                    if case .failed(let detail) = modelListState {
                        KnotSettingsRowSubtitle(
                            text: settings.tf(.settingsFetchModelsFailed, detail),
                            isAccent: true
                        )
                    }
                },
                control: {
                    if showManualModelInput {
                        KnotSettingsTextField(
                            placeholder: settings.t(.settingsModelNamePlaceholder),
                            accessibilityLabel: settings.t(.settingsSectionModel),
                            text: $settings.config.modelName,
                            isMonospaced: true,
                            onSubmit: { showManualModelInput = false }
                        )
                        .frame(width: 220)

                        KnotSettingsButton(title: settings.t(.settingsDone)) {
                            showManualModelInput = false
                        }
                    } else {
                        let currentModel = settings.config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
                        KnotSettingsPopUpButton(
                            title: currentModel.isEmpty ? settings.t(.settingsModelSelectPlaceholder) : currentModel,
                            accessibilityLabel: settings.t(.settingsSectionModel),
                            isPlaceholder: currentModel.isEmpty,
                            isMonospaced: !currentModel.isEmpty,
                            maxWidth: 240,
                            items: modelMenuItems
                        )

                        Button(action: { fetchModels() }) {
                            Group {
                                if modelListState == .loading {
                                    ProgressView()
                                        .controlSize(.small)
                                        .scaleEffect(0.75)
                                        .frame(width: 14, height: 14)
                                } else {
                                    Text(verbatim: "↻")
                                        .font(.system(size: 13))
                                        .foregroundColor(theme.text2)
                                }
                            }
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(modelListState == .loading)
                        .help(settings.t(.settingsRefreshModelsHelp))
                        .accessibilityLabel(settings.t(.settingsRefreshModelsHelp))
                    }
                }
            )

            // Test connection row
            HStack(spacing: 10) {
                KnotSettingsButton(
                    title: settings.t(.settingsTestConnection),
                    disabled: connectionState == .testing
                ) {
                    runConnectionTest()
                }

                switch connectionState {
                case .idle:
                    EmptyView()
                case .testing:
                    KnotSettingsStatusText(status: .progress(settings.t(.settingsTestingShort)))
                case .success(let durationText):
                    KnotSettingsStatusText(status: .success(settings.tf(.settingsConnectedElapsed, durationText)))
                case .failed(let detail):
                    KnotSettingsStatusText(status: .failure(settings.tf(.settingsConnectionFailed, detail)))
                }

                Spacer(minLength: 0)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
        }

        // Organizing group
        KnotSettingsGroup(title: settings.t(.settingsSectionOrganize)) {
            KnotSettingsRow(
                title: settings.t(.settingsThinking),
                showDivider: true,
                subtitle: {
                    KnotSettingsRowSubtitle(text: settings.t(.settingsThinkingHint))
                },
                control: {
                    KnotSettingsSegmentedControl(
                        accessibilityLabel: settings.t(.settingsThinking),
                        options: [
                            KnotSettingsSegmentOption(value: ThinkingMode.off, label: settings.t(.thinkingModeOff)),
                            KnotSettingsSegmentOption(value: ThinkingMode.auto, label: settings.t(.thinkingModeAuto)),
                            KnotSettingsSegmentOption(value: ThinkingMode.low, label: settings.t(.thinkingModeLow)),
                            KnotSettingsSegmentOption(value: ThinkingMode.medium, label: settings.t(.thinkingModeMedium)),
                            KnotSettingsSegmentOption(value: ThinkingMode.high, label: settings.t(.thinkingModeHigh)),
                        ],
                        selection: $settings.config.thinkingMode
                    )
                }
            )

            KnotSettingsRow(
                title: settings.t(.settingsMaxFollowUps),
                subtitle: {
                    KnotSettingsRowSubtitle(text: settings.t(.settingsMaxFollowUpsHint))
                },
                control: {
                    KnotSettingsSegmentedControl(
                        accessibilityLabel: settings.t(.settingsMaxFollowUps),
                        options: [
                            KnotSettingsSegmentOption(value: 0, label: settings.t(.settingsFollowUpsNone)),
                            KnotSettingsSegmentOption(value: 1, label: settings.t(.settingsGrillRoundsOne)),
                            KnotSettingsSegmentOption(value: 2, label: settings.tf(.settingsGrillRoundsCount, 2)),
                            KnotSettingsSegmentOption(value: 3, label: settings.tf(.settingsGrillRoundsCount, 3)),
                        ],
                        selection: maxGrillRoundsBinding
                    )
                }
            )
        }
    }

    // MARK: - Tab 4: Advanced

    @ViewBuilder
    private var advancedTabContent: some View {
        // Timeout, rebuild index, legacy agent mode
        KnotSettingsGroup {
            KnotSettingsRow(
                title: settings.t(.settingsRequestTimeout),
                showDivider: true
            ) {
                KnotSettingsPopUpButton(
                    title: settings.tf(.settingsTimeoutValue, settings.config.clampedTimeoutSeconds),
                    accessibilityLabel: settings.t(.settingsRequestTimeout),
                    items: timeoutMenuItems
                )
            }

            KnotSettingsRow(
                title: settings.t(.menuRebuildIndex),
                showDivider: true,
                subtitle: {
                    if let indexStatusMessage {
                        KnotSettingsStatusText(
                            status: indexStatusIsError ? .failure(indexStatusMessage) : .success(indexStatusMessage),
                            fontSize: 11.5
                        )
                    } else {
                        KnotSettingsRowSubtitle(text: settings.t(.settingsRebuildIndexHint))
                    }
                },
                control: {
                    KnotSettingsButton(
                        title: settings.t(.settingsRebuildAction),
                        disabled: !settings.config.isRootDirectoryConfigured || isRebuildingIndex
                    ) {
                        performRebuildIndex()
                    }
                }
            )

            KnotSettingsRow(
                title: settings.t(.settingsLegacyAgentMode),
                subtitle: {
                    KnotSettingsRowSubtitle(text: settings.t(.settingsAgentModeHint))
                },
                control: {
                    KnotSettingsToggle(
                        accessibilityLabel: settings.t(.settingsLegacyAgentMode),
                        isOn: $settings.config.enableLegacyAgentMode
                    )
                }
            )
        }

        // MCP setup instructions group
        KnotSettingsGroup(title: settings.t(.settingsSectionMCP)) {
            let mcpPath = resolvedMCPCommandPath
            KnotSettingsRow(
                title: settings.t(.settingsMCPCommand),
                subtitle: {
                    VStack(alignment: .leading, spacing: 4) {
                        KnotSettingsRowSubtitle(text: settings.t(.settingsMCPCommandHint))

                        if let mcpPath {
                            let promptText = MCPSetupPrompt.text(
                                commandPath: mcpPath,
                                language: settings.resolvedLanguage
                            )
                            Text(verbatim: promptText)
                                .font(.system(size: 11.5))
                                .foregroundColor(theme.text2)
                                .lineLimit(3)
                                .truncationMode(.tail)
                        } else {
                            Text(settings.t(.settingsMCPNotInBuild))
                                .font(.system(size: 11.5))
                                .foregroundColor(theme.text2)
                        }
                    }
                },
                control: {
                    KnotSettingsButton(
                        title: mcpCopied ? settings.t(.settingsCopied) : settings.t(.settingsCopy),
                        disabled: mcpPath == nil
                    ) {
                        copyMCPCommand()
                    }
                }
            )
        }
    }

    // MARK: - Derived Data & Menu Builders

    private var displayedVersionText: String? {
        if let override = debugPreview?.displayVersionOverride {
            return override
        }
        return AppInfo.versionText(info: Bundle.main.infoDictionary)
    }

    private var aboutRowTitle: String {
        if let version = displayedVersionText, !version.isEmpty {
            return "\(settings.t(.appName)) \(version)"
        }
        return settings.t(.appName)
    }

    private var displayedRootPath: String? {
        if let override = debugPreview?.displayRootPathOverride {
            return override
        }
        guard settings.config.isRootDirectoryConfigured else { return nil }
        let raw = settings.config.rootDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw as NSString).abbreviatingWithTildeInPath
    }

    private var resolvedMCPCommandPath: String? {
        if let override = debugPreview?.displayMCPPathOverride {
            return override
        }
        let candidate = Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS/knot-mcp", isDirectory: false)
            .path
        return FileManager.default.fileExists(atPath: candidate) ? candidate : nil
    }

    private var availableModelOptions: [String] {
        var result: [String] = []
        let current = settings.config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !current.isEmpty {
            result.append(current)
        }
        for model in fetchedModels where !result.contains(model) {
            result.append(model)
        }
        return result
    }

    private var modelMenuItems: [KnotSettingsMenuItem] {
        let current = settings.config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        var items: [KnotSettingsMenuItem] = availableModelOptions.map { model in
            .option(
                title: model,
                isSelected: model == current,
                action: {
                    settings.config.modelName = model
                }
            )
        }
        if !items.isEmpty {
            items.append(.separator)
        }
        items.append(
            .option(
                title: settings.t(.settingsManualModelInputEllipsis),
                isSelected: false,
                action: {
                    showManualModelInput = true
                }
            )
        )
        return items
    }

    private var hotkeyMenuItems: [KnotSettingsMenuItem] {
        let presets: [HotkeyPreset] = [
            .controlOptionK,
            .controlSpace,
            .optionSpace,
            .commandShiftK,
        ]
        return presets.map { preset in
            .option(
                title: hotkeyLabel(for: preset),
                isSelected: settings.config.primaryHotkey == preset,
                action: {
                    settings.config.primaryHotkey = preset
                }
            )
        }
    }

    private func hotkeyLabel(for preset: HotkeyPreset) -> String {
        switch preset {
        case .controlOptionK: return settings.t(.settingsHotkeyCtrlOptK)
        case .controlSpace: return settings.t(.settingsHotkeyCtrlSpace)
        case .optionSpace: return settings.t(.settingsHotkeyOptSpace)
        case .commandShiftK: return settings.t(.settingsHotkeyCmdShiftK)
        }
    }

    private func hotkeyKeycaps(for preset: HotkeyPreset) -> [String] {
        switch preset {
        case .controlOptionK: return ["⌃", "⌥", "K"]
        case .controlSpace: return ["⌃", "Space"]
        case .optionSpace: return ["⌥", "Space"]
        case .commandShiftK: return ["⌘", "⇧", "K"]
        }
    }

    private var dictationLanguageMenuItems: [KnotSettingsMenuItem] {
        let choices: [(String, L10n)] = [
            (KnotSettingsStore.followInterfaceDictationCode, .settingsDictationFollowInterface),
            ("zh-CN", .settingsDictationZhCN),
            ("en-US", .settingsDictationEnUS),
        ]
        return choices.map { code, key in
            .option(
                title: settings.t(key),
                isSelected: settings.config.transcriptionLanguage == code,
                action: {
                    settings.config.transcriptionLanguage = code
                }
            )
        }
    }

    private func dictationLanguageLabel(for code: String) -> String {
        switch code {
        case "zh-CN": return settings.t(.settingsDictationZhCN)
        case "en-US": return settings.t(.settingsDictationEnUS)
        default: return settings.t(.settingsDictationFollowInterface)
        }
    }

    private var interfaceLanguageMenuItems: [KnotSettingsMenuItem] {
        let choices: [(AppLanguage, L10n)] = [
            (.system, .settingsLanguageSystem),
            (.zhHans, .settingsLanguageZhHans),
            (.en, .settingsLanguageEn),
        ]
        return choices.map { lang, key in
            .option(
                title: settings.t(key),
                isSelected: settings.config.interfaceLanguage == lang,
                action: {
                    settings.config.interfaceLanguage = lang
                }
            )
        }
    }

    private func interfaceLanguageLabel(for language: AppLanguage) -> String {
        switch language {
        case .system: return settings.t(.settingsLanguageSystem)
        case .zhHans: return settings.t(.settingsLanguageZhHans)
        case .en: return settings.t(.settingsLanguageEn)
        }
    }

    private var timeoutMenuItems: [KnotSettingsMenuItem] {
        let current = settings.config.clampedTimeoutSeconds
        var values = Self.timeoutPresets
        if !values.contains(current) {
            values.append(current)
            values.sort()
        }
        return values.map { seconds in
            .option(
                title: settings.tf(.settingsTimeoutValue, seconds),
                isSelected: current == seconds,
                action: {
                    settings.config.timeoutSeconds = seconds
                }
            )
        }
    }

    private var retentionDaysMenuItems: [KnotSettingsMenuItem] {
        let current = settings.config.clampedTemporaryRetentionDays
        return MemoryImportancePolicy.allowedRetentionDays.map { days in
            .option(
                title: settings.tf(.settingsDaysValue, days),
                isSelected: current == days,
                action: {
                    settings.config.temporaryRetentionDays = days
                }
            )
        }
    }

    private var maxGrillRoundsBinding: Binding<Int> {
        Binding(
            get: { settings.config.clampedMaxGrillRounds },
            set: { settings.config.maxGrillRounds = $0 }
        )
    }

    private var launchAtLoginBinding: Binding<Bool> {
        if let override = debugPreview?.displayLaunchAtLoginOverride {
            return .constant(override)
        }
        return $settings.config.launchAtLogin
    }

    // MARK: - Actions & State Transitions

    private func syncInitialState() {
        baseURLText = settings.config.baseURL
        apiKeyInput = settings.apiKey

        if let debugPreview {
            if !debugPreview.sampleModels.isEmpty {
                fetchedModels = debugPreview.sampleModels
                modelListState = .loaded(debugPreview.sampleModels.count)
            }
            if let elapsed = debugPreview.forcedConnectionSuccessElapsed {
                connectionState = .success(elapsed)
            }
            return
        }

        if activeTab == .ai {
            autoFetchModelsIfNeeded()
        }
    }

    private func selectTab(_ tab: KnotSettingsTab) {
        windowState.selectedTab = tab
    }

    private func autoFetchModelsIfNeeded() {
        guard debugPreview == nil,
              !hasAutoFetchedModels,
              !settings.config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        hasAutoFetchedModels = true
        fetchModels()
    }

    private func chooseRootFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            settings.updateRootDirectory(url.path)
            indexStatusMessage = nil
            categoryErrorMessage = nil
        }
    }

    private func openArchiveFolder() {
        guard debugPreview == nil, let rootURL = settings.rootDirectoryURL else { return }
        let archiveURL = MemoryStore(rootDirectory: rootURL).archiveDirectoryURL
        try? FileManager.default.createDirectory(at: archiveURL, withIntermediateDirectories: true)
        NSWorkspace.shared.open(archiveURL)
    }

    private func scheduleAPIKeySave() {
        apiKeySaveTask?.cancel()
        isAPIKeyDirty = true
        apiKeySaveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            commitAPIKeyNow()
        }
    }

    private func flushPendingAPIKeySave() {
        guard debugPreview == nil else { return }
        guard apiKeySaveTask != nil || isAPIKeyDirty else { return }
        apiKeySaveTask?.cancel()
        apiKeySaveTask = nil
        commitAPIKeyNow()
    }

    private func commitAPIKeyNow() {
        apiKeySaveTask = nil
        isAPIKeyDirty = false
        do {
            try settings.saveAPIKey(apiKeyInput)
            apiKeySaveFailed = false
        } catch {
            apiKeySaveFailed = true
        }
    }

    private func clearAPIKeyAction() {
        apiKeySaveTask?.cancel()
        apiKeySaveTask = nil
        isAPIKeyDirty = false
        if !apiKeyInput.isEmpty {
            suppressNextAPIKeyChange = true
            apiKeyInput = ""
        }
        do {
            try settings.clearAPIKey()
            apiKeySaveFailed = false
        } catch {
            apiKeySaveFailed = true
        }
    }

    private func performRebuildIndex() {
        guard !isRebuildingIndex else { return }
        isRebuildingIndex = true
        indexStatusMessage = nil
        indexStatusIsError = false
        Task { @MainActor in
            let result = await controller.rebuildIndex()
            isRebuildingIndex = false
            switch result {
            case .success(let count):
                indexStatusIsError = false
                indexStatusMessage = settings.tf(.settingsIndexRebuilt, count)
            case .failure(let error):
                indexStatusIsError = true
                indexStatusMessage = settings.tf(.settingsIndexRebuildFailed, error.localizedDescription)
            }
        }
    }

    private func copyMCPCommand() {
        guard let mcpPath = resolvedMCPCommandPath else { return }
        let promptText = MCPSetupPrompt.text(
            commandPath: mcpPath,
            language: settings.resolvedLanguage
        )
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(promptText, forType: .string)

        mcpCopied = true
        mcpCopyResetTask?.cancel()
        mcpCopyResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            mcpCopied = false
        }
    }

    private func commitCategoryDescription(name: String, description: String) {
        categoryErrorMessage = nil
        do {
            try settings.updateCategoryDescription(name: name, description: description)
        } catch let error as TaxonomyError {
            categoryErrorMessage = localizeTaxonomyError(error)
        } catch {
            categoryErrorMessage = error.localizedDescription
        }
    }

    private func handleCategoryDeleteTap(name: String) {
        if pendingDeleteCategoryName == name {
            cancelPendingDeleteConfirmation()
            removeCategory(name: name)
        } else {
            pendingDeleteCategoryName = name
            pendingDeleteResetTask?.cancel()
            pendingDeleteResetTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !Task.isCancelled else { return }
                if pendingDeleteCategoryName == name {
                    pendingDeleteCategoryName = nil
                }
            }
        }
    }

    private func cancelPendingDeleteConfirmation() {
        pendingDeleteResetTask?.cancel()
        pendingDeleteResetTask = nil
        pendingDeleteCategoryName = nil
    }

    private func addCategory() {
        categoryErrorMessage = nil
        do {
            try settings.addCategory(name: newCategoryName, description: newCategoryDescription)
            cancelAddingCategory()
        } catch let error as TaxonomyError {
            categoryErrorMessage = localizeTaxonomyError(error)
        } catch {
            categoryErrorMessage = error.localizedDescription
        }
    }

    private func cancelAddingCategory() {
        newCategoryName = ""
        newCategoryDescription = ""
        isAddingCategory = false
        focusedAddField = nil
    }

    private func removeCategory(name: String) {
        categoryErrorMessage = nil
        do {
            try settings.removeCategory(name: name)
        } catch let error as TaxonomyError {
            categoryErrorMessage = localizeTaxonomyError(error)
        } catch {
            categoryErrorMessage = error.localizedDescription
        }
    }

    private func localizeTaxonomyError(_ error: TaxonomyError) -> String {
        switch error {
        case .invalidName:
            return settings.t(.settingsCategoryInvalidName)
        case .duplicateCategory:
            return settings.t(.settingsCategoryDuplicate)
        case .limitExceeded(let maxCount):
            return settings.tf(.errorCategoryLimitReached, maxCount)
        case .cannotRemoveInbox:
            return settings.t(.settingsCategoryInboxTag)
        case .categoryNotFound(let name):
            return name
        case .unreadable:
            return settings.t(.errorTaxonomyUnreadable)
        }
    }

    private func fetchModels() {
        guard debugPreview == nil else { return }
        flushPendingAPIKeySave()
        let configSnapshot = settings.config
        let trimmedBaseURL = configSnapshot.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBaseURL.isEmpty else {
            modelListState = .failed(settings.t(.errorMissingBaseURL))
            return
        }
        guard configSnapshot.modelsURL != nil else {
            modelListState = .failed(settings.t(.fallbackReasonInvalidBaseURL))
            return
        }

        let apiKeySnapshot = settings.apiKey
        fetchModelsTask?.cancel()
        modelListState = .loading

        fetchModelsTask = Task {
            let client = OpenAICompatibleClient()
            do {
                let models = try await client.listModels(
                    config: configSnapshot,
                    apiKey: apiKeySnapshot.isEmpty ? nil : apiKeySnapshot
                )
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    fetchedModels = models
                    modelListState = .loaded(models.count)
                }
            } catch is CancellationError {
                return
            } catch let llmError as LLMError {
                if case .cancelled = llmError { return }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    modelListState = .failed(describeLLMError(llmError))
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    modelListState = .failed(error.localizedDescription)
                }
            }
        }
    }

    private func runConnectionTest() {
        guard debugPreview == nil else { return }
        flushPendingAPIKeySave()
        let configSnapshot = settings.config
        guard configSnapshot.chatCompletionsURL != nil else {
            connectionState = .failed(settings.t(.errorMissingBaseURL))
            return
        }
        let model = configSnapshot.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            connectionState = .failed(settings.t(.errorMissingModelName))
            return
        }

        let apiKeySnapshot = settings.apiKey
        let timeoutSeconds = min(configSnapshot.clampedTimeoutSeconds, 30)
        connectionTestTask?.cancel()
        connectionState = .testing

        connectionTestTask = Task {
            let start = Date()
            let client = OpenAICompatibleClient()
            do {
                try await client.testConnection(
                    config: configSnapshot,
                    apiKey: apiKeySnapshot.isEmpty ? nil : apiKeySnapshot,
                    timeoutSeconds: timeoutSeconds
                )
                guard !Task.isCancelled else { return }
                let elapsed = String(format: "%.1f", Date().timeIntervalSince(start))
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    connectionState = .success(elapsed)
                }
            } catch is CancellationError {
                return
            } catch let llmError as LLMError {
                if case .cancelled = llmError { return }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    connectionState = .failed(describeLLMError(llmError))
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    connectionState = .failed(error.localizedDescription)
                }
            }
        }
    }

    private func describeLLMError(_ error: LLMError) -> String {
        switch error {
        case .timeout:
            return settings.t(.errorNetworkTimeout)
        case .httpError(let statusCode, _):
            return settings.tf(.errorHTTPStatus, statusCode)
        case .invalidBaseURL:
            return settings.t(.fallbackReasonInvalidBaseURL)
        case .missingModel:
            return settings.t(.errorMissingModelName)
        case .networkError:
            return settings.t(.errorModelUnavailable)
        case .emptyResponse, .invalidJSON:
            return settings.t(.errorInvalidModelResponse)
        case .outputTruncated:
            return settings.t(.errorModelOutputTruncated)
        case .emptyModelList:
            return settings.t(.errorEmptyModelList)
        case .cancelled:
            return settings.t(.cancel)
        }
    }
}

// MARK: - Inline Editable Category Row

private struct KnotCategoryEditableRow: View {
    let item: CategoryItem
    let isInbox: Bool
    let defaultTagText: String
    let descriptionPlaceholder: String
    let deleteText: String
    let confirmDeleteText: String
    let isConfirmingDelete: Bool
    let forcedHovered: Bool
    let onCommitDescription: (String) -> Void
    let onTapDelete: () -> Void

    @Environment(\.knotTheme) private var theme
    @State private var draftDescription: String
    @State private var isHovered: Bool = false
    @FocusState private var isDescriptionFocused: Bool

    init(
        item: CategoryItem,
        isInbox: Bool,
        defaultTagText: String,
        descriptionPlaceholder: String,
        deleteText: String,
        confirmDeleteText: String,
        isConfirmingDelete: Bool,
        forcedHovered: Bool,
        onCommitDescription: @escaping (String) -> Void,
        onTapDelete: @escaping () -> Void
    ) {
        self.item = item
        self.isInbox = isInbox
        self.defaultTagText = defaultTagText
        self.descriptionPlaceholder = descriptionPlaceholder
        self.deleteText = deleteText
        self.confirmDeleteText = confirmDeleteText
        self.isConfirmingDelete = isConfirmingDelete
        self.forcedHovered = forcedHovered
        self.onCommitDescription = onCommitDescription
        self.onTapDelete = onTapDelete
        self._draftDescription = State(initialValue: item.description)
    }

    private var showHoverHighlight: Bool {
        forcedHovered || isHovered || isConfirmingDelete
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(item.name)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(theme.text)
                .lineLimit(1)
                .frame(minWidth: 44, alignment: .leading)

            ZStack(alignment: .leading) {
                if draftDescription.isEmpty {
                    Text(descriptionPlaceholder)
                        .font(.system(size: 12.5))
                        .foregroundColor(theme.text2.opacity(0.7))
                        .lineLimit(1)
                        .allowsHitTesting(false)
                }

                TextField("", text: $draftDescription)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundColor(isDescriptionFocused ? theme.text : theme.text2)
                    .tint(theme.accent)
                    .focused($isDescriptionFocused)
                    .accessibilityLabel(item.name)
                    .onSubmit {
                        commitIfChanged()
                        isDescriptionFocused = false
                    }
            }
            .padding(.bottom, 1)
            .overlay(alignment: .bottom) {
                if isDescriptionFocused {
                    Rectangle()
                        .fill(theme.accent)
                        .frame(height: 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isInbox {
                Text(defaultTagText)
                    .font(.system(size: 11))
                    .foregroundColor(theme.text2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(theme.settingsTrack)
                    )
            } else if showHoverHighlight {
                Button(action: onTapDelete) {
                    Text(isConfirmingDelete ? confirmDeleteText : deleteText)
                        .font(.system(size: 12))
                        .foregroundColor(theme.accent)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 14)
        .background(showHoverHighlight ? theme.settingsTrack : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .onChange(of: isDescriptionFocused) { wasFocused, nowFocused in
            if wasFocused && !nowFocused {
                commitIfChanged()
            }
        }
        .onChange(of: item.description) { _, newValue in
            if !isDescriptionFocused && draftDescription != newValue {
                draftDescription = newValue
            }
        }
        .onDisappear {
            commitIfChanged()
        }
    }

    private func commitIfChanged() {
        guard draftDescription != item.description else { return }
        onCommitDescription(draftDescription)
    }
}
