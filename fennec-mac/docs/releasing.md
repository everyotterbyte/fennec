# Releasing Fennec

Fennec is released as a DMG on GitHub Releases, signed with a self-signed
certificate called "Fennec", not with an Apple Developer ID, and not
notarized. macOS therefore asks each person to allow it once (see the
[README](../README.md#install)). After that the app works like any other:
the self-signed identity stays the same from release to release, so macOS
keeps the microphone and Accessibility permissions and the Keychain key
across updates. Updates come through [Sparkle](https://sparkle-project.org),
which checks each one against Fennec's own update key.

## Publish a release

Tag the commit on `main` and push the tag:

```sh
git tag mac-v0.2.0
git push origin mac-v0.2.0
```

The [Release workflow](../../.github/workflows/release.yml) runs
[`release.sh`](../release.sh). It builds and signs the app with that
version and the workflow's run number as the build number, packs the DMG,
signs it for Sparkle, checks that signature against the public key inside
the app, and writes `appcast.xml`. It attests that the DMG was built by this
workflow and publishes the `mac-v0.2.0` release with the DMG, its SHA-256
and the appcast. Releases run one at a time.

Installed copies read the appcast from a fixed release, `mac-updates`, which
also holds the newest DMG as `Fennec.dmg` for the README's download link.
The workflow creates it the first time and moves it only to a newer build,
so no other project's release can break updates.

## One-time setup

Run these steps on the owner's Mac, from the repository's `fennec-mac`
folder. They create the two keys every release needs and hand them to
GitHub as secrets of the `release` environment. Keep both keys, with their
passwords, in a password manager:

- **Losing the signing identity** means the next release has a new identity,
  and everyone grants permissions again once.
- **Losing the Sparkle key** means people already on Fennec no longer receive
  updates.

1. **The environment.** Create it, then in the repository's Settings ›
   Environments › release add yourself as a required reviewer, so every
   release waits for your approval:

   ```sh
   gh api -X PUT repos/everyotterbyte/fennec/environments/release
   ```

2. **The signing identity.** A self-signed code-signing certificate valid
   for 20 years, made in a temporary folder. Use macOS's own `openssl`:
   Homebrew's OpenSSL 3 writes a `.p12` file that `security` can't read.

   ```sh
   dir=$(mktemp -d) && (
     set -e; cd "$dir"
     /usr/bin/openssl req -x509 -newkey rsa:3072 -sha256 -days 7300 -nodes -subj "/CN=Fennec" \
       -addext "keyUsage=critical,digitalSignature" \
       -addext "extendedKeyUsage=critical,codeSigning" \
       -addext "basicConstraints=critical,CA:FALSE" \
       -keyout fennec.key -out fennec.crt
     /usr/bin/openssl pkcs12 -export -inkey fennec.key -in fennec.crt -name Fennec -out fennec.p12
     base64 -i fennec.p12 | gh secret set FENNEC_SIGNING_P12 -R everyotterbyte/fennec --env release
     gh secret set FENNEC_SIGNING_P12_PASSWORD -R everyotterbyte/fennec --env release
   ) && open "$dir"
   ```

   Save `fennec.p12` and its password in the password manager, then delete
   the folder: `rm -rf "$dir"`.

3. **The Sparkle key.** Sparkle's `generate_keys` keeps the private key in
   the login Keychain. This exports it once for GitHub, into a temporary
   folder it removes:

   ```sh
   (
     set -e; swift package resolve
     bin=$PWD/.build/artifacts/sparkle/Sparkle/bin
     "$bin/generate_keys"
     gh variable set SPARKLE_PUBLIC_KEY -R everyotterbyte/fennec --env release --body "$("$bin/generate_keys" -p)"
     key=$(mktemp -d); trap 'rm -rf "$key"' EXIT
     "$bin/generate_keys" -x "$key/sparkle.key"
     gh secret set SPARKLE_PRIVATE_KEY -R everyotterbyte/fennec --env release < "$key/sparkle.key"
   )
   ```

`release.sh` also runs on this Mac to try a release without publishing it.
Import `fennec.p12` into the login Keychain first, then:

```sh
FENNEC_SIGN_IDENTITY=Fennec \
FENNEC_SPARKLE_PUBLIC_KEY="$(.build/artifacts/sparkle/Sparkle/bin/generate_keys -p)" \
sh release.sh 0.2.0 1
```

Without `SPARKLE_PRIVATE_KEY`, it signs with the Sparkle key in the Keychain.

## Later: Developer ID

With an Apple Developer ID, signing with the hardened runtime, and
notarization, macOS opens Fennec without asking. Switching changes the
app's identity once: everyone grants the permissions again and
lets Fennec read its Keychain key once. Sign that release with the same
Sparkle key: Fennec checks the key before it opens an update.
