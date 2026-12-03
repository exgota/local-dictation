import Foundation
import XCTest
@testable import DictationEngine

final class ModelInstallationTests: XCTestCase {
    // Sparse files exercise launch-time presence and size checks without loading the weights.
    private func stage(_ files: [ModelFile], directory: URL) throws {
        for file in files {
            let url = directory.appendingPathComponent(file.path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(file.size))
            try handle.close()
        }
    }

    private func receipt(repository: String, revision: String, at url: URL) throws {
        try JSONEncoder().encode(["repository": repository, "revision": revision]).write(to: url)
    }

    func testInstallationRequiresPinnedReceiptsAndCompleteSpeechAndVoiceActivityFiles() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        let store = ModelStore(rootDirectory: root)

        try stage(ModelManifest.files, directory: store.revisionDirectory)
        try stage(VoiceActivityModelManifest.files, directory: store.voiceActivityDirectory)
        XCTAssertFalse(store.isInstalled)
        try receipt(repository: VoiceActivityModelManifest.repository, revision: VoiceActivityModelManifest.revision, at: store.voiceActivityRecordURL)
        try receipt(repository: ModelManifest.repository, revision: "another-revision", at: store.installationRecordURL)
        XCTAssertFalse(store.isInstalled)
        try receipt(repository: ModelManifest.repository, revision: ModelManifest.revision, at: store.installationRecordURL)
        XCTAssertTrue(store.isInstalled)
        let weights = store.voiceActivityModelURL.appendingPathComponent("weights/weight.bin")
        try manager.removeItem(at: weights)
        XCTAssertFalse(store.isInstalled)
        try stage(VoiceActivityModelManifest.files, directory: store.voiceActivityDirectory)
        try Data().write(to: store.vocabularyURL)
        XCTAssertFalse(store.isInstalled)
    }

    func testCleanupRequiresCompleteInstallAndPreservesCurrentAndVoiceActivityModels() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        let store = ModelStore(rootDirectory: root)
        let bark = root.appendingPathComponent("4b5c51e04aa8d16dda9ecdff71bc29f7360149e4")
        let previous = root.appendingPathComponent(String(repeating: "a", count: 40))
        let interrupted = root.appendingPathComponent(String(repeating: "d", count: 40))
        let unrelated = root.appendingPathComponent("user-files")
        let unrecognized = root.appendingPathComponent(String(repeating: "b", count: 40))
        let linked = root.appendingPathComponent(String(repeating: "c", count: 40))
        for directory in [bark, previous, interrupted.appendingPathComponent("Encoder.mlmodelc"), unrelated, unrecognized] {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try manager.createSymbolicLink(at: linked, withDestinationURL: unrelated)
        try receipt(repository: ModelManifest.repository, revision: previous.lastPathComponent,
                    at: previous.appendingPathComponent("installation.json"))
        try stage(ModelManifest.files, directory: store.revisionDirectory)
        try stage(VoiceActivityModelManifest.files, directory: store.voiceActivityDirectory)
        try receipt(repository: VoiceActivityModelManifest.repository, revision: VoiceActivityModelManifest.revision,
                    at: store.voiceActivityRecordURL)
        try store.removeObsoleteSpeechRevisions()
        XCTAssertTrue(manager.fileExists(atPath: bark.path))
        XCTAssertTrue(manager.fileExists(atPath: previous.path))
        XCTAssertTrue(manager.fileExists(atPath: interrupted.path))

        try receipt(repository: ModelManifest.repository, revision: ModelManifest.revision, at: store.installationRecordURL)
        try store.removeObsoleteSpeechRevisions()
        XCTAssertFalse(manager.fileExists(atPath: bark.path))
        XCTAssertFalse(manager.fileExists(atPath: previous.path))
        XCTAssertFalse(manager.fileExists(atPath: interrupted.path))
        XCTAssertTrue(store.isInstalled)
        for directory in [unrelated, unrecognized, linked, store.revisionDirectory, store.voiceActivityDirectory] {
            XCTAssertTrue(manager.fileExists(atPath: directory.path), directory.lastPathComponent)
        }
        XCTAssertNoThrow(try store.removeObsoleteSpeechRevisions())
    }
}
