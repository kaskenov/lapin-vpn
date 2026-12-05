# Contributing

lapin is a Swift command-line tool for macOS 13 and later, built with SwiftPM only.

## Layout

```text
Package.swift
Sources/
  LapinCore/       # Profile model, keychain, lock and state files, status models,
                   # openconnect argument building, doctor checks
  lapin/           # CLI: command parsing, terminal output, prompts
Tests/
  LapinCoreTests/  # Swift Testing tests against LapinCore
completions/       # zsh, bash, fish
scripts/           # version, release, bump
```

`LapinCore` is the code every front-end shares: the CLI today, and later the background mode, the privileged helper, and `Lapin.app`. It does no terminal I/O (`print`, `readLine`, `fputs`): it throws errors and returns messages, and the CLI decides how to show them. The `openconnect` command line is built in one place, `openconnectArguments(for:hipReport:user:)`, so nothing that starts openconnect can drift from the CLI.

New logic goes into `LapinCore` with tests; `Sources/lapin` should only parse arguments, prompt, and print.

Shell completions are plain scripts in `completions/`: `_lapin` (zsh), `lapin.bash` (bash 3.2 compatible), and `lapin.fish`. They read profile names from `~/.config/lapin/*.json` themselves. When you add or rename a command, update all three. The release zip ships them next to the binary, and the Homebrew cask installs them.

To try one without installing, source it in a running shell:

```sh
source completions/lapin.bash               # bash
fpath=("$PWD/completions" $fpath); compinit # zsh
source completions/lapin.fish               # fish
```

## Build

Install the tools the CLI shells out to:

```sh
brew install openconnect vpn-slice
```

Command Line Tools are enough (`xcode-select --install`).

```sh
swift build -c release
swift test
```

The release binary is `$(swift build -c release --show-bin-path)/lapin`. SwiftPM does not always write it to `.build/release`.

To run a Debug build without installing it: `swift run lapin <arguments>`.

A Homebrew install is `$(brew --prefix)/bin/lapin`; don't replace it with a Debug build if you also want `brew upgrade` to own it.

## Version

`VERSION` at the repo root is the source of truth. `lapin --version` reads `Sources/lapin/Version.swift`, which `scripts/embed-version.sh` generates:

- On a tagged commit (`v0.2.2`), the displayed version is exactly `VERSION`.
- On any other commit it is `X.Y.Z-dev+<git-short-sha>`.

After cloning or editing `VERSION`:

```sh
./scripts/embed-version.sh
swift build -c release
```

## Release

1. Add notes under `## [Unreleased]` in `CHANGELOG.md`.
2. Run `scripts/bump.sh patch` (or `minor` / `major`). It moves those notes into the new version section, writes `VERSION` and `Sources/lapin/Version.swift`, commits `Release X.Y.Z`, and tags `vX.Y.Z`.
3. `git push && git push origin vX.Y.Z`.

`scripts/bump.sh --no-commit` and `--no-tag` preview the file changes without committing.

Pushing the tag runs `.github/workflows/release.yml`. The workflow builds the universal zip, signs it with a Developer ID Application certificate, notarizes the zip, and publishes a GitHub Release with that zip, its SHA-256 checksum, and the notes from the matching section in `CHANGELOG.md`.

The tag workflow fails until these GitHub Actions secrets exist on `kaskenov/lapin-vpn`:

| Secret | Value |
| --- | --- |
| `APPLE_CERTIFICATE_P12` | Developer ID Application certificate and private key, exported as a `.p12`, then `base64 -i Certificates.p12` |
| `APPLE_CERTIFICATE_PASSWORD` | Password for that `.p12` |
| `APPLE_NOTARY_KEY` | Contents of the App Store Connect API key `.p8` |
| `APPLE_NOTARY_KEY_ID` | Key ID of that API key |
| `APPLE_NOTARY_ISSUER_ID` | Issuer ID. Required for a team key. Leave empty for an individual key |

Create the certificate in the Apple Developer account under Certificates as **Developer ID Application**. An Apple Development certificate cannot sign releases for other Macs. Export it from Keychain Access together with the private key. Create the API key in App Store Connect under Users and Access → Integrations, with access to notarize.

A local `./scripts/build-release.sh` stays unsigned. The release workflow sets `CODESIGN_IDENTITY` after importing the certificate. The script then signs `dist/lapin` with the hardened runtime and a timestamp, zips that binary, and submits the zip to `notarytool`. A bare CLI binary is not stapled. Gatekeeper checks the notarization ticket for the zip online.

After the release is published, update `Casks/lapin-vpn.rb` in [`kaskenov/homebrew-tap`](https://github.com/kaskenov/homebrew-tap) by hand. Set `version` to `X.Y.Z` and `sha256` to the value in that release's `.sha256` asset. The cask installs that signed zip, so users don't need the Xcode Command Line Tools. A formula would not work here: Homebrew runs its compiler checks for every formula without a bottle, even one that only copies a binary.

### Universal zip

`scripts/build-release.sh` builds arm64 and x86_64, zips the binary together with `completions/`, and writes the checksum:

```sh
./scripts/embed-version.sh
./scripts/build-release.sh           # dev builds may show -dev+gitsha
./scripts/build-release.sh --release # force the version in VERSION (what the tag workflow runs)
```

Outputs are gitignored:

- `dist/lapin-<version>-macos-universal.zip`
- `dist/lapin-<version>-macos-universal.zip.sha256`

The same steps without the script:

```sh
swift build -c release --arch arm64 --arch x86_64
BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
mkdir -p dist && cp "$BIN_DIR/lapin" dist/ && cp -R completions dist/
(cd dist && zip -q -X -r lapin.zip lapin completions)
shasum -a 256 dist/lapin.zip
```

The CLI targets Apple Silicon. The universal binary is what GitHub Releases ship. New Xcode SDKs may warn that `x86_64` is deprecated for the latest macOS deployment target; the fat binary remains valid for older macOS versions.
