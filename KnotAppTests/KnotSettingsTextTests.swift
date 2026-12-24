import AppKit
import Testing
@testable import Flytrap
@testable import KnotCore

@Suite("Settings texts")
@MainActor
struct KnotSettingsTextTests {
    /// A look card shows its description on a single line, and the developer gallery only draws Chinese.
    @Test("Descriptions on the look cards fit on their line", arguments: ResolvedLanguage.allCases)
    func lookCardDescriptions(language: ResolvedLanguage) {
        // Window, side padding, two gaps between three cards, padding inside a card.
        let available = (KnotSettingsView.windowWidth - 2 * 24 - 2 * 10) / 3 - 2 * 8
        for key in [L10n.settingsThemePaperDesc, .settingsThemeRulerDesc, .settingsThemeClearDesc] {
            let text = key.text(language)
            let width = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width
            #expect(width + 2 <= available, "\(text)")
        }
    }
}
