import Darwin
import Foundation

enum ProfileStore {
    static let folder = URL(fileURLWithPath: "/Library/Application Support/DNSCrypt Connect", isDirectory: true)
    static let logs = folder.appending(path: "logs", directoryHint: .isDirectory)
    private static let settings = folder.appending(path: "settings", directoryHint: .isDirectory)
    private static let legacyLink = folder.appending(path: "current")
    private static let privateMode: mode_t = 0o750

    static var legacyNeedsMigration: Bool {
        var info = stat()
        return lstat(legacyLink.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK && (info.st_mode & 0o007) == 0
    }

    static func read() throws -> ProxyProfile {
        let active = try generation(at: settings.appending(path: "current"), prefix: "settings/generation-")
            ?? (legacyNeedsMigration ? nil : generation(at: legacyLink, prefix: "profiles/"))
        guard let active else { return ProxyProfile() }
        let data = try Data(contentsOf: active.appending(path: "preferences.json"))
        return try JSONDecoder().decode(ProxyProfile.self, from: data)
    }

    static func apply(_ profile: ProxyProfile, catalog: ResolverCatalog) throws {
        let files = try profile.makeFiles(catalog: catalog)
        try prepareSettings()
        let generationName = "generation-\(UUID().uuidString)"
        let stage = settings.appending(path: generationName, directoryHint: .isDirectory)
        let link = settings.appending(path: "pending-\(UUID().uuidString)")
        let current = settings.appending(path: "current")
        let previous = try generation(at: current, prefix: "settings/generation-")
        let owner = getuid()
        let group = try nobodyGroup()
        var published = false
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: NSNumber(value: privateMode)])
        defer {
            try? FileManager.default.removeItem(at: link)
            if !published { try? FileManager.default.removeItem(at: stage) }
        }
        try checkDirectory(stage, owner: owner, group: group)
        for (name, bytes) in files {
            let target = stage.appending(path: name)
            try bytes.write(to: target, options: .withoutOverwriting)
            let mode: mode_t = name == "preferences.json" ? 0o600 : 0o640
            guard chmod(target.path, mode) == 0 else { throw POSIXError(.EACCES) }
            var info = stat()
            guard lstat(target.path, &info) == 0, info.st_uid == owner, info.st_gid == group else {
                throw ClientError("The system could not secure the generated proxy settings.")
            }
        }
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "settings/\(generationName)")
        guard rename(link.path, current.path) == 0 else {
            throw ClientError("macOS could not activate the new proxy profile.")
        }
        published = true
        if let previous { try? FileManager.default.removeItem(at: previous) }
    }

    static func prepareSettings() throws {
        let owner = getuid()
        let group = try nobodyGroup()
        var info = stat()
        let exists = lstat(settings.path, &info) == 0
        if !exists && errno != ENOENT { throw ClientError("The proxy settings folder cannot be accessed.") }
        if !exists || legacyNeedsMigration {
            try authorize("""
            set -eu
            root=\(quote(folder.path))
            if [ -L "$root" ]; then exit 1; fi
            if [ -e "$root" ] && [ "$(/usr/bin/stat -f %u "$root")" != 0 ]; then exit 1; fi
            /usr/bin/install -d -m 755 -o root -g wheel "$root"
            if [ ! -e "$root/settings" ] && [ ! -L "$root/settings" ]; then
                /usr/bin/install -d -m 750 -o \(owner) -g nobody "$root/settings"
            fi
            if [ ! -e "$root/logs" ] && [ ! -L "$root/logs" ]; then
                /usr/bin/install -d -m 750 -o nobody -g admin "$root/logs"
            fi
            if [ -L "$root/current" ]; then
                /bin/chmod -h 755 "$root/current"
            fi
            """)
        }
        try checkDirectory(settings, owner: owner, group: group)
    }

    private static func checkDirectory(_ directory: URL, owner: uid_t, group: gid_t) throws {
        var info = stat()
        guard lstat(directory.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_uid == owner, info.st_gid == group, (info.st_mode & 0o777) == privateMode else {
            throw ClientError("The profile folder has unexpected ownership or permissions.")
        }
    }

    private static func nobodyGroup() throws -> gid_t {
        guard let entry = getgrnam("nobody"), entry.pointee.gr_gid != 0 else {
            throw ClientError("macOS could not find the unprivileged proxy account.")
        }
        return entry.pointee.gr_gid
    }

    private static func generation(at link: URL, prefix: String) throws -> URL? {
        let destination: String
        do {
            destination = try FileManager.default.destinationOfSymbolicLink(atPath: link.path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
        guard destination.hasPrefix(prefix),
              let id = UUID(uuidString: String(destination.dropFirst(prefix.count))),
              prefix + id.uuidString == destination else {
            throw ClientError("The saved DNS proxy profile pointer is invalid.")
        }
        return folder.appending(path: destination, directoryHint: .isDirectory)
    }

    static func remove() throws {
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try authorize("""
        set -eu
        root=\(quote(folder.path))
        if [ -L "$root" ] || [ "$(/usr/bin/stat -f %u "$root")" != 0 ]; then exit 1; fi
        /bin/rm -rf "$root"
        """)
    }

    static func logText(_ filename: String) throws -> String {
        guard ["queries.log", "blocked-names.log", "blocked-ips.log"].contains(filename) else {
            throw ClientError("Unknown DNS log.")
        }
        let file = logs.appending(path: filename)
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return "" }
        guard fd >= 0 else { throw ClientError("The DNS log cannot be opened safely.") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_nlink == 1, info.st_uid == getpwnam("nobody")?.pointee.pw_uid else {
            throw ClientError("The DNS log has unexpected ownership or file type.")
        }
        do {
            let size = try handle.seekToEnd()
            try handle.seek(toOffset: size > 128_000 ? size - 128_000 : 0)
            let bytes = try handle.read(upToCount: 128_000) ?? Data()
            let text = String(decoding: bytes, as: UTF8.self)
            if size > 128_000, let newline = text.firstIndex(of: "\n") {
                return String(text[text.index(after: newline)...])
            }
            return text
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return ""
        }
    }

    static func validate(_ profile: ProxyProfile, catalog: ResolverCatalog) throws {
        let folder = try TemporaryFolder()
        let port = Int.random(in: 49_152...65_535)
        for (name, data) in try profile.makeFiles(catalog: catalog, testPort: port) {
            try data.write(to: folder.url.appending(path: name))
        }
        let config = folder.url.appending(path: "dnscrypt-proxy.toml")
        _ = try ProxyCommand.run(["-check", "-config", config.path], in: folder.url, timeout: 15)

        let log = folder.url.appending(path: "probe.log")
        _ = FileManager.default.createFile(atPath: log.path, contents: nil)
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        let process = Process()
        process.executableURL = Bundle.main.executableURL?.deletingLastPathComponent()
            .appending(path: "dnscrypt-proxy")
        process.arguments = ["-config", config.path]
        process.standardOutput = output
        process.standardError = output
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        for _ in 0..<2 where process.isRunning {
            if Proxy.probe(port: port) { return }
        }
        let text = String(decoding: try Data(contentsOf: log).suffix(8_000), as: UTF8.self)
        let diagnostic = text.split(separator: "\n").last { $0.contains("[FATAL]") || $0.contains("[ERROR]") }
        throw ClientError(diagnostic.map(String.init) ?? "The new resolver or relay did not answer the test queries.")
    }

    private static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func authorize(_ script: String) throws {
        let task = Process()
        let output = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", "on run argv",
                          "-e", "do shell script (item 1 of argv) with administrator privileges",
                          "-e", "end run", script]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = output
        try task.run()
        let errors = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else {
            let detail = String(decoding: errors, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if detail.contains("(-128)") { throw ClientError("Administrator authorization was canceled.") }
            throw ClientError(detail.isEmpty ? "macOS could not save the proxy configuration." : detail)
        }
    }
}
