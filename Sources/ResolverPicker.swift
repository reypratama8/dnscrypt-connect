import SwiftUI

struct ResolverPicker: View {
    let catalog: ResolverCatalog
    let choose: (String) -> Void
    let cancel: () -> Void
    @StateObject private var filter: ResolverFilter

    init(catalog: ResolverCatalog, chosen: String, choose: @escaping (String) -> Void, cancel: @escaping () -> Void) {
        self.catalog = catalog
        self.choose = choose
        self.cancel = cancel
        _filter = StateObject(wrappedValue: ResolverFilter(selected: chosen))
    }

    private var visible: [Resolver] {
        catalog.servers.filter { resolver in
            (filter.kind == nil || resolver.proto == filter.kind)
                && (filter.family == .any || resolver.ipv6 == (filter.family == .ipv6))
                && (!filter.dnssec || resolver.dnssec == true)
                && (!filter.nolog || resolver.nolog == true)
                && (!filter.nofilter || resolver.nofilter == true)
                && (filter.search.isEmpty || resolver.name.localizedCaseInsensitiveContains(filter.search)
                    || resolver.description.localizedCaseInsensitiveContains(filter.search))
        }
    }

    var body: some View {
        let matches = visible
        VStack(alignment: .leading, spacing: 11) {
            Text("Choose a Resolver").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            TextField("Search name, provider, or location", text: $filter.search)
                .textFieldStyle(.roundedBorder)
            HStack(spacing: 16) {
                Picker("Protocol", selection: $filter.kind) {
                    Text("All").tag(nil as ResolverKind?)
                    ForEach([ResolverKind.dnscrypt, .doh, .odoh], id: \.self) { kind in
                        Text(kind.title).tag(Optional(kind))
                    }
                }
                Picker("Address", selection: $filter.family) {
                    ForEach(ResolverFamily.allCases, id: \.self) { family in Text(family.rawValue).tag(family) }
                }
            }
            HStack(spacing: 17) {
                Toggle("DNSSEC", isOn: $filter.dnssec)
                Toggle("No logs", isOn: $filter.nolog)
                Toggle("No filtering", isOn: $filter.nofilter)
            }
            .help("Capabilities declared by the resolver operator")

            HStack(alignment: .top, spacing: 0) {
                List(selection: $filter.selected) {
                    Text(ResolverCatalog.automatic).tag(ResolverCatalog.automatic)
                    ForEach(matches) { resolver in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(resolver.name).lineLimit(1)
                            Text(resolver.proto.title).font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(resolver.id)
                    }
                }
                .listStyle(.bordered)
                .frame(minWidth: 270)
                .accessibilityLabel("Resolvers")
                if filter.selected == ResolverCatalog.automatic {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Quad9 Secure").font(.headline)
                        Text("Uses Quad9 over DNSCrypt and DNS over HTTPS.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(14)
                    .frame(width: 265, alignment: .topLeading)
                } else if let selected = catalog.entry(filter.selected ?? "") {
                    ScrollView {
                        ResolverDetails(resolver: selected)
                            .padding(14)
                    }
                    .frame(width: 265, alignment: .topLeading)
                }
            }
            .frame(minHeight: 300)
            HStack {
                Text("\(matches.count) resolvers").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Use Resolver") {
                    if let selected = filter.selected { choose(selected) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(filter.selected == nil)
            }
        }
        .padding(20)
        .frame(width: 652, height: 535)
    }
}

private enum ResolverFamily: String, CaseIterable {
    case any = "Any"
    case ipv4 = "IPv4 or hostname"
    case ipv6 = "IPv6"
}

@MainActor
private final class ResolverFilter: ObservableObject {
    @Published var selected: String?
    @Published var search = ""
    @Published var kind: ResolverKind?
    @Published var family = ResolverFamily.any
    @Published var dnssec = false
    @Published var nolog = false
    @Published var nofilter = false

    init(selected: String) { self.selected = selected }
}

struct LogSheet: View {
    let log: LogViewData
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(log.title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if log.text.isEmpty {
                Text("No log entries yet. Enable logging in Advanced and apply the settings to start collecting entries.")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView([.vertical, .horizontal]) {
                    Text(log.text)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .border(.separator)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 650, height: 405)
    }
}
