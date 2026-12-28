# Releasing spoon

Releases are cut by pushing a `vX.Y.Z` tag that matches `version` in `package.blood` and in
`src/main.blood`. `.github/workflows/release.yml` type-checks and tests the Blood source, builds
`spoon` with `scripts/build.sh`, signs it with the Developer ID certificate (hardened runtime,
secure timestamp), notarizes it, and publishes a zip to the GitHub Release for that tag.

```sh
git tag v0.1.0 && git push origin v0.1.0
```

Each release carries `spoon-macos-arm64-X.Y.Z.zip`, the same file as `spoon-macos-arm64.zip`
(so `releases/latest/download/spoon-macos-arm64.zip` always serves the newest), and
`SHA256SUMS.txt`. A bare command-line binary cannot be stapled, so Gatekeeper checks its
notarization online the first time it runs.

## How it is built

There is no Xcode project. `scripts/build.sh` compiles `spoon.main` with the Blood version
pinned as `toolchain` in `package.blood` and signs the binary. Both workflows run on GitHub's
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
```
