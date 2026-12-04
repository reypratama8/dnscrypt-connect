import Darwin
import Foundation
import Security
import SystemConfiguration

struct ClientError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct NetworkService: Identifiable {
    let id: String
    let name: String
}

struct DNSBackup: Codable {
    let serviceID: String
    let serviceName: String
    let servers: [String]?
}

enum NetworkDNS {
    static let loopback = ["127.0.0.1"]
    private static let key = kSCPropNetDNSServerAddresses as String

    private static var journal: URL {
        ResolverCatalog.folder.appending(path: "dns-backup.json", directoryHint: .notDirectory)
    }

    static func backup() throws -> DNSBackup? {
        do {
            return try JSONDecoder().decode(DNSBackup.self, from: Data(contentsOf: journal))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    static func services() throws -> [NetworkService] {
        let preferences = try readPreferences()
        guard let set = SCNetworkSetCopyCurrent(preferences),
              let all = SCNetworkSetCopyServices(set) as? [SCNetworkService] else {
            throw ClientError("macOS did not return the current network location.")
        }
        let primary = primaryService
        return all.compactMap { service -> NetworkService? in
            guard SCNetworkServiceGetEnabled(service),
                  SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeDNS) != nil,
                  let id = SCNetworkServiceGetServiceID(service) as String?,
                  let name = SCNetworkServiceGetName(service) as String? else { return nil }
            return NetworkService(id: id, name: name)
        }.sorted { lhs, rhs in
            if lhs.id == primary { return rhs.id != primary }
            if rhs.id == primary { return false }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    static var primaryService: String? {
        for family in ["IPv4", "IPv6"] {
            let key = "State:/Network/Global/\(family)" as CFString
            let state = SCDynamicStoreCopyValue(nil, key) as? [String: Any]
            if let id = state?["PrimaryService"] as? String { return id }
        }
        return nil
    }

    static func addresses(for id: String) throws -> [String]? {
        let preferences = try readPreferences()
        guard let service = SCNetworkServiceCopy(preferences, id as CFString) else { return nil }
        let (_, configuration) = try dnsSettings(service)
        return configuration[key] as? [String]
    }

    static func automaticAddresses(for id: String) -> [String] {
        let keyPath = "State:/Network/Service/\(id)/DNS" as CFString
        let state = SCDynamicStoreCopyValue(nil, keyPath) as? [String: Any]
        return state?[key] as? [String] ?? []
    }

    @MainActor
    static func connect(_ selected: NetworkService) throws {
        try modify { preferences in
            guard try backup() == nil else {
                throw ClientError("Restore the previous DNS settings before connecting a service.")
            }
            let service = try currentService(selected, in: preferences)
            let (dns, configuration) = try dnsSettings(service)
            let oldServers = configuration[key] as? [String]
            guard oldServers?.contains(loopback[0]) != true else {
                throw ClientError("This service already uses 127.0.0.1. Remove it in System Settings before connecting.")
            }
            let saved = DNSBackup(serviceID: selected.id, serviceName: selected.name, servers: oldServers)
            try PrivateState.prepare()
            try JSONEncoder().encode(saved).write(to: journal, options: .atomic)
            guard chmod(journal.path, 0o600) == 0 else {
                throw ClientError("The previous DNS settings could not be saved privately.")
            }
            try write(loopback, dns: dns, configuration: configuration, preferences: preferences)
        }
    }

    @MainActor
    static func configureDisconnected(_ selected: NetworkService, addresses: [String]?) throws {
        try modify { preferences in
            guard try backup() == nil else {
                throw ClientError("Disconnect before changing the network service’s unencrypted DNS.")
            }
            let service = try currentService(selected, in: preferences)
            let (dns, configuration) = try dnsSettings(service)
            guard (configuration[key] as? [String])?.contains(loopback[0]) != true else {
                throw ClientError("This service already uses the local proxy. Disconnect it before changing DNS.")
            }
            try write(addresses, dns: dns, configuration: configuration, preferences: preferences)
        }
    }

    @MainActor
    static func restore(use override: DisconnectedDNS = .restore, custom: [String] = []) throws -> String {
        var result = "Previous DNS settings restored."
        try modify { preferences in
            guard let backup = try backup() else { return }
            if let service = SCNetworkServiceCopy(preferences, backup.serviceID as CFString) {
                let (dns, configuration) = try dnsSettings(service)
                let current = configuration[key] as? [String]
                let replacement = switch override {
                    case .restore: backup.servers
                    case .automatic: nil as [String]?
                    case .custom: custom
                }
                if current == loopback {
                    try write(replacement, dns: dns, configuration: configuration, preferences: preferences)
                    if override != .restore { result = "Set DNS to \(override.rawValue) for \(backup.serviceName)." }
                } else if current == replacement || current == backup.servers {
                    guard SCPreferencesApplyChanges(preferences) else { throw systemError("Apply DNS settings") }
                } else {
                    result = "Kept the DNS settings currently configured for \(backup.serviceName)."
                }
            }
            try FileManager.default.removeItem(at: journal)
        }
        return result
    }

    static func hasLoopbackUsers() throws -> Bool {
        let preferences = try readPreferences()
        guard let services = SCNetworkServiceCopyAll(preferences) as? [SCNetworkService] else {
            throw systemError("Read network services")
        }
        return services.contains { service in
            guard let dns = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeDNS) else { return false }
            let config = SCNetworkProtocolGetConfiguration(dns) as? [String: Any]
            return (config?[key] as? [String])?.contains(loopback[0]) == true
        }
    }

    private static func currentService(_ selected: NetworkService, in preferences: SCPreferences) throws -> SCNetworkService {
        guard let set = SCNetworkSetCopyCurrent(preferences),
              let services = SCNetworkSetCopyServices(set) as? [SCNetworkService],
              let service = services.first(where: {
                  (SCNetworkServiceGetServiceID($0) as String?) == selected.id
              }), SCNetworkServiceGetEnabled(service) else {
            throw ClientError("The selected network service is no longer available in this location.")
        }
        return service
    }

    private static func readPreferences() throws -> SCPreferences {
        guard let preferences = SCPreferencesCreate(nil, "DNSCrypt Connect" as CFString, nil) else {
            throw systemError("Read network settings")
        }
        return preferences
    }

    private static func dnsSettings(_ service: SCNetworkService) throws -> (SCNetworkProtocol, [String: Any]) {
        guard let dns = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeDNS),
              SCNetworkProtocolGetEnabled(dns) else {
            throw ClientError("DNS settings are unavailable for this network service.")
        }
        return (dns, SCNetworkProtocolGetConfiguration(dns) as? [String: Any] ?? [:])
    }

    @MainActor
    private static func modify(_ body: (SCPreferences) throws -> Void) throws {
        let authorization = try NetworkAuthorization.reference()
        guard let preferences = SCPreferencesCreateWithAuthorization(nil, "DNSCrypt Connect" as CFString,
                                                                       nil, authorization) else {
            throw systemError("Authorize network settings")
        }
        guard SCPreferencesLock(preferences, false) else { throw systemError("Open network settings for editing") }
        defer { SCPreferencesUnlock(preferences) }
        try body(preferences)
    }

    private static func write(_ servers: [String]?, dns: SCNetworkProtocol,
                              configuration: [String: Any], preferences: SCPreferences) throws {
        var updated = configuration
        updated[key] = servers
        guard SCNetworkProtocolSetConfiguration(dns, updated as CFDictionary),
              SCPreferencesCommitChanges(preferences) else { throw systemError("Save DNS settings") }
        guard SCPreferencesApplyChanges(preferences) else { throw systemError("Apply DNS settings") }
    }

    private static func systemError(_ action: String) -> ClientError {
        ClientError("\(action) failed (macOS error \(SCError())).")
    }
}

// Only an in-process Authorization Services reference is held. macOS still enforces its own rules.
@MainActor
private enum NetworkAuthorization {
    private static var cached: AuthorizationRef?
    private static var expiry: Task<Void, Never>?

    static func reference() throws -> AuthorizationRef {
        if let cached { return cached }
        var reference: AuthorizationRef?
        let result = AuthorizationCreate(nil, nil, [], &reference)
        guard result == errAuthorizationSuccess, let reference else {
            throw ClientError("macOS could not authorize the network change (\(result)).")
        }
        cached = reference
        expiry = Task {
            do { try await Task.sleep(for: .seconds(300)) } catch { return }
            if let cached { AuthorizationFree(cached, []) }
            cached = nil
            expiry = nil
        }
        return reference
    }
}
