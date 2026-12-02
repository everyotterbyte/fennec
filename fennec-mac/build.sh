#!/bin/sh
set -eu
cd "$(dirname "$0")"
# `sh build.sh debug` builds the debug app scenarios drive, with its own bundle
# identifier so it never shares the installed app's preferences.
config=${1:-release}
id=app.fennec.dictation
app="$PWD/.build/Fennec.app"
if [ "$config" = debug ]; then id=app.fennec.dictation.debug; app="$PWD/.build/FennecDebug.app"; fi
swift build -c "$config"
bin=$(swift build -c "$config" --show-bin-path)
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
cp "$bin/Fennec" "$app/Contents/MacOS/Fennec"
cp Info.plist "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string "$id" "$app/Contents/Info.plist"
# release.sh stamps a release's version and its update feed; other builds never update themselves.
if [ -n "${FENNEC_VERSION:-}" ]; then
    plutil -replace CFBundleShortVersionString -string "$FENNEC_VERSION" "$app/Contents/Info.plist"
    plutil -replace CFBundleVersion -string "${FENNEC_BUILD_NUMBER:?}" "$app/Contents/Info.plist"
    plutil -replace SUFeedURL -string "https://github.com/everyotterbyte/fennec/releases/download/mac-updates/appcast.xml" "$app/Contents/Info.plist"
    plutil -replace SUPublicEDKey -string "${FENNEC_SPARKLE_PUBLIC_KEY:?}" "$app/Contents/Info.plist"
    plutil -replace SUEnableAutomaticChecks -bool YES "$app/Contents/Info.plist"
    # Sparkle checks an update's signature before it opens the DMG.
    plutil -replace SUVerifyUpdateBeforeExtraction -bool YES "$app/Contents/Info.plist"
fi
rsync -a --delete "$bin/Fennec_Fennec.bundle/" "$app/Contents/Resources/Fennec_Fennec.bundle/"
# The Icon Composer icon compiles to Assets.car (Liquid Glass) plus AppIcon.icns.
xcrun actool "$PWD/AppIcon.icon" --compile "$app/Contents/Resources" --app-icon AppIcon --platform macosx \
    --target-device mac --minimum-deployment-target 26.0 --output-partial-info-plist "$PWD/.build/AppIcon.plist" >/dev/null
# Whisper and transcribe.cpp are dynamic; ONNX is linked statically.
# SwiftPM names the artifacts folder after this checkout's folder, lowercased.
artifacts="$PWD/.build/artifacts/$(basename "$PWD" | tr '[:upper:]' '[:lower:]')"
framework="$artifacts/whisper/whisper.xcframework/macos-arm64_x86_64/whisper.framework"
rsync -a --delete "$framework/" "$app/Contents/Frameworks/whisper.framework/"
transcribe="$artifacts/CTranscribe/TranscribeCpp.xcframework/macos-arm64_x86_64/CTranscribe.framework"
rsync -a --delete "$transcribe/" "$app/Contents/Frameworks/CTranscribe.framework/"
mkdir -p "$app/Contents/Resources/transcribe-licenses"
cp "$artifacts"/CTranscribe/TranscribeCpp.xcframework/LICENSE* "$app/Contents/Resources/transcribe-licenses/"
sparkle_artifact="$PWD/.build/artifacts/sparkle/Sparkle"
rsync -a --delete "$sparkle_artifact/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework/" "$app/Contents/Frameworks/Sparkle.framework/"
mkdir -p "$app/Contents/Resources/sparkle-license"
cp "$sparkle_artifact/LICENSE" "$app/Contents/Resources/sparkle-license/"
install_name_tool -add_rpath @executable_path/../Frameworks "$app/Contents/MacOS/Fennec"
# A stable identity keeps macOS permission grants across rebuilds; ad hoc
# signing changes on every build and macOS asks again.
identity=${FENNEC_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')}
codesign --force --sign "${identity:--}" "$app/Contents/Frameworks/whisper.framework"
codesign --force --sign "${identity:--}" "$app/Contents/Frameworks/CTranscribe.framework"
# Sparkle's helpers are signed inside out, as its documentation says.
sparkle="$app/Contents/Frameworks/Sparkle.framework/Versions/B"
for part in XPCServices/Installer.xpc XPCServices/Downloader.xpc Autoupdate Updater.app; do
    codesign --force --sign "${identity:--}" --preserve-metadata=entitlements "$sparkle/$part"
done
codesign --force --sign "${identity:--}" "$app/Contents/Frameworks/Sparkle.framework"
codesign --force --sign "${identity:--}" --identifier "$id" "$app"
codesign --verify --deep --strict "$app"
"$app/Contents/MacOS/Fennec" --check-installation
printf '%s\n' "$app"
