import Foundation

public struct LLMHTTPRequest: Equatable, Sendable {
    public let url: URL
    public let method: String
    public let headers: [String: String]
    public let body: Data
    public let timeoutInterval: TimeInterval

    public init(
        url: URL,
        method: String = "POST",
        headers: [String: String] = [:],
        body: Data = Data(),
        timeoutInterval: TimeInterval = 120
    ) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.timeoutInterval = timeoutInterval
    }
}

public struct LLMHTTPResponse: Equatable, Sendable {
    public let statusCode: Int
    public let body: Data
    public let headers: [String: String]

    public init(statusCode: Int, body: Data, headers: [String: String] = [:]) {
        self.statusCode = statusCode
        self.body = body
        self.headers = headers
    }
}

public enum LLMError: Error, Equatable, Sendable {
    case invalidBaseURL(String)
    case missingModel
    case timeout
    case cancelled
    case networkError(String)
    case httpError(statusCode: Int, message: String)
    case emptyResponse
    case invalidJSON(rawOutput: String)
    case outputTruncated
    case emptyModelList
}

public protocol LLMTransport: Sendable {
    func send(_ request: LLMHTTPRequest) async throws -> LLMHTTPResponse
}

/// Default `URLSession`-backed HTTP transport for OpenAI-compatible endpoints.
public final class URLSessionTransport: LLMTransport, @unchecked Sendable {
    private let session: URLSession

    // KNOT-HOOK
    public static var defaultUserAgent: String {
        let rawVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        let trimmed = rawVersion?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let version = trimmed.isEmpty ? "0.1.0" : trimmed
        return "Knot/\(version)"
    }

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func send(_ request: LLMHTTPRequest) async throws -> LLMHTTPResponse {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        if !request.body.isEmpty {
            urlRequest.httpBody = request.body
        }
        urlRequest.timeoutInterval = request.timeoutInterval
        for (key, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }
        // KNOT-HOOK
        let hasUserAgent = request.headers.keys.contains { $0.lowercased() == "user-agent" }
        if !hasUserAgent {
            urlRequest.setValue(Self.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        }

        do {
            let (data, response) = try await session.data(for: urlRequest)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw LLMError.networkError("Invalid non-HTTP response")
            }
            var stringHeaders: [String: String] = [:]
            for (k, v) in httpResponse.allHeaderFields {
                if let ks = k as? String {
                    stringHeaders[ks] = "\(v)"
                }
            }
            return LLMHTTPResponse(
                statusCode: httpResponse.statusCode,
                body: data,
                headers: stringHeaders
            )
        } catch is CancellationError {
            throw LLMError.cancelled
        } catch let urlError as URLError {
            switch urlError.code {
            case .timedOut:
                throw LLMError.timeout
            case .cancelled:
                throw LLMError.cancelled
            default:
                throw LLMError.networkError(urlError.localizedDescription)
            }
        } catch let llmError as LLMError {
            throw llmError
        } catch {
            throw LLMError.networkError(error.localizedDescription)
        }
    }
}
