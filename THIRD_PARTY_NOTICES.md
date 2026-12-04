# Third-party notices

DNSCrypt Connect is an independent macOS client. It was inspired by the [original DNSCrypt OS X client](https://github.com/stammy/dnscrypt-osx-client).

- The build downloads [dnscrypt-proxy 2.1.21](https://github.com/DNSCrypt/dnscrypt-proxy/releases/tag/2.1.21). Its [ISC license](third_party/dnscrypt-proxy/LICENSE) and [vendored notices](third_party/dnscrypt-proxy/vendor) are reproduced from the corresponding upstream tag.
- The official proxy binaries used by the build were compiled with Go 1.27.4. The [Go license](third_party/go/LICENSE) and [patent notice](third_party/go/PATENTS) are included.
- The app downloads from the [DNSCrypt resolver catalog](https://github.com/DNSCrypt/dnscrypt-resolvers) and verify the upstream signatures. The source package contains the source URLs, verification key, and default resolver connection stamps. The full catalog is downloaded at runtime.
- The app’s MIT license covers its original code, documentation, and icon. Third-party materials retain their applicable terms.
