# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.9.3] - 2026-12-17

### Removed

- SwiftBar / xbar plugin (`integrations/swiftbar/`). Menu bar use will come from `Lapin.app`.
- macOS notification posting from the CLI and LapinCore, and the profile key `notifications`. Connection events and `status` / `--watch` remain the feed for front-ends; alerts will live in the GUI.

## [0.9.2] - 2026-12-06

### Fixed

- `lapin doctor`: being connected no longer counts as a warning (it only inflated the footer while looking like every check was `ok`). Connection state is the Profiles Status column.

### Changed

- `lapin doctor`: Profiles uses a PM2-style bordered table; real profile warnings/failures print under it. Include profiles with `domains` but empty `routes`/`hosts` get an explicit warning about DNS vs tunnel traffic.

## [0.9.1] - 2026-12-06

### Fixed

- `lapin up -d` never exited for profiles with only `domains` (empty `routes` / `hosts`): the tunnel interface wasn't detected, so the foreground process kept waiting. Detection now uses lapin's `/etc/resolver` files. `lapin status` also falls back to that when the state file has no interface yet.

## [0.9.0] - 2026-12-06

### Changed

- Profile key `host` is now `gateway` (the VPN server). `hosts` is unchanged. Existing profiles need the key renamed.
- Gateway Mac DNS is `systemDnsForGateway` (bool), not a list. Profiles that used `domainsExclude` for the gateway should set `"systemDnsForGateway": true` and remove `domainsExclude`.

### Added

- `systemDnsForGateway`: while connected, resolve the gateway hostname via the Mac's DNS (more specific `/etc/resolver/<gateway>`). The gateway-under-domain warning suggests this when it applies.
- `splitMode` (`include` default / `exclude`) with separate list sets. Exclude mode sends all traffic through the VPN except `excludeRoutes` / `excludeHosts` / `excludeDomains` ([#41](https://github.com/kaskenov/lapin-vpn/issues/41)).


## [0.8.0] - 2026-12-06

### Added

- Split DNS: the profile key `domains` (`["company.com"]`) sends lookups for every name under those domains to the VPN's DNS servers while connected, through macOS's `/etc/resolver` files. Unlike `hosts`, names are resolved on every lookup, so new names and changed addresses just work. lapin never replaces resolver files it didn't write, warns when a connected profile has the same domain, shows each domain in `lapin status` (and `--verify`), and `lapin cleanup` removes files left by a crash.

## [0.7.2] - 2026-12-06

### Fixed

- SwiftBar plugin: a connected profile's line could turn disabled after a refresh, so its menu (Disconnect, Show log) didn't open.

## [0.7.1] - 2026-12-06

### Fixed

- `lapin up -d` could fail with "'lapin up' didn't pass the password": the descriptors passed to the background lapin could overwrite each other, depending on which descriptor numbers were free.

## [0.7.0] - 2026-12-06

### Added

- `--json` for `list`, `show`, and `doctor`, like `status`. Each document has `"schemaVersion": 1`; with `--json`, errors are printed as JSON on stdout too. The formats are documented in [docs/cli-interface.md](docs/cli-interface.md).
- Documented exit codes: 0 success, 1 error, 2 usage error, 3 input needed, 4 not connected.
- `--non-interactive` (implied when stdin isn't a terminal): lapin never asks and exits with code 3, naming what it needed (`password`, `otp`, `confirmation`, `editor`).
- `lapin remove -y` skips the question.
- Background mode: `lapin up <profile> -d` connects in the foreground (password, sudo, output) and keeps the connection running without a terminal once the tunnel is up. `lapin down <profile>` (or `--all`) disconnects as Ctrl+C would and waits; `lapin logs <profile> [-f]` shows its log in `~/Library/Logs/lapin/`. Reconnects don't need sudo again: the foreground sudo starts a root helper that can only start and stop that profile's openconnect command, for the background lapin only. `up`, `down`, and `logs` can no longer be profile names.
- `lapin otp <profile> [--stdin]` sends a one-time code to a background connection with `"mfa": "prompt"`. When it needs one, the connection notifies you, records a `needs_input` event, and shows `"needsInput": "otp"` in `lapin status --json`. `otp` can no longer be a profile name.
- A [SwiftBar](https://swiftbar.app) / [xbar](https://xbarapp.com) plugin, `integrations/swiftbar/lapin.30s.sh`, also in the release zip: a menu bar icon for connected, disconnected, or needing attention (connecting, waiting for a code, traffic bypassing the tunnel), and a menu to connect, disconnect, and enter codes.
- `lapin status --watch [--json]` prints connection events as they happen (`connecting`, `connected`, `lost`, `reconnecting`, `gave_up`, `disconnected`), starting with the current state. Each connection writes them to `~/.config/lapin/.<profile>.events`.
- Profile editing without an editor: `lapin create|edit <profile> --from-json <file|->` writes the whole profile, `lapin set <profile> <key> <value…>` changes one key (`lapin set work routes 10.0.0.0/8 172.16.5.0/24`), and `lapin unset <profile> <key>` removes one. Changes are checked before the file is replaced. `set` and `unset` can no longer be profile names.

### Changed

- Programs lapin starts (sudo, hooks, passwordCommand) no longer inherit blocked signals from the thread that started them, so a hook that runs too long is stopped with SIGTERM as intended.
- `lapin status <profile>` exits with 4 instead of 1 when the profile isn't connected. Unknown options and wrong argument counts exit with 2.

### Fixed

- lapin crashed after disconnecting when a profile had no `keepAlive` or no `reconnect`, so `onDisconnect` hooks didn't run and the session's state file was left behind.

## [0.6.0] - 2026-12-05

### Added

- One-time codes: with `"mfa": "prompt"`, lapin asks on the terminal for the code the server wants after the password and passes it to openconnect; the code is never stored. Reconnects wait for Enter, and a mistyped code can be tried again.
- Faster recovery after sleep or a network change: lapin pings a host behind the tunnel (`keepAlive.host` or the first entry of `hosts`) for 15 seconds, and if it doesn't answer, ends the stale session and logs in again right away. Profile key `reconnectOnNetworkChange` (default `true`).
- `onConnect` and `onDisconnect` hooks: commands run as you (never as root) when the tunnel comes up, after each reconnect, and after it goes down, with `LAPIN_PROFILE`, `LAPIN_INTERFACE`, and `LAPIN_EVENT` set. Failures only warn; hooks are stopped after 30 seconds.
- macOS notifications when the connection drops and lapin starts reconnecting, when the reconnect succeeds, and when lapin gives up. Profile key `notifications` (default `true`) turns them off.
- `passwordCommand` profile key: read the VPN password from a command (`op read …`, `pass show …`) run as you before each login, including reconnects. `keychainService` and `keychainAccount` are optional when it's set. `lapin list` and `lapin doctor` show "password from command" without running it.
- `certificate` and `certificateKey` profile keys for gateways that require a client certificate, passed to openconnect as `--certificate` and `--sslkey`. lapin checks that the files are readable when loading the profile, and `lapin doctor` warns if the private key is readable by other users.

### Changed

- `lapin doctor` reports a missing keychain password as a warning instead of a problem, since `lapin <profile>` asks for it.

## [0.5.0] - 2026-12-05

### Added

- `lapin cleanup` removes `/etc/hosts` entries vpn-slice left behind after a crash, `kill -9`, or power loss: lines tagged `vpn-slice-utunN AUTOCREATED` whose tunnel is gone or belongs to no connected lapin profile. It lists them and asks first (`-y` skips the question), removes them with one `sudo` call while holding vpn-slice's lock on the file, and keeps the rest byte-for-byte. Tunnels that are still up are never touched. `lapin doctor` warns about stale entries.
- `lapin status [profile]` shows each connected profile's tunnel interface and address, uptime, reconnects, whether each route goes through the tunnel, and the `/etc/hosts` entries vpn-slice added. `--verify` exits non-zero if anything bypasses the tunnel; `--json` prints machine-readable output with `"schemaVersion": 1` (format in the README). While connected, lapin keeps this in `~/.config/lapin/.<profile>.state`.
- `lapin show <profile>` prints the profile with every default filled in, so it's clear what lapin will run. `lapin copy <from> <to>` and `lapin rename <from> <to>` copy or rename a profile, set `keychainService` to `lapin.<to>`, and copy or move the saved password. `show`, `copy`, and `rename` can no longer be profile names.
- JSON Schema for profiles in `schema/profile.schema.json`. `lapin create` writes `"$schema"` into new profiles, so editors complete and check the keys. lapin warns about unknown keys (`unknown key 'keepalive' in work.json`) when connecting, after `lapin edit`, and in `lapin doctor`.
- `lapin password <profile> --stdin` reads the password from the first line of stdin, for scripts and password managers (`op read … | lapin password work --stdin`).
- When no password is saved, `lapin <profile>` asks for it in the terminal and uses it for this run (reconnects included). After a connection that lasted, it offers once to save it in the keychain. Without a terminal it still fails with `No saved password`.

### Fixed

- Default tool paths follow the Homebrew prefix instead of assuming `/opt/homebrew`: `$HOMEBREW_PREFIX`, then `/opt/homebrew` or `/usr/local` (whichever has `bin/brew`), then `brew --prefix`. Intel Macs and custom prefixes no longer fail with `Not executable: …`. `lapin doctor` prints the prefix it found. Paths set in a profile still win.

### Changed

- Internal restructuring: the shared code (profiles, keychain, locks, openconnect arguments, doctor checks) is now a `LapinCore` library in `Sources/LapinCore`, and the CLI in `Sources/lapin` is a thin front-end on top of it. The Xcode project is gone; lapin builds with SwiftPM only. No change in behaviour.

## [0.4.0] - 2026-12-05

### Added

- `keepAlive` profile option: pings a host through the tunnel every few minutes so the gateway's idle timeout doesn't end the session.

## [0.3.0] - 2026-12-04

### Added

- Shell completions for zsh, bash, and fish: commands, and profile names from `~/.config/lapin/`. The release zip includes them in `completions/`, and the Homebrew cask installs them.

## [0.2.3] - 2026-12-04

### Changed

- Release zips are signed with a Developer ID Application certificate and notarized by Apple, so Gatekeeper accepts the downloaded `lapin` binary.

## [0.2.2] - 2026-12-04

### Fixed

- Release builds find the universal binary with `swift build --show-bin-path`. SwiftPM no longer always writes it to `.build/release`.

## [0.2.1] - 2026-12-04

### Fixed

- `lapin doctor` builds on Swift 6. The Touch ID check switches on `Bool?` with `.some` and `.none`.

## [0.2.0] - 2026-12-03

### Added

- Swift Testing unit tests (`swift test`): Network, profiles, shell quoting, doctor helpers.
- `scripts/build-release.sh`: universal Release binary, zip, and SHA-256 checksum in `dist/`.

### Changed

- Split `main.swift` into focused source files under `lapin/`.

## [0.1.2] - 2026-12-03
## [0.1.1] - 2026-12-03
## [0.1.0] - 2026-11-19

### Added

- Split-tunnel VPN CLI (`openconnect` + `vpn-slice`), profiles in `~/.config/lapin/`.
- Keychain-backed VPN passwords, profile lock for concurrent connections.
- `lapin doctor` for dependencies, sudo, profiles, and overlap warnings.
- `lapin --version` / `-v`.

[Unreleased]: https://github.com/kaskenov/lapin-vpn/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/kaskenov/lapin-vpn/releases/tag/v0.1.0
