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
echo "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || { echo "The version must look like 1.2.3." >&2; exit 1; }
echo "$build" | grep -Eq '^[0-9]+$' || { echo "The build number must be a whole number." >&2; exit 1; }
: "${FENNEC_SIGN_IDENTITY:?a release is signed with the Fennec identity}"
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
if [ -n "${SPARKLE_PRIVATE_KEY:-}" ]; then
    signature=$(printf '%s' "$SPARKLE_PRIVATE_KEY" | "$sign_update" --ed-key-file - "$out/$dmg")
else
    signature=$("$sign_update" "$out/$dmg")
fi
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
