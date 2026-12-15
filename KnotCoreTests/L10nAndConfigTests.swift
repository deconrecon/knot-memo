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
        #expect(decoded.disableThinking == false)
        #expect(decoded.timeoutSeconds == 90)
        #expect(decoded.maxGrillRounds == 1)
        #expect(decoded.primaryHotkey == .controlSpace)
        #expect(decoded.transcriptionLanguage == "en-US")
        #expect(decoded.interfaceLanguage == .en)
        #expect(decoded.launchAtLogin == true)
        #expect(decoded.enableLegacyAgentMode == false)
        #expect(decoded.appearance == .system) // key absent in older saved configs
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
