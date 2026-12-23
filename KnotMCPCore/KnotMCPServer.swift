import Foundation

/// Pure JSON-RPC 2.0 / MCP protocol handler separated from stdio transport for testability.
public final class KnotMCPServer: @unchecked Sendable {
    public static let serverName = "knot"
    public static var serverVersion: String {
        let raw = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "0.0.0-dev" : trimmed
    }
    public static let supportedProtocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26"]

    public static let parseErrorCode: Int64 = -32700
    public static let invalidRequestCode: Int64 = -32600
    public static let methodNotFoundCode: Int64 = -32601
    public static let invalidParamsCode: Int64 = -32602

    private let toolExecutor: KnotMCPToolExecutor
    // Requests are handled concurrently, so the name is guarded.
    private let clientNameLock = NSLock()
    private var clientName: String?

    public init(toolExecutor: KnotMCPToolExecutor = KnotMCPToolExecutor()) {
        self.toolExecutor = toolExecutor
    }

    /// Processes one UTF-8 JSON-RPC request line and returns a compact single-line JSON response,
    /// or `nil` for notifications that require no reply.
    public func handleRequestString(_ rawLine: String) async -> String? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let data = trimmed.data(using: .utf8) else {
            return try? makeErrorResponse(id: .null, code: Self.parseErrorCode, message: "Invalid UTF-8 input")
                .encodeCompactString()
        }
        guard let responseData = await handleRequestData(data) else {
            return nil
        }
        return String(data: responseData, encoding: .utf8)
    }

    /// Processes raw JSON request data and returns compact UTF-8 JSON response data, or `nil` for notifications.
    public func handleRequestData(_ data: Data) async -> Data? {
        let decoded: JSONValue
        do {
            decoded = try JSONValue.decode(from: data)
        } catch {
            let err = makeErrorResponse(
                id: .null,
                code: Self.parseErrorCode,
                message: "Parse error: invalid JSON"
            )
            return try? err.encodeCompactData()
        }

        guard let response = await handleMessage(decoded) else {
            return nil
        }
        return try? response.encodeCompactData()
    }

    /// Pure JSON-RPC 2.0 message handler.
    public func handleMessage(_ message: JSONValue) async -> JSONValue? {
        guard case .object(let obj) = message else {
            return makeErrorResponse(
                id: .null,
                code: Self.invalidRequestCode,
                message: "Invalid Request: message must be a JSON object"
            )
        }

        let hasID = obj.keys.contains("id")
        let requestID = obj["id"] ?? .null

        guard let jsonrpc = obj["jsonrpc"]?.stringValue, jsonrpc == "2.0" else {
            guard hasID else { return nil }
            return makeErrorResponse(
                id: requestID,
                code: Self.invalidRequestCode,
                message: "Invalid Request: 'jsonrpc' must be '2.0'"
            )
        }

        guard let method = obj["method"]?.stringValue, !method.isEmpty else {
            guard hasID else { return nil }
            return makeErrorResponse(
                id: requestID,
                code: Self.invalidRequestCode,
                message: "Invalid Request: 'method' must be a non-empty string"
            )
        }

        let params = obj["params"]

        switch method {
        case "initialize":
            return handleInitialize(id: requestID, params: params)

        case "notifications/initialized":
            return nil

        case "ping":
            guard hasID else { return nil }
            return makeResultResponse(id: requestID, result: .object([:]))

        case "tools/list":
            guard hasID else { return nil }
            return makeResultResponse(
                id: requestID,
                result: .object([
                    "tools": .array(KnotMCPToolExecutor.toolDefinitions)
                ])
            )

        case "tools/call":
            guard hasID else { return nil }
            return await handleToolsCall(id: requestID, params: params)

        default:
            if !hasID {
                // JSON-RPC 2.0 notifications do not receive a response.
                return nil
            }
            return makeErrorResponse(
                id: requestID,
                code: Self.methodNotFoundCode,
                message: "Method not found: \(method)"
            )
        }
    }

    // MARK: - Protocol Methods

    private func handleInitialize(id: JSONValue, params: JSONValue?) -> JSONValue {
        if let params, !params.isNull, params.objectValue == nil {
            return makeErrorResponse(
                id: id,
                code: Self.invalidParamsCode,
                message: "Invalid params: 'params' must be an object"
            )
        }

        clientNameLock.withLock { clientName = params?["clientInfo"]?["name"]?.stringValue }

        let requestedVersion = params?["protocolVersion"]?.stringValue
        let negotiatedVersion: String
        if let requestedVersion, Self.supportedProtocolVersions.contains(requestedVersion) {
            negotiatedVersion = requestedVersion
        } else {
            negotiatedVersion = Self.supportedProtocolVersions[0]
        }

        let result: JSONValue = .object([
            "protocolVersion": .string(negotiatedVersion),
            "capabilities": .object([
                "tools": .object([:])
            ]),
            "serverInfo": .object([
                "name": .string(Self.serverName),
                "version": .string(Self.serverVersion),
            ]),
        ])
        return makeResultResponse(id: id, result: result)
    }

    private func handleToolsCall(id: JSONValue, params: JSONValue?) async -> JSONValue {
        guard let paramsObj = params?.objectValue else {
            return makeErrorResponse(
                id: id,
                code: Self.invalidParamsCode,
                message: "Invalid params: 'tools/call' requires an object with 'name' and optional 'arguments'"
            )
        }

        guard let toolName = paramsObj["name"]?.stringValue, !toolName.isEmpty else {
            return makeErrorResponse(
                id: id,
                code: Self.invalidParamsCode,
                message: "Invalid params: missing or invalid string 'name'"
            )
        }

        let arguments: [String: JSONValue]
        if let rawArgs = paramsObj["arguments"], !rawArgs.isNull {
            guard let argsObj = rawArgs.objectValue else {
                return makeErrorResponse(
                    id: id,
                    code: Self.invalidParamsCode,
                    message: "Invalid params: 'arguments' must be a JSON object"
                )
            }
            arguments = argsObj
        } else {
            arguments = [:]
        }

        guard KnotMCPToolExecutor.knownToolNames.contains(toolName) else {
            return makeErrorResponse(
                id: id,
                code: Self.invalidParamsCode,
                message: "Invalid params: unknown tool '\(toolName)'"
            )
        }

        let toolResult = await toolExecutor.callTool(
            name: toolName,
            arguments: arguments,
            clientName: clientNameLock.withLock { clientName }
        )
        return makeResultResponse(id: id, result: toolResult.toJSONValue())
    }

    // MARK: - JSON-RPC Envelope Builders

    private func makeResultResponse(id: JSONValue, result: JSONValue) -> JSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "result": result,
        ])
    }

    private func makeErrorResponse(id: JSONValue, code: Int64, message: String) -> JSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "error": .object([
                "code": .int(code),
                "message": .string(message),
            ]),
        ])
    }
}
