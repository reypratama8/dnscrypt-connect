import Foundation
import ServiceManagement

enum Proxy {
    private static let daemonPlist = "org.dnscrypt.connect.secure.plist"
    @MainActor private static let legacy = [
        SMAppService.daemon(plistName: "org.dnscrypt.connect.profile.plist"),
        SMAppService.daemon(plistName: "org.dnscrypt.connect.proxy.plist")
    ]
    @MainActor static let service = SMAppService.daemon(plistName: daemonPlist)
    static let installPath = "/Applications/DNSCrypt Connect.app"

    static var installed: Bool {
        Bundle.main.bundleURL.resolvingSymlinksInPath().path == installPath
    }

    @MainActor
    static func removeLegacyService() async throws {
        for service in legacy where service.status == .enabled || service.status == .requiresApproval {
            guard try !NetworkDNS.hasLoopbackUsers() else {
                throw ClientError("Restore the network service’s previous DNS before upgrading the background proxy.")
            }
            try await service.unregister()
        }
    }

    static func needsRegistration(_ status: SMAppService.Status) -> Bool {
        // macOS can return .notFound until the daemon has a registration record.
        status == .notRegistered || status == .notFound
    }

    static func validateDaemonBundle() throws {
        let contents = Bundle.main.bundleURL.appending(path: "Contents")
        let daemon = contents.appending(path: "Library/LaunchDaemons/\(daemonPlist)")
        let executable = contents.appending(path: "MacOS/dnscrypt-proxy")
        guard FileManager.default.isReadableFile(atPath: daemon.path),
              FileManager.default.isExecutableFile(atPath: executable.path),
              FileManager.default.isExecutableFile(atPath: contents.appending(path: "MacOS/ProxyLauncher").path) else {
            throw ClientError("The app bundle is missing its background service files. Replace it with a fresh copy.")
        }
    }

    static func probe(port: Int = 53) -> Bool {
        ["example.com.", "example.net.", "iana.org."].contains { domain in
            query(port: port, tcp: false, domain: domain) && query(port: port, tcp: true, domain: domain)
        }
    }

    static func responds(port: Int = 53) -> Bool {
        query(port: port, tcp: false, domain: "example.com.") || query(port: port, tcp: true, domain: "example.com.")
    }

    private static func query(port: Int, tcp: Bool, domain: String) -> Bool {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/dig")
        process.arguments = ["@127.0.0.1", "-p", String(port), domain, "A",
                             "+time=2", "+tries=1", "+noall", "+answer",
                             tcp ? "+tcp" : "+notcp"] + (tcp ? [] : ["+ignore"])
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let response = String(decoding: data, as: UTF8.self)
        return process.terminationStatus == 0 && response.split(separator: "\n").contains {
            let fields = $0.split(whereSeparator: \.isWhitespace)
            return fields.count == 5 && fields[0] == domain && fields[3] == "A"
        }
    }
}
