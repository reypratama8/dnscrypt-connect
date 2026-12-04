import Foundation

enum ResolverKind: String, Codable, CaseIterable, Sendable {
    case dnscrypt = "DNSCrypt"
    case doh = "DoH"
    case odoh = "oDoH target"
    case dnscryptRelay = "DNSCrypt relay"
    case odohRelay = "oDoH relay"

    var title: String {
        switch self {
        case .odoh: "Oblivious DoH"
        case .odohRelay: "Oblivious DoH relay"
        default: rawValue
        }
    }
}

struct Resolver: Decodable, Identifiable, Sendable {
    let name: String
    let proto: ResolverKind
    let ipv6: Bool
    let addrs: [String]?
    let ports: [Int]?
    let dnssec: Bool?
    let nolog: Bool?
    let nofilter: Bool?
    let description: String
    let stamp: String

    var id: String { name }

    var providerURL: URL? {
        guard let range = description.range(of: #"https?://[^\s<>"]+"#, options: .regularExpression) else { return nil }
        guard let url = URL(string: String(description[range]).trimmingCharacters(in: CharacterSet(charactersIn: ".,);"))),
              url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else { return nil }
        return url
    }

    var relayKind: ResolverKind? {
        switch proto {
        case .dnscrypt: .dnscryptRelay
        case .odoh: .odohRelay
        default: nil
        }
    }
}

struct ResolverCatalog: Sendable {
    static let automatic = "Automatic · Quad9 Secure"
    static let preferred = ["quad9-dnscrypt-ip4-filter-pri", "quad9-doh-ip4-port443-filter-pri"]
    static let folder = URL.applicationSupportDirectory.appending(path: "DNSCrypt Connect", directoryHint: .isDirectory)
    private static var pointer: URL { folder.appending(path: "signed-catalog") }
    private static let sources = ["public-resolvers", "relays", "odoh-servers", "odoh-relays"]
    let entries: [Resolver]

    var servers: [Resolver] { entries.filter { $0.proto != .dnscryptRelay && $0.proto != .odohRelay } }

    func entry(_ name: String) -> Resolver? {
        entries.first { $0.name == name }
    }

    static func load() -> Self {
        if let snapshot = activeSnapshot(), let verified = try? verify(snapshot: snapshot) { return verified }
        return Self(entries: [
            Resolver(name: preferred[0], proto: .dnscrypt, ipv6: false, addrs: ["9.9.9.9"],
                     ports: [8443], dnssec: true, nolog: true, nofilter: false,
                     description: "Quad9 Secure over DNSCrypt.",
                     stamp: "sdns://AQMAAAAAAAAADDkuOS45Ljk6ODQ0MyBnyEe4yHWM0SAkVUO-dWdG3zTfHYTAC4xHA2jfgh2GPhkyLmRuc2NyeXB0LWNlcnQucXVhZDkubmV0"),
            Resolver(name: preferred[1], proto: .doh, ipv6: false, addrs: ["9.9.9.9"],
                     ports: [443], dnssec: true, nolog: true, nofilter: false,
                     description: "Quad9 Secure over DNS over HTTPS.",
                     stamp: "sdns://AgMAAAAAAAAABzkuOS45LjkgsBkgdEu7dsmrBT4B4Ht-BQ5HPSD3n3vqQ1-v5DydJC8SZG5zOS5xdWFkOS5uZXQ6NDQzCi9kbnMtcXVlcnk")
        ])
    }

    var needsInitialDownload: Bool { entries.count == Self.preferred.count }

    static func update() throws -> Self {
        let temporary = try TemporaryFolder()
        let catalog = try runCatalog(in: temporary.url, fetch: true)
        try PrivateState.prepare()
        let previous = activeSnapshot()
        let id = UUID().uuidString
        let snapshot = folder.appending(path: "catalog-\(id)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            try copySources(from: temporary.url, to: snapshot)
            try Data(id.utf8).write(to: pointer, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: snapshot)
            throw error
        }
        if let previous { try? FileManager.default.removeItem(at: previous) }
        return catalog
    }

    private static func activeSnapshot() -> URL? {
        guard let id = try? String(contentsOf: pointer, encoding: .utf8),
              UUID(uuidString: id)?.uuidString == id else { return nil }
        return folder.appending(path: "catalog-\(id)", directoryHint: .isDirectory)
    }

    private static func verify(snapshot: URL) throws -> Self {
        let temporary = try TemporaryFolder()
        try copySources(from: snapshot, to: temporary.url)
        return try runCatalog(in: temporary.url, fetch: false)
    }

    private static func copySources(from input: URL, to output: URL) throws {
        for name in sources {
            for suffix in ["md", "md.minisig"] {
                let entry = "\(name).\(suffix)"
                try FileManager.default.copyItem(at: input.appending(path: entry), to: output.appending(path: entry))
            }
        }
    }

    private static func runCatalog(in directory: URL, fetch: Bool) throws -> Self {
        guard let template = Bundle.main.url(forResource: "Catalog", withExtension: "toml") else {
            throw ClientError("The resolver source configuration is missing.")
        }
        let config = directory.appending(path: "Catalog.toml")
        let text = try String(contentsOf: template, encoding: .utf8)
        let settings = fetch ? text : text.components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("urls = ") }.joined(separator: "\n")
        try settings.write(to: config, atomically: true, encoding: .utf8)
        let data = try ProxyCommand.run(["-list-all", "-include-relays", "-json", "-config", config.path],
                                        in: directory, timeout: fetch ? 40 : 5)
        return try decode(data)
    }

    private static func decode(_ data: Data) throws -> Self {
        let entries = try JSONDecoder().decode([Resolver].self, from: data)
        let types = Set(entries.map(\.proto))
        guard types.isSuperset(of: ResolverKind.allCases), entries.count >= 100,
              Set(entries.map(\.id)).count == entries.count else {
            throw ClientError("The signed resolver catalog is incomplete.")
        }
        return Self(entries: entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
    }
}

final class TemporaryFolder {
    let url = URL.temporaryDirectory.appending(path: "dnscrypt-connect-\(UUID().uuidString)", directoryHint: .isDirectory)

    init() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

enum ProxyCommand {
    static func run(_ arguments: [String], in folder: URL, timeout: Int) throws -> Data {
        let stdout = folder.appending(path: "stdout")
        let stderr = folder.appending(path: "stderr")
        _ = FileManager.default.createFile(atPath: stdout.path, contents: nil)
        _ = FileManager.default.createFile(atPath: stderr.path, contents: nil)
        let out = try FileHandle(forWritingTo: stdout)
        let err = try FileHandle(forWritingTo: stderr)
        defer { try? out.close(); try? err.close() }

        let process = Process()
        process.executableURL = Bundle.main.executableURL?.deletingLastPathComponent()
            .appending(path: "dnscrypt-proxy")
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let deadline = Date().addingTimeInterval(TimeInterval(timeout))
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning {
            process.terminate()
            throw ClientError("The proxy command timed out.")
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let output = String(decoding: try Data(contentsOf: stderr).suffix(4096), as: UTF8.self)
            let line = output.split(separator: "\n").last.map(String.init)
            throw ClientError(line ?? "The proxy command failed (\(process.terminationStatus)).")
        }
        return try Data(contentsOf: stdout)
    }
}
