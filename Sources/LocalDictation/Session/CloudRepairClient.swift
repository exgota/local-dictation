import Foundation
import TextProcessing

final class RepairRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct CloudRepairClient: TranscriptRepairing {
    private struct Options {
        var reasoning: String? = "none"
        var thinking: String? = "disabled"
        var effort = true
        var tokenLimit = true
    }

    let endpoint: RepairEndpoint
    let modelID: String
    private var provider: CloudRepairProvider { endpoint.provider }
    var secrets: any RepairSecretStoring = KeychainSecretStore()
    var session: URLSession = repairSession
    var report: @Sendable (TranscriptRepairFailure?) async -> Void = { _ in }
    var maySend: @Sendable () async -> Bool

    static let repairSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()
    static let redirectDelegate = RepairRedirectDelegate()

    func repair(_ request: TranscriptRepairRequest) async throws -> String {
        do {
            let result = try await send(request)
            await report(nil)
            return result
        } catch {
            if !(error is CancellationError) { await report(error as? TranscriptRepairFailure ?? .provider) }
            throw error
        }
    }

    private func send(_ request: TranscriptRepairRequest, purpose: TextModelPurpose = .repair) async throws -> String {
        let maximumTokens = min(2048, max(256, request.text.split(whereSeparator: \.isWhitespace).count * 3))
        return try await complete(request.text, instructions: { try Self.instructions(glossary: request.glossary) },
                                  maximumTokens: maximumTokens, timeout: 3.5, purpose: purpose)
    }

    /// Sends `text` with `instructions` to the configured provider and returns its reply, retrying once per
    /// unsupported option. Consent is checked before the key is read, before each request and after the reply.
    func complete(_ text: String, instructions makeInstructions: () throws -> String, maximumTokens: Int,
                  timeout: TimeInterval, purpose: TextModelPurpose = .repair) async throws -> String {
        try Task.checkCancellation()
        guard await maySend() else { throw CancellationError() }
        let key = try secrets.key(for: endpoint.account)
        guard !modelID.isEmpty else { throw TranscriptRepairFailure.invalidResponse }
        guard provider == .custom || key?.isEmpty == false else { throw TranscriptRepairFailure.missingKey }
        let instructions = try makeInstructions()
        var options = Options()
        if provider == .openrouter && purpose == .repair { options.reasoning = nil }
        if provider == .anthropic && purpose == .selectionEdit
            && (modelID == "claude-sonnet-5-5" || modelID.hasPrefix("claude-sonnet-5-5-")) {
            // Sonnet 5.5 rejects "disabled". With no tools, "between_tools" skips up-front thinking.
            options.thinking = "between_tools"
        }
        while true {
            let outgoing = try makeRequest(text: text, instructions: instructions, key: key, options: options,
                                           maximumTokens: maximumTokens, timeout: timeout)
            // Keychain access and a compatibility retry can outlive the original consent or focus.
            guard await maySend() else { throw CancellationError() }
            try Task.checkCancellation()
            let (data, response) = try await session.data(for: outgoing, delegate: Self.redirectDelegate)
            guard let http = response as? HTTPURLResponse else { throw TranscriptRepairFailure.invalidResponse }
            switch http.statusCode {
            case 200..<300:
                guard await maySend() else { throw CancellationError() }
                do { return try transcript(from: data) }
                catch is DecodingError { throw TranscriptRepairFailure.invalidResponse }
            case 400, 422:
                if (provider == .openai || provider == .openrouter), let effort = options.reasoning,
                   Self.rejects("reasoning", in: data) {
                    if effort == "none" { options.reasoning = "low" }
                    else if purpose == .repair || Self.rejectsReasoningParameter(in: data) { options.reasoning = nil }
                    else { throw TranscriptRepairFailure.http(http.statusCode) }
                } else if provider == .anthropic, http.statusCode == 400, options.effort, Self.rejects("output_config", in: data) {
                    options.effort = false
                } else if provider == .anthropic, http.statusCode == 400, options.thinking != nil, Self.rejects("thinking", in: data) {
                    options.thinking = nil
                } else if (provider == .openrouter || provider == .custom), options.tokenLimit, Self.rejects("max_tokens", in: data) {
                    options.tokenLimit = false
                } else { throw TranscriptRepairFailure.http(http.statusCode) }
            default: throw TranscriptRepairFailure.http(http.statusCode)
            }
        }
    }

    func testConnection(purpose: TextModelPurpose = .repair) async throws {
        let sample = "The weather is pleasant today."
        let text = try await TranscriptRepairCoordinator.withDeadline(.milliseconds(3500)) {
            try await send(.init(text: sample, vocabulary: .init()), purpose: purpose)
        }
        guard text == sample else { throw TranscriptRepairFailure.invalidResponse }
    }

    private static func instructions(glossary: [String]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let terms = String(decoding: try encoder.encode(glossary), as: UTF8.self)
        return """
            You are a strict speech-to-text phonetic repair filter.
            Your ONLY job is to fix clear speech recognition mishearings in the user's dictated text.

            User's technical glossary (use exact spelling/casing ONLY when the sentence context clearly intends that term):
            \(terms)

            Rules (strict):
            1. Fix clear phonetic mishearings of glossary terms, filenames matching glossary entries (restoring underscores, dots, and casing), slash commands (spoken "slash <command>" -> "/<command>" when clearly invoking a command), spaced or dotted acronyms (e.g. "f. a. q." -> "FAQ", "s. s. h." -> "SSH"), obvious technical homophones in technical sentences, and immediate accidental doubled words.
            2. ZERO HARM on non-technical speech: if a sentence is about music, food, outdoors, or everyday life, NEVER substitute glossary words for normal English words (keep ordinary words untouched).
            3. NEVER rewrite phrasing, sentence structure, style, or tone. Keep fillers and casual speech as-is.
            4. If no clear ASR error is present, return the input text completely unchanged.
            5. Output ONLY the repaired transcript text, with no commentary, quotes, or markdown.
            """
    }

    private func makeRequest(text: String, instructions: String, key: String?, options: Options, maximumTokens: Int,
                             timeout: TimeInterval) throws -> URLRequest {
        let path: String
        var body: [String: Any]
        switch provider {
        case .openai:
            path = "responses"
            body = ["model": modelID, "store": false, "instructions": instructions, "input": text, "max_output_tokens": maximumTokens]
            if let reasoning = options.reasoning { body["reasoning"] = ["effort": reasoning] }
        case .anthropic:
            path = "messages"
            body = ["model": modelID, "system": instructions, "messages": [["role": "user", "content": text]],
                    "max_tokens": maximumTokens]
            if let thinking = options.thinking { body["thinking"] = ["type": thinking] }
            if options.effort { body["output_config"] = ["effort": "low"] }
        case .openrouter, .custom:
            path = "chat/completions"
            body = ["model": modelID, "messages": [["role": "system", "content": instructions], ["role": "user", "content": text]]]
            if provider == .openrouter, let reasoning = options.reasoning { body["reasoning"] = ["effort": reasoning] }
            if options.tokenLimit { body["max_tokens"] = maximumTokens }
        }
        var request = endpoint.request(path: path, key: key, timeout: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private struct Rejection: Decodable {
        struct Detail: Decodable { let param: String?; let message: String? }
        let error: Detail
    }

    private static func rejects(_ field: String, in data: Data) -> Bool {
        guard let detail = (try? JSONDecoder().decode(Rejection.self, from: data))?.error else { return false }
        if let param = detail.param, param == field || param.hasPrefix(field + ".") { return true }
        let message = detail.message?.lowercased() ?? ""
        return message.contains(field) && ["unsupported", "not supported", "does not support", "unknown", "not permitted", "extra inputs", "invalid"].contains(where: message.contains)
    }

    private static func rejectsReasoningParameter(in data: Data) -> Bool {
        // Older non-reasoning models reject the entire parameter. If only the effort is rejected,
        // omitting it could switch Edit selection to a provider's higher default.
        guard let detail = (try? JSONDecoder().decode(Rejection.self, from: data))?.error,
              let message = detail.message?.lowercased(), message.contains("reasoning") else { return false }
        return message.contains("unsupported parameter") || message.contains("unknown parameter")
            || message.contains("does not support reasoning") || message.contains("reasoning is not supported")
    }

    private func transcript(from data: Data) throws -> String {
        struct Content: Decodable { let type: String; let text: String? }
        let blocks: [Content]
        let expectedType: String
        switch provider {
        case .openai:
            struct Response: Decodable {
                struct Item: Decodable { let type: String; let role: String?; let content: [Content]? }
                let status: String
                let output: [Item]
            }
            let response = try JSONDecoder().decode(Response.self, from: data)
            let messages = response.output.filter { $0.type == "message" }
            guard response.status == "completed", messages.count == 1, messages[0].role == "assistant",
                  let content = messages[0].content else { throw TranscriptRepairFailure.invalidResponse }
            blocks = content
            expectedType = "output_text"
        case .anthropic:
            struct Response: Decodable { let stop_reason: String; let content: [Content] }
            let response = try JSONDecoder().decode(Response.self, from: data)
            guard response.stop_reason == "end_turn" else { throw TranscriptRepairFailure.invalidResponse }
            blocks = response.content.filter { $0.type != "thinking" && $0.type != "redacted_thinking" }
            expectedType = "text"
        case .openrouter, .custom:
            struct Response: Decodable {
                struct Choice: Decodable {
                    struct Message: Decodable { let content: String }
                    let finish_reason: String
                    let message: Message
                }
                let choices: [Choice]
            }
            let choices = try JSONDecoder().decode(Response.self, from: data).choices
            guard choices.count == 1, choices[0].finish_reason == "stop" else { throw TranscriptRepairFailure.invalidResponse }
            return choices[0].message.content
        }
        guard !blocks.isEmpty, blocks.allSatisfy({ $0.type == expectedType && $0.text != nil }) else { throw TranscriptRepairFailure.invalidResponse }
        return blocks.compactMap(\.text).joined()
    }
}
