#!/bin/sh
set -eu
cd "$(dirname "$0")"
# `sh release.sh 0.1.0 12`: a release of Fennec 0.1.0, build 12, in .build/release: the DMG,
# its checksum and the appcast.xml that points Sparkle at it. The release workflow runs it
# for a mac-v* tag (docs/releasing.md). The app is signed with FENNEC_SIGN_IDENTITY, the
# self-signed "Fennec" identity; the DMG with the Sparkle key in SPARKLE_PRIVATE_KEY, or
# with the one in this Mac's Keychain.
version=${1:?usage: sh release.sh <version> <build number>}
build=${2:?usage: sh release.sh <version> <build number>}
expr "x$version" : 'x[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*$' >/dev/null || { echo "The version must look like 1.2.3." >&2; exit 1; }
expr "x$build" : 'x[0-9][0-9]*$' >/dev/null || { echo "The build number must be a whole number." >&2; exit 1; }
: "${FENNEC_SIGN_IDENTITY:?a release is signed with the Fennec identity}"
# Only sign_update sees the Sparkle key, not the build or the app.
sparkle_key=${SPARKLE_PRIVATE_KEY:-}
unset SPARKLE_PRIVATE_KEY
FENNEC_VERSION=$version FENNEC_BUILD_NUMBER=$build sh build.sh >/dev/null
out="$PWD/.build/release"
rm -rf "$out"; mkdir -p "$out/dmg"
ditto .build/Fennec.app "$out/dmg/Fennec.app"
ln -s /Applications "$out/dmg/Applications"
dmg="Fennec-$version.dmg"
hdiutil create -quiet -volname Fennec -srcfolder "$out/dmg" -format UDZO "$out/$dmg"
rm -rf "$out/dmg"
(cd "$out" && shasum -a 256 "$dmg" > "$dmg.sha256")
sign_update=.build/artifacts/sparkle/Sparkle/bin/sign_update
if [ -n "$sparkle_key" ]; then
    signature=$(printf '%s' "$sparkle_key" | "$sign_update" --ed-key-file - "$out/$dmg")
else
    signature=$("$sign_update" "$out/$dmg")
fi
# The DMG must verify against the public key inside the app, or installed copies would refuse the next update.
public_key=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' .build/Fennec.app/Contents/Info.plist)
edsignature=$(printf '%s' "$signature" | sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p')
swift - "$public_key" "$edsignature" "$out/$dmg" <<'EOF' || { echo "The Sparkle key doesn't match SUPublicEDKey." >&2; exit 1; }
import CryptoKit
import Foundation
let arguments = CommandLine.arguments
guard let raw = Data(base64Encoded: arguments[1]), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
      let signature = Data(base64Encoded: arguments[2]),
      key.isValidSignature(signature, for: try Data(contentsOf: URL(fileURLWithPath: arguments[3]))) else { exit(1) }
EOF
releases=https://github.com/everyotterbyte/fennec/releases
cat > "$out/appcast.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Fennec</title>
    <item>
      <title>Fennec $version</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <link>$releases/tag/mac-v$version</link>
      <sparkle:version>$build</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
      <enclosure url="$releases/download/mac-v$version/$dmg" $signature type="application/octet-stream"/>
    </item>
  </channel>
</rss>
EOF
printf '%s\n' "$out"
