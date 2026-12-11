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
version and a build number made from it (0.2.0 is 200), packs the DMG,
signs it for Sparkle, checks that signature against the public key inside
the app, and writes `appcast.xml`. It attests that the DMG was built by this
workflow and publishes the `mac-v0.2.0` release with the DMG and the
appcast. Releases run one at a time.

Installed copies read the appcast from a fixed release, `mac-updates`, which
also holds the newest DMG as `Fennec.dmg` for the README's download link.
The workflow creates it the first time and moves it only to a newer version,
so no other project's release can break updates.

## Publish a nightly build

Every merge to `main` that changes the app in `fennec-mac/` publishes one
(not one that changes only its docs, tests or scenarios); merges close
together publish the newest. To publish `main` by hand, run the workflow on
it, as often as you like:

```sh
gh workflow run release.yml --ref main
```

It builds `main` as a nightly build named after the last release and
`main`'s commit count: after 0.2.0, commit 412 is version `0.2.0-nightly.412`,
build `200.412`. That sorts after 0.2.0 and before 0.2.1 (build 201), so a
nightly never hides the next release. It doesn't wait for approval. The DMG
goes to the fixed `mac-nightly` release, which keeps the newest three, and the
appcast in `mac-updates` gets a second item on Sparkle's `nightly` channel.
Each run replaces only its own channel's item, and a build no newer than the
feed's changes nothing.

Only copies with Settings › Fennec › **Get nightly builds for testing** turned
on are offered that item, and they look for updates every hour instead of
once a day. Sparkle offers the newer of the two items, so they get each
release too. Turning it off never moves a copy back: it stays on its nightly
until the next release. To install a waiting update at once, choose **Check
for Updates…** in the menu.

Releases and nightlies run one at a time, because both write the same
appcast. A run waiting behind another is replaced by a newer one, so a
release tagged while a nightly builds can be replaced by the next merge's
nightly: if a release's run shows as cancelled, run it again.

## One-time setup

Run these steps on the owner's Mac, from the repository's `fennec-mac`
folder. They create the two keys every release needs and hand them to
GitHub as secrets of the `release` environment. Keep both keys, with their
passwords, in a password manager:

- **Losing the signing identity** means the next release has a new identity,
  and everyone grants permissions again once.
- **Losing the Sparkle key** means people already on Fennec no longer receive
  updates.

1. **The environments.** Create `release`, then in the repository's
   Settings › Environments › release add yourself as a required reviewer, so
   every release waits for your approval. Create `nightly` too, limited to
   `main` and without a reviewer:

   ```sh
   gh api -X PUT repos/everyotterbyte/fennec/environments/release
   gh api -X PUT repos/everyotterbyte/fennec/environments/nightly --input - <<'EOF'
   {"deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}
   EOF
   gh api -X POST repos/everyotterbyte/fennec/environments/nightly/deployment-branch-policies -f name=main -f type=branch
   ```

   Steps 2 and 3 set the secrets of `release`. Set the same ones in
   `nightly`: run each `gh secret set` or `gh variable set` line again with
   `--env nightly`, from the saved `fennec.p12` and the Keychain's Sparkle key.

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
sh release.sh 0.2.0
```

Without `SPARKLE_PRIVATE_KEY`, it signs with the Sparkle key in the Keychain.

## Later: Developer ID

With an Apple Developer ID, signing with the hardened runtime, and
notarization, macOS opens Fennec without asking. Switching changes the
app's identity once: everyone grants the permissions again and
lets Fennec read its Keychain key once. Sign that release with the same
Sparkle key: Fennec checks the key before it opens an update.
