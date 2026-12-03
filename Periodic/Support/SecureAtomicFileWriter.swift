import Darwin
import Foundation

enum SecureAtomicFileWriter {
    static func write(
        _ data: Data,
        to destinationURL: URL,
        createsParentDirectory: Bool = false
    ) throws {
        try write(
            data,
            to: destinationURL,
            createsParentDirectory: createsParentDirectory,
            synchronizeDirectory: syncDirectory
        )
    }

    static func write(
        _ data: Data,
        to destinationURL: URL,
        createsParentDirectory: Bool = false,
        synchronizeDirectory: (URL) throws -> Void
    ) throws {
        let directoryURL = destinationURL.deletingLastPathComponent()
        if createsParentDirectory {
            try FileManager.default.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: directoryURL.path
            )
        }

        let temporaryURL = directoryURL
            .appending(path: ".\(destinationURL.lastPathComponent).\(UUID().uuidString).tmp")
        var descriptor: Int32 = temporaryURL.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, S_IRUSR | S_IWUSR)
        }
        guard descriptor >= 0 else { throw currentPOSIXError() }

        var didCommit = false
        defer {
            if descriptor >= 0 { Darwin.close(descriptor) }
            if !didCommit { try? FileManager.default.removeItem(at: temporaryURL) }
        }

        guard Darwin.fchmod(descriptor, S_IRUSR | S_IWUSR) == 0 else {
            throw currentPOSIXError()
        }
        try writeAll(data, to: descriptor)
        guard Darwin.fsync(descriptor) == 0 else { throw currentPOSIXError() }
        guard Darwin.close(descriptor) == 0 else { throw currentPOSIXError() }
        descriptor = -1

        try verifyOwnerOnlyPermissions(at: temporaryURL)
        let renameResult: Int32 = temporaryURL.withUnsafeFileSystemRepresentation { sourcePath in
            destinationURL.withUnsafeFileSystemRepresentation { destinationPath in
                guard let sourcePath, let destinationPath else { return Int32(-1) }
                return Darwin.rename(sourcePath, destinationPath)
            }
        }
        guard renameResult == 0 else { throw currentPOSIXError() }
        didCommit = true

        try synchronizeDirectory(directoryURL)
    }

    static func verifyOwnerOnlyPermissions(at url: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let permissions = attributes[.posixPermissions] as? NSNumber,
              permissions.intValue & 0o777 == 0o600 else {
            throw CocoaError(.fileWriteNoPermission)
        }
    }

    private static func writeAll(_ data: Data, to descriptor: Int32) throws {
        try data.withUnsafeBytes { bytes in
            guard let baseAddress = bytes.baseAddress else { return }
            var written = 0
            while written < bytes.count {
                let result = Darwin.write(
                    descriptor,
                    baseAddress.advanced(by: written),
                    bytes.count - written
                )
                guard result > 0 else { throw currentPOSIXError() }
                written += result
            }
        }
    }

    private static func syncDirectory(_ directoryURL: URL) throws {
        let descriptor: Int32 = directoryURL.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return Darwin.open(path, O_RDONLY | O_CLOEXEC)
        }
        guard descriptor >= 0 else { throw currentPOSIXError() }
        guard Darwin.fsync(descriptor) == 0 else {
            let error = currentPOSIXError()
            Darwin.close(descriptor)
            throw error
        }
        guard Darwin.close(descriptor) == 0 else { throw currentPOSIXError() }
    }

    private static func currentPOSIXError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
