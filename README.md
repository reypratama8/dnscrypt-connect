# DNSCrypt Connect

DNSCrypt Connect is a SwiftUI app and menu bar control for macOS 14 or later. Its universal build includes Apple Silicon and Intel executables and bundles the official dnscrypt-proxy 2.1.21 engine. The original [DNSCrypt OS X client](https://github.com/stammy/dnscrypt-osx-client) paired a preference pane and menu bar app with configuration scripts. DNSCrypt Connect uses Apple's Service Management and System Configuration frameworks.

## Use

1. Move **DNSCrypt Connect.app** to **Applications** and open that copy. Disconnect an older installation before replacing it.
2. In **General**, select Wi-Fi or Ethernet and choose a resolver. The default uses Quad9 Secure over DNSCrypt and DNS over HTTPS.
3. Click **Connect**. Approve the background service in **System Settings → General → Login Items & Extensions** if macOS asks, then click **Connect** again. macOS may request administrator authorization for saved proxy profiles and DNS changes.
4. Use **Test Local DNS** to verify the local listener over UDP and TCP. Use **Disconnect** to restore DNS or apply your configured disconnected DNS setting. **About → Uninstall** restores the previous DNS, unregisters the daemon, removes app-managed profiles and logs, and moves the app to Trash.

### General

- Search and filter the [official signed resolver catalog](https://github.com/DNSCrypt/dnscrypt-resolvers) by name, provider, location text, protocol, address family, and the operator’s declared DNSSEC, logging, and filtering policies. Provider links and endpoint details are included where the catalog supplies them.
- Choose a direct DNSCrypt or DoH endpoint, use an Anonymized DNSCrypt relay, or pair an Oblivious DoH target with an Oblivious DoH relay. **Refresh Catalog** verifies all four upstream lists using dnscrypt-proxy and the published Minisign key before replacing the local catalog.
- **Block IPv6 DNS answers** suppresses AAAA responses in the proxy. Hide the menu bar icon separately.

### Advanced

- Set disconnected DNS to the previous settings, automatic DNS, or explicit server IP addresses.
- Enable DNS query logging, blocked-query logging, or both. Logs are kept locally and available in the app. The engine rotates them by size and age.
- Block domain patterns and IP addresses in replies. Forward specified domains to explicit DNS server addresses, `$DHCP`, or `$BOOTSTRAP` using the upstream forwarding rule format. Enable HTTP/3 for compatible DoH endpoints.
- **Save and Apply** tests the profile on an isolated local port before saving it. If you are connected, the app restores the prior system DNS during reconfiguration and switches back after the new proxy answers queries.

**About** links to upstream projects, resolver availability and the resolver map. **Release Notes** describes app changes and links to the engine release.

## DNS routing and recovery

The selected network service sends DNS to `127.0.0.1:53`. The proxy encrypts upstream queries except for configured direct forwarding and any bootstrap lookups needed by hostname-based stamps. A VPN, network profile, another network service, or an app with its own resolver can use different DNS. The red close button hides the window and removes the running app from the Dock. Use the shield in the menu bar to reopen or quit it. Quit restores DNS and stops the app’s proxy.

Use **Proxy → Restart Proxy** while disconnected to reload a stale registration. If the app is unavailable and DNS fails, remove its `127.0.0.1` entry under **System Settings → Network → your network service → Details → DNS**, and restore any prior custom server entries. Those entries are in `~/Library/Application Support/DNSCrypt Connect/dns-backup.json` until the app restores DNS.

## Authorization and privacy

**General → Open DNSCrypt Connect at login** registers the GUI as a macOS login item. The approved DNS daemon can run at boot and continues serving a connected network service if the window closes.

An administrator authorizes the profile folder once. After that, the same account can save profiles using normal file permissions. macOS controls approval for registering the background service and changing system DNS. The app keeps only a short-lived Authorization Services reference in memory to reduce repeat system DNS prompts. It never captures or stores a password. **Unlock Existing Profile** authorizes the migration of an older root-only profile pointer.

The launcher opens UDP and TCP on the IPv4 loopback interface and drops to the unprivileged `nobody` account before opening proxy configuration or executing the bundled engine. DNS profile files are available to the configuring account and the proxy account. Query logs are opt-in and readable by local administrators. Resolver refreshes are checked against the upstream Minisign key, including when the cached catalog is reopened.

Default profiles suppress single-label lookups and known local-use zones such as `.local`, `.lan`, and `.home.arpa`. For new profiles, hostname-based bootstrap requires **Advanced → Allow plain DNS bootstrap**. Explicit domain forwarding, disconnected DNS, and other programs’ DNS settings can send ordinary DNS queries outside the encrypted proxy. An encrypted DNS resolver can still see the domain names it processes. This app has no telemetry and does not proxy file contents or other network traffic. VPNs and browser-specific DNS settings can route DNS independently.

This build is locally signed. Its review focused on privilege boundaries, resolver authenticity, DNS privacy, and on-disk data permissions. It has not been independently audited or notarized.

## Build

Use Xcode or its command-line tools with a Swift 6 compiler and macOS SDK.

```sh
./scripts/build.sh
```

The script downloads the [upstream 2.1.21 archives](https://github.com/DNSCrypt/dnscrypt-proxy/releases/tag/2.1.21), checks pinned SHA-256 digests and generates `dist/DNSCrypt Connect.app`. You can pass an output folder as the first argument, set `DNSCRYPT_ARCHIVES` to a folder with `arm64.zip` and `x86_64.zip`.

The first launch downloads and verifies the public resolver catalog. Quad9 Secure is available as a default while the catalog downloads or when the download fails.

To package the app in a disk image, run `./scripts/package-dmg.sh` after building.

The local build uses an ad-hoc signature. For distribution, set `SIGNING_IDENTITY` to a Developer ID Application identity and complete Apple's notarization process.


## App icon

The app icon is a flat shield on a navy tile, stored as `Resources/AppIcon.png`. The build packages it as a macOS ICNS file.

## License

The app is available under the [MIT License](LICENSE). See [third-party notices](THIRD_PARTY_NOTICES.md) for the upstream engine, its dependencies, and the resolver catalog.
