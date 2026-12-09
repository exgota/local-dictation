import CryptoKit
import Foundation

public enum ModelInstallationError: LocalizedError {
    case httpStatus(path: String, status: Int)
    case sizeMismatch(path: String, expected: Int64, actual: Int64)
    case checksumMismatch(path: String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .httpStatus(let path, let status): return "Download of \(path) failed with HTTP status \(status)."
        case .sizeMismatch(let path, let expected, let actual):
            return "\(path) has \(actual) bytes; expected \(expected)."
        case .checksumMismatch(let path): return "\(path) failed SHA-256 validation."
        case .cancelled: return "Model installation was cancelled."
        }
    }
}

public struct InstallationProgress: Sendable {
    public enum Phase: Sendable { case downloading, validating }
    public let phase: Phase
    public let completedBytes: Int64
    public let totalBytes: Int64
    public let currentFile: String

    public var fraction: Double { totalBytes > 0 ? Double(completedBytes) / Double(totalBytes) : 0 }
}

/// Stores upstream files at their published relative paths under each pinned revision.
/// The speech installation record is written after both speech and VAD files have passed validation.
public struct ModelStore: Sendable {
    private struct InstallationRecord: Decodable {
        let repository: String
        let revision: String
    }

    public let rootDirectory: URL

    public init(rootDirectory: URL) {
        self.rootDirectory = rootDirectory
    }

    public static var defaultRootDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LocalDictation/Models", isDirectory: true)
    }

    public var revisionDirectory: URL { rootDirectory.appendingPathComponent(ModelManifest.revision, isDirectory: true) }
    public var vocabularyURL: URL { revisionDirectory.appendingPathComponent(ModelManifest.vocabularyFileName) }
    var installationRecordURL: URL { revisionDirectory.appendingPathComponent("installation.json") }
    public var voiceActivityDirectory: URL {
        rootDirectory.appendingPathComponent("silero-vad/\(VoiceActivityModelManifest.revision)", isDirectory: true)
    }
    public var voiceActivityModelURL: URL {
        voiceActivityDirectory.appendingPathComponent(VoiceActivityModelManifest.compiledModelName, isDirectory: true)
    }
    var voiceActivityRecordURL: URL { voiceActivityDirectory.appendingPathComponent("installation.json") }

    public var vocabularyModelDirectory: URL {
        rootDirectory.appendingPathComponent("parakeet-ctc-110m/\(VocabularyModelManifest.revision)", isDirectory: true)
    }
    var vocabularyModelRecordURL: URL { vocabularyModelDirectory.appendingPathComponent("installation.json") }

    public var isVocabularyModelInstalled: Bool {
        installed(VocabularyModelManifest.files, in: vocabularyModelDirectory, record: vocabularyModelRecordURL,
                  repository: VocabularyModelManifest.repository, revision: VocabularyModelManifest.revision)
    }

    private func installed(_ files: [ModelFile], in directory: URL, record: URL, repository: String, revision: String) -> Bool {
        guard let data = try? Data(contentsOf: record),
            let receipt = try? JSONDecoder().decode(InstallationRecord.self, from: data),
            receipt.repository == repository, receipt.revision == revision
        else { return false }
        // The installer already hashed each file. Check cheaply for missing or truncated files at launch.
        return files.allSatisfy { file in
            let values = try? directory.appendingPathComponent(file.path).resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            return values?.isRegularFile == true && values?.fileSize == Int(file.size)
        }
    }

    public var isInstalled: Bool {
        return installed(ModelManifest.files, in: revisionDirectory, record: installationRecordURL,
                         repository: ModelManifest.repository, revision: ModelManifest.revision)
            && installed(VoiceActivityModelManifest.files, in: voiceActivityDirectory, record: voiceActivityRecordURL,
                         repository: VoiceActivityModelManifest.repository, revision: VoiceActivityModelManifest.revision)
    }

    /// Reuses only byte-for-byte valid files, including VAD assets left by an earlier speech model.
    public func install(progress: @escaping @Sendable (InstallationProgress) -> Void) async throws {
        try await installFiles([
            (ModelManifest.files, revisionDirectory, ModelManifest.remoteURL(for:)),
            (VoiceActivityModelManifest.files, voiceActivityDirectory, VoiceActivityModelManifest.remoteURL(for:)),
        ], invalidating: installationRecordURL, progress: progress)
        let voiceActivityRecord = try JSONSerialization.data(
            withJSONObject: ["repository": VoiceActivityModelManifest.repository, "revision": VoiceActivityModelManifest.revision],
            options: [.sortedKeys])
        try voiceActivityRecord.write(to: voiceActivityRecordURL, options: .atomic)

        try Task.checkCancellation()
        let record: [String: String] = [
            "repository": ModelManifest.repository,
            "revision": ModelManifest.revision,
            "installedAt": ISO8601DateFormatter().string(from: Date()),
            "operatingSystem": ProcessInfo.processInfo.operatingSystemVersionString,
        ]
        let data = try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: installationRecordURL, options: .atomic)
    }

    /// Verify again before the first load of an installed revision, including same-size damage since installation.
    @concurrent public func verifyVocabularyModel() async throws {
        for file in VocabularyModelManifest.files {
            try Task.checkCancellation()
            try Self.validate(fileAt: vocabularyModelDirectory.appendingPathComponent(file.path), against: file)
        }
    }

    public func installVocabularyModel(progress: @escaping @Sendable (InstallationProgress) -> Void) async throws {
        try await installFiles([(VocabularyModelManifest.files, vocabularyModelDirectory, VocabularyModelManifest.remoteURL(for:))],
                               invalidating: vocabularyModelRecordURL, progress: progress)
        try Task.checkCancellation()
        let receipt = ["repository": VocabularyModelManifest.repository, "revision": VocabularyModelManifest.revision]
        try JSONEncoder().encode(receipt).write(to: vocabularyModelRecordURL, options: .atomic)
    }

    private func installFiles(
        _ artifacts: [(files: [ModelFile], directory: URL, remoteURL: (ModelFile) -> URL)],
        invalidating recordURL: URL, progress: @escaping @Sendable (InstallationProgress) -> Void
    ) async throws {
        let manager = FileManager.default
        let total = artifacts.flatMap(\.files).reduce(Int64(0)) { $0 + $1.size }
        var completed: Int64 = 0
        var hasReceipt = manager.fileExists(atPath: recordURL.path)

        let configuration = URLSessionConfiguration.ephemeral
        // An idle timeout: a slow download that keeps moving is unaffected, and a lost connection is reported in
        // about 15 seconds instead of minutes.
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 60 * 60
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        for artifact in artifacts {
            for file in artifact.files {
                try Task.checkCancellation()
                let destination = artifact.directory.appendingPathComponent(file.path)
                if manager.fileExists(atPath: destination.path) {
                    progress(InstallationProgress(phase: .validating, completedBytes: completed, totalBytes: total, currentFile: file.path))
                    if (try? Self.validate(fileAt: destination, against: file)) != nil {
                        completed += file.size
                        continue
                    }
                }
                // A failed repair must not leave a receipt vouching for missing or corrupt bytes.
                if hasReceipt {
                    try manager.removeItem(at: recordURL)
                    hasReceipt = false
                }
                let base = completed
                try await Self.retrying(attempts: 3) {
                    try await Self.download(from: artifact.remoteURL(file), file: file, to: destination, session: session,
                        validating: {
                            progress(InstallationProgress(phase: .validating, completedBytes: base + file.size, totalBytes: total, currentFile: file.path))
                        }, received: { received in
                            progress(InstallationProgress(phase: .downloading, completedBytes: base + received, totalBytes: total, currentFile: file.path))
                        })
                }
                completed += file.size
            }
        }
    }

    /// Called after both replacement models load. Retain unrelated directories under Models.
    public func removeObsoleteSpeechRevisions() throws {
        guard isInstalled else { return }
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let directories = try manager.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: Array(keys))
        for directory in directories {
            let revision = directory.lastPathComponent
            guard revision.caseInsensitiveCompare(ModelManifest.revision) != .orderedSame,
                  revision.utf8.count == 40, revision.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { continue }
            let attributes = try directory.resourceValues(forKeys: keys)
            guard attributes.isDirectory == true, attributes.isSymbolicLink == false else { continue }
            if Self.isSpeechRevision(directory) { try manager.removeItem(at: directory) }
        }
    }

    private static func isSpeechRevision(_ directory: URL) -> Bool {
        let revision = directory.lastPathComponent
        if revision == "4b5c51e04aa8d16dda9ecdff71bc29f7360149e4" { return true }
        let receiptURL = directory.appendingPathComponent("installation.json")
        if let receipt = try? JSONDecoder().decode(InstallationRecord.self, from: Data(contentsOf: receiptURL)) {
            return receipt.revision == revision && !receipt.repository.isEmpty && receipt.repository != VoiceActivityModelManifest.repository
        }
        // Interrupted model downloads can have a component directory before the app writes a receipt.
        return ModelManifest.componentNames.contains { name in
            ["\(name).mlmodelc", "compiled/\(name).mlmodelc", "packages/\(name).mlpackage"].contains { path in
                let attributes = try? directory.appendingPathComponent(path).resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                return attributes?.isDirectory == true && attributes?.isSymbolicLink == false
            }
        }
    }

    /// Removes the installed speech model and voice activity model, including their installation records.
    public func remove() throws {
        for directory in [revisionDirectory, voiceActivityDirectory] where FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    static func validate(fileAt url: URL, against file: ModelFile) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? -1
        guard size == file.size else { throw ModelInstallationError.sizeMismatch(path: file.path, expected: file.size, actual: size) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try autoreleasepool { try handle.read(upToCount: 8 << 20) }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == file.sha256 else { throw ModelInstallationError.checksumMismatch(path: file.path) }
    }

    /// Downloads one file. When a download is interrupted or cancelled and URLSession supplies resume data, the resume
    /// data is written next to the destination as `<destination>.resume`. The next attempt, even after a relaunch,
    /// continues where the download stopped.
    static func download(
        from remoteURL: URL, file: ModelFile, to destination: URL, session: URLSession,
        validating: @Sendable () -> Void = {}, received: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let manager = FileManager.default
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let resumeURL = destination.appendingPathExtension("resume")
        let transfer = ModelDownloadTransfer(received: received)
        let temporary: URL
        let response: URLResponse
        do {
            if let resumeData = try? Data(contentsOf: resumeURL) {
                // The resume file is removed first, so a resume that the server refuses starts over on the next
                // attempt.
                try? manager.removeItem(at: resumeURL)
                (temporary, response) = try await transfer.download(session: session, remoteURL: remoteURL, resumeData: resumeData)
            } else {
                (temporary, response) = try await transfer.download(session: session, remoteURL: remoteURL, resumeData: nil)
            }
        } catch {
            if let resumeData = (error as? URLError)?.downloadTaskResumeData { try? resumeData.write(to: resumeURL) }
            throw error
        }
        defer { try? manager.removeItem(at: temporary) }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw ModelInstallationError.httpStatus(path: file.path, status: http.statusCode)
        }
        received(file.size)
        validating()
        try validate(fileAt: temporary, against: file)
        try Task.checkCancellation()
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try manager.moveItem(at: temporary, to: destination)
        }
    }

    static func retrying(attempts: Int, _ operation: () async throws -> Void) async throws {
        var lastError: Error?
        for attempt in 0..<attempts {
            do {
                try await operation()
                return
            } catch is CancellationError {
                throw ModelInstallationError.cancelled
            } catch {
                lastError = error
                guard attempt + 1 < attempts, shouldRetry(after: error) else { break }
                try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 2_000_000_000)
            }
        }
        throw lastError!
    }

    /// No connection is not retried: retrying would keep the percentage frozen while setup still looks busy, and
    /// Try Again resumes from the files already downloaded.
    static func shouldRetry(after error: Error) -> Bool {
        if let installationError = error as? ModelInstallationError {
            switch installationError {
            case .sizeMismatch, .checksumMismatch, .cancelled: return false
            case .httpStatus: return true
            }
        }
        guard let error = error as? URLError else { return true }
        switch error.code {
        case .timedOut, .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
             .internationalRoamingOff, .dataNotAllowed:
            return false
        default:
            return true
        }
    }
}
