import Foundation
import KnotCore
import Testing

@Suite("Taxonomy")
struct TaxonomyTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("knot-tax-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Provides Chinese and English default taxonomies with Inbox")
    func defaultTaxonomies() {
        let zh = Taxonomy.defaultTaxonomy(for: .zhHans)
        #expect(zh.categoryNames == ["工作", "研发", "踩坑", "想法", "资料", "生活", "收件箱"])
        #expect(zh.inboxName == "收件箱")

        let en = Taxonomy.defaultTaxonomy(for: .en)
        #expect(en.categoryNames == ["Work", "Research", "Gotchas", "Ideas", "Reference", "Life", "Inbox"])
        #expect(en.inboxName == "Inbox")
    }

    @Test("Resolves known categories and falls back unknown categories to Inbox")
    func categoryResolution() {
        let en = Taxonomy.defaultTaxonomy(for: .en)
        #expect(en.resolveCategory("Research") == "Research")
        #expect(en.resolveCategory("research") == "Research")
        #expect(en.resolveCategory("NonExistent") == "Inbox")
        #expect(en.resolveCategory(nil) == "Inbox")
        #expect(en.resolveCategory("   ") == "Inbox")
    }

    @Test("Enforces maximum of 15 categories, prevents duplicates, invalid names, and inbox removal")
    func limitsAndValidation() throws {
        var taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans) // 7 items

        #expect(throws: TaxonomyError.invalidName) {
            try taxonomy.addCategory(name: "bad/name")
        }
        #expect(throws: TaxonomyError.invalidName) {
            try taxonomy.addCategory(name: ".hidden")
        }
        #expect(throws: TaxonomyError.duplicateCategory("工作")) {
            try taxonomy.addCategory(name: "工作")
        }
        #expect(throws: TaxonomyError.cannotRemoveInbox) {
            try taxonomy.removeCategory(name: "收件箱")
        }

        // Fill up to 15 categories
        for idx in 1...8 {
            try taxonomy.addCategory(name: "自定义\(idx)", description: "说明\(idx)")
        }
        #expect(taxonomy.categories.count == 15)
        // Inbox remains last
        #expect(taxonomy.categories.last?.name == "收件箱")

        // 16th category must be rejected
        #expect(throws: TaxonomyError.limitExceeded(max: 15)) {
            try taxonomy.addCategory(name: "超出上限")
        }
    }

    @Test("Persists and reloads .knot/taxonomy.json")
    func persistenceRoundTrip() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = TaxonomyStore(rootDirectory: root)
        var created = try store.loadOrCreate(defaultLanguage: .en)
        #expect(FileManager.default.fileExists(atPath: store.taxonomyFileURL.path))
        #expect(created.inboxName == "Inbox")

        try created.addCategory(name: "Reading", description: "Book notes")
        try store.save(created)

        let reloaded = try store.loadOrCreate(defaultLanguage: .zhHans)
        #expect(reloaded.contains(name: "Reading"))
        #expect(reloaded.inboxName == "Inbox")
    }

    @Test("Rejects assets (case-insensitive) as a category name")
    func rejectsAssetsCategoryName() {
        #expect(!Taxonomy.isValidCategoryName("assets"))
        #expect(!Taxonomy.isValidCategoryName("Assets"))
        #expect(!Taxonomy.isValidCategoryName("ASSETS"))

        var taxonomy = Taxonomy.defaultTaxonomy(for: .zhHans)
        #expect(throws: TaxonomyError.invalidName) {
            try taxonomy.addCategory(name: "Assets")
        }
        #expect(throws: TaxonomyError.invalidName) {
            try taxonomy.addCategory(name: "assets")
        }
    }

    @Test("TaxonomyStore.update preserves concurrent disk additions and throws unreadable without overwriting corrupt files")
    func updatePreservesDiskChangesAndProtectsCorruptFile() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = TaxonomyStore(rootDirectory: root)
        var initial = try store.loadOrCreate(defaultLanguage: .zhHans)
        try initial.addCategory(name: "外部新增", description: "别处写入的类目")
        try store.save(initial)

        // Updating via store.update reads the latest disk taxonomy first, preserving "外部新增"
        let updated = try store.update(defaultLanguage: .zhHans) { tax in
            try tax.addCategory(name: "本地新增", description: "本次添加")
        }
        #expect(updated.contains(name: "外部新增"))
        #expect(updated.contains(name: "本地新增"))

        let reloaded = try store.loadOrCreate(defaultLanguage: .zhHans)
        #expect(reloaded.contains(name: "外部新增"))
        #expect(reloaded.contains(name: "本地新增"))

        // Corrupt the file on disk: both loadOrCreate and update must throw .unreadable and leave the file intact
        let corruptText = "{broken taxonomy json"
        try corruptText.write(to: store.taxonomyFileURL, atomically: true, encoding: .utf8)

        do {
            _ = try store.loadOrCreate(defaultLanguage: .zhHans)
            Issue.record("Expected TaxonomyError.unreadable from loadOrCreate")
        } catch let error as TaxonomyError {
            if case .unreadable = error {
                // expected
            } else {
                Issue.record("Unexpected TaxonomyError: \(error)")
            }
        }

        do {
            _ = try store.update(defaultLanguage: .zhHans) { tax in
                try tax.addCategory(name: "不应覆盖")
            }
            Issue.record("Expected TaxonomyError.unreadable from update")
        } catch let error as TaxonomyError {
            if case .unreadable = error {
                // expected
            } else {
                Issue.record("Unexpected TaxonomyError: \(error)")
            }
        }

        #expect(try String(contentsOf: store.taxonomyFileURL, encoding: .utf8) == corruptText)
    }
}
