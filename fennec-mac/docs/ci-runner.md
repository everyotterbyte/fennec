# The owner's Mac as the CI runner

CI builds the owner's own pull requests and pushes to main on the owner's Mac,
which is faster than GitHub's free macOS runner and keeps `.build` between
runs. Everyone else's pull requests, which come from forks, build on GitHub's.
While the Mac is asleep or busy, its jobs wait; clearing the `MAC_RUNNER`
repository variable sends every build to GitHub's runner.

## Who can run on it

- `ci.yml` asks for the Mac only for a branch in this repository (only people
  with write access can push one) that a bot didn't open, and for pushes to main.
- A fork's workflows wait for the owner's approval (Settings › Actions › Approval
  for all external contributors). A fork can edit `ci.yml` to ask for the Mac,
  so `fork-guard.yml` fails on any fork that changes `.github`: read those
  changes before approving.
- The runner runs as its own standard macOS user, with no access to the owner's
  home folder, keys or Keychain, and the repository's Actions have no secrets
  the Mac job needs.

## Setting it up

As an administrator, with Xcode and `brew install swiftlint` done:

```sh
sudo sysadminctl -addUser fennec-runner -fullName "Fennec runner" -password -
sudo -u fennec-runner -H sh -c '
  mkdir -p ~/actions-runner && cd ~/actions-runner &&
  curl -fsSLO https://github.com/actions/runner/releases/download/v2.339.0/actions-runner-osx-arm64-2.339.0.tar.gz &&
  echo "663c02b9a236af59c56083952e19e0e8a92db6118f6dd6bb57f65bb40085d1a0  actions-runner-osx-arm64-2.339.0.tar.gz" | shasum -a 256 -c &&
  tar xzf actions-runner-osx-arm64-2.339.0.tar.gz &&
  echo PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin > .env'
# A registration token: gh api -X POST orgs/<org>/actions/runners/registration-token --jq .token
sudo -u fennec-runner -H sh -c 'cd ~/actions-runner && ./config.sh --unattended \
  --url https://github.com/<org> --token <token> --name fennec-mac --labels fennec-mac'
```

Then a launch daemon starts it at boot as that user, with no login needed
(`/Library/LaunchDaemons/dev.fennec.ci-runner.plist`, `UserName`
`fennec-runner`, `ProgramArguments` `~fennec-runner/actions-runner/run.sh`,
`RunAtLoad` and `KeepAlive` true; `sudo launchctl bootstrap system` it), and
`gh variable set MAC_RUNNER --body fennec-mac` routes the builds to it.
