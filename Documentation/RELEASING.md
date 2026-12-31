# Releasing spoon

Every push to `main` is a release. Finish the feature, check it on a Mac, rebase on
`origin/main` and push; about 10 minutes later the update is in the Sparkle feed. There are no
pull requests, version bumps or tags to make by hand.

Before pushing, run on a Mac (a Mac satellite in an Amp thread): `blood check`, `blood test src/`,
and, after changing any statement on `files`, `contents` or `pieces`, the scale tests at the top
of `src/scale_tests.blood`. Have a review subagent read the diff of changes to the catalog,
copies or burns. When git refuses the push because another thread pushed first, rebase and run
the quick checks again. If `main` then fails CI, nothing ships until a fix lands; fix it forward.

Never edit the version lines or push a `v*` tag: the release workflow owns both. It picks the
next version (the newest `vX.Y.Z` tag plus one patch) and writes it with
`scripts/set-version.sh` into `version` in `package.blood` and in `src/main.blood`,
`AGENT_VERSION` in `src/agent.blood`, and `VERSION` in `scripts/install-companion.sh`. Pushes
that change only Markdown or `Documentation/` do not release.

`.github/workflows/release.yml` runs one push at a time; pushes that arrive during a run ship
together in the next one. It runs CI (`ci.yml`) beside the builds: it builds `spoon` with
`scripts/build.sh` and Spoon.app with `scripts/build-app.sh`, signs both with the Developer ID
certificate (hardened runtime, secure timestamp), notarizes both at once, staples the app and
signs a Sparkle appcast. Only when CI passes does it tag the stamped commit, publish everything
to the GitHub Release for that tag, and push the stamp to `main` as `Release X.Y.Z`; rebase
over it like any other commit. A run that fails CI or a build publishes nothing and uses up no
version; rerun its failed jobs once GitHub or the fix is ready.

Sparkle never offers an older version, so a broken release is undone by pushing the fix (or a
revert); the older DMGs stay on the releases page for a manual reinstall, which an older Spoon
refuses once the catalog has migrated past it. To start stable releases (1.0), the flow will
change: see the release flow proposal in the Spoon Space.

Each release carries `Spoon-X.Y.Z.dmg` (the app, in a signed, notarized and stapled DMG),
`Spoon-X.Y.Z.zip` and `appcast.xml` (what Sparkle installs updates from),
`spoon-macos-arm64-X.Y.Z.zip` (the command-line binary), unversioned copies of both (so
`releases/latest/download/Spoon.dmg` and `.../spoon-macos-arm64.zip` always serve the newest),
and `SHA256SUMS.txt`. A bare command-line binary cannot be stapled, so Gatekeeper checks its
notarization online the first time it runs.

## How it is built

There is no Xcode project. `scripts/build.sh` compiles `spoon.main` with the Blood version
pinned as `toolchain` in `package.blood` and signs the binary. `scripts/build-app.sh` compiles
`spoon.gui.main`, wraps it in a bundle with `mac/Info.plist` and an icon made from
`mac/Spoon.png`, and signs it inside-out. Both workflows run on GitHub's
`macos-26` image; Blood needs Apple silicon, macOS 15 or later, and Clang 16 or later.

## Repository secrets

The names match napkin's, so the same values work here. Set each under Settings → Secrets and
variables → Actions, or with `gh`:

```sh
gh secret set MACOS_CERTIFICATE_P12       # base64 of the Developer ID Application .p12
gh secret set MACOS_CERTIFICATE_PASSWORD  # the .p12 export password
gh secret set KEYCHAIN_PASSWORD           # any random string, e.g. `uuidgen`
gh secret set APPLE_TEAM_ID               # Apple Developer Team ID
gh secret set ASC_KEY_ID                  # App Store Connect API key ID
gh secret set ASC_ISSUER_ID               # App Store Connect API issuer ID
gh secret set ASC_PRIVATE_KEY             # contents of the AuthKey_XXXX.p8 file
gh secret set SPARKLE_PRIVATE_KEY         # Sparkle EdDSA private key (the shared key; see below)
```

## Updates: Sparkle

Spoon.app updates itself with Sparkle, the same way as napkin. `mac/native_mac.m` loads
`Sparkle.framework` from the bundle at launch, starts `SPUStandardUpdaterController`, and adds
**Check for Updates…** to the Spoon menu. `scripts/build-app.sh` downloads and embeds Sparkle
(`SPARKLE_VERSION`); a bare `blood build` binary runs without an updater. `mac/Info.plist` sets
`SUFeedURL` to `https://github.com/inxilpro/spoon/releases/latest/download/appcast.xml`, so the
newest release's appcast is always the feed.

`SUPublicEDKey` is the shared key napkin, Blink, Ant Farm and Security Groupie use
(`bA1sl1HrvwpXicvAwazlXX2ntAhNY+EnDGZWLl26il4=`), so their `SPARKLE_PRIVATE_KEY` value works here.
Without that secret a release still publishes, with a warning and no `appcast.xml`, and
installed copies see no update until a release that has one. Installed copies only accept
updates signed with the key they shipped with, so change the key only together with a release
everyone installs by hand.
