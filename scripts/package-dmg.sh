#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="${1:-$PWD/dist/DNSCrypt Connect.app}"
version="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
output="${2:-$PWD/dist/DNSCrypt-Connect-$version.dmg}"
mkdir -p "$(dirname "$output")"
stage="$(mktemp -d "${TMPDIR:-/tmp}/dnscrypt-connect-dmg.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT

/usr/bin/codesign --verify --strict --deep "$app"
/usr/bin/ditto "$app" "$stage/DNSCrypt Connect.app"
ln -s /Applications "$stage/Applications"
/usr/bin/hdiutil create -srcfolder "$stage" -volname "DNSCrypt Connect" -format UDZO "$output"
/usr/bin/hdiutil verify "$output"
/usr/bin/shasum -a 256 "$output"
