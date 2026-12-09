import CryptoKit
import Darwin
import Foundation

/// The persistent schema-3 Core ML evaluator. A cold or failed request leaves delivery to the caller.
actor HexCleanupRuntime {
    static let shared = HexCleanupRuntime()

    private var worker: HexCleanupWorker?
    private var starting: Task<Bool, Never>?
    private var retryAfter: DispatchTime?

    var isReady: Bool { worker?.isRunning == true }

    @discardableResult
    func warmup() async -> Bool {
        if isReady { return true }
        if let starting { return await starting.value }
        let preparation = Task {
            // Hashing the model, Core ML compilation, and the first prediction may take seconds.
            // Keep all three off the actor so a concurrent dictation can immediately fall back.
            worker = await Task.detached(priority: .utility) { try? HexCleanupWorker.start() }.value
            starting = nil
            retryAfter = isReady ? nil : .now() + .seconds(30)
            return isReady
        }
        starting = preparation
        return await preparation.value
    }

    func clean(_ text: String, protectedTerms: [String]) async -> String? {
        guard !Task.isCancelled else { return nil }
        guard let worker else {
            if let retryAfter, DispatchTime.now() >= retryAfter, starting == nil {
                Task { await warmup() }
            }
            return nil
        }
        if !worker.isRunning {
            self.worker = nil
            Task { await warmup() }
            return nil
        }
        do {
            let result = try await worker.clean(text, protectedTerms: protectedTerms)
            return Task.isCancelled ? nil : result
        } catch {
            if self.worker === worker {
                self.worker = nil
                Task { await warmup() }
            }
            return nil
        }
    }
}

private struct HexCleanupRequest: Encodable {
    let id = UUID()
    let asr = "parakeet"
    let casual = false
    let text: String
    let protectedTerms: [String]

    enum CodingKeys: String, CodingKey {
        case id, asr, casual, text
        case protectedTerms = "protected_terms"
    }
}

private struct HexCleanupResponse: Decodable {
    let id: UUID
    let rendered: String
    let trace: [String]
}

private enum HexCleanupError: Error {
    case unavailable, timedOut, invalidResponse
}

/// After the startup probe, only the serial queue owns the two pipe descriptors and performs exchanges.
private final class HexCleanupWorker: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let queue = DispatchQueue(label: "LocalDictation.HexCleanup")
    var isRunning: Bool { process.isRunning }

    private init() {}

    deinit {
        if process.isRunning { process.terminate() }
    }

    static func start() throws -> HexCleanupWorker {
        let worker = HexCleanupWorker()
        let manager = FileManager.default
        guard let executable = Bundle.main.executableURL else { throw HexCleanupError.unavailable }
        let products = executable.deletingLastPathComponent()
        let contents = Bundle.main.bundleURL.pathExtension == "app"
            ? Bundle.main.bundleURL.appendingPathComponent("Contents") : products
        let helper = contents.appendingPathComponent("Helpers/HexCleanupHelper")
        let resources = contents.appendingPathComponent("Resources/HexCleanup")
        guard manager.isExecutableFile(atPath: helper.path) else { throw HexCleanupError.unavailable }
        let models = try compilationDirectory(resources: resources)

        // The eval entry point precedes Hex's GUI, instance lock, settings and logging initialization.
        // Supply the full model path and only this request's terms. No user environment is inherited.
        let process = worker.process
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", "(version 1)(allow default)(deny network*)", helper.path,
                             "dev", "cleanup-eval", "--model-dir", models.path,
                             "--guard-mode", "pure", "--asr", "parakeet"]
        process.currentDirectoryURL = models
        process.environment = ["HOME": models.path, "LANG": "en_US.UTF-8", "PATH": "/usr/bin:/bin",
                               "TMPDIR": manager.temporaryDirectory.path + "/"]
        process.standardInput = worker.input
        process.standardOutput = worker.output
        process.standardError = FileHandle.nullDevice
        let writer = worker.input.fileHandleForWriting.fileDescriptor
        let reader = worker.output.fileHandleForReading.fileDescriptor
        for descriptor in [writer, reader] {
            let flags = fcntl(descriptor, F_GETFL)
            guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
                throw HexCleanupError.unavailable
            }
        }
        // A helper exiting between poll and write must never deliver SIGPIPE to the app.
        guard fcntl(writer, F_SETNOSIGPIPE, 1) == 0 else { throw HexCleanupError.unavailable }
        try process.run()

        let probe = HexCleanupRequest(text: "We can, uh, ship today.", protectedTerms: [])
        guard try worker.exchange(probe, deadline: .now() + .seconds(60)) == "We can ship today." else {
            throw HexCleanupError.invalidResponse
        }
        return worker
    }

    private static func compilationDirectory(resources: URL) throws -> URL {
        // Upstream takes an interprocess install lock and atomically publishes its .mlmodelc beside
        // the source package. Link the signed resources into a writable, versioned cache directory.
        let manager = FileManager.default
        let location = SHA256.hash(data: Data(resources.standardizedFileURL.path.utf8)).prefix(12)
            .map { String(format: "%02x", $0) }.joined()
        let cache = try manager.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let models = cache.appendingPathComponent("com.exgota.LocalDictation/HexCleanup/3.6.0-7fe0c6d2/" + location)
        try manager.createDirectory(at: models, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for name in ["CleanupTaggerV3.mlpackage", "tokenizer.json", "runtime.json"] {
            let source = resources.appendingPathComponent(name)
            let link = models.appendingPathComponent(name)
            guard manager.fileExists(atPath: source.path) else { throw HexCleanupError.unavailable }
            do {
                try manager.createSymbolicLink(atPath: link.path, withDestinationPath: source.path)
            } catch {
                guard (try? manager.destinationOfSymbolicLink(atPath: link.path)) == source.path else { throw error }
            }
        }
        return models
    }

    func clean(_ text: String, protectedTerms: [String]) async throws -> String? {
        let deadline = DispatchTime.now() + .milliseconds(1250) // Upstream has its own one-second inference budget.
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard DispatchTime.now() < deadline else {
                    continuation.resume(returning: nil)
                    return
                }
                do {
                    let request = HexCleanupRequest(text: text, protectedTerms: protectedTerms)
                    continuation.resume(returning: try self.exchange(request, deadline: deadline))
                } catch {
                    // Discard both streams together so a partial response cannot become another request's answer.
                    if self.process.isRunning { self.process.terminate() }
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func exchange(_ request: HexCleanupRequest, deadline: DispatchTime) throws -> String? {
        var message = try JSONEncoder().encode(request)
        message.append(0x0A)
        let writer = input.fileHandleForWriting.fileDescriptor
        try message.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { throw HexCleanupError.invalidResponse }
            var offset = 0
            while offset < bytes.count {
                try wait(for: Int16(POLLOUT), on: writer, until: deadline)
                let count = Darwin.write(writer, base.advanced(by: offset), bytes.count - offset)
                if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard count > 0 else { throw HexCleanupError.unavailable }
                offset += count
            }
        }

        let reader = output.fileHandleForReading.fileDescriptor
        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while response.last != 0x0A {
            try wait(for: Int16(POLLIN), on: reader, until: deadline)
            let count = buffer.withUnsafeMutableBytes { Darwin.read(reader, $0.baseAddress, $0.count) }
            if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard count > 0 else { throw HexCleanupError.unavailable }
            guard response.count + count <= 8 * 1024 * 1024 else { throw HexCleanupError.invalidResponse }
            response.append(contentsOf: buffer.prefix(count))
        }
        let answer = try JSONDecoder().decode(HexCleanupResponse.self, from: response)
        guard answer.id == request.id else { throw HexCleanupError.invalidResponse }
        return answer.trace.isEmpty ? answer.rendered : nil
    }

    private func wait(for event: Int16, on descriptor: Int32, until deadline: DispatchTime) throws {
        var entry = pollfd(fd: descriptor, events: event, revents: 0)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline.uptimeNanoseconds else { throw HexCleanupError.timedOut }
            let remaining = (deadline.uptimeNanoseconds - now + 999_999) / 1_000_000
            let status = Darwin.poll(&entry, 1, Int32(clamping: remaining))
            if status < 0 && errno == EINTR { continue }
            if status == 0 { throw HexCleanupError.timedOut }
            guard status > 0, entry.revents & entry.events != 0 else { throw HexCleanupError.unavailable }
            return
        }
    }
}
