import AppKit
import ServiceManagement
import SwiftUI

struct LogViewData: Identifiable {
    var id: String { title }
    let title: String
    let text: String
}

struct ConnectView: View {
    @ObservedObject var model: ConnectModel
    @Binding var showMenuBarIcon: Bool
    @StateObject private var panels = PanelState()

    var body: some View {
        VStack(spacing: 0) {
            TabView {
                general.tabItem { Label("General", systemImage: "lock.shield") }
                advanced.tabItem { Label("Advanced", systemImage: "slider.horizontal.3") }
                about.tabItem { Label("About", systemImage: "info.circle") }
                notes.tabItem { Label("Release Notes", systemImage: "doc.text") }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            footer
        }
        .frame(minWidth: 605, minHeight: 535)
        .sheet(isPresented: $panels.picking) {
            if let catalog = model.catalog {
                ResolverPicker(catalog: catalog, chosen: model.draft.resolver) { name in
                    model.chooseResolver(name)
                    panels.picking = false
                } cancel: {
                    panels.picking = false
                }
            }
        }
        .sheet(item: $model.shownLog) { log in
            LogSheet(log: log)
        }
        .alert("Uninstall DNSCrypt Connect?", isPresented: $panels.confirmUninstall) {
            Button("Cancel", role: .cancel) {}
            Button("Uninstall", role: .destructive) { Task { await model.uninstall() } }
        } message: {
            Text("This restores DNS for this app’s connection, removes its background service and system logs, and moves the app to Trash.")
        }
    }

    private var general: some View {
        let resolver = model.catalog?.entry(model.draft.resolver)
        return ScrollView {
            VStack(alignment: .leading, spacing: 19) {
                HStack(spacing: 14) {
                    Image(systemName: model.usingProxy ? "lock.shield.fill" : "lock.shield")
                        .font(.system(size: 31))
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        Text(model.saved?.serviceName ?? "Encrypted DNS for your Mac")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if model.busy { ProgressView().controlSize(.small) }
                }

                if !Proxy.installed {
                    HStack {
                        Text("Move the app to Applications to enable encrypted DNS.")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                        }
                    }
                } else if model.serviceStatus == .requiresApproval {
                    Button("Open Background Items") { SMAppService.openSystemSettingsLoginItems() }
                }

                if model.legacyProfileNeedsMigration && Proxy.installed {
                    HStack {
                        Text("Authorize profile access once to keep your existing resolver and settings visible.")
                            .font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button("Unlock Existing Profile…") { Task { await model.migrateSettings() } }
                    }
                }

                GroupBox("Connection") {
                    VStack(alignment: .leading, spacing: 11) {
                        if let saved = model.saved {
                            LabeledContent("Network service", value: saved.serviceName)
                            if model.usingProxy && !model.preferredService {
                                Text("macOS currently reports a different or unavailable primary network service.")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                        } else if model.services.isEmpty {
                            Text("No enabled network services were found.").foregroundStyle(.secondary)
                        } else {
                            Picker("Network service", selection: $model.selected) {
                                ForEach(model.services) { service in Text(service.name).tag(service.id) }
                            }
                            .onChange(of: model.selected) { _, _ in model.refresh() }
                        }
                        LabeledContent("Current DNS settings", value: model.currentDNS)
                        if model.usingProxy {
                            LabeledContent("Active resolver", value: model.applied.resolver)
                        }
                    }.padding(5)
                }

                GroupBox("Resolver") {
                    VStack(alignment: .leading, spacing: 11) {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("DNSCrypt name server").font(.caption).foregroundStyle(.secondary)
                                Text(model.draft.resolver).font(.headline).textSelection(.enabled)
                            }
                            Spacer(minLength: 10)
                            Button("Choose Resolver…") { panels.picking = true }
                                .disabled(model.catalog == nil)
                            Button("Refresh Catalog") { Task { await model.updateCatalog() } }
                        }
                        if let resolver {
                            ResolverDetails(resolver: resolver)
                            if let relayKind = resolver.relayKind {
                                Picker(relayKind.title, selection: $model.draft.relay) {
                                    Text(resolver.proto == .odoh ? "Choose a relay…" : "Direct connection").tag("")
                                    ForEach(model.catalog?.entries.filter { $0.proto == relayKind } ?? []) { relay in
                                        Text(relay.name).tag(relay.id)
                                    }
                                }
                            }
                        } else if model.draft.resolver == ResolverCatalog.automatic {
                            Text("Quad9 Secure · DNSCrypt and DNS over HTTPS")
                                .foregroundStyle(.secondary)
                            Link("Quad9 resolver details", destination: URL(string: "https://quad9.net/service/service-addresses-and-features/")!)
                        } else {
                            Text("Choose an available resolver after refreshing the catalog.").foregroundStyle(.secondary)
                        }
                    }.padding(5)
                }

                Toggle("Block IPv6 DNS answers (AAAA)", isOn: $model.draft.blockIPv6)
                Toggle("Hide menu bar icon", isOn: Binding(get: { !showMenuBarIcon }, set: { showMenuBarIcon = !$0 }))
                Toggle("Open DNSCrypt Connect at login", isOn: Binding(
                    get: { model.loginStatus == .enabled || model.loginStatus == .requiresApproval },
                    set: { enabled in Task { await model.setLaunchAtLogin(enabled) } }
                ))
                .disabled(!Proxy.installed)
                if model.loginStatus == .requiresApproval {
                    Button("Approve Login Item") { SMAppService.openSystemSettingsLoginItems() }
                }
            }
            .padding(17)
            .disabled(model.busy)
        }
    }

    private var advanced: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                GroupBox("DNS when disconnected") {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("Network DNS", selection: $model.draft.disconnectedDNS) {
                            ForEach(DisconnectedDNS.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                        }
                        if model.draft.disconnectedDNS == .custom {
                            TextField("DNS server IP addresses", text: $model.draft.fallbackServers,
                                      prompt: Text("9.9.9.9, 2620:fe::fe"))
                        }
                        Text("Applies when you disconnect or save a new setting while disconnected.")
                            .font(.callout).foregroundStyle(.secondary)
                    }.padding(5)
                }
                GroupBox("Query logs") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Toggle("Log DNS queries", isOn: $model.draft.logQueries)
                            Spacer()
                            Button("View Query Log") { Task { await model.showLogs(blocked: false) } }
                        }
                        HStack {
                            Toggle("Log blocked queries", isOn: $model.draft.logBlocked)
                            Spacer()
                            Button("View Blocked Log") { Task { await model.showLogs(blocked: true) } }
                        }
                    }.padding(5)
                }
                RuleEditor(title: "Block domains", hint: "One pattern per line, for example ads.example or *.tracking.example.",
                           rule: $model.draft.blockedNames)
                RuleEditor(title: "Block IP addresses in replies", hint: "One address or pattern per line, for example 192.0.2.7 or 192.0.2.*.",
                           rule: $model.draft.blockedIPs)
                RuleEditor(title: "Forward selected domains", hint: "One domain and server list per line, for example internal.example 192.168.1.1 or internal.example $DHCP. Queries for these domains go directly to those servers.",
                           rule: $model.draft.forwarding)
                Toggle("Use HTTP/3 for compatible DoH resolvers", isOn: $model.draft.http3)
                Toggle("Allow plain DNS bootstrap", isOn: Binding(
                    get: { model.draft.allowPlainBootstrap == true },
                    set: { model.draft.allowPlainBootstrap = $0 ? true : nil }
                ))
                Text("Some hostname-based resolvers and Oblivious DoH relays need an ordinary DNS lookup to start.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(17)
            .disabled(model.busy)
        }
    }

    private var about: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                Text("DNSCrypt Connect").font(.title.weight(.semibold)).accessibilityAddTraits(.isHeader)
                LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.0")
                LabeledContent("Proxy engine", value: "dnscrypt-proxy 2.1.21")
                Text("Runs the upstream encrypted DNS proxy as a macOS background service and manages DNS for the network service you choose.")
                Link("dnscrypt-proxy project", destination: URL(string: "https://github.com/DNSCrypt/dnscrypt-proxy")!)
                Link("Original DNSCrypt OS X client", destination: URL(string: "https://github.com/stammy/dnscrypt-osx-client")!)
                Link("Official resolver catalog", destination: URL(string: "https://github.com/DNSCrypt/dnscrypt-resolvers")!)
                Link("Resolver availability", destination: URL(string: "https://status.dnscrypt.info")!)
                Link("Resolver map", destination: URL(string: "https://dnscrypt.info/map")!)
                Divider()
                Button("Uninstall…", role: .destructive) { panels.confirmUninstall = true }
                    .disabled(model.busy || !Proxy.installed)
            }.padding(17).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var notes: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Version 2.1").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text("Added Open at Login, a new app icon, and a one-time setup for regular profile changes.")
                Text("The launcher drops root privileges before reading DNS settings or starting the proxy. Bootstrap through ordinary DNS requires an explicit opt-in for new profiles.")
                Text("Version 2.0").font(.headline).accessibilityAddTraits(.isHeader)
                Text("Browse and refresh the signed resolver catalog, choose DNSCrypt or Oblivious DoH relays, and inspect resolver details.")
                Text("Configure disconnected DNS, opt-in logs, blocking, domain forwarding, IPv6 DNS answers, and HTTP/3.")
                Text("Version 1.0.3").font(.headline).accessibilityAddTraits(.isHeader)
                Text("Fixed the daemon’s privilege-drop launch path and added a way to restart a stale background service.")
                Link("dnscrypt-proxy 2.1.21 release notes",
                     destination: URL(string: "https://github.com/DNSCrypt/dnscrypt-proxy/releases/tag/2.1.21")!)
            }.padding(17).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red).font(.callout)
                    .textSelection(.enabled)
            } else if let message = model.message {
                Text(message).foregroundStyle(.secondary).font(.callout).textSelection(.enabled)
            }
            HStack {
                Button("Test Local DNS") { Task { await model.checkDNS() } }
                    .disabled(model.serviceStatus != .enabled)
                if model.saved == nil && (model.serviceStatus == .enabled || model.serviceStatus == .requiresApproval) {
                    Menu("Proxy") {
                        if model.serviceStatus == .enabled {
                            Button("Restart Proxy") { Task { await model.repairProxy() } }
                        }
                        Button("Stop Proxy") { Task { await model.disconnect() } }
                    }
                    .fixedSize()
                }
                Spacer()
                if model.pending {
                    Button("Save and Apply") { Task { await model.applyProfile() } }
                        .disabled(!Proxy.installed)
                }
                if model.saved != nil {
                    Button(model.usingProxy ? "Disconnect" : "Restore DNS") {
                        Task { await model.disconnect() }
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button("Connect") { Task { await model.connect() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(!Proxy.installed || model.selected.isEmpty || model.catalog == nil)
                }
            }
            .disabled(model.busy)
        }
        .padding(16)
    }
}

@MainActor
private final class PanelState: ObservableObject {
    @Published var picking = false
    @Published var confirmUninstall = false
}

private struct RuleEditor: View {
    let title: String
    let hint: String
    @Binding var rule: String

    var body: some View {
        GroupBox(title) {
            VStack(alignment: .leading, spacing: 7) {
                Text(hint).font(.callout).foregroundStyle(.secondary)
                TextEditor(text: $rule)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 70)
                    .accessibilityLabel(title)
                    .border(.separator)
            }.padding(5)
        }
    }
}

struct ResolverDetails: View {
    let resolver: Resolver

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("\(resolver.proto.title) · \(resolver.ipv6 ? "IPv6" : "IPv4 or hostname")")
                .font(.callout)
            let properties = [
                resolver.dnssec == true ? "DNSSEC" : nil,
                resolver.nolog == true ? "No logs declared" : nil,
                resolver.nofilter == true ? "No filtering declared" : nil
            ].compactMap { $0 }
            if !properties.isEmpty {
                Text(properties.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
            }
            if let addresses = resolver.addrs, !addresses.isEmpty {
                Text(addresses.joined(separator: ", ")).font(.callout).textSelection(.enabled)
            }
            Text(resolver.description).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            if let url = resolver.providerURL {
                Link("Provider Website", destination: url)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
