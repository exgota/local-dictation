import Foundation
import Security
import Synchronization
import XCTest
@testable import LocalDictation

final class RepairCredentialTests: XCTestCase {
    private final class TestKeychain: RepairSecretStoring {
        let entries = Mutex<[RepairCredentialAccount: String]>([:])
        let status = Mutex<OSStatus>(errSecSuccess)
        func checkAccess() throws {
            let status = status.withLock { $0 }
            if status != errSecSuccess { throw KeychainError(status: status) }
        }
        func key(for provider: RepairCredentialAccount) throws -> String? {
            try checkAccess()
            return entries.withLock { $0[provider] }
        }
        func save(_ key: String, for provider: RepairCredentialAccount) throws {
            try checkAccess()
            entries.withLock { $0[provider] = key }
        }
        func remove(for provider: RepairCredentialAccount) throws {
            try checkAccess()
            entries.withLock { $0[provider] = nil }
        }
    }

    private func storage() throws -> DeviceRepairCredentials {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return DeviceRepairCredentials(directory: root.appendingPathComponent("Credentials", isDirectory: true))
    }

    func testAdHocStoreSurvivesReplacementAndExcludesSecretsFromBackups() throws {
        let files = try storage(), keychain = TestKeychain()
        let key = UUID().uuidString
        let original = KeychainSecretStore(keychain: keychain, files: files, usesAdHocSignature: true)
        try original.save(key, for: .openai)
        let rebuilt = KeychainSecretStore(keychain: TestKeychain(), files: files, usesAdHocSignature: true)
        XCTAssertTrue(try rebuilt.key(for: .openai) == key)
        XCTAssertEqual(try rebuilt.location(for: .openai), .deviceFile)
        XCTAssertFalse(try rebuilt.hasKey(for: .anthropic))
        XCTAssertNil(try keychain.key(for: .openai))
        for (url, mode) in [(files.directory, 0o700), (files.directory.appendingPathComponent("openai"), 0o600)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, mode)
            XCTAssertTrue(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        }
        try rebuilt.remove(for: .openai)
        XCTAssertFalse(try original.hasKey(for: .openai))
    }

    func testSignedStoreVerifiesReadabilityAndFallsBackForAnInaccessibleLegacyItem() throws {
        for status in [errSecAuthFailed, errSecInteractionNotAllowed] {
            let files = try storage(), keychain = TestKeychain()
            let store = KeychainSecretStore(keychain: keychain, files: files, usesAdHocSignature: false)
            try store.save(UUID().uuidString, for: .anthropic)
            XCTAssertEqual(try store.location(for: .anthropic), .keychain)
            XCTAssertNil(try files.key(for: .anthropic))
            keychain.status.withLock { $0 = status }
            XCTAssertThrowsError(try store.hasKey(for: .anthropic))
            let replacement = UUID().uuidString
            try store.save(replacement, for: .anthropic)
            XCTAssertTrue(try store.key(for: .anthropic) == replacement)
            XCTAssertEqual(try store.location(for: .anthropic), .deviceFile)
            try store.remove(for: .anthropic)
            keychain.status.withLock { $0 = errSecSuccess }
            XCTAssertFalse(try store.hasKey(for: .anthropic))
            try store.save(replacement, for: .anthropic)
            XCTAssertEqual(try store.location(for: .anthropic), .keychain)
            XCTAssertNil(try files.key(for: .anthropic))
        }
    }

    func testUnreadableOrSubstitutedFileDoesNotReportSaved() throws {
        let files = try storage()
        let store = KeychainSecretStore(keychain: TestKeychain(), files: files, usesAdHocSignature: true)
        try store.save(UUID().uuidString, for: .openai)
        let url = files.directory.appendingPathComponent("openai")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        XCTAssertThrowsError(try store.hasKey(for: .openai))
        let link = files.directory.appendingPathComponent("anthropic")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        XCTAssertThrowsError(try store.hasKey(for: .anthropic))
    }
}
