import Darwin
import Foundation

enum PrivateState {
    static func prepare() throws {
        let folder = ResolverCatalog.folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ClientError("The app data folder cannot be opened safely.") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), fchmod(fd, 0o700) == 0 else {
            throw ClientError("macOS could not secure the app data folder.")
        }
    }
}
