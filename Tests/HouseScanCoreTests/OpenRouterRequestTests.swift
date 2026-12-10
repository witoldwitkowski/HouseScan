import Foundation
import Testing
@testable import HouseScanCore

/// Captures the request the client actually puts on the wire.
///
/// Written because a real scan came back "HTTP 401 Missing Authentication header", which
/// says the key never reached OpenRouter. Reasoning about the code was not enough to tell
/// whether the header was missing or the stored key was wrong, and those have opposite
/// fixes.
/// The recorder is one static slot, so these tests must not run against each other.
private final class RequestRecorder: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var lastRequest: URLRequest?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lastRequest = request
        let body = #"{"choices":[{"message":{"content":"{}"}}],"usage":{"prompt_tokens":1,"completion_tokens":1}}"#
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("OpenRouter request", .serialized)
struct OpenRouterRequestTests {
    private func recordingClient(key: String?) -> OpenRouterClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RequestRecorder.self]
        return OpenRouterClient(
            session: URLSession(configuration: configuration),
            keyProvider: { key }
        )
    }

    @Test("the key is sent as a bearer token")
    func keyIsSent() async throws {
        RequestRecorder.lastRequest = nil
        let client = recordingClient(key: "test-key-value")
        let request = ChatRequest(
            model: "test/model",
            messages: [.user("hello")]
        )
        _ = try? await client.completeStructured(request, as: JSONValue.self, task: .inventory)

        let sent = try #require(RequestRecorder.lastRequest)
        #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer test-key-value")
        #expect(sent.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
    }

    @Test("no key means no request at all")
    func missingKeyNeverCalls() async throws {
        RequestRecorder.lastRequest = nil
        let client = recordingClient(key: "")
        let request = ChatRequest(model: "test/model", messages: [.user("hello")])
        _ = try? await client.completeStructured(request, as: JSONValue.self, task: .inventory)
        #expect(RequestRecorder.lastRequest == nil)
    }
}
