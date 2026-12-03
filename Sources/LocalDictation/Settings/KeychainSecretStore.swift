import Foundation
import LocalAuthentication
import Security

protocol RepairSecretStoring: Sendable {
    func location(for provider: RepairCredentialAccount) throws -> RepairCredentialLocation?
    func hasKey(for provider: RepairCredentialAccount) throws -> Bool
    func key(for provider: RepairCredentialAccount) throws -> String?
    func save(_ key: String, for provider: RepairCredentialAccount) throws
    func remove(for provider: RepairCredentialAccount) throws
}

enum RepairCredentialLocation { case keychain, deviceFile }

extension RepairSecretStoring {
    func hasKey(for provider: RepairCredentialAccount) throws -> Bool { try key(for: provider)?.isEmpty == false }
    func location(for provider: RepairCredentialAccount) throws -> RepairCredentialLocation? {
        try hasKey(for: provider) ? .keychain : nil
    }
}

struct KeychainError: Error {
    let status: OSStatus
    var accessDenied: Bool { status == errSecAuthFailed || status == errSecInteractionNotAllowed }
}

struct KeychainSecretStore: RepairSecretStoring {
    var keychain: any RepairSecretStoring = LoginKeychainItems()
    var files = DeviceRepairCredentials(directory: ApplicationFiles.supportDirectory.appendingPathComponent("Repair Credentials"))
    var usesAdHocSignature = isAdHocSigned

    static let isAdHocSigned: Bool = {
        var code: SecCode?
        let status = SecCodeCopySelf([], &code)
        if status == errSecCSUnsigned { return true }
        guard status == errSecSuccess, let code else { return false }
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, [], &info) == errSecSuccess,
              let flags = (info as? [String: Any])?[kSecCodeInfoFlags as String] as? NSNumber else { return false }
        return SecCodeSignatureFlags(rawValue: flags.uint32Value).contains(.adhoc)
    }()

    private func credential(_ provider: RepairCredentialAccount) throws -> (String, RepairCredentialLocation)? {
        if let stored = try files.key(for: provider) {
            // An empty marker records explicit removal if an older Keychain item was inaccessible.
            return stored.isEmpty ? nil : (stored, .deviceFile)
        }
        do { return try keychain.key(for: provider).flatMap { $0.isEmpty ? nil : ($0, .keychain) } }
        catch let error as KeychainError where error.accessDenied && usesAdHocSignature { return nil }
    }

    func location(for provider: RepairCredentialAccount) throws -> RepairCredentialLocation? { try credential(provider)?.1 }
    func key(for provider: RepairCredentialAccount) throws -> String? { try credential(provider)?.0 }

    func save(_ key: String, for provider: RepairCredentialAccount) throws {
        guard !key.isEmpty else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
        if usesAdHocSignature { try files.save(key, for: provider); return }
        do {
            try keychain.save(key, for: provider)
            try files.remove(for: provider)
        } catch let error as KeychainError where error.accessDenied {
            // Only an explicit Save may put a replacement key in the file after an ACL failure.
            try files.save(key, for: provider)
        }
    }

    func remove(for provider: RepairCredentialAccount) throws {
        do {
            try keychain.remove(for: provider)
            try files.remove(for: provider)
        } catch let error as KeychainError where error.accessDenied {
            // Never resurrect an inaccessible legacy key on a later build.
            try files.save("", for: provider)
        }
    }
}

struct LoginKeychainItems: RepairSecretStoring {

    private func query(for provider: RepairCredentialAccount) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.exgota.LocalDictation.TranscriptRepair",
         kSecAttrAccount: provider.rawValue, kSecAttrSynchronizable: false]
    }

    // Automatic dictation and Settings status checks must never display a Keychain authentication panel.
    func key(for provider: RepairCredentialAccount) throws -> String? {
        let context = LAContext()
        context.interactionNotAllowed = true
        var attributes = query(for: provider)
        attributes[kSecUseAuthenticationContext] = context
        attributes[kSecMatchLimit] = kSecMatchLimitOne
        attributes[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        guard let data = result as? Data, let key = String(data: data, encoding: .utf8) else { throw KeychainError(status: errSecDecode) }
        return key
    }

    func save(_ key: String, for provider: RepairCredentialAccount) throws {
        let attributes = query(for: provider)
        let context = LAContext()
        context.interactionNotAllowed = true
        var existing = attributes
        existing[kSecUseAuthenticationContext] = context
        let value = [kSecValueData: Data(key.utf8)] as CFDictionary
        var status = SecItemUpdate(existing as CFDictionary, value)
        if status == errSecItemNotFound {
            var item = attributes
            item[kSecValueData] = Data(key.utf8)
            item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
            if status == errSecDuplicateItem { status = SecItemUpdate(existing as CFDictionary, value) }
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    func remove(for provider: RepairCredentialAccount) throws {
        var attributes = query(for: provider)
        let context = LAContext()
        context.interactionNotAllowed = true
        attributes[kSecUseAuthenticationContext] = context
        let status = SecItemDelete(attributes as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}
