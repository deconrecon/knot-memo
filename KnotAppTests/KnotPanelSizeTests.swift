import AppKit
import Combine
import Foundation
import SwiftUI
import Testing
@testable import Flytrap
@testable import KnotCore

/// Panel resize model, persistence, screen capping, and SwiftUI shell layout sizing.
/// Uses an isolated UserDefaults suite and temporary directory; nothing touches user defaults or vault.
@Suite("Panel size", .serialized)
@MainActor
final class KnotPanelSizeTests {
    private struct EmptyKeychain: KeychainStoring {
        func save(secret: String, account: String) throws {}
        func load(account: String) throws -> String? { nil }
        func delete(account: String) throws {}
    }

    private let suiteName = "app.knotmemo.panelsize.tests.\(UUID().uuidString)"
    private let base = FileManager.default.temporaryDirectory
        .appendingPathComponent("knot-panel-size-tests-\(UUID().uuidString)", isDirectory: true)

    deinit {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: base)
    }

    private func makeDefaults() -> UserDefaults {
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    // MARK: - Model

    @Test("Defaults and independence between Capture, Find, input, and draft")
    func defaultsAndIndependence() {
        let size = KnotPanelSize(defaults: nil)
        #expect(size.width(isFind: false) == 440)
        #expect(size.width(isFind: true) == 680)
        #expect(size.height(of: .input) == 0)
        #expect(size.height(of: .draft) == 0)
        #expect(size.height(of: .find) == 400)

        size.beginDrag(isFind: false, panel: NSSize(width: 440, height: 100), region: .input, regionHeight: 28)
        size.drag(to: NSSize(width: 560, height: 240))
        size.endDrag(regionHeight: 168)

        #expect(size.width(isFind: false) == 560)
        #expect(size.height(of: .input) == 168)
        #expect(size.width(isFind: true) == 680)
        #expect(size.height(of: .draft) == 0)
        #expect(size.height(of: .find) == 400)

        size.beginDrag(isFind: false, panel: NSSize(width: 560, height: 300), region: .draft, regionHeight: 60)
        size.drag(to: NSSize(width: 580, height: 420))
        size.endDrag(regionHeight: 180)

        #expect(size.width(isFind: false) == 580)
        #expect(size.height(of: .draft) == 180)
        #expect(size.height(of: .input) == 168)
        #expect(size.width(isFind: true) == 680)
        #expect(size.height(of: .find) == 400)

        size.beginDrag(isFind: true, panel: NSSize(width: 680, height: 520), region: .find, regionHeight: 400)
        size.drag(to: NSSize(width: 840, height: 640))
        size.endDrag(regionHeight: 520)

        #expect(size.width(isFind: true) == 840)
        #expect(size.height(of: .find) == 520)
        #expect(size.width(isFind: false) == 580)
        #expect(size.height(of: .input) == 168)
        #expect(size.height(of: .draft) == 180)
    }

    @Test("Drag clamps to minimums and leaves heights unchanged when region is nil")
    func dragClampingAndNilRegion() {
        let size = KnotPanelSize(defaults: nil)

        size.beginDrag(isFind: false, panel: NSSize(width: 440, height: 100), region: .input, regionHeight: 28)
        size.drag(to: NSSize(width: 200, height: 20))
        size.endDrag(regionHeight: 28)
        #expect(size.width(isFind: false) == 440)
        #expect(size.height(of: .input) == 0)

        size.beginDrag(isFind: true, panel: NSSize(width: 680, height: 520), region: .find, regionHeight: 400)
        size.drag(to: NSSize(width: 400, height: 200))
        size.endDrag(regionHeight: 240)
        #expect(size.width(isFind: true) == 680)
        #expect(size.height(of: .find) == 240)

        size.beginDrag(isFind: false, panel: NSSize(width: 440, height: 100), region: .input, regionHeight: 28)
        size.drag(to: NSSize(width: 500, height: 220))
        size.endDrag(regionHeight: 148)

        size.beginDrag(isFind: false, panel: NSSize(width: 500, height: 220), region: nil, regionHeight: 0)
        size.drag(to: NSSize(width: 620, height: 420))
        size.endDrag(regionHeight: nil)
        #expect(size.width(isFind: false) == 620)
        #expect(size.height(of: .input) == 148)
        #expect(size.height(of: .draft) == 0)
        #expect(size.height(of: .find) == 240)
    }

    @Test("Screen caps read values without modifying stored sizes")
    func screenCapPreservesStoredValues() {
        let defaults = makeDefaults()
        let size = KnotPanelSize(defaults: defaults)

        size.beginDrag(isFind: false, panel: NSSize(width: 440, height: 100), region: .input, regionHeight: 28)
        size.drag(to: NSSize(width: 900, height: 572))
        size.endDrag(regionHeight: 500)

        size.beginDrag(isFind: false, panel: NSSize(width: 900, height: 300), region: .draft, regionHeight: 50)
        size.drag(to: NSSize(width: 900, height: 700))
        size.endDrag(regionHeight: 450)

        size.beginDrag(isFind: true, panel: NSSize(width: 680, height: 520), region: .find, regionHeight: 400)
        size.drag(to: NSSize(width: 1100, height: 720))
        size.endDrag(regionHeight: 600)

        size.screen = NSSize(width: 800, height: 600)
        #expect(size.width(isFind: false) == 800)
        #expect(size.width(isFind: true) == 800)
        #expect(size.height(of: .input) == 440)
        #expect(size.height(of: .draft) == 280)
        #expect(size.height(of: .find) == 430)

        // Even on a tiny screen, read values never drop below their minimums.
        size.screen = NSSize(width: 300, height: 150)
        #expect(size.width(isFind: false) == 440)
        #expect(size.width(isFind: true) == 680)
        #expect(size.height(of: .input) == 0)
        #expect(size.height(of: .draft) == 0)
        #expect(size.height(of: .find) == 240)

        // Returning to a large screen restores the original dragged values.
        size.screen = NSSize(width: 2560, height: 1440)
        #expect(size.width(isFind: false) == 900)
        #expect(size.width(isFind: true) == 1100)
        #expect(size.height(of: .input) == 500)
        #expect(size.height(of: .draft) == 450)
        #expect(size.height(of: .find) == 600)

        // Persisted values remained untouched.
        let reloaded = KnotPanelSize(defaults: defaults)
        #expect(reloaded.width(isFind: false) == 900)
        #expect(reloaded.width(isFind: true) == 1100)
        #expect(reloaded.height(of: .input) == 500)
        #expect(reloaded.height(of: .draft) == 450)
        #expect(reloaded.height(of: .find) == 600)
    }

    @Test("Persistence writes only on endDrag, deletes defaults, and ignores bad values")
    func persistenceLifecycleAndBadValues() {
        let defaults = makeDefaults()
        let size = KnotPanelSize(defaults: defaults)

        size.beginDrag(isFind: false, panel: NSSize(width: 440, height: 100), region: .input, regionHeight: 28)
        size.drag(to: NSSize(width: 550, height: 272))
        // Not written before endDrag.
        #expect(defaults.object(forKey: "KnotPanelWidth.capture") == nil)
        #expect(defaults.object(forKey: "KnotPanelHeight.input") == nil)

        size.endDrag(regionHeight: 200)
        let afterCapture = KnotPanelSize(defaults: defaults)
        #expect(afterCapture.width(isFind: false) == 550)
        #expect(afterCapture.height(of: .input) == 200)

        size.beginDrag(isFind: true, panel: NSSize(width: 680, height: 520), region: .find, regionHeight: 400)
        size.drag(to: NSSize(width: 800, height: 620))
        size.endDrag(regionHeight: 500)
        let afterFind = KnotPanelSize(defaults: defaults)
        #expect(afterFind.width(isFind: true) == 800)
        #expect(afterFind.height(of: .find) == 500)

        // Returning to defaults removes the keys.
        size.beginDrag(isFind: false, panel: NSSize(width: 550, height: 272), region: .input, regionHeight: 200)
        size.drag(to: NSSize(width: 440, height: 72))
        size.endDrag(regionHeight: 28)
        #expect(defaults.object(forKey: "KnotPanelWidth.capture") == nil)
        #expect(defaults.object(forKey: "KnotPanelHeight.input") == nil)

        size.beginDrag(isFind: true, panel: NSSize(width: 800, height: 620), region: .find, regionHeight: 500)
        size.drag(to: NSSize(width: 680, height: 520))
        size.endDrag(regionHeight: 400)
        #expect(defaults.object(forKey: "KnotPanelWidth.find") == nil)
        #expect(defaults.object(forKey: "KnotPanelHeight.find") == nil)

        // Bad values are treated as absent.
        defaults.set(-100.0, forKey: "KnotPanelWidth.capture")
        defaults.set(Double.nan, forKey: "KnotPanelWidth.find")
        defaults.set(Double.infinity, forKey: "KnotPanelHeight.input")
        defaults.set(-Double.infinity, forKey: "KnotPanelHeight.draft")
        defaults.set("not-a-number", forKey: "KnotPanelHeight.find")
        let fromBad = KnotPanelSize(defaults: defaults)
        #expect(fromBad.width(isFind: false) == 440)
        #expect(fromBad.width(isFind: true) == 680)
        #expect(fromBad.height(of: .input) == 0)
        #expect(fromBad.height(of: .draft) == 0)
        #expect(fromBad.height(of: .find) == 400)
    }

    @Test("endDrag resets input and draft to auto when actual content is taller than dragged height")
    func endDragResetsToAutoWhenContentTaller() {
        let defaults = makeDefaults()
        let size = KnotPanelSize(defaults: defaults)

        // First persist non-zero heights for both input and draft.
        size.beginDrag(isFind: false, panel: NSSize(width: 440, height: 100), region: .input, regionHeight: 28)
        size.drag(to: NSSize(width: 440, height: 272))
        size.endDrag(regionHeight: 200)
        #expect(size.height(of: .input) == 200)
        #expect(defaults.object(forKey: "KnotPanelHeight.input") != nil)

        size.beginDrag(isFind: false, panel: NSSize(width: 440, height: 300), region: .draft, regionHeight: 60)
        size.drag(to: NSSize(width: 440, height: 440))
        size.endDrag(regionHeight: 200)
        #expect(size.height(of: .draft) == 200)
        #expect(defaults.object(forKey: "KnotPanelHeight.draft") != nil)

        // Drag smaller than actual content height -> resets to 0 and clears stored key.
        size.beginDrag(isFind: false, panel: NSSize(width: 440, height: 272), region: .input, regionHeight: 200)
        size.drag(to: NSSize(width: 440, height: 172))
        size.endDrag(regionHeight: 160)
        #expect(size.height(of: .input) == 0)
        #expect(defaults.object(forKey: "KnotPanelHeight.input") == nil)

        size.beginDrag(isFind: false, panel: NSSize(width: 440, height: 440), region: .draft, regionHeight: 200)
        size.drag(to: NSSize(width: 440, height: 340))
        size.endDrag(regionHeight: 150)
        #expect(size.height(of: .draft) == 0)
        #expect(defaults.object(forKey: "KnotPanelHeight.draft") == nil)
    }

    @Test("Unchanged assignments do not republish")
    func unchangedValuesDoNotRepublish() {
        let size = KnotPanelSize(defaults: nil)
        var changes = 0
        let cancellable = size.objectWillChange.sink { _ in changes += 1 }
        defer { cancellable.cancel() }

        size.screen = NSSize(width: 1440, height: 900)
        #expect(changes == 1)
        size.screen = NSSize(width: 1440, height: 900)
        #expect(changes == 1)

        // Dragging at/below minimum when already at minimum does not publish.
        size.beginDrag(isFind: false, panel: NSSize(width: 440, height: 100), region: .input, regionHeight: 28)
        size.drag(to: NSSize(width: 300, height: 50))
        #expect(changes == 1)
    }

    // MARK: - SwiftUI Shell Layout

    private func settleLayout<V: View>(_ host: NSHostingView<V>, in window: NSWindow) -> CGSize {
        host.layoutSubtreeIfNeeded()
        let fitted = host.fittingSize
        let size = NSSize(width: max(ceil(fitted.width), 1), height: max(ceil(fitted.height), 1))
        window.setContentSize(size)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    @Test("KnotPanelShellView fittingSize follows panelSize in Capture and Find")
    func shellViewFittingSizeFollowsPanelSize() throws {
        _ = NSApplication.shared

        let library = base.appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let taxonomy = try TaxonomyStore(rootDirectory: library).loadOrCreate(defaultLanguage: .zhHans)
        let store = MemoryStore(rootDirectory: library)
        _ = try store.save(
            draft: MemoryDraft(
                title: "面板尺寸测试",
                category: L10n.categoryWork.text(.zhHans),
                summary: "测试查找模式列表与正文高度",
                body: "第一行正文内容\n第二行正文内容",
                rawInput: "面板尺寸测试",
                status: .organized
            ),
            taxonomy: taxonomy,
            language: .zhHans
        )
        let entries = try store.loadAllMemories()
        let results = MemorySearch.recent(limit: KnotFindController.recentResultsLimit, category: nil, in: entries)

        let defaults = makeDefaults()
        let settings = KnotSettingsStore(defaults: defaults, keychain: EmptyKeychain())
        settings.updateRootDirectory(library.path)
        let controller = KnotFlowController(
            settingsStore: settings,
            persistenceURL: base.appendingPathComponent("pending.json", isDirectory: false)
        )
        let findController = KnotFindController(settingsStore: settings, observeSettings: false)
        let cleanupController = KnotCleanupController(settingsStore: settings, findController: findController)
        let panelSize = KnotPanelSize(defaults: nil)

        controller.applyDebugGalleryState(.composing(ComposingContext(rawInput: "")))
        findController.applyDebugGalleryState(isActive: false)

        let shell = KnotPanelShellView(
            controller: controller,
            findController: findController,
            cleanupController: cleanupController,
            settings: settings,
            panelSize: panelSize,
            textInput: .constant("")
        )
        .environment(\.knotSolidGlassFallback, true)

        let host = NSHostingView(rootView: shell)
        host.frame = NSRect(x: 0, y: 0, width: 440, height: 120)
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 440, height: 120),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }

        // Capture default width is 440; setting .input to 200 adds exactly (200 - initialInputHeight).
        let captureDefault = settleLayout(host, in: window)
        #expect(abs(captureDefault.width - 440) < 0.5)
        let inputMarker = try #require(KnotResizableRegion.find(in: host))
        #expect(inputMarker.region == .input)
        let initialInputHeight = inputMarker.height
        #expect(initialInputHeight > 0 && initialInputHeight < 200)

        panelSize.beginDrag(
            isFind: false,
            panel: captureDefault,
            region: .input,
            regionHeight: initialInputHeight
        )
        panelSize.drag(to: NSSize(
            width: 440,
            height: captureDefault.height + (200 - initialInputHeight)
        ))
        panelSize.endDrag(regionHeight: 200)

        let captureTaller = settleLayout(host, in: window)
        #expect(abs(captureTaller.width - 440) < 0.5)
        #expect(abs((captureTaller.height - captureDefault.height) - (200 - initialInputHeight)) < 0.5)

        // Find with results: .find 400 -> 500 adds 100pt height and follows the dragged width.
        findController.applyDebugGalleryState(
            isActive: true,
            snapshot: entries,
            results: results,
            selectedIndex: 0
        )

        let findDefault = settleLayout(host, in: window)
        #expect(abs(findDefault.width - 680) < 0.5)
        let findMarker = try #require(KnotResizableRegion.find(in: host))
        #expect(findMarker.region == .find)
        #expect(abs(findMarker.height - 400) < 0.5)

        panelSize.beginDrag(
            isFind: true,
            panel: findDefault,
            region: .find,
            regionHeight: findMarker.height
        )
        panelSize.drag(to: NSSize(width: 820, height: findDefault.height + 100))
        panelSize.endDrag(regionHeight: 500)

        let findResized = settleLayout(host, in: window)
        #expect(abs(findResized.width - 820) < 0.5)
        #expect(abs((findResized.height - findDefault.height) - 100) < 0.5)
    }
}
