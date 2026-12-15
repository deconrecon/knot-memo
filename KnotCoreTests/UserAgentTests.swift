import Testing
import KnotCore

@Suite("URLSessionTransport User-Agent")
struct UserAgentTests {
    @Test("defaultUserAgent starts with Knot/ and is ASCII-only")
    func defaultUserAgentFormat() {
        let ua = URLSessionTransport.defaultUserAgent
        #expect(ua.hasPrefix("Knot/"))
        #expect(ua.unicodeScalars.allSatisfy { $0.isASCII })
    }
}
