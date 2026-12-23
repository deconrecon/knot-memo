import Foundation

/// Builds copyable natural-language instructions for connecting Knot's local MCP server (`knot-mcp`)
/// to Claude Code, Codex, or other MCP-capable agents.
public enum MCPSetupPrompt {
    /// Returns the localized setup prompt with the given `knot-mcp` executable path interpolated.
    ///
    /// Intentionally kept out of `L10n` because the prompt embeds `commandPath` (both raw and
    /// shell-quoted when whitespace is present) directly inside multi-line prose.
    public static func text(commandPath: String, language: ResolvedLanguage) -> String {
        let quotedPath = commandPath.contains(where: \.isWhitespace)
            ? "\"\(commandPath)\""
            : commandPath

        switch language {
        case .zhHans:
            return """
            请帮我把「结绳」（Knot，我的本地记忆库）接入为 MCP 服务器。
            它是本机运行的 stdio 服务器，启动命令是：\(commandPath)
            不需要参数、环境变量或密钥。
            如果你是 Claude Code，直接运行：claude mcp add knot -s user -- \(quotedPath)
            其他工具请按各自的 MCP 配置方式添加。
            添加后请列出它提供的工具（remember、update_memory、search_memories、read_memory、list_categories），确认已经连上。
            """
        case .en:
            return """
            Please add Knot (my local memory library) as an MCP server for me.
            It is a local stdio server launched with: \(commandPath)
            No arguments, environment variables, or API keys are needed.
            If you are Claude Code, run: claude mcp add knot -s user -- \(quotedPath)
            For other tools, add it using their MCP configuration.
            After adding it, please list the tools it provides (remember, update_memory, search_memories, read_memory, list_categories) to confirm it is connected.
            """
        }
    }
}
