import Darwin
import Foundation

enum DisconnectedDNS: String, Codable, CaseIterable, Sendable {
    case restore = "Restore previous settings"
    case automatic = "Automatic (DHCP)"
    case custom = "Custom DNS servers"
}

struct ProxyProfile: Codable, Equatable, Sendable {
    var resolver = ResolverCatalog.automatic
    var relay = ""
    var blockIPv6 = false
    var http3 = false
    var allowPlainBootstrap: Bool?
    var disconnectedDNS = DisconnectedDNS.restore
    var fallbackServers = ""
    var logQueries = false
    var logBlocked = false
    var blockedNames = ""
    var blockedIPs = ""
    var forwarding = ""

    func customFallback() throws -> [String] {
        let addresses = fallbackServers.split { $0.isWhitespace || $0 == "," }.map(String.init)
        guard !addresses.isEmpty, addresses.count <= 8, addresses.allSatisfy({ address in
            DNSAddress.isIP(address) && !DNSAddress.isLoopback(address)
        }) else {
            throw ClientError("Enter one to eight IPv4 or IPv6 DNS server addresses. Use Automatic for DHCP.")
        }
        return addresses
    }

    func makeFiles(catalog: ResolverCatalog, testPort: Int? = nil) throws -> [String: Data] {
        if disconnectedDNS == .custom { _ = try customFallback() }
        let servers: [Resolver]
        if resolver == ResolverCatalog.automatic {
            servers = ResolverCatalog.preferred.compactMap(catalog.entry)
            guard servers.count == ResolverCatalog.preferred.count else {
                throw ClientError("The catalog no longer offers both automatic Quad9 endpoints. Choose a resolver.")
            }
        } else {
            guard let server = catalog.servers.first(where: { $0.id == resolver }) else {
                throw ClientError("Choose a resolver from the official catalog.")
            }
            servers = [server]
        }

        var route: Resolver?
        if servers.count == 1, let server = servers.first, !relay.isEmpty {
            guard let relayEntry = catalog.entry(relay), relayEntry.proto == server.relayKind else {
                throw ClientError("Choose a relay that supports the selected resolver protocol.")
            }
            route = relayEntry
        }
        if servers.contains(where: { $0.proto == .odoh }) && route == nil {
            throw ClientError("Choose an Oblivious DoH relay for this resolver.")
        }

        let forwardRules = try normalizeForwarding()
        let names = try ruleFileText(blockedNames, label: "Blocked domains")
        let ips = try ruleFileText(blockedIPs, label: "Blocked IP addresses")
        let logDirectory = ProfileStore.logs.path
        let bootstrap = (servers + [route].compactMap { $0 }).contains { resolver in
            resolver.proto == .odohRelay || !(resolver.addrs ?? []).contains(where: DNSAddress.isIP)
        } || forwardRules.contains("$BOOTSTRAP")
        if bootstrap && allowPlainBootstrap != true {
            throw ClientError("This resolver, relay, or forwarding rule requires ordinary DNS for bootstrap. Choose an IP-based resolver or enable Allow plain DNS bootstrap in Advanced.")
        }
        let bootstrapAddresses = bootstrap ? "['9.9.9.9:53', '149.112.112.112:53']" : "[]"
        var config = """
        listen_addresses = ['127.0.0.1:\(testPort ?? 53)']
        server_names = [\(try servers.map { try token($0.id) }.joined(separator: ", "))]
        \(testPort == nil ? "user_name = 'nobody'" : "")
        ipv4_servers = true
        ipv6_servers = \(servers.contains(where: \.ipv6) || route?.ipv6 == true)
        dnscrypt_servers = true
        doh_servers = true
        odoh_servers = \(servers.contains { $0.proto == .odoh })
        ignore_system_dns = true
        bootstrap_resolvers = \(bootstrapAddresses)
        netprobe_timeout = 0
        timeout = 5000
        cache = true
        use_syslog = \(testPort == nil)
        log_level = 3
        block_unqualified = true
        block_undelegated = true
        block_ipv6 = \(blockIPv6)
        http3 = \(http3)
        log_files_max_size = 5
        log_files_max_backups = 2
        log_files_max_age = 7

        """
        var files: [String: Data] = [:]
        if !forwardRules.isEmpty {
            config += "\nforwarding_rules = 'forwarding.txt'\n"
            files["forwarding.txt"] = Data(forwardRules.utf8)
        }
        if !names.isEmpty {
            config += "\n[blocked_names]\nblocked_names_file = 'blocked-names.txt'\n"
            if logBlocked && testPort == nil { config += "log_file = '\(logDirectory)/blocked-names.log'\n" }
            files["blocked-names.txt"] = Data(names.utf8)
        }
        if !ips.isEmpty {
            config += "\n[blocked_ips]\nblocked_ips_file = 'blocked-ips.txt'\n"
            if logBlocked && testPort == nil { config += "log_file = '\(logDirectory)/blocked-ips.log'\n" }
            files["blocked-ips.txt"] = Data(ips.utf8)
        }
        if logQueries && testPort == nil {
            config += "\n[query_log]\nfile = '\(logDirectory)/queries.log'\nformat = 'tsv'\n"
        }
        if let route, let server = servers.first {
            config += "\n[anonymized_dns]\nroutes = [{server_name = \(try token(server.id)), via = [\(try token(route.id))]}]\n"
            config += "skip_incompatible = true\ndirect_cert_fallback = false\n"
        }
        for resolver in servers + [route].compactMap({ $0 }) {
            config += "\n[static.\(try token(resolver.id))]\nstamp = \(try token(resolver.stamp))\n"
        }
        files["dnscrypt-proxy.toml"] = Data(config.utf8)
        files["preferences.json"] = try JSONEncoder().encode(self)
        return files
    }

    private func normalizeForwarding() throws -> String {
        let plain = try ruleFileText(forwarding, label: "Domain forwarding")
        return try plain.split(whereSeparator: \.isNewline).enumerated().compactMap { index, raw -> String? in
            let text = raw.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("#") || text.isEmpty { return nil }
            let fields = text.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            let domain = fields.first.map(String.init) ?? ""
            guard fields.count == 2, domain.count <= 253,
                  domain.range(of: #"^[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*\.?$"#, options: .regularExpression) != nil else {
                throw ClientError("Forwarding line \(index + 1) needs a domain and a DNS server.")
            }
            let destinations = fields[1].split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard destinations.allSatisfy({ DNSAddress.isForwardDestination($0) }) else {
                throw ClientError("Forwarding line \(index + 1) contains an invalid DNS address or port.")
            }
            return "\(domain) \(destinations.joined(separator: ","))"
        }.joined(separator: "\n")
    }

    private func ruleFileText(_ text: String, label: String) throws -> String {
        guard text.utf8.count <= 12_000, !text.contains("\0") else {
            throw ClientError("\(label) must be plain text, up to 12 KB.")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func token(_ value: String) throws -> String {
        guard !value.isEmpty, value.utf8.count <= 2_048,
              value.range(of: #"^[A-Za-z0-9_.:/+=-]+$"#, options: .regularExpression) != nil else {
            throw ClientError("A resolver or relay has an invalid catalog identifier or stamp.")
        }
        return "'\(value)'"
    }
}

enum DNSAddress {
    static func isIP(_ value: String) -> Bool {
        var ipv4 = in_addr()
        var ipv6 = in6_addr()
        return inet_pton(AF_INET, value, &ipv4) == 1 || inet_pton(AF_INET6, value, &ipv6) == 1
    }

    static func isLoopback(_ value: String) -> Bool {
        var ipv4 = in_addr()
        var ipv6 = in6_addr()
        if inet_pton(AF_INET, value, &ipv4) == 1 {
            return UInt32(bigEndian: ipv4.s_addr) >> 24 == 127
        }
        guard inet_pton(AF_INET6, value, &ipv6) == 1 else { return false }
        let bytes = withUnsafeBytes(of: ipv6) { Array($0) }
        return (bytes.prefix(15).allSatisfy { $0 == 0 } && bytes[15] == 1)
            || (bytes.prefix(10).allSatisfy { $0 == 0 } && bytes[10] == 255 && bytes[11] == 255 && bytes[12] == 127)
    }

    static func isForwardDestination(_ value: String) -> Bool {
        if ["$DHCP", "$BOOTSTRAP"].contains(value) { return true }
        if isIP(value) { return !isLoopback(value) }
        if value.hasPrefix("["), let bracket = value.firstIndex(of: "]") {
            let host = String(value[value.index(after: value.startIndex)..<bracket])
            let port = value[value.index(after: bracket)...]
            guard isIP(host) else { return false }
            if port.isEmpty { return !isLoopback(host) }
            return port.hasPrefix(":") && validPort(port.dropFirst(), host: host)
        }
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, isIP(String(parts[0])) else { return false }
        return validPort(parts[1], host: String(parts[0]))
    }

    private static func validPort(_ value: Substring, host: String) -> Bool {
        guard let port = UInt16(value) else { return false }
        return port != 0 && !(port == 53 && isLoopback(host))
    }
}
