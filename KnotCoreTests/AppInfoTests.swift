import Foundation
import Testing
import KnotCore

@Suite("AppInfo")
struct AppInfoTests {
    @Test("versionText formats version and build")
    func versionAndBuild() {
        let info: [String: Any] = [
            "CFBundleShortVersionString": "0.4.1",
            "CFBundleVersion": "6",
        ]
        #expect(AppInfo.versionText(info: info) == "0.4.1 (6)")
    }

    @Test("versionText returns version alone when build is missing or blank")
    func versionWithoutBuild() {
        #expect(AppInfo.versionText(info: ["CFBundleShortVersionString": "0.4.1"]) == "0.4.1")
        #expect(
            AppInfo.versionText(info: [
                "CFBundleShortVersionString": "0.4.1",
                "CFBundleVersion": "  \t\n ",
            ]) == "0.4.1"
        )
    }

    @Test("versionText returns nil when short version is missing, blank, or not a string")
    func missingOrInvalidShortVersion() {
        #expect(AppInfo.versionText(info: nil) == nil)
        #expect(AppInfo.versionText(info: [:]) == nil)
        #expect(AppInfo.versionText(info: ["CFBundleVersion": "6"]) == nil)
        #expect(AppInfo.versionText(info: ["CFBundleShortVersionString": ""]) == nil)
        #expect(AppInfo.versionText(info: ["CFBundleShortVersionString": "  \n\t "]) == nil)
        #expect(AppInfo.versionText(info: ["CFBundleShortVersionString": 42]) == nil)
    }

    @Test("versionText trims surrounding whitespace")
    func trimsWhitespace() {
        let info: [String: Any] = [
            "CFBundleShortVersionString": "  0.4.1 \n",
            "CFBundleVersion": "\t 6  ",
        ]
        #expect(AppInfo.versionText(info: info) == "0.4.1 (6)")
        #expect(AppInfo.versionText(info: ["CFBundleShortVersionString": " 0.4.1 "]) == "0.4.1")
    }

    @Test("repository and releases URLs use https and share the same prefix")
    func urlsFormat() {
        #expect(AppInfo.repositoryURL.scheme == "https")
        #expect(AppInfo.releasesURL.scheme == "https")
        #expect(AppInfo.releasesURL.absoluteString.hasPrefix(AppInfo.repositoryURL.absoluteString))
    }
}
