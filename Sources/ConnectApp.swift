import AppKit
import Combine
import ServiceManagement
import SwiftUI

@MainActor
final class ConnectModel: ObservableObject {
    @Published var services: [NetworkService] = []
    @Published var selected = ""
    @Published var saved: DNSBackup?
    @Published var serviceStatus = SMAppService.Status.notRegistered
    @Published var loginStatus = SMAppService.Status.notRegistered
    @Published var usingProxy = false
    @Published var preferredService = false
    @Published var busy = false
    @Published var message: String?
    @Published var error: String?
    @Published var catalog: ResolverCatalog?
    @Published var draft = ProxyProfile()
    @Published private(set) var applied = ProxyProfile()
    @Published var currentDNS = "Automatic"
    @Published var shownLog: LogViewData?
    @Published var legacyProfileNeedsMigration = ProfileStore.legacyNeedsMigration
    private var settingsLoaded = false
    private var triedInitialCatalog = false
    private var didUninstall = false
    private var repairRequested = CommandLine.arguments.contains("--repair-proxy")

    var title: String {
        if usingProxy && serviceStatus != .enabled { return "Proxy needs attention" }
        if usingProxy { return "DNS configured" }
        if saved != nil { return "DNS settings changed" }
        if serviceStatus == .requiresApproval { return "Approval required" }
        if serviceStatus == .enabled { return "Proxy enabled" }
        return "Disconnected"
    }

    func refresh() {
        if !settingsLoaded {
            settingsLoaded = true
            do { try PrivateState.prepare() }
            catch { self.error = error.localizedDescription }
            catalog = ResolverCatalog.load()
            do {
                applied = try ProfileStore.read()
                draft = applied
            } catch { self.error = error.localizedDescription }
        }
        loginStatus = SMAppService.mainApp.status
        serviceStatus = Proxy.service.status
        do {
            saved = try NetworkDNS.backup()
            usingProxy = try saved.map { try NetworkDNS.addresses(for: $0.serviceID) == NetworkDNS.loopback } ?? false
            preferredService = saved?.serviceID == NetworkDNS.primaryService
            services = try NetworkDNS.services()
            if !services.contains(where: { $0.id == selected }) {
                selected = services.first?.id ?? ""
            }
            try refreshDNS()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func refreshDNS() throws {
        let id = saved?.serviceID ?? selected
        let servers = id.isEmpty ? nil : try NetworkDNS.addresses(for: id)
        if let servers, !servers.isEmpty {
            currentDNS = servers.joined(separator: ", ")
        } else {
            let automatic = id.isEmpty ? [] : NetworkDNS.automaticAddresses(for: id)
            currentDNS = automatic.isEmpty ? "Automatic (DHCP)" : "Automatic · " + automatic.joined(separator: ", ")
        }
    }

    var pending: Bool { draft != applied }

    func chooseResolver(_ name: String) {
        guard draft.resolver != name else { return }
        draft.resolver = name
        draft.relay = ""
    }

    func migrateSettings() async {
        await perform {
            guard Proxy.installed else { throw ClientError("Open the copy in Applications to prepare the profile folder.") }
            try await Task.detached { try ProfileStore.prepareSettings() }.value
            applied = try ProfileStore.read()
            draft = applied
            legacyProfileNeedsMigration = ProfileStore.legacyNeedsMigration
            message = "Profile settings are ready. Changing resolvers and rules uses this account’s permissions."
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) async {
        await perform {
            guard Proxy.installed else { throw ClientError("Open the copy in Applications to enable Open at Login.") }
            if enabled {
                try SMAppService.mainApp.register()
                if SMAppService.mainApp.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                }
            } else {
                try await SMAppService.mainApp.unregister()
            }
        }
    }

    func downloadCatalogIfNeeded() async {
        guard !triedInitialCatalog, catalog?.needsInitialDownload == true else { return }
        triedInitialCatalog = true
        await updateCatalog()
    }

    func updateCatalog() async {
        await perform {
            let updated = try await Task.detached { try ResolverCatalog.update() }.value
            catalog = updated
            message = "Updated the signed resolver catalog (\(updated.entries.count) entries)."
        }
    }

    func applyProfile() async {
        await perform {
            let active = usingProxy ? saved : nil
            let previous = applied
            let selectedService = services.first { $0.id == selected }
            try await publishProfile()
            if let active {
                guard try await prepareProxy() else { return }
                try NetworkDNS.connect(NetworkService(id: active.serviceID, name: active.serviceName))
                message = "Settings applied. DNS is configured for \(active.serviceName)."
            } else if let selectedService, applied.disconnectedDNS != .restore,
                      previous.disconnectedDNS != applied.disconnectedDNS
                      || (applied.disconnectedDNS == .custom && previous.fallbackServers != applied.fallbackServers) {
                let addresses = applied.disconnectedDNS == .custom ? try applied.customFallback() : nil
                try NetworkDNS.configureDisconnected(selectedService, addresses: addresses)
                message = "Settings saved and updated DNS for \(selectedService.name)."
            } else {
                message = "Settings saved. They take effect when you connect."
            }
        }
    }

    private func publishProfile() async throws {
        guard Proxy.installed else { throw ClientError("Open the copy in Applications to save proxy settings.") }
        guard let catalog else { throw ClientError("Load the official resolver catalog first.") }
        let candidate = draft
        try await Task.detached {
            try ProfileStore.validate(candidate, catalog: catalog)
            try ProfileStore.prepareSettings()
        }.value
        legacyProfileNeedsMigration = ProfileStore.legacyNeedsMigration
        let previous = usingProxy ? saved : nil
        let proxyWasEnabled = Proxy.service.status == .enabled
        if saved != nil { _ = try NetworkDNS.restore() }
        do {
            if Proxy.service.status == .enabled || Proxy.service.status == .requiresApproval {
                guard try !NetworkDNS.hasLoopbackUsers() else {
                    throw ClientError("Another network service uses the local proxy. Restore that service’s DNS first.")
                }
                try await Proxy.service.unregister()
            }
            try await Task.detached { try ProfileStore.apply(candidate, catalog: catalog) }.value
        } catch {
            if (previous != nil || proxyWasEnabled), (try? await prepareProxy()) == true, let previous {
                try? NetworkDNS.connect(NetworkService(id: previous.serviceID, name: previous.serviceName))
            }
            throw error
        }
        applied = candidate
    }

    func connect() async {
        guard let target = services.first(where: { $0.id == selected }) else { return }
        await perform {
            if pending { try await publishProfile() }
            guard try await prepareProxy() else { return }
            try NetworkDNS.connect(target)
            message = "DNSCrypt Connect is configured for \(target.name)."
        }
    }

    func repairIfRequested() async {
        guard repairRequested else { return }
        repairRequested = false
        await repairProxy()
    }

    func repairProxy() async {
        await perform {
            guard Proxy.installed else { throw ClientError("Open the copy in Applications to repair the proxy.") }
            guard try NetworkDNS.backup() == nil, try !NetworkDNS.hasLoopbackUsers() else {
                throw ClientError("Restore your network service’s DNS settings before restarting the proxy.")
            }
            if Proxy.service.status == .enabled {
                try await Proxy.service.unregister()
            }
            guard try await prepareProxy() else { return }
            message = "Background proxy restarted and passed its DNS test."
        }
    }

    private func prepareProxy() async throws -> Bool {
        guard Proxy.installed else { throw ClientError("Open the copy in Applications to enable DNS.") }
        if Proxy.needsRegistration(Proxy.service.status) {
            try Proxy.validateDaemonBundle()
            try await Proxy.removeLegacyService()
            if await Task.detached(operation: { Proxy.responds() }).value {
                throw ClientError("Another DNS server is already answering at 127.0.0.1:53.")
            }
            do {
                try Proxy.service.register()
            } catch {
                if Proxy.service.status != .requiresApproval {
                    let details = error as NSError
                    throw ClientError("Background service registration failed. \(details.localizedDescription) (\(details.domain), \(details.code))")
                }
            }
        }
        switch Proxy.service.status {
        case .requiresApproval:
            message = "Allow the background service in System Settings, then choose Connect again."
            SMAppService.openSystemSettingsLoginItems()
            return false
        case .enabled: break
        case .notRegistered, .notFound:
            throw ClientError("macOS has yet to report an active registration. Try Connect again.")
        @unknown default:
            throw ClientError("macOS returned an unknown background service status.")
        }
        let ready = await Task.detached {
            for _ in 0..<3 {
                if Proxy.probe() { return true }
                try? await Task.sleep(for: .seconds(1))
            }
            return false
        }.value
        guard ready else {
            throw ClientError("The proxy could not resolve a test domain. Check connectivity to Quad9 and whether port 53 is in use.")
        }
        return true
    }

    func disconnect() async {
        await perform {
            message = try await stopProxy(requireShutdown: false)
        }
    }

    private func stopProxy(requireShutdown: Bool) async throws -> String {
        let backup = try NetworkDNS.backup()
        let result: String?
        if backup != nil {
            let custom = applied.disconnectedDNS == .custom ? try applied.customFallback() : []
            result = try NetworkDNS.restore(use: applied.disconnectedDNS, custom: custom)
        } else {
            result = nil
        }
        if Proxy.service.status == .enabled || Proxy.service.status == .requiresApproval {
            if try NetworkDNS.hasLoopbackUsers() {
                let detail = "A network service still uses 127.0.0.1. Restore its DNS before stopping the proxy."
                if requireShutdown { throw ClientError(detail) }
                return [result, detail].compactMap { $0 }.joined(separator: " ")
            }
            try await Proxy.service.unregister()
        }
        if requireShutdown { try await Proxy.removeLegacyService() }
        return result ?? "Background proxy disabled."
    }

    func prepareToQuit() async throws {
        guard !didUninstall, Proxy.installed else { return }
        guard !busy else { throw ClientError("Wait for the current DNS operation to finish, then choose Quit.") }
        busy = true
        defer {
            busy = false
            refresh()
        }
        _ = try await stopProxy(requireShutdown: true)
    }

    func showLogs(blocked: Bool) async {
        await perform {
            let files = blocked ? ["blocked-names.log", "blocked-ips.log"] : ["queries.log"]
            let text = try await Task.detached {
                try files.compactMap { name -> String? in
                    let log = try ProfileStore.logText(name)
                    return log.isEmpty ? nil : "\(name)\n\n\(log)"
                }.joined(separator: "\n\n")
            }.value
            shownLog = LogViewData(title: blocked ? "Blocked Queries" : "DNS Queries", text: text)
        }
    }

    func uninstall() async {
        await perform {
            guard Proxy.installed else { throw ClientError("Open the copy in Applications to uninstall it.") }
            if saved != nil { _ = try NetworkDNS.restore() }
            guard try !NetworkDNS.hasLoopbackUsers() else {
                throw ClientError("Restore DNS for any network services that still use 127.0.0.1 before uninstalling.")
            }
            if Proxy.service.status == .enabled || Proxy.service.status == .requiresApproval {
                try await Proxy.service.unregister()
            }
            try await Proxy.removeLegacyService()
            try await Task.detached { try ProfileStore.remove() }.value
            if loginStatus == .enabled || loginStatus == .requiresApproval {
                try await SMAppService.mainApp.unregister()
            }
            try FileManager.default.trashItem(at: Bundle.main.bundleURL, resultingItemURL: nil)
            try? FileManager.default.removeItem(at: ResolverCatalog.folder)
            if let identifier = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: identifier) }
            didUninstall = true
            NSApp.terminate(nil)
        }
    }

    func checkDNS() async {
        await perform {
            guard await Task.detached(operation: { Proxy.probe() }).value else {
                throw ClientError("The local proxy did not return a DNS answer over both UDP and TCP.")
            }
            message = "The local proxy resolved the test domain over UDP and TCP."
        }
    }

    private func perform(_ action: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        message = nil
        error = nil
        defer {
            refresh()
            busy = false
        }
        do { try await action() }
        catch { self.error = error.localizedDescription }
    }
}

@main
struct ConnectApp: App {
    @NSApplicationDelegateAdaptor(DockController.self) private var dock
    @StateObject private var model = ConnectModel()
    @Environment(\.openWindow) private var openWindow
    @AppStorage("showMenuBarIcon") private var showMenuBarIcon = true

    var body: some Scene {
        Window("DNSCrypt Connect", id: "main") {
            ConnectView(model: model, showMenuBarIcon: $showMenuBarIcon)
                .background(DockWindow(controller: dock))
                .task {
                    dock.prepareToQuit = { [model] in try await model.prepareToQuit() }
                    dock.showQuitError = { [model] error in model.error = error }
                    model.refresh()
                    await model.repairIfRequested()
                    await model.downloadCatalogIfNeeded()
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(3))
                        if !Task.isCancelled && !model.busy { model.refresh() }
                    }
                }
        }
        .defaultSize(width: 700, height: 610)

        MenuBarExtra("DNSCrypt Connect",
                     systemImage: model.usingProxy ? "lock.shield.fill" : "lock.shield",
                     isInserted: Binding(
                        get: { dock.isHidden || showMenuBarIcon },
                        set: { if !dock.isHidden { showMenuBarIcon = $0 } }
                     )) {
            Text(model.title)
            Button("Open DNSCrypt Connect") {
                if !dock.showWindow() {
                    openWindow(id: "main")
                    NSApp.activate()
                }
            }
            if model.saved != nil {
                Button("Disconnect") { Task { await model.disconnect() } }
                    .disabled(model.busy)
            }
            Divider()
            Button("Quit DNSCrypt Connect") { NSApp.terminate(nil) }
        }
        .menuBarExtraStyle(.menu)
    }
}
