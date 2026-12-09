import Foundation
import Synchronization
import TextProcessing
import XCTest
@testable import LocalDictation

/// In-process HTTP transport. Every URL is intercepted, including an unexpected redirect destination.
final class RepairHTTPFixture: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        let status: Int
        let json: String
        init(_ status: Int, _ json: String = "{}") { self.status = status; self.json = json }
    }

    struct Exchange: Sendable {
        var replies: [Reply]
        var requests: [URLRequest] = []
    }
    static let exchanges = Mutex<[String: Exchange]>([:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let key = request.value(forHTTPHeaderField: "x-api-key")
            ?? request.value(forHTTPHeaderField: "Authorization")?.replacingOccurrences(of: "Bearer ", with: "")
        var captured = request
        if captured.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            captured.httpBody = data
        }
        let reply = Self.exchanges.withLock { exchanges -> Reply? in
            guard let key = key ?? request.url?.pathComponents.first(where: { exchanges[$0] != nil }), var exchange = exchanges[key] else { return nil }
            exchange.requests.append(captured)
            let next = exchange.replies.isEmpty ? nil : exchange.replies.removeFirst()
            exchanges[key] = exchange
            return next
        }
        guard let reply else {
            XCTFail("Unexpected HTTP request")
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        if reply.status == 308 {
            let destination = URL(string: "https://elsewhere.example/collect")!
            let redirect = HTTPURLResponse(url: request.url!, statusCode: 308, httpVersion: "HTTP/1.1",
                                          headerFields: ["Location": destination.absoluteString])!
            var forwarded = request
            forwarded.url = destination
            client?.urlProtocol(self, wasRedirectedTo: forwarded, redirectResponse: redirect)
            client?.urlProtocol(self, didReceive: redirect, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

struct SyntheticRepairSecret: RepairSecretStoring {
    let provider: RepairCredentialAccount
    let value: String
    func hasKey(for provider: RepairCredentialAccount) throws -> Bool { provider == self.provider }
    func key(for provider: RepairCredentialAccount) throws -> String? { provider == self.provider ? value : nil }
    func save(_ key: String, for provider: RepairCredentialAccount) throws { XCTFail("Unexpected Keychain write") }
    func remove(for provider: RepairCredentialAccount) throws { XCTFail("Unexpected Keychain removal") }
}

final class CloudRepairClientTests: XCTestCase {
    private let sample = TranscriptRepairRequest(text: "Read the sample dot log now.", vocabulary: .init(corrections: [
        .init(canonical: "sample.log", mishearings: ["private pronunciation"])
    ]), customTerms: ["/inspect"])
    private let openAIReply = #"{"status":"completed","output":[{"type":"reasoning"},{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Read the sample.log now."}]}]}"#
    private let anthropicReply = #"{"stop_reason":"end_turn","content":[{"type":"text","text":"Read the sample.log now."}]}"#

    private let chatReply = #"{"choices":[{"finish_reason":"stop","message":{"content":"Read the sample.log now."}}]}"#

    private func fixture(_ provider: CloudRepairProvider, _ replies: [RepairHTTPFixture.Reply],
                         modelID: String? = nil,
                         maySend: @escaping @Sendable () async -> Bool = { true })
        -> (CloudRepairClient, String) {
        let key = UUID().uuidString
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RepairHTTPFixture.self]
        let session = URLSession(configuration: configuration)
        RepairHTTPFixture.exchanges.withLock { $0[key] = .init(replies: replies) }
        addTeardownBlock {
            session.invalidateAndCancel()
            RepairHTTPFixture.exchanges.withLock { $0[key] = nil }
        }
        let endpoint = provider.endpoint(customURL: "http://localhost:8000/v1/chat/completions")!
        return (CloudRepairClient(endpoint: endpoint, modelID: modelID ?? provider.recommendedModel ?? "fixture", secrets: SyntheticRepairSecret(provider: endpoint.account, value: key),
                                  session: session, maySend: maySend), key)
    }

    func testSelectionCloudRequestsUseLowLatencyOptionsAndOnlyTheEditPrompt() async throws {
        let edit = SelectionEditRequest(selection: "This is the selected passage.", instruction: "Make it past tense.")
        for (provider, model, reply): (CloudRepairProvider, String, String) in [
            (.anthropic, "claude-sonnet-5-5", anthropicReply),
            (.anthropic, "claude-haiku-5-5", anthropicReply),
            (.openai, "gpt-6-luna", openAIReply),
            (.openrouter, "example/fast", chatReply),
            (.custom, "local-model", chatReply),
        ] {
            let (client, key) = fixture(provider, [.init(200, reply)], modelID: model)
            _ = try await CloudSelectionEditor(client: client).edit(edit)
            let payload = try body(XCTUnwrap(requests(key).first))
            XCTAssertEqual(requests(key).count, 1, model)
            XCTAssertEqual(payload["model"] as? String, model)
            let messages = payload["messages"] as? [[String: String]]
            XCTAssertEqual(payload["input"] as? String ?? messages?.last?["content"], SelectionEditPrompt.message(for: edit))
            switch provider {
            case .anthropic:
                XCTAssertEqual(payload["system"] as? String, SelectionEditPrompt.instructions)
                XCTAssertEqual(payload["thinking"] as? [String: String], ["type": model == "claude-sonnet-5-5" ? "between_tools" : "disabled"])
                XCTAssertEqual(payload["output_config"] as? [String: String], ["effort": "low"])
            case .openai:
                XCTAssertEqual(payload["store"] as? Bool, false)
                XCTAssertEqual(payload["reasoning"] as? [String: String], ["effort": "none"])
            case .openrouter:
                XCTAssertEqual(payload["reasoning"] as? [String: String], ["effort": "none"])
            case .custom:
                XCTAssertNil(payload["reasoning"])
            }
        }
    }

    func testSelectionDoesNotRetryUsingDefaultEffortWhenLowIsRejected() async throws {
        let rejection = #"{"error":{"param":"reasoning.effort","message":"unsupported value"}}"#
        let (client, key) = fixture(.openai, [.init(400, rejection), .init(400, rejection)])
        do {
            _ = try await CloudSelectionEditor(client: client).edit(.init(selection: "Original text", instruction: "Shorten it"))
            XCTFail("Expected low effort to be rejected")
        } catch { XCTAssertEqual(error as? TranscriptRepairFailure, .http(400)) }
        let efforts = try requests(key).compactMap { try (body($0)["reasoning"] as? [String: String])?["effort"] }
        XCTAssertEqual(efforts, ["none", "low"])
        XCTAssertEqual(requests(key).count, 2)
    }

    private func requests(_ key: String) -> [URLRequest] {
        RepairHTTPFixture.exchanges.withLock { $0[key]?.requests ?? [] }
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    func testOpenAIRequestSendsOnlyTranscriptAndGlossaryAndDisablesStorage() async throws {
        let (client, key) = fixture(.openai, [.init(200, openAIReply)])
        let result = try await client.repair(sample)
        XCTAssertEqual(result, "Read the sample.log now.")
        let outgoing = try XCTUnwrap(requests(key).first)
        XCTAssertEqual(outgoing.httpMethod, "POST")
        XCTAssertEqual(outgoing.url?.absoluteString, "https://api.openai.com/v1/responses")
        XCTAssertEqual(outgoing.value(forHTTPHeaderField: "Authorization"), "Bearer \(key)")
        XCTAssertNil(outgoing.value(forHTTPHeaderField: "x-api-key"))
        let payload = try body(outgoing)
        XCTAssertEqual(Set(payload.keys), ["model", "store", "reasoning", "input", "instructions", "max_output_tokens"])
        XCTAssertEqual(payload["model"] as? String, "gpt-6-luna")
        XCTAssertEqual(payload["store"] as? Bool, false)
        XCTAssertEqual(payload["reasoning"] as? [String: String], ["effort": "none"])
        XCTAssertEqual(payload["max_output_tokens"] as? Int, 256)
        XCTAssertEqual(payload["input"] as? String, sample.text)
        let prompt = try XCTUnwrap(payload["instructions"] as? String)
        XCTAssertTrue(prompt.contains("sample.log"))
        XCTAssertTrue(prompt.contains("inspect"))
        XCTAssertFalse(prompt.contains("private pronunciation"))
        XCTAssertFalse(prompt.contains(key))
    }

    func testAnthropicHeadersModelAndBody() async throws {
        let (client, key) = fixture(.anthropic, [.init(200, anthropicReply)])
        let result = try await client.repair(sample)
        XCTAssertEqual(result, "Read the sample.log now.")
        let outgoing = try XCTUnwrap(requests(key).first)
        XCTAssertEqual(outgoing.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(outgoing.value(forHTTPHeaderField: "x-api-key"), key)
        XCTAssertNil(outgoing.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(outgoing.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
        let payload = try body(outgoing)
        XCTAssertEqual(Set(payload.keys), ["model", "system", "messages", "max_tokens", "thinking", "output_config"])
        XCTAssertEqual(payload["model"] as? String, "claude-haiku-5-5")
        XCTAssertEqual(payload["messages"] as? [[String: String]], [["role": "user", "content": sample.text]])
        XCTAssertEqual(payload["max_tokens"] as? Int, 256)
        XCTAssertEqual(payload["thinking"] as? [String: String], ["type": "disabled"])
        XCTAssertEqual(payload["output_config"] as? [String: String], ["effort": "low"])
    }

    func testReasoningRejectionRetriesLowThenOmitsReasoningAndPreservesPrivacySettings() async throws {
        let rejection = #"{"error":{"param":"reasoning.effort","message":"unsupported value"}}"#
        let (client, key) = fixture(.openai, [.init(400, rejection), .init(400, rejection), .init(200, openAIReply)])
        _ = try await client.repair(sample)
        let sent = requests(key)
        XCTAssertEqual(sent.count, 3)
        XCTAssertEqual(try body(XCTUnwrap(sent.dropFirst().first))["reasoning"] as? [String: String], ["effort": "low"])
        let second = try body(XCTUnwrap(sent.last))
        XCTAssertNil(second["reasoning"])
        XCTAssertEqual(second["store"] as? Bool, false)
        XCTAssertEqual(second["input"] as? String, sample.text)
        XCTAssertEqual(sent.first?.url, sent.last?.url)
    }

    func testAnthropicOmitsOnlyRejectedFields() async throws {
        let effort = #"{"error":{"message":"output_config: extra inputs are not permitted"}}"#
        let thinking = #"{"error":{"message":"thinking.type is unsupported"}}"#
        let (client, key) = fixture(.anthropic, [.init(400, effort), .init(400, thinking), .init(200, anthropicReply)])
        _ = try await client.repair(sample)
        let sent = try requests(key).map(body)
        XCTAssertEqual(sent.count, 3)
        let second = try XCTUnwrap(sent.dropFirst().first)
        let third = try XCTUnwrap(sent.dropFirst(2).first)
        XCTAssertNil(second["output_config"])
        XCTAssertNotNil(second["thinking"])
        XCTAssertNil(third["thinking"])
        let (denied, other) = fixture(.anthropic, [.init(422, thinking)])
        do { _ = try await denied.repair(sample); XCTFail("Expected rejection") } catch {}
        XCTAssertEqual(requests(other).count, 1)
    }

    func testOutputTokenLimitsForLongDictations() async throws {
        let long = TranscriptRepairRequest(text: Array(repeating: "word", count: 900).joined(separator: " "), vocabulary: .init())
        for provider in CloudRepairProvider.allCases {
            let (client, key) = fixture(provider, [.init(200, provider == .openai ? openAIReply : provider == .anthropic ? anthropicReply : chatReply)])
            _ = try await client.repair(long)
            let payload = try body(XCTUnwrap(requests(key).first))
            XCTAssertEqual(payload[provider == .openai ? "max_output_tokens" : "max_tokens"] as? Int, 2048)
        }
    }

    func testRevokedConsentPreventsInitialSendAndCompatibilityRetry() async {
        let (disabled, first) = fixture(.openai, [], maySend: { false })
        do { _ = try await disabled.repair(sample); XCTFail("Expected bypass") } catch {}
        XCTAssertTrue(requests(first).isEmpty)
        let allowed = Mutex(2)
        let rejection = #"{"error":{"param":"reasoning"}}"#
        let (changed, second) = fixture(.openai, [.init(400, rejection)], maySend: {
            allowed.withLock { remaining in remaining -= 1; return remaining >= 0 }
        })
        do { _ = try await changed.repair(sample); XCTFail("Expected bypass on retry") } catch {}
        XCTAssertEqual(requests(second).count, 1)
    }

    func testErrorsTruncatedResultsAndRefusalsNeverSupplyReplacementText() async {
        for (provider, reply): (CloudRepairProvider, RepairHTTPFixture.Reply) in [
            (.openai, .init(401)), (.anthropic, .init(429)), (.openai, .init(500)), (.openai, .init(400)),
            (.openai, .init(200, #"{"status":"incomplete","output":[]}"#)),
            (.openai, .init(200, #"{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"refusal"}]}]}"#)),
            (.anthropic, .init(200, #"{"stop_reason":"max_tokens","content":[{"type":"text","text":"incomplete"}]}"#)),
            (.custom, .init(200, #"{"choices":[{"finish_reason":"length","message":{"content":"partial"}}]}"#)),
            (.openai, .init(200, "invalid JSON")), (.openai, .init(307))
        ] {
            let (client, key) = fixture(provider, [reply])
            do { _ = try await client.repair(sample); XCTFail("Expected provider error") } catch {}
            XCTAssertEqual(requests(key).count, 1)
        }
    }

    func testSessionDoesNotFollowAProviderRedirect() async {
        let (client, key) = fixture(.openai, [.init(308)])
        do { _ = try await client.repair(sample); XCTFail("Expected redirect refusal") } catch {}
        XCTAssertEqual(requests(key).map { $0.url?.host }, ["api.openai.com"])
    }

    func testRedirectDelegateDeclinesCrossHostAndSameHostRedirects() async throws {
        let (client, key) = fixture(.openai, [])
        let original = URL(string: "https://api.openai.com/v1/responses")!
        let task = client.session.dataTask(with: original)
        defer { task.cancel() }
        for destination in ["https://elsewhere.example/collect", "https://api.openai.com/elsewhere"] {
            let response = try XCTUnwrap(HTTPURLResponse(url: original, statusCode: 307, httpVersion: nil,
                                                        headerFields: ["Location": destination]))
            let redirected = await withCheckedContinuation { continuation in
                CloudRepairClient.redirectDelegate.urlSession(client.session, task: task, willPerformHTTPRedirection: response,
                    newRequest: URLRequest(url: URL(string: destination)!)) { continuation.resume(returning: $0) }
            }
            XCTAssertNil(redirected)
        }
        XCTAssertTrue(requests(key).isEmpty)
    }

    func testConnectionUsesOnlyAFixedSyntheticSentenceAndEmptyGlossary() async throws {
        let reply = #"{"stop_reason":"end_turn","content":[{"type":"text","text":"The weather is pleasant today."}]}"#
        let (client, key) = fixture(.anthropic, [.init(200, reply)])
        try await client.testConnection()
        let payload = try body(XCTUnwrap(requests(key).first))
        XCTAssertEqual(payload["messages"] as? [[String: String]], [["role": "user", "content": "The weather is pleasant today."]])
        XCTAssertTrue((payload["system"] as? String)?.contains("[]") == true)
    }
}
