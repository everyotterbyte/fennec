#!/bin/sh
set -eu
cd "$(dirname "$0")"
# `sh release.sh 0.1.0`: the DMG and appcast.xml of Fennec 0.1.0 in .build/release
# (docs/releasing.md). `sh release.sh 0.1.0 nightly 412`: the nightly build of main's commit 412,
# made after 0.1.0. The app is signed with FENNEC_SIGN_IDENTITY; the DMG with the Sparkle
# key in SPARKLE_PRIVATE_KEY, or with the one in this Mac's Keychain. With FENNEC_FEED, the
# published appcast, the new appcast keeps the feed's item of the other channel, and none is
# written when the feed's item of this channel is as new.
usage="usage: sh release.sh <version> [nightly <commit count>]"
version=${1:?$usage}
expr "x$version" : 'x[0-9][0-9]*\.[0-9][0-9]\{0,1\}\.[0-9][0-9]\{0,1\}$' >/dev/null || { echo "The version must look like 1.2.3, with minor and patch under 100." >&2; exit 1; }
# The build number follows the version (1.2.3 is 10203), so Sparkle never offers an older version as an update.
build=$(echo "$version" | awk -F. '{ print $1 * 10000 + $2 * 100 + $3 }')
nightly=
if [ $# -gt 1 ]; then
    [ "$2" = nightly ] && expr "x${3:-}" : 'x[0-9][0-9]*$' >/dev/null || { echo "$usage" >&2; exit 1; }
    # A nightly sorts after the release it follows and before the next one: 0.1.0's nightly 412 is build 100.412.
    nightly=$3; version="$version-nightly.$nightly"; build="$build.$nightly"
fi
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
sign_update=.build/artifacts/sparkle/Sparkle/bin/sign_update
if [ -n "$sparkle_key" ]; then
    signature=$(printf '%s' "$sparkle_key" | "$sign_update" --ed-key-file - "$out/$dmg")
else
    signature=$("$sign_update" "$out/$dmg")
fi
# The DMG must verify against the public key inside the app, or installed copies would refuse the next update.
public_key=$(plutil -extract SUPublicEDKey raw .build/Fennec.app/Contents/Info.plist)
edsignature=$(printf '%s' "$signature" | sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p')
swift - "$public_key" "$edsignature" "$out/$dmg" <<'EOF' || { echo "The Sparkle key doesn't match SUPublicEDKey." >&2; exit 1; }
import CryptoKit
import Foundation
let arguments = CommandLine.arguments
guard let raw = Data(base64Encoded: arguments[1]), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
      let signature = Data(base64Encoded: arguments[2]),
      key.isValidSignature(signature, for: try Data(contentsOf: URL(fileURLWithPath: arguments[3]))) else { exit(1) }
EOF
# Is build $1 newer than build $2? Builds are 100 or 100.412.
newer() { awk -v a="$1" -v b="$2" 'BEGIN { split(a, x, "."); split(b, y, "."); exit !(x[1] > y[1] || (x[1] == y[1] && x[2] + 0 > y[2] + 0)) }'; }
# The feed's <item> of this channel (same=1) or of the other one (same=0).
item() {
    if [ -s "${FENNEC_FEED:-}" ]; then
        awk -v same="$1" -v nightly="$nightly" '/<item>/ { b = ""; i = 1 } i { b = b $0 "\n" } /<\/item>/ { i = 0; if (((b ~ /<sparkle:channel>/) == (nightly != "")) == same) printf "%s", b }' "$FENNEC_FEED"
    fi
}
current=$(item 1 | sed -n 's#.*<sparkle:version>\([0-9.]*\)</sparkle:version>.*#\1#p')
if [ -n "$current" ] && ! newer "$build" "$current"; then
    echo "The feed already has build $current; it stays." >&2
    printf '%s\n' "$out"; exit 0
fi
releases=https://github.com/everyotterbyte/fennec/releases
if [ -n "$nightly" ]; then tag=mac-nightly channel="
      <sparkle:channel>nightly</sparkle:channel>"; else tag=mac-v$version channel=; fi
other=$(item 0; echo .); other=${other%.} # with its last newline
cat > "$out/appcast.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Fennec</title>
    <item>
      <title>Fennec $version</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <link>$releases/tag/$tag</link>$channel
      <sparkle:version>$build</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
      <enclosure url="$releases/download/$tag/$dmg" $signature type="application/octet-stream"/>
    </item>
$other  </channel>
</rss>
EOF
printf '%s\n' "$out"
