import Darwin
import Foundation

/// Ad-hoc signatures change on every rebuild. This private directory survives app replacement.
struct DeviceRepairCredentials: Sendable {
    let directory: URL

    private func openDirectory(create: Bool) throws -> Int32? {
        if create {
            try FileManager.default.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
            if mkdir(directory.path, 0o700) != 0 && errno != EEXIST { throw POSIXError(.EACCES) }
        }
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 && !create && errno == ENOENT { return nil }
        guard fd >= 0 else { throw POSIXError(.EACCES) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o777 == 0o700 else {
            close(fd)
            throw POSIXError(.EACCES)
        }
        if create {
            do { try excludeFromBackup(directory) } catch { close(fd); throw error }
        }
        return fd
    }

    private func excludeFromBackup(_ location: URL) throws {
        var url = location, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    func key(for provider: RepairCredentialAccount) throws -> String? {
        guard let directoryFD = try openDirectory(create: false) else { return nil }
        defer { close(directoryFD) }
        let fd = openat(directoryFD, provider.fileName, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw POSIXError(.EACCES) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o777 == 0o600, info.st_nlink == 1 else { throw POSIXError(.EACCES) }
        let data = try handle.readToEnd() ?? Data()
        guard let key = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
        return key
    }

    func save(_ key: String, for provider: RepairCredentialAccount) throws {
        guard let directoryFD = try openDirectory(create: true) else { throw POSIXError(.ENOENT) }
        defer { close(directoryFD) }
        let temporary = UUID().uuidString
        let fd = openat(directoryFD, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.EACCES) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { unlinkat(directoryFD, temporary, 0) }
        try excludeFromBackup(directory.appendingPathComponent(temporary))
        try handle.write(contentsOf: Data(key.utf8))
        try handle.synchronize()
        try handle.close()
        guard renameat(directoryFD, temporary, directoryFD, provider.fileName) == 0 else { throw POSIXError(.EIO) }
    }

    func remove(for provider: RepairCredentialAccount) throws {
        guard let fd = try openDirectory(create: false) else { return }
        defer { close(fd) }
        guard unlinkat(fd, provider.fileName, 0) == 0 || errno == ENOENT else { throw POSIXError(.EACCES) }
    }
}
