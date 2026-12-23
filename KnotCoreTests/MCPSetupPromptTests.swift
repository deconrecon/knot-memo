import Foundation
import KnotCore
import Testing

@Suite("MCPSetupPrompt")
struct MCPSetupPromptTests {
    @Test("Chinese and English prompts include command path and claude mcp add command")
    func includesPathAndCommandInBothLanguages() {
        let path = "/Applications/Knot.app/Contents/MacOS/knot-mcp"

        let zh = MCPSetupPrompt.text(commandPath: path, language: .zhHans)
        let en = MCPSetupPrompt.text(commandPath: path, language: .en)

        #expect(zh.contains(path))
        #expect(zh.contains("claude mcp add knot -s user -- \(path)"))
        #expect(en.contains(path))
        #expect(en.contains("claude mcp add knot -s user -- \(path)"))
    }

    @Test("Path containing whitespace is double-quoted in the CLI command")
    func quotesPathWithWhitespace() {
        let path = "/Applications/My Apps/Knot App.app/Contents/MacOS/knot-mcp"

        let zh = MCPSetupPrompt.text(commandPath: path, language: .zhHans)
        let en = MCPSetupPrompt.text(commandPath: path, language: .en)

        #expect(zh.contains("启动命令是：\(path)"))
        #expect(zh.contains("claude mcp add knot -s user -- \"\(path)\""))
        #expect(en.contains("launched with: \(path)"))
        #expect(en.contains("claude mcp add knot -s user -- \"\(path)\""))
    }

    @Test("Path without whitespace is not quoted in the CLI command")
    func doesNotQuotePathWithoutWhitespace() {
        let path = "/usr/local/bin/knot-mcp"

        let zh = MCPSetupPrompt.text(commandPath: path, language: .zhHans)
        let en = MCPSetupPrompt.text(commandPath: path, language: .en)

        #expect(zh.contains("claude mcp add knot -s user -- \(path)"))
        #expect(!zh.contains("\"\(path)\""))
        #expect(en.contains("claude mcp add knot -s user -- \(path)"))
        #expect(!en.contains("\"\(path)\""))
    }

    @Test("Chinese prompt lists all five MCP tool names")
    func chinesePromptIncludesAllFiveToolNames() {
        let path = "/Applications/Knot.app/Contents/MacOS/knot-mcp"
        let zh = MCPSetupPrompt.text(commandPath: path, language: .zhHans)

        for toolName in ["remember", "update_memory", "search_memories", "read_memory", "list_categories"] {
            #expect(zh.contains(toolName), "Expected Chinese prompt to contain \(toolName)")
        }
    }
}
