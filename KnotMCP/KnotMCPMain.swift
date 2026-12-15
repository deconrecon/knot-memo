import Foundation
import KnotMCPCore

@main
struct KnotMCPMain {
    static func main() async {
        let cliArgs = KnotMCPCLIArguments.parse(CommandLine.arguments)
        let environment = KnotMCPEnvironment(cliRootPath: cliArgs.rootPath)
        let executor = KnotMCPToolExecutor(environment: environment)
        let server = KnotMCPServer(toolExecutor: executor)

        let stdout = FileHandle.standardOutput
        let stderr = FileHandle.standardError

        while let line = readLine(strippingNewline: true) {
            if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                continue
            }

            if let response = await server.handleRequestString(line) {
                let singleLine = response
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                if let outData = (singleLine + "\n").data(using: .utf8) {
                    do {
                        try stdout.write(contentsOf: outData)
                    } catch {
                        logStderr("knot-mcp: failed to write response: \(error.localizedDescription)\n", to: stderr)
                        break
                    }
                }
            }
        }
    }

    private static func logStderr(_ message: String, to handle: FileHandle) {
        if let data = message.data(using: .utf8) {
            try? handle.write(contentsOf: data)
        }
    }
}
