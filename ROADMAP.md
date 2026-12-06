# Roadmap

Where lapin is going, release by release. The [milestones](https://github.com/kaskenov/lapin-vpn/milestones) on GitHub are the live version of this list; this file explains the plan behind them.

Versions are targets, not dates. Issues can move between milestones.

## Direction

- **The CLI is the product.** All connection logic (profiles, keychain, routes, reconnect, conflict checks) lives in `lapin`.
- **The GUI is a front-end.** `Lapin.app` and the SwiftBar plugin show state and run `lapin` commands; they don't reimplement anything. Both live in this repository.
- **No shortcuts on security.** No `NOPASSWD` sudo rules, no stored TOTP secrets: a second factor on the same Mac as the password is not a second factor.

## 0.5: Foundations and quick wins

The base later work builds on, plus small fixes people hit today.

- [#38](https://github.com/kaskenov/lapin-vpn/issues/38) Extract a `LapinCore` library from the CLI target
- [#2](https://github.com/kaskenov/lapin-vpn/issues/2) Find Homebrew tools on Intel Macs and custom prefixes
- [#18](https://github.com/kaskenov/lapin-vpn/issues/18) `lapin status`: tunnel interface, uptime, route verification, `--json`
- [#19](https://github.com/kaskenov/lapin-vpn/issues/19) `lapin cleanup`: remove stale vpn-slice entries from `/etc/hosts`
- [#21](https://github.com/kaskenov/lapin-vpn/issues/21) `lapin password --stdin`
- [#22](https://github.com/kaskenov/lapin-vpn/issues/22) Ask for the VPN password when none is saved
- [#23](https://github.com/kaskenov/lapin-vpn/issues/23) JSON Schema for profiles, warnings for unknown keys
- [#24](https://github.com/kaskenov/lapin-vpn/issues/24) `lapin show`, `copy`, `rename`

## 0.6: Auth and reliability

Gateways with a second factor, and connections that survive real-world networks.

- [#29](https://github.com/kaskenov/lapin-vpn/issues/29) Ask for a one-time code (MFA) in the terminal
- [#20](https://github.com/kaskenov/lapin-vpn/issues/20) Notify when the connection drops, recovers, or gives up
- [#28](https://github.com/kaskenov/lapin-vpn/issues/28) Reconnect quickly after sleep or a network change
- [#27](https://github.com/kaskenov/lapin-vpn/issues/27) `passwordCommand`: read the VPN password from a command
- [#25](https://github.com/kaskenov/lapin-vpn/issues/25) Client certificate profile keys
- [#26](https://github.com/kaskenov/lapin-vpn/issues/26) `onConnect` / `onDisconnect` hooks

## 0.7: Machine interface and background mode

Everything a front-end needs, and VPNs that don't occupy a terminal.

- [#39](https://github.com/kaskenov/lapin-vpn/issues/39) Machine-readable CLI interface: JSON, events, non-interactive mode, answering prompts
- [#31](https://github.com/kaskenov/lapin-vpn/issues/31) Background mode: `lapin up -d`, `down`, `logs`
- [#35](https://github.com/kaskenov/lapin-vpn/issues/35) SwiftBar/xbar plugin

## 0.8: Split DNS

- [#33](https://github.com/kaskenov/lapin-vpn/issues/33) Split DNS by domain with `/etc/resolver`

## 0.9: Split modes and gateway DNS

- `systemDnsForGateway`: keep the gateway on the Mac's DNS under `domains`
- [#41](https://github.com/kaskenov/lapin-vpn/issues/41) `splitMode` include/exclude with separate list sets (`excludeRoutes` / `excludeHosts` / `excludeDomains`)

## 1.0: GUI

- [#37](https://github.com/kaskenov/lapin-vpn/issues/37) Privileged helper as the CLI's alternative to sudo
- [#36](https://github.com/kaskenov/lapin-vpn/issues/36) `Lapin.app`: menu bar front-end for the CLI
- [#32](https://github.com/kaskenov/lapin-vpn/issues/32) Autostart profiles at login

## Later

- [#30](https://github.com/kaskenov/lapin-vpn/issues/30) SAML/SSO login through the browser: openconnect supports it only for AnyConnect, and it needs a SAML gateway to test against
- [#34](https://github.com/kaskenov/lapin-vpn/issues/34) SOCKS proxy mode without root
- [#11](https://github.com/kaskenov/lapin-vpn/issues/11) Submit the formula to homebrew-core, once the project has users

## Not planned

- L2TP over IPsec ([#12](https://github.com/kaskenov/lapin-vpn/issues/12)): openconnect doesn't support it, and driving macOS's built-in VPN is a different tool.
- Generating TOTP codes from a stored secret: see Direction.
