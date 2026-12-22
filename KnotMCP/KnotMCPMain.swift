import Foundation
import KnotMCPCore

private actor StdoutWriter {
    private let stdout = FileHandle.standardOutput
    private let stderr = FileHandle.standardError
    private var writeFailed = false

    func writeLine(_ response: String) {
        guard !writeFailed else { return }
        let singleLine = response
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        guard let outData = (singleLine + "\n").data(using: .utf8) else {
            return
        }
        do {
            try stdout.write(contentsOf: outData)
        } catch {
            writeFailed = true
            if let data = "knot-mcp: failed to write response: \(error.localizedDescription)\n".data(using: .utf8) {
                try? stderr.write(contentsOf: data)
            }
        }
    }
}

@main
struct KnotMCPMain {
    static func main() async {
        let cliArgs = KnotMCPCLIArguments.parse(CommandLine.arguments)
        let environment = KnotMCPEnvironment(cliRootPath: cliArgs.rootPath)
        let executor = KnotMCPToolExecutor(environment: environment)
        let server = KnotMCPServer(toolExecutor: executor)
        let writer = StdoutWriter()

        await withDiscardingTaskGroup { group in
            while let line = readLine(strippingNewline: true) {
                if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    continue
                }
                group.addTask {
                    if let response = await server.handleRequestString(line) {
                        await writer.writeLine(response)
                    }
                }
            }
        }
    }
}
