import AppKit
import KnotCore
import SwiftUI

/// Full Knot preferences view covering storage, categories, OpenAI-compatible model settings,
/// shortcuts, dictation/interface language, launch at login, and legacy Agent toggle.
struct KnotSettingsView: View {
    @ObservedObject var settings: KnotSettingsStore
    @ObservedObject var controller: KnotFlowController

    @State private var baseURLText: String = ""
    @State private var apiKeyInput: String = ""
    @State private var newCategoryName: String = ""
    @State private var newCategoryDescription: String = ""
    @State private var categoryErrorMessage: String?
    @State private var indexStatusMessage: String?
    @State private var indexStatusIsError: Bool = false

    @State private var fetchedModels: [String] = []
    @State private var modelListState: ModelListState = .idle
    @State private var showManualModelInput: Bool = false
    @State private var hasAutoFetchedModels: Bool = false
    @State private var fetchModelsTask: Task<Void, Never>?

    @State private var connectionState: ConnectionTestState = .idle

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

    var body: some View {
        Form {
            storageAndCategoriesSection
            modelSection
            behaviorAndShortcutsSection
            generalSection
        }
        .formStyle(.grouped)
        .frame(minWidth: 520, minHeight: 580)
        .onAppear {
            baseURLText = settings.config.baseURL
            apiKeyInput = settings.apiKey
            if !hasAutoFetchedModels,
               !settings.config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                hasAutoFetchedModels = true
                fetchModels()
            }
        }
        .onDisappear {
            fetchModelsTask?.cancel()
            fetchModelsTask = nil
        }
        .onChange(of: settings.config.baseURL) { _, newValue in
            if baseURLText != newValue {
                baseURLText = newValue
            }
        }
    }

    // MARK: - Section 1: Storage & Categories

    private var storageAndCategoriesSection: some View {
        Section(settings.t(.settingsSectionStorage)) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(settings.t(.settingsRootDirectory))
                        .font(.system(size: 13))
                    Text(
                        settings.config.isRootDirectoryConfigured
                            ? settings.config.rootDirectoryPath
                            : settings.t(.settingsRootNotSet)
                    )
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                }

                Spacer()

                Button(settings.t(.settingsChooseFolder)) {
                    chooseRootFolder()
                }
            }

            HStack(spacing: 10) {
                Button(settings.t(.settingsOpenFolder)) {
                    controller.openRootFolderInFinder()
                }
                .disabled(!settings.config.isRootDirectoryConfigured)

                Button(settings.t(.menuRebuildIndex)) {
                    performRebuildIndex()
                }
                .disabled(!settings.config.isRootDirectoryConfigured)

                Spacer()
            }

            if let indexStatusMessage {
                Text(indexStatusMessage)
                    .font(.system(size: 11.5))
                    .foregroundColor(indexStatusIsError ? .red : .green)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(settings.t(.settingsCategories))
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
                    Text(settings.tf(.settingsCategoryCount, settings.taxonomy.categories.count, Taxonomy.maxCategories))
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }

                ForEach(settings.taxonomy.categories) { item in
                    categoryRow(item)
                }

                Divider()

                HStack(spacing: 8) {
                    TextField(settings.t(.settingsCategoryNamePlaceholder), text: $newCategoryName)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)

                    TextField(settings.t(.settingsCategoryDescPlaceholder), text: $newCategoryDescription)
                        .textFieldStyle(.roundedBorder)

                    Button(settings.t(.settingsAddCategory)) {
                        addCategory()
                    }
                    .disabled(
                        newCategoryName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || settings.taxonomy.categories.count >= Taxonomy.maxCategories
                    )
                }

                if let categoryErrorMessage {
                    Text(categoryErrorMessage)
                        .font(.system(size: 11.5))
                        .foregroundColor(.red)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func categoryRow(_ item: CategoryItem) -> some View {
        let isInbox = item.isInbox || item.name == settings.taxonomy.inboxName
        return HStack(spacing: 8) {
            HStack(spacing: 4) {
                Text(item.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                if isInbox {
                    Text(settings.t(.settingsCategoryInboxTag))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.secondary.opacity(0.15)))
                }
            }
            .frame(minWidth: 110, alignment: .leading)

            TextField(
                settings.t(.settingsCategoryDescPlaceholder),
                text: descriptionBinding(for: item)
            )
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 12))

            if !isInbox {
                Button(settings.t(.settingsCategoryDelete)) {
                    removeCategory(name: item.name)
                }
                .foregroundColor(.red)
                .buttonStyle(.borderless)
            }
        }
    }

    // MARK: - Section 2: Model

    private var modelSection: some View {
        Section(settings.t(.settingsSectionModel)) {
            HStack {
                Text(settings.t(.settingsBaseURL))
                    .frame(width: 120, alignment: .leading)
                TextField(settings.t(.settingsBaseURLPlaceholder), text: $baseURLText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .onChange(of: baseURLText) { _, newValue in
                        if settings.config.baseURL != newValue {
                            settings.updateBaseURL(newValue)
                            connectionState = .idle
                            modelListState = .idle
                        }
                    }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(settings.t(.settingsModelName))
                        .frame(width: 120, alignment: .leading)

                    Picker(settings.t(.settingsModelName), selection: $settings.config.modelName) {
                        if settings.config.modelName.isEmpty {
                            Text(settings.t(.settingsModelSelectPlaceholder)).tag("")
                        }
                        ForEach(availableModelOptions, id: \.self) { model in
                            Text(model).tag(model)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)

                    Button(action: { fetchModels() }) {
                        HStack(spacing: 5) {
                            if modelListState == .loading {
                                ProgressView()
                                    .scaleEffect(0.55)
                                    .frame(width: 12, height: 12)
                            }
                            Text(settings.t(.settingsFetchModels))
                        }
                    }
                    .disabled(modelListState == .loading)
                }

                HStack(alignment: .top, spacing: 8) {
                    Color.clear
                        .frame(width: 120, height: 1)

                    VStack(alignment: .leading, spacing: 6) {
                        switch modelListState {
                        case .idle, .loading:
                            EmptyView()
                        case .loaded(let count):
                            Text(settings.tf(.settingsModelsFetchedCount, count))
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        case .failed(let detail):
                            HStack(alignment: .top, spacing: 4) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 10.5))
                                    .foregroundColor(.orange)
                                Text(settings.tf(.settingsFetchModelsFailed, detail))
                                    .font(.system(size: 11))
                                    .foregroundColor(.red)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        Button(action: { showManualModelInput.toggle() }) {
                            HStack(spacing: 4) {
                                Image(systemName: showManualModelInput ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(settings.t(.settingsManualModelInput))
                                    .font(.system(size: 11))
                            }
                            .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)

                        if showManualModelInput {
                            TextField(settings.t(.settingsModelNamePlaceholder), text: $settings.config.modelName)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, design: .monospaced))
                        }
                    }
                }
            }

            HStack {
                Text(settings.t(.settingsAPIKey))
                    .frame(width: 120, alignment: .leading)
                SecureField(settings.t(.settingsAPIKeyPlaceholder), text: $apiKeyInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .onChange(of: apiKeyInput) { _, newValue in
                        settings.saveAPIKey(newValue)
                    }

                if !apiKeyInput.isEmpty {
                    Button(settings.t(.settingsClearAPIKey)) {
                        apiKeyInput = ""
                        settings.clearAPIKey()
                    }
                }
            }

            Toggle(settings.t(.settingsDisableThinking), isOn: $settings.config.disableThinking)

            HStack {
                Text(settings.t(.settingsTimeoutSeconds))
                Spacer()
                Stepper(
                    value: timeoutBinding,
                    in: KnotConfig.minTimeoutSeconds...KnotConfig.maxTimeoutSeconds,
                    step: 10
                ) {
                    Text(verbatim: "\(settings.config.clampedTimeoutSeconds) \(settings.t(.settingsSecondsUnit))")
                        .font(.system(size: 12, design: .monospaced))
                }
            }

            HStack(spacing: 10) {
                Button(settings.t(.settingsTestConnection)) {
                    runConnectionTest()
                }
                .disabled(connectionState == .testing)

                switch connectionState {
                case .idle:
                    EmptyView()
                case .testing:
                    ProgressView()
                        .scaleEffect(0.6)
                        .frame(width: 14, height: 14)
                    Text(settings.t(.settingsTestingConnection))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                case .success(let durationText):
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text(settings.tf(.settingsConnectionSuccess, durationText))
                        .font(.system(size: 12))
                        .foregroundColor(.green)
                case .failed(let detail):
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.red)
                    Text(settings.tf(.settingsConnectionFailed, detail))
                        .font(.system(size: 12))
                        .foregroundColor(.red)
                        .lineLimit(2)
                }

                Spacer()
            }
        }
    }

    // MARK: - Section 3: Behavior & Shortcuts

    private var behaviorAndShortcutsSection: some View {
        Section(settings.t(.settingsSectionBehavior)) {
            Picker(settings.t(.settingsMaxGrillRounds), selection: maxGrillRoundsBinding) {
                Text(settings.t(.settingsGrillRoundsNever)).tag(0)
                Text(settings.t(.settingsGrillRoundsOne)).tag(1)
                Text(settings.tf(.settingsGrillRoundsCount, 2)).tag(2)
                Text(settings.tf(.settingsGrillRoundsCount, 3)).tag(3)
            }

            Picker(settings.t(.settingsHotkey), selection: $settings.config.primaryHotkey) {
                Text(settings.t(.settingsHotkeyCtrlOptK)).tag(HotkeyPreset.controlOptionK)
                Text(settings.t(.settingsHotkeyCtrlSpace)).tag(HotkeyPreset.controlSpace)
                Text(settings.t(.settingsHotkeyOptSpace)).tag(HotkeyPreset.optionSpace)
                Text(settings.t(.settingsHotkeyCmdShiftK)).tag(HotkeyPreset.commandShiftK)
            }

            Picker(settings.t(.settingsTranscriptionLanguage), selection: $settings.config.transcriptionLanguage) {
                Text(settings.t(.settingsDictationFollowInterface)).tag(KnotSettingsStore.followInterfaceDictationCode)
                Text(settings.t(.settingsDictationZhCN)).tag("zh-CN")
                Text(settings.t(.settingsDictationEnUS)).tag("en-US")
            }

            Picker(settings.t(.settingsInterfaceLanguage), selection: $settings.config.interfaceLanguage) {
                Text(settings.t(.settingsLanguageSystem)).tag(AppLanguage.system)
                Text(settings.t(.settingsLanguageZhHans)).tag(AppLanguage.zhHans)
                Text(settings.t(.settingsLanguageEn)).tag(AppLanguage.en)
            }
        }
    }

    // MARK: - Section 4: General

    private var generalSection: some View {
        Section(settings.t(.settingsSectionGeneral)) {
            Picker(settings.t(.settingsAppearance), selection: $settings.config.appearance) {
                Text(settings.t(.settingsLanguageSystem)).tag(AppAppearance.system)
                Text(settings.t(.settingsAppearanceLight)).tag(AppAppearance.light)
                Text(settings.t(.settingsAppearanceDark)).tag(AppAppearance.dark)
            }
            .pickerStyle(.segmented)

            Toggle(settings.t(.settingsLaunchAtLogin), isOn: $settings.config.launchAtLogin)

            VStack(alignment: .leading, spacing: 3) {
                Toggle(settings.t(.settingsEnableLegacyAgentMode), isOn: $settings.config.enableLegacyAgentMode)
                Text(settings.t(.settingsAgentModeHint))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
        }
    }

    // MARK: - Bindings & Actions

    private var availableModelOptions: [String] {
        let current = settings.config.modelName
        if !current.isEmpty && !fetchedModels.contains(current) {
            return [current] + fetchedModels
        }
        return fetchedModels
    }

    private func fetchModels() {
        let configSnapshot = settings.config
        let trimmedBaseURL = configSnapshot.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBaseURL.isEmpty else {
            modelListState = .failed(settings.t(.errorMissingBaseURL))
            showManualModelInput = true
            return
        }
        guard configSnapshot.modelsURL != nil else {
            modelListState = .failed(settings.t(.fallbackReasonInvalidBaseURL))
            showManualModelInput = true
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
                    showManualModelInput = true
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    modelListState = .failed(error.localizedDescription)
                    showManualModelInput = true
                }
            }
        }
    }

    private var timeoutBinding: Binding<Int> {
        Binding(
            get: { settings.config.clampedTimeoutSeconds },
            set: { settings.config.timeoutSeconds = $0 }
        )
    }

    private var maxGrillRoundsBinding: Binding<Int> {
        Binding(
            get: { settings.config.clampedMaxGrillRounds },
            set: { settings.config.maxGrillRounds = $0 }
        )
    }

    private func descriptionBinding(for item: CategoryItem) -> Binding<String> {
        Binding(
            get: { item.description },
            set: { newValue in
                categoryErrorMessage = nil
                try? settings.updateCategoryDescription(name: item.name, description: newValue)
            }
        )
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

    private func performRebuildIndex() {
        switch controller.rebuildIndex() {
        case .success(let count):
            indexStatusIsError = false
            indexStatusMessage = settings.tf(.settingsIndexRebuilt, count)
        case .failure(let error):
            indexStatusIsError = true
            indexStatusMessage = settings.tf(.settingsIndexRebuildFailed, error.localizedDescription)
        }
    }

    private func addCategory() {
        categoryErrorMessage = nil
        do {
            try settings.addCategory(name: newCategoryName, description: newCategoryDescription)
            newCategoryName = ""
            newCategoryDescription = ""
        } catch let error as TaxonomyError {
            categoryErrorMessage = localizeTaxonomyError(error)
        } catch {
            categoryErrorMessage = error.localizedDescription
        }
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
        }
    }

    private func runConnectionTest() {
        guard let endpointURL = settings.config.chatCompletionsURL else {
            connectionState = .failed(settings.t(.errorMissingBaseURL))
            return
        }
        let model = settings.config.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            connectionState = .failed(settings.t(.errorMissingModelName))
            return
        }

        let apiKey = settings.apiKey
        let disableThinking = settings.config.disableThinking
        let timeout = TimeInterval(min(settings.config.clampedTimeoutSeconds, 30))
        connectionState = .testing

        Task {
            let start = Date()
            var payload: [String: Any] = [
                "model": model,
                "messages": [["role": "user", "content": "hi"]],
                "temperature": 0,
                "max_tokens": 16,
            ]
            if disableThinking {
                payload["chat_template_kwargs"] = ["enable_thinking": false]
            }

            guard let bodyData = try? JSONSerialization.data(withJSONObject: payload) else {
                await MainActor.run {
                    connectionState = .failed(settings.t(.errorInvalidModelResponse))
                }
                return
            }

            var headers: [String: String] = [
                "Content-Type": "application/json",
                "Accept": "application/json",
            ]
            if !apiKey.isEmpty {
                headers["Authorization"] = "Bearer \(apiKey)"
            }

            let request = LLMHTTPRequest(
                url: endpointURL,
                method: "POST",
                headers: headers,
                body: bodyData,
                timeoutInterval: timeout
            )
            let transport = URLSessionTransport()

            do {
                let response = try await transport.send(request)
                let elapsed = String(format: "%.1f", Date().timeIntervalSince(start))
                await MainActor.run {
                    if (200...299).contains(response.statusCode) {
                        connectionState = .success(elapsed)
                    } else {
                        connectionState = .failed(settings.tf(.errorHTTPStatus, response.statusCode))
                    }
                }
            } catch let llmError as LLMError {
                await MainActor.run {
                    connectionState = .failed(describeLLMError(llmError))
                }
            } catch {
                await MainActor.run {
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
        case .emptyModelList:
            return settings.t(.errorEmptyModelList)
        case .cancelled:
            return settings.t(.cancel)
        }
    }
}
