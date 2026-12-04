#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:-$PWD/dist}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
stage="$(mktemp -d "${TMPDIR:-/tmp}/dnscrypt-connect.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/DNSCrypt Connect.app"
mkdir -p "$app/Contents/"{MacOS,Resources,Library/LaunchDaemons}
version=2.1.21
base="https://github.com/DNSCrypt/dnscrypt-proxy/releases/download/$version"

for arch in arm64 x86_64; do
    case "$arch" in
        arm64) digest=7a629803a0eb992003edcfa37f164ddd91c9503115d8555d6a2025eecc8dadf0 ;;
        x86_64) digest=6a7a9d9d32c2e9410d6d9289ea596f54cb536695de3099bf2bd5b2a6e8dca581 ;;
    esac
    archive="$stage/$arch.zip"
    if [[ -n "${DNSCRYPT_ARCHIVES:-}" ]]; then
        cp "$DNSCRYPT_ARCHIVES/$arch.zip" "$archive"
    else
        /usr/bin/curl --fail --silent --show-error --location --retry 2 \
            "$base/dnscrypt-proxy-macos_$arch-$version.zip" -o "$archive"
    fi
    printf '%s  %s\n' "$digest" "$archive" | /usr/bin/shasum -a 256 -c -
    /usr/bin/unzip -p "$archive" dnscrypt-proxy > "$stage/proxy-$arch"
    /usr/bin/unzip -p "$archive" LICENSE > "$app/Contents/Resources/dnscrypt-proxy-LICENSE.txt"
    xcrun swiftc -module-cache-path "$stage/module-cache" -O -swift-version 6 -parse-as-library -target "$arch-apple-macosx14.0" \
        Sources/*.swift -o "$stage/gui-$arch"
    xcrun clang -Os -Wall -Wextra -target "$arch-apple-macosx14.0" \
        Sources/ProxyLauncher.c -o "$stage/launcher-$arch"
done

cp Resources/Catalog.toml "$app/Contents/Resources/"
cp LICENSE "$app/Contents/Resources/DNSCrypt-Connect-LICENSE.txt"
cp THIRD_PARTY_NOTICES.md "$app/Contents/Resources/"
cp -R third_party "$app/Contents/Resources/"
xcrun lipo -create "$stage/proxy-arm64" "$stage/proxy-x86_64" -output "$app/Contents/MacOS/dnscrypt-proxy"
xcrun lipo -create "$stage/gui-arm64" "$stage/gui-x86_64" -output "$app/Contents/MacOS/DNSCryptConnect"
xcrun lipo -create "$stage/launcher-arm64" "$stage/launcher-x86_64" -output "$app/Contents/MacOS/ProxyLauncher"
chmod 755 "$app/Contents/MacOS/"*
iconset="$stage/AppIcon.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
    /usr/bin/sips -z "$size" "$size" Resources/AppIcon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    /usr/bin/sips -z "$double" "$double" Resources/AppIcon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
/usr/bin/iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"
cp Resources/Info.plist "$app/Contents/"
cp Resources/dnscrypt-proxy.toml "$app/Contents/Resources/"
cp Resources/org.dnscrypt.connect.{proxy,profile,secure}.plist "$app/Contents/Library/LaunchDaemons/"
identity="${SIGNING_IDENTITY:--}"
/usr/bin/codesign --force --options runtime --sign "$identity" "$app/Contents/MacOS/dnscrypt-proxy"
/usr/bin/codesign --force --options runtime --identifier org.dnscrypt.connect.launcher --sign "$identity" "$app/Contents/MacOS/ProxyLauncher"
/usr/bin/codesign --force --options runtime --sign "$identity" "$app"
/usr/bin/codesign --verify --strict --deep "$app"
/usr/bin/ditto "$app" "$out/DNSCrypt Connect.app"
