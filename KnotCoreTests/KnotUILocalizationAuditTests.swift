import Foundation
import Testing

@Suite("KnotUI Localization Audit")
struct KnotUILocalizationAuditTests {
    /// Matches SwiftUI view initializers / `.help(...)` passed a non-empty string literal directly:
    /// `Text("...")`, `Button("...")`, `Label("...")`, `.help("...")`, `TextField("...")`,
    /// `Toggle("...")`, `Picker("...")`, `Section("...")`.
    /// Excludes empty literals (`""`), `Text(verbatim: ...)`, and `L10n` / variable expressions.
    private static let pattern =
        #"(?:(?<![A-Za-z0-9_.])(?:Text|Button|Label|TextField|Toggle|Picker|Section)|\.help)\s*\(\s*"[^"\r\n]+""#

    private func findViolations(in source: String, filename: String) throws -> [String] {
        let regex = try NSRegularExpression(pattern: Self.pattern, options: [])
        let stripped = stripBlockComments(from: source)
        let lines = stripped.components(separatedBy: "\n")
        var violations: [String] = []

        for (index, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//") {
                continue
            }
            let codePart = stripTrailingLineComment(rawLine)
            let range = NSRange(codePart.startIndex..., in: codePart)
            let matches = regex.matches(in: codePart, options: [], range: range)
            for match in matches {
                if let swiftRange = Range(match.range, in: codePart) {
                    let snippet = String(codePart[swiftRange])
                    violations.append("\(filename):\(index + 1): \(snippet)")
                }
            }
        }
        return violations
    }

    private func stripBlockComments(from text: String) -> String {
        var result = ""
        let chars = Array(text)
        var i = 0
        var inBlock = false
        while i < chars.count {
            if !inBlock && i + 1 < chars.count && chars[i] == "/" && chars[i + 1] == "*" {
                inBlock = true
                i += 2
                continue
            }
            if inBlock {
                if i + 1 < chars.count && chars[i] == "*" && chars[i + 1] == "/" {
                    inBlock = false
                    i += 2
                } else {
                    // Preserve line numbers
                    if chars[i] == "\n" {
                        result.append("\n")
                    }
                    i += 1
                }
                continue
            }
            result.append(chars[i])
            i += 1
        }
        return result
    }

    private func stripTrailingLineComment(_ line: String) -> String {
        let chars = Array(line)
        var inString = false
        var escaped = false
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inString {
                if escaped {
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == "\"" {
                    inString = false
                }
                i += 1
                continue
            }
            if c == "\"" {
                inString = true
                i += 1
                continue
            }
            if c == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
                return String(chars[..<i])
            }
            i += 1
        }
        return line
    }

    @Test("No hardcoded UI string literals in Flytrap/KnotUI/*.swift")
    func knotUIFilesContainNoHardcodedLiterals() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // KnotCoreTests
            .deletingLastPathComponent() // repo root
        let knotUIDir = repoRoot
            .appendingPathComponent("Flytrap", isDirectory: true)
            .appendingPathComponent("KnotUI", isDirectory: true)

        let files = try FileManager.default.contentsOfDirectory(
            at: knotUIDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        .filter { $0.pathExtension == "swift" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }

        #expect(!files.isEmpty, "Expected Swift files under Flytrap/KnotUI/")

        var allViolations: [String] = []
        for fileURL in files {
            let content = try String(contentsOf: fileURL, encoding: .utf8)
            let fileViolations = try findViolations(in: content, filename: fileURL.lastPathComponent)
            allViolations.append(contentsOf: fileViolations)
        }

        #expect(
            allViolations.isEmpty,
            "Found hardcoded UI literals in Flytrap/KnotUI/:\n\(allViolations.joined(separator: "\n"))"
        )
    }

    @Test("Localization audit scanner flags literals and allows L10n, verbatim, and empty strings")
    func scannerSelfCheck() throws {
        let sample = """
        // Text("ignored in comment")
        let a = Text(settings.t(.appName))
        let b = Text(verbatim: "⌘K")
        let c = Text("")
        let d = Text("Hardcoded")
        let e = Button("Click me") {}
        let f = Label("Tag", systemImage: "tag")
        let g = view.help("Tooltip")
        let h = TextField("Name", text: $name)
        let i = Toggle("Enabled", isOn: $flag)
        let j = Picker("Mode", selection: $mode) {}
        let k = Section("General") {}
        """

        let violations = try findViolations(in: sample, filename: "Sample.swift")
        #expect(violations.count == 8)
    }
}
