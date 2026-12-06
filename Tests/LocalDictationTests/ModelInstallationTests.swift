import Foundation
import XCTest
@testable import DictationEngine
@testable import LocalDictation

final class ModelInstallationTests: XCTestCase, @unchecked Sendable {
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

    func testVocabularyManifestMatchesPublishedInventoryAndPinsEveryDownload() throws {
        struct Inventory: Decodable {
            struct File: Decodable { let path: String; let size: Int64; let sha256: String }
            let repository: String
            let revision: String
            let files: [File]
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let document = try Data(contentsOf: root.appendingPathComponent("docs/model/ctc_110m_manifest.json"))
        let inventory = try JSONDecoder().decode(Inventory.self, from: document)
        XCTAssertEqual(inventory.repository, VocabularyModelManifest.repository)
        XCTAssertEqual(inventory.revision, "accdafd8cf8a2ff1cabe3c11e54416b405d409aa")
        XCTAssertEqual(inventory.revision, VocabularyModelManifest.revision)
        let paths = ["AudioEncoder.mlmodelc", "MelSpectrogram.mlmodelc"].flatMap { component in
            ["analytics/coremldata.bin", "coremldata.bin", "metadata.json", "model.mil", "weights/weight.bin"].map { component + "/" + $0 }
        } + ["vocab.json", "tokenizer.json"]
        XCTAssertEqual(VocabularyModelManifest.files.map(\.path).sorted(), paths.sorted())
        XCTAssertEqual(inventory.files.count, paths.count)
        XCTAssertEqual(VocabularyModelManifest.totalSize, 102_802_455)
        for (published, file) in zip(inventory.files, VocabularyModelManifest.files) {
            XCTAssertEqual(published.path, file.path)
            XCTAssertEqual(published.size, file.size)
            XCTAssertEqual(published.sha256, file.sha256)
            XCTAssertEqual(file.sha256.count, 64)
            XCTAssertTrue(file.sha256.allSatisfy { $0.isHexDigit })
            XCTAssertEqual(VocabularyModelManifest.remoteURL(for: file).absoluteString,
                           "https://huggingface.co/\(inventory.repository)/resolve/\(inventory.revision)/\(file.path)")
        }
    }

    @MainActor func testOptionalVocabularyModelRequiresItsOwnReceiptAndLeavesSpeechReadinessIndependent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ModelStore(rootDirectory: root)
        let controller = ModelController(computeTarget: .neuralEngine, store: store)
        XCTAssertEqual(controller.vocabularyModelState, .notInstalled)
        XCTAssertNil(controller.vocabularyBooster)
        XCTAssertNil(VocabularyBooster.installedModelDirectory(modelRoot: root))

        try stage(ModelManifest.files, directory: store.revisionDirectory)
        try stage(VoiceActivityModelManifest.files, directory: store.voiceActivityDirectory)
        try receipt(repository: ModelManifest.repository, revision: ModelManifest.revision, at: store.installationRecordURL)
        try receipt(repository: VoiceActivityModelManifest.repository, revision: VoiceActivityModelManifest.revision, at: store.voiceActivityRecordURL)
        XCTAssertTrue(store.isInstalled)
        try stage(VocabularyModelManifest.files, directory: store.vocabularyModelDirectory)
        XCTAssertFalse(store.isVocabularyModelInstalled)
        try receipt(repository: VocabularyModelManifest.repository, revision: "wrong", at: store.vocabularyModelRecordURL)
        XCTAssertFalse(store.isVocabularyModelInstalled)
        try receipt(repository: VocabularyModelManifest.repository, revision: VocabularyModelManifest.revision, at: store.vocabularyModelRecordURL)
        XCTAssertEqual(VocabularyBooster.installedModelDirectory(modelRoot: root), store.vocabularyModelDirectory)
        let file = try XCTUnwrap(VocabularyModelManifest.files.first { $0.path == "vocab.json" })
        let url = store.vocabularyModelDirectory.appendingPathComponent(file.path)
        // Same-size corruption must fail the installer's SHA-256 check.
        XCTAssertThrowsError(try ModelStore.validate(fileAt: url, against: file)) { error in
            guard case ModelInstallationError.checksumMismatch(let path) = error else { return XCTFail("Expected checksum failure") }
            XCTAssertEqual(path, file.path)
        }
        try Data().write(to: url)
        XCTAssertNil(VocabularyBooster.installedModelDirectory(modelRoot: root))
        XCTAssertTrue(store.isInstalled)
    }

    func testRecordingStopShortensAnAlreadyPendingVocabularyWait() async {
        let delivery = VocabularyTermDelivery {
            try? await Task.sleep(for: .seconds(3))
            return ["Late"]
        }
        defer { delivery.cancel() }
        let waiting = Task { await delivery.terms() }
        try? await Task.sleep(for: .milliseconds(20))
        let stop = ContinuousClock.now
        delivery.recordingEnded()
        let result = await waiting.value
        XCTAssertTrue(result.isEmpty)
        XCTAssertLessThan(stop.duration(to: .now), .milliseconds(400))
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
