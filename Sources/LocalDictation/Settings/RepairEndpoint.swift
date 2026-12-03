import CryptoKit
import Darwin
import Foundation

enum RepairCredentialAccount: Hashable, Sendable {
    case openai, anthropic, openrouter, custom(origin: String)

    var rawValue: String {
        switch self {
        case .openai: "openai"
        case .anthropic: "anthropic"
        case .openrouter: "openrouter"
        case .custom(let origin): "custom|" + origin
        }
    }

    var fileName: String {
        guard case .custom = self else { return rawValue }
        return "custom-" + SHA256.hash(data: Data(rawValue.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct RepairEndpoint: Hashable, Sendable {
    let provider: CloudRepairProvider
    let baseURL: URL

    var account: RepairCredentialAccount {
        switch provider {
        case .openai: return .openai
        case .anthropic: return .anthropic
        case .openrouter: return .openrouter
        case .custom:
            var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
            parts.path = ""
            return .custom(origin: parts.string!)
        }
    }

    enum ValidationError: String, Error {
        case malformed = "Enter a URL that starts with http:// or https://"
        case insecure = "Use https:// for servers outside your local network"
    }

    static func validate(_ input: String) -> Result<URL, ValidationError> {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: trimmed, encodingInvalidCharacters: false),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              !trimmed.contains("\\"), parts.percentEncodedHost?.contains("%") == false,
              parts.port.map({ (1...65535).contains($0) }) ?? true
        else { return .failure(.malformed) }
        if scheme == "http", !isLocal(host) { return .failure(.insecure) }
        parts.scheme = scheme
        parts.host = host
        if parts.port == (scheme == "https" ? 443 : 80) { parts.port = nil }
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        if path.lowercased().hasSuffix("/chat/completions") { path.removeLast("/chat/completions".count) }
        parts.percentEncodedPath = path
        guard let url = parts.url else { return .failure(.malformed) }
        return .success(url)
    }

    private static func isLocal(_ host: String) -> Bool {
        let name = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        var ipv4 = in_addr()
        if inet_aton(name, &ipv4) != 0 {
            // Reject noncanonical numeric forms, which URL loaders may interpret differently.
            guard inet_pton(AF_INET, name, &ipv4) == 1 else { return false }
            let bits = UInt32(bigEndian: ipv4.s_addr)
            return bits >> 24 == 127 || bits >> 24 == 10 || bits >> 20 == 0xac1
                || bits >> 16 == 0xc0a8 || bits >> 16 == 0xa9fe
        }
        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, name, &ipv6) == 1 {
            return withUnsafeBytes(of: ipv6) { bytes in
                (bytes.dropLast().allSatisfy { $0 == 0 } && bytes.last == 1)
                    || bytes[0] & 0xfe == 0xfc || (bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80)
            }
        }
        return name.hasSuffix(".local") || name.wholeMatch(of: /^[a-z0-9][a-z0-9-]*$/) != nil
    }

    func request(path: String, key: String?, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent(path), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        if provider == .anthropic {
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else if let key, !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        return request
    }
}
