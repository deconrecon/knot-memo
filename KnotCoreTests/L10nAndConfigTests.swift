import Foundation
import KnotCore
import Testing

@Suite("L10n & Config")
struct L10nAndConfigTests {
    /// Extracts printf-style format specifiers (`%@`, `%d`, `%1$@`, etc.) from a template string.
    private func extractFormatSpecifiers(from text: String) -> [String] {
        let scalars = Array(text.unicodeScalars)
        var result: [String] = []
        var i = 0
        let specifiers: Set<UnicodeScalar> = ["@", "d", "i", "u", "f", "g", "e", "s", "c", "x", "X", "o", "p"]
        let modifiers: Set<UnicodeScalar> = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "$", ".", "-", "+", " ", "#", "l", "h", "z"]

        while i < scalars.count {
            if scalars[i] == "%" {
                if i + 1 < scalars.count && scalars[i + 1] == "%" {
                    i += 2
                    continue
                }
                var j = i + 1
                var token = "%"
                while j < scalars.count && modifiers.contains(scalars[j]) {
                    token.unicodeScalars.append(scalars[j])
                    j += 1
                }
                if j < scalars.count && specifiers.contains(scalars[j]) {
                    token.unicodeScalars.append(scalars[j])
                    result.append(token)
                    i = j + 1
                    continue
                }
            }
            i += 1
        }
        return result
    }

    @Test("Every L10n case has non-empty Chinese and English text with matching format specifiers")
    func allL10nCasesCompleteAndConsistent() {
        #expect(!L10n.allCases.isEmpty)

        for item in L10n.allCases {
            let zh = item.text(.zhHans)
            let en = item.text(.en)

            #expect(!zh.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty zh text for \(item)")
            #expect(!en.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty en text for \(item)")

            let zhSpecifiers = extractFormatSpecifiers(from: zh)
            let enSpecifiers = extractFormatSpecifiers(from: en)
            #expect(
                zhSpecifiers == enSpecifiers,
                "Placeholder mismatch for \(item): zh=\(zhSpecifiers), en=\(enSpecifiers)"
            )
        }
    }

    @Test("Formats parameterized L10n strings in Chinese and English")
    func l10nFormattingAndLanguageResolution() {
        #expect(L10n.savedToast.formatted(.zhHans, "工作/2026-12-15-测试.md") == "已存入 工作/2026-12-15-测试.md")
        #expect(L10n.savedToast.formatted(.en, "Work/2026-12-15-Test.md") == "Saved to Work/2026-12-15-Test.md")
        #expect(L10n.errorCategoryLimitReached.formatted(.zhHans, 15) == "类目数量已达上限（最多 15 个）")
        #expect(L10n.errorCategoryLimitReached.formatted(.en, 15) == "Category limit reached (max 15)")

        #expect(ResolvedLanguage.resolve(.system, preferredLanguages: ["en-US", "zh-Hans-CN"]) == .en)
        #expect(ResolvedLanguage.resolve(.system, preferredLanguages: ["zh-Hans-CN", "en-US"]) == .zhHans)
        #expect(ResolvedLanguage.resolve(.zhHans, preferredLanguages: ["en-US"]) == .zhHans)
        #expect(ResolvedLanguage.resolve(.en, preferredLanguages: ["zh-Hans-CN"]) == .en)
        #expect(L10n.appName.text(for: .system, preferredLanguages: ["en-US"]) == "Knot")
        #expect(L10n.savedToast.formatted(for: .system, preferredLanguages: ["zh-Hans-CN"], "工作/a.md") == "已存入 工作/a.md")
    }

    @Test("KnotConfig defaults, baseURL updates, and range clamping")
    func configDefaultsAndInvariants() {
        var config = KnotConfig()
        #expect(config.rootDirectoryPath.isEmpty)
        #expect(config.baseURL.isEmpty)
        #expect(config.modelName.isEmpty)
        #expect(config.thinkingMode == .off)
        #expect(config.disableThinking == true)
        #expect(config.timeoutSeconds == 120)
        #expect(config.maxGrillRounds == 2)
        #expect(config.primaryHotkey == .controlOptionK)
        #expect(config.enableLegacyAgentMode == false)

        config.updateBaseURL("http://127.0.0.1:8080/v1")
        #expect(config.baseURL == "http://127.0.0.1:8080/v1")
        #expect(config.chatCompletionsURL?.absoluteString == "http://127.0.0.1:8080/v1/chat/completions")

        config.updateBaseURL("http://127.0.0.1:9090/v1/")
        #expect(config.chatCompletionsURL?.absoluteString == "http://127.0.0.1:9090/v1/chat/completions")

        // Range clamping
        config.timeoutSeconds = 5
        #expect(config.clampedTimeoutSeconds == 30)
        config.timeoutSeconds = 999
        #expect(config.clampedTimeoutSeconds == 300)

        config.maxGrillRounds = -2
        #expect(config.clampedMaxGrillRounds == 0)
        config.maxGrillRounds = 10
        #expect(config.clampedMaxGrillRounds == 3)
    }

    @Test("KnotConfig resolves modelsURL for various baseURL formats")
    func configModelsURLResolution() {
        #expect(KnotConfig(baseURL: "").modelsURL == nil)
        #expect(KnotConfig(baseURL: "   \n  ").modelsURL == nil)
        #expect(KnotConfig(baseURL: "/").modelsURL == nil)
        #expect(KnotConfig(baseURL: "/chat/completions").modelsURL == nil)

        #expect(
            KnotConfig(baseURL: "http://127.0.0.1:8080/v1").modelsURL?.absoluteString
                == "http://127.0.0.1:8080/v1/models"
        )
        #expect(
            KnotConfig(baseURL: "http://127.0.0.1:8080/v1/").modelsURL?.absoluteString
                == "http://127.0.0.1:8080/v1/models"
        )
        #expect(
            KnotConfig(baseURL: "  https://api.example.com/v1///  ").modelsURL?.absoluteString
                == "https://api.example.com/v1/models"
        )
        #expect(
            KnotConfig(baseURL: "https://api.example.com/v1/chat/completions").modelsURL?.absoluteString
                == "https://api.example.com/v1/models"
        )
        #expect(
            KnotConfig(baseURL: "https://api.example.com/v1/chat/completions/").modelsURL?.absoluteString
                == "https://api.example.com/v1/models"
        )
    }

    @Test("KnotConfig decodes legacy UserDefaults JSON containing removed isLocalModel key")
    func configDecodesLegacyJSONWithIsLocalModel() throws {
        let legacyJSON = """
        {
          "rootDirectoryPath": "/tmp/sample-vault",
          "baseURL": "https://api.example.com/v1",
          "modelName": "example-model",
          "isLocalModel": true,
          "disableThinking": false,
          "timeoutSeconds": 90,
          "maxGrillRounds": 1,
          "primaryHotkey": "ctrl+space",
          "transcriptionLanguage": "en-US",
          "interfaceLanguage": "en",
          "launchAtLogin": true,
          "enableLegacyAgentMode": false
        }
        """

        let decoded = try JSONDecoder().decode(KnotConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.rootDirectoryPath == "/tmp/sample-vault")
        #expect(decoded.baseURL == "https://api.example.com/v1")
        #expect(decoded.modelName == "example-model")
        #expect(decoded.thinkingMode == .auto)
        #expect(decoded.disableThinking == false)
        #expect(decoded.timeoutSeconds == 90)
        #expect(decoded.maxGrillRounds == 1)
        #expect(decoded.primaryHotkey == .controlSpace)
        #expect(decoded.transcriptionLanguage == "en-US")
        #expect(decoded.interfaceLanguage == .en)
        #expect(decoded.launchAtLogin == true)
        #expect(decoded.enableLegacyAgentMode == false)
        #expect(decoded.appearance == .system) // key absent in older saved configs
        #expect(decoded.theme == .paper) // key absent in older saved configs
        #expect(decoded.enableDictation == false) // voice input stays off until the user turns it on
    }

    @Test("KnotConfig decodes theme with fallback to paper when missing or invalid")
    func configThemeTolerantDecoding() throws {
        // Missing theme key -> defaults to .paper while preserving other fields
        let missingThemeJSON = """
        {
          "rootDirectoryPath": "/tmp/sample-vault",
          "baseURL": "https://api.example.com/v1",
          "modelName": "example-model",
          "appearance": "dark"
        }
        """
        let missingDecoded = try JSONDecoder().decode(KnotConfig.self, from: Data(missingThemeJSON.utf8))
        #expect(missingDecoded.theme == .paper)
        #expect(missingDecoded.rootDirectoryPath == "/tmp/sample-vault")
        #expect(missingDecoded.baseURL == "https://api.example.com/v1")
        #expect(missingDecoded.modelName == "example-model")
        #expect(missingDecoded.appearance == .dark)

        // Unknown theme value -> falls back to .paper while preserving other fields
        let invalidThemeJSON = """
        {
          "rootDirectoryPath": "/tmp/sample-vault",
          "modelName": "example-model",
          "theme": "unknown-future-theme",
          "timeoutSeconds": 180
        }
        """
        let invalidDecoded = try JSONDecoder().decode(KnotConfig.self, from: Data(invalidThemeJSON.utf8))
        #expect(invalidDecoded.theme == .paper)
        #expect(invalidDecoded.rootDirectoryPath == "/tmp/sample-vault")
        #expect(invalidDecoded.modelName == "example-model")
        #expect(invalidDecoded.timeoutSeconds == 180)

        // Valid themes round-trip cleanly
        for theme in AppTheme.allCases {
            let cfg = KnotConfig(rootDirectoryPath: "/tmp/sample-vault", theme: theme)
            let roundTripped = try JSONDecoder().decode(KnotConfig.self, from: JSONEncoder().encode(cfg))
            #expect(roundTripped.theme == theme)
            #expect(roundTripped.rootDirectoryPath == "/tmp/sample-vault")
        }
    }

    @Test("New C2 unified layout and theme L10n keys have non-empty Chinese and English strings")
    func c2ThemeAndLayoutL10nKeysPresent() {
        let keys: [L10n] = [
            .modeCapture,
            .actionOrganizeShort,
            .actionSaveRawShort,
            .statusOrganizing,
            .actionSaveRawDirect,
            .actionHideContinue,
            .labelOriginalShort,
            .grillingProgress,
            .actionNextQuestion,
            .actionOrganizeNow,
            .suggestedCategoryChip,
            .actionRecordNote,
            .addTagPlaceholder,
            .hintInlineEdit,
            .removeTagHelp,
            .bodyPlaceholder,
            .statusSavingShort,
            .settingsTheme,
            .settingsThemePaper,
            .settingsThemeRuler,
            .settingsThemeClear,
            .settingsThemePaperDesc,
            .settingsThemeRulerDesc,
            .settingsThemeClearDesc,
        ]
        for key in keys {
            #expect(!key.text(.zhHans).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!key.text(.en).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        #expect(L10n.grillingProgress.formatted(.zhHans, 2, 3) == "第 2 / 3 题")
        #expect(L10n.grillingProgress.formatted(.en, 2, 3) == "Q 2 / 3")
        #expect(L10n.suggestedCategoryChip.formatted(.zhHans, "健康") == "新类目：健康")
        #expect(L10n.suggestedCategoryChip.formatted(.en, "Health") == "New: Health")
    }

    @Test("KnotConfig keeps saved values when keys are missing or hold unknown values")
    func configDecodingFallsBackPerKey() throws {
        let partialJSON = """
        {
          "rootDirectoryPath": "/tmp/sample-vault",
          "modelName": "example-model",
          "primaryHotkey": "some-future-preset",
          "appearance": "dark"
        }
        """
        let decoded = try JSONDecoder().decode(KnotConfig.self, from: Data(partialJSON.utf8))
        #expect(decoded.rootDirectoryPath == "/tmp/sample-vault")
        #expect(decoded.modelName == "example-model")
        #expect(decoded.primaryHotkey == KnotConfig().primaryHotkey)
        #expect(decoded.timeoutSeconds == KnotConfig.defaultTimeoutSeconds)
        #expect(decoded.appearance == .dark)

        var config = KnotConfig(rootDirectoryPath: "/tmp/sample-vault", appearance: .light)
        config.modelName = "example-model"
        let roundTripped = try JSONDecoder().decode(KnotConfig.self, from: JSONEncoder().encode(config))
        #expect(roundTripped == config)
    }

    @Test("KnotConfig decodes thinkingMode with legacy disableThinking compatibility and omits disableThinking on encode")
    func configThinkingModeCompatibilityAndEncoding() throws {
        // 1. Only disableThinking: true -> .off
        let legacyTrue = try JSONDecoder().decode(
            KnotConfig.self,
            from: Data(#"{"disableThinking": true}"#.utf8)
        )
        #expect(legacyTrue.thinkingMode == .off)
        #expect(legacyTrue.disableThinking == true)

        // 2. Only disableThinking: false -> .auto
        let legacyFalse = try JSONDecoder().decode(
            KnotConfig.self,
            from: Data(#"{"disableThinking": false}"#.utf8)
        )
        #expect(legacyFalse.thinkingMode == .auto)
        #expect(legacyFalse.disableThinking == false)

        // 3. Neither key -> .off
        let neither = try JSONDecoder().decode(
            KnotConfig.self,
            from: Data(#"{"modelName": "example-model"}"#.utf8)
        )
        #expect(neither.thinkingMode == .off)
        #expect(neither.disableThinking == true)

        // 4. thinkingMode takes precedence over legacy disableThinking
        let explicitMode = try JSONDecoder().decode(
            KnotConfig.self,
            from: Data(#"{"thinkingMode": "high", "disableThinking": true}"#.utf8)
        )
        #expect(explicitMode.thinkingMode == .high)
        #expect(explicitMode.disableThinking == false)

        // 5. Invalid thinkingMode value falls back to .off
        let invalidMode = try JSONDecoder().decode(
            KnotConfig.self,
            from: Data(#"{"thinkingMode": "ultra", "disableThinking": false}"#.utf8)
        )
        #expect(invalidMode.thinkingMode == .off)
        #expect(invalidMode.disableThinking == true)

        // 6. All valid modes round-trip and encoding does not emit disableThinking
        for mode in ThinkingMode.allCases {
            let cfg = KnotConfig(modelName: "example-model", thinkingMode: mode)
            let encoded = try JSONEncoder().encode(cfg)
            let jsonObj = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            #expect(jsonObj["thinkingMode"] as? String == mode.rawValue)
            #expect(jsonObj["disableThinking"] == nil)

            let roundTripped = try JSONDecoder().decode(KnotConfig.self, from: encoded)
            #expect(roundTripped.thinkingMode == mode)
            #expect(roundTripped.disableThinking == (mode == .off))
        }
    }

    @Test("C2b renamed UI strings remove 原样 and provide model/thinking L10n keys")
    func c2bRenamedAndNewL10nKeys() {
        for item in L10n.allCases {
            #expect(!item.text(.zhHans).contains("原样"), "Unexpected '原样' in \(item)")
        }

        #expect(L10n.actionOrganizeShort.text(.zhHans) == "AI 整理")
        #expect(L10n.actionOrganizeShort.text(.en) == "AI Organize")
        #expect(L10n.actionSaveRawShort.text(.zhHans) == "直接存")
        #expect(L10n.actionSaveRawShort.text(.en) == "Just Save")
        #expect(L10n.actionSaveRawDirect.text(.zhHans) == "不等了，直接存")
        #expect(L10n.actionSaveRawDirect.text(.en) == "Skip AI, Save")
        #expect(L10n.saveRaw.text(.zhHans) == "直接保存原文")
        #expect(L10n.saveRaw.text(.en) == "Save Original Text")
        #expect(L10n.cancelAndSaveRaw.text(.zhHans) == "取消并保存原文")
        #expect(L10n.cancelAndSaveRaw.text(.en) == "Cancel and Save Original")

        let newKeys: [L10n] = [
            .settingsSectionModel,
            .modelNotConfigured,
            .settingsThinking,
            .settingsThinkingHint,
            .thinkingModeOff,
            .thinkingModeAuto,
            .thinkingModeLow,
            .thinkingModeMedium,
            .thinkingModeHigh,
        ]
        for key in newKeys {
            #expect(!key.text(.zhHans).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!key.text(.en).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @Test("C2c redesigned settings L10n keys have non-empty Chinese and English strings")
    func c2cSettingsL10nKeysPresent() {
        let keys: [L10n] = [
            .settingsTabLibrary,
            .settingsTabAI,
            .settingsTabAdvanced,
            .settingsColorScheme,
            .settingsSectionUsage,
            .settingsSummonKnot,
            .settingsSummonKnotHint,
            .settingsLaunchAtLoginLabel,
            .settingsStorageLocation,
            .settingsStorageLocationHint,
            .settingsChangeFolder,
            .settingsOpenInFinder,
            .settingsNoFolderSelected,
            .settingsCategoryDefaultTag,
            .settingsCategoryConfirmDelete,
            .settingsAddCategoryPlus,
            .settingsCategoryFootnote,
            .settingsSectionConnection,
            .settingsSectionOrganize,
            .settingsSecretKey,
            .settingsSecretKeyPlaceholder,
            .settingsClearShort,
            .settingsManualModelInputEllipsis,
            .settingsDone,
            .settingsRefreshModelsHelp,
            .settingsTestingShort,
            .settingsConnectedElapsed,
            .settingsMaxFollowUps,
            .settingsMaxFollowUpsHint,
            .settingsFollowUpsNone,
            .settingsRequestTimeout,
            .settingsTimeoutValue,
            .settingsRebuildAction,
            .settingsRebuildIndexHint,
            .settingsLegacyAgentMode,
            .settingsSectionMCP,
            .settingsMCPCommand,
            .settingsMCPCommandHint,
            .settingsMCPNotInBuild,
            .settingsCopy,
            .settingsCopied,
        ]
        for key in keys {
            #expect(!key.text(.zhHans).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!key.text(.en).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        #expect(L10n.settingsConnectedElapsed.formatted(.zhHans, "1.2") == "已连通，用时 1.2 秒")
        #expect(L10n.settingsConnectedElapsed.formatted(.en, "1.2") == "Connected in 1.2s")
        #expect(L10n.settingsTimeoutValue.formatted(.zhHans, 120) == "120 秒")
        #expect(L10n.settingsTimeoutValue.formatted(.en, 120) == "120 sec")
    }

    @Test("InMemoryKeychainStore saves, loads, updates, and deletes secrets")
    func inMemoryKeychainStore() throws {
        let store = InMemoryKeychainStore()
        #expect(try store.load(account: KeychainStore.apiKeyAccount) == nil)

        try store.save(secret: "sample-secret-1", account: KeychainStore.apiKeyAccount)
        #expect(try store.load(account: KeychainStore.apiKeyAccount) == "sample-secret-1")

        try store.save(secret: "sample-secret-2", account: KeychainStore.apiKeyAccount)
        #expect(try store.load(account: KeychainStore.apiKeyAccount) == "sample-secret-2")

        // Saving empty string deletes secret
        try store.save(secret: "", account: KeychainStore.apiKeyAccount)
        #expect(try store.load(account: KeychainStore.apiKeyAccount) == nil)
    }
}
