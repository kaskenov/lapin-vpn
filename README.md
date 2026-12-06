# lapin

A small macOS CLI for **split-tunnel VPN** connections. It wraps [`openconnect`](https://www.infradead.org/openconnect/) and [`vpn-slice`](https://github.com/dlenski/vpn-slice) so that only the subnets and hosts you list go through the VPN. Everything else uses your normal connection.

```sh
lapin create work     # describe the VPN once
lapin password work   # save its password in the keychain
lapin work            # connect; Ctrl+C disconnects
```

- **Several profiles:** one JSON file per VPN in `~/.config/lapin/`.
- **Password in the keychain:** stored in your login keychain and passed to `openconnect` through stdin, so it never appears in `ps`, in shell history, or in a file.
- **Clean disconnect:** Ctrl+C makes `openconnect` and `vpn-slice` remove their routes and `/etc/hosts` entries before `lapin` exits.

## Install

You need macOS, [Homebrew](https://brew.sh), and an administrator account. lapin finds `openconnect` and `vpn-slice` under your Homebrew prefix: `$HOMEBREW_PREFIX` if it's set, otherwise `/opt/homebrew` (Apple Silicon) or `/usr/local` (Intel), whichever has `bin/brew`, otherwise what `brew --prefix` says. `lapin doctor` shows the prefix it found. Tool paths set in a profile always win ([see below](#profile-format)).

```sh
brew install kaskenov/tap/lapin-vpn
```

That installs the `lapin` command, plus `openconnect` and `vpn-slice`. The binary is signed and notarized by Apple, so nothing is compiled on your Mac.

### Shell completions

Homebrew also installs completions for zsh, bash, and fish. Tab completes the commands, their options, and the profile names from `~/.config/lapin/` after `lapin` and the commands that take a profile.

- **zsh:** works if your `~/.zshrc` adds Homebrew's functions to `fpath` before `compinit`. Oh My Zsh and most setups that run `brew shellenv` already do this. Otherwise add:
  ```sh
  FPATH="$(brew --prefix)/share/zsh/site-functions:${FPATH}"
  autoload -Uz compinit && compinit
  ```
- **bash:** needs the `bash-completion` package loaded from your shell profile (`brew install bash-completion`, then follow its caveats).
- **fish:** works with no setup.

Open a new terminal after installing.

## Set up a VPN

### Create a profile

```sh
lapin create work
```

This creates `~/.config/lapin/work.json` from a template and opens it in `nano` (or `$EDITOR` if you've set it). Fill in your VPN details ([profile format](#profile-format)), save with **Ctrl+O, Enter**, and exit with **Ctrl+X**.

### Save the password

```sh
lapin password work
```

What you type isn't shown. The password is stored in your login keychain.

To save it from a script or a password manager, pipe it in with `--stdin`. lapin reads the first line and strips the trailing newline:

```sh
op read op://Work/VPN/password | lapin password work --stdin
```

You can also skip this step. When no password is saved, `lapin work` asks for it, uses it for this run only (including reconnects), and once the connection has worked, offers to save it in the keychain.

### Password from a command

If your VPN password lives in 1Password, Bitwarden, `pass`, or similar, let lapin fetch it each time instead of copying it into the keychain:

```json
"passwordCommand": "op read op://Work/VPN/password"
```

lapin runs the command with `/bin/sh -c` as you, never as root, before each login, including reconnects, so a rotated password is picked up. The first line it prints is the password; the keychain isn't read, and `keychainService`/`keychainAccount` can be left out. The command's stdin and stderr stay on the terminal, so it can ask you to unlock the vault. If it fails or prints nothing, lapin stops with an error (during a reconnect, it counts as a failed attempt and tries again). `lapin list` and `lapin doctor` show "password from command" without running it, and `lapin password` refuses to save a password for such a profile.

### Connect

```sh
lapin work
```

Run it **without** `sudo`. It asks for your Mac password when it starts `openconnect` (or for Touch ID, [below](#touch-id-for-sudo)). Leave the terminal open while you need the VPN, and press **Ctrl+C** to disconnect.

To keep the VPN up without a terminal, use [background mode](#background-mode): `lapin up work -d`.

If the profile has no saved VPN password, lapin asks for it first (hidden input). After a connection that lasted, it asks once on exit: `Save the VPN password for 'work' in the keychain? [y/N]`. Answer `n` (or just press Enter) to never store it. Without a terminal (stdin is a pipe or a file), lapin doesn't ask and fails with `No saved password`.

## Commands

| Command | Description |
| --- | --- |
| `lapin [profile]` | Connect (same as `lapin connect`) |
| `lapin connect [profile]` | Connect using `~/.config/lapin/<profile>.json`; Ctrl+C disconnects |
| `lapin up [profile] [-d]` | Same as `connect`; with `-d` the connection keeps running in the background once it's up ([details](#background-mode)) |
| `lapin down [profile]`, `lapin down --all` | Disconnect, as Ctrl+C would, and wait until it's done. Works for background and foreground connections |
| `lapin logs [profile] [-f]` | Show a background connection's log; `-f` follows it |
| `lapin otp [profile] [--stdin]` | Send the one-time code a background connection waits for |
| `lapin create [profile]` | Create a profile from the template and open it in the editor |
| `lapin edit [profile]` | Open an existing profile in the editor |
| `lapin create\|edit [profile] --from-json <file\|->` | Write the whole profile from JSON (`-` reads stdin), without an editor. Refused if the JSON isn't a valid profile; the old file stays as it was |
| `lapin set <profile> <key> <value…>` | Change one key: `lapin set work routes 10.0.0.0/8 172.16.5.0/24`, `lapin set work reconnect off`, `lapin set work keepAlive.host 10.0.0.1`. Checked like `--from-json`. The file is rewritten with sorted keys |
| `lapin unset <profile> <key>` | Remove a key, so its default applies |
| `lapin password [profile] [--stdin]` | Save the profile's VPN password in the keychain. `--stdin` reads it from the first line of stdin instead of the terminal |
| `lapin show [profile] [--json]` | Print the profile as JSON with every default filled in (protocol, tool paths, HIP report, reconnect, keepAlive): what lapin will actually use. Never prints the password |
| `lapin copy <from> <to>` | Copy a profile. The copy gets `keychainService` `lapin.<to>` and a copy of the saved password (macOS may ask once for keychain access) |
| `lapin rename <from> <to>` | Like `copy`, then remove the old profile and its keychain item. Refused while `<from>` is connected |
| `lapin list [--json]` | Show all profiles, whether a password is saved, and which are connected |
| `lapin status [profile] [--verify] [--json]` | Show the tunnel interface, uptime, reconnects, routes, and `/etc/hosts` entries of connected profiles ([details](#check-the-tunnel)) |
| `lapin status [profile] --watch [--json]` | Print connection events as they happen, until Ctrl+C |
| `lapin doctor [--json]` | Check Homebrew tools, sudo, profiles, keychain passwords, stale `/etc/hosts` entries, and overlapping routes or hosts |
| `lapin cleanup [-y]` | Remove `/etc/hosts` entries that `vpn-slice` left behind after a crash, `kill -9`, or power loss, and lapin's `/etc/resolver` files of profiles that aren't connected. Lists them and asks first (`-y` skips the question) |
| `lapin remove <profile> [-y]` | Delete the profile and its saved password (asks first unless `-y`; refused while connected) |
| `lapin help`, `-h`, `--help` | Show help |
| `lapin --version`, `-v` | Show the version |

Scripts and front-ends: `--json` on `list`, `show`, `status`, and `doctor` prints machine-readable output, and errors as JSON too. `--non-interactive` (implied when stdin isn't a terminal) makes lapin fail with exit code 3 instead of asking for anything. Formats and exit codes are in [docs/cli-interface.md](docs/cli-interface.md).

`[profile]` defaults to `default`. The command names (`connect`, `up`, `down`, `logs`, `create`, `edit`, `password`, `show`, `copy`, `rename`, `list`, `status`, `doctor`, `cleanup`, `remove`, `set`, `unset`, `help`) can't be used as profile names.

## Profile format

`~/.config/lapin/<profile>.json`:

```json
{
  "$schema": "https://raw.githubusercontent.com/kaskenov/lapin-vpn/main/schema/profile.schema.json",
  "gateway": "vpn.company.com",
  "username": "your.name",
  "keychainService": "lapin.work",
  "keychainAccount": "your.name",
  "routes": ["10.20.0.0/16", "172.16.5.0/24"],
  "hosts": ["jira.company.com", "git.company.com"]
}
```

| Key | Required | Description |
| --- | --- | --- |
| `$schema` | no | URL of the [profile JSON Schema](schema/profile.schema.json). `lapin create` adds it, so editors such as VS Code, Cursor, and Zed complete the keys, show their descriptions, and flag typos. lapin itself ignores it |
| `gateway` | yes | VPN gateway address |
| `username` | yes | VPN login |
| `keychainService` | yes, unless `passwordCommand` is set | Keychain item service name. Keep it unique per profile (the template uses `lapin.<profile>`) |
| `keychainAccount` | yes, unless `passwordCommand` is set | Keychain item account name, usually your username |
| `passwordCommand` | no | Read the VPN password from a command instead of the keychain, e.g. `"op read op://Work/VPN/password"`. See [password from a command](#password-from-a-command) |
| `routes` | yes | Include mode: subnets to send through the VPN: IPv4/IPv6 CIDR like `10.20.0.0/16`, or a single IP. Checked when the profile is loaded |
| `hosts` | yes | Include mode: hostnames to resolve with the VPN's DNS. Each one is added to `/etc/hosts` and routed through the VPN. Can be `[]` |
| `domains` | no | Include mode: domains whose names are all looked up through the VPN's DNS while connected: `"company.com"` covers `jira.company.com` and anything else under it, including names added later. See [Split DNS](#split-dns) |
| `splitMode` | no | `"include"` (default) or `"exclude"`. Each mode has its own lists. Include uses `routes` / `hosts` / `domains`. Exclude sends everything through the VPN except `excludeRoutes` / `excludeHosts` / `excludeDomains`. See [Split modes](#split-modes) |
| `systemDnsForGateway` | no | `true`: resolve the gateway hostname via the Mac's DNS while connected (more specific `/etc/resolver/<gateway>`). Use when the gateway sits under `domains`. See [Split DNS](#split-dns) |
| `excludeRoutes` | no | Exclude mode: subnets that bypass the VPN |
| `excludeHosts` | no | Exclude mode: hostnames resolved at connect (Mac DNS); their addresses bypass the VPN |
| `excludeDomains` | no | Exclude mode: Mac DNS for the domain, and apex addresses looked up at connect bypass the VPN |
| `protocol` | no | `openconnect` protocol: `gp` (GlobalProtect, default), `anyconnect`, `nc`, `pulse`, `fortinet`, `f5`, `array` |
| `openconnectPath` | no | Default `<prefix>/bin/openconnect`, where `<prefix>` is the Homebrew prefix (`/opt/homebrew` on Apple Silicon, `/usr/local` on Intel) |
| `vpnSlicePath` | no | Default `<prefix>/bin/vpn-slice` |
| `hipReport` | no | Script that answers GlobalProtect HIP checks (`--csd-wrapper`). For `gp` it defaults to openconnect's `<prefix>/opt/openconnect/libexec/openconnect/hipreport.sh`; `""` turns it off |
| `reconnect` | no | Default `true`: when the connection drops and openconnect gives up (e.g. `Cookie was rejected by server`), log in again with the saved password. Retries with a growing delay (up to 60s) and stops after 10 failed tries in a row. A connection that fails within its first minute isn't retried |
| `onConnect` | no | Command to run once the tunnel is up, and again after each reconnect, e.g. `"~/bin/work-up.sh"`. See [hooks](#hooks) |
| `onDisconnect` | no | Command to run after the tunnel goes down, e.g. `"~/bin/work-down.sh"` |
| `notifications` | no | Default `true`: a macOS notification when the connection drops and lapin starts reconnecting, when the reconnect succeeds, and when lapin gives up. Not on the first connect or on Ctrl+C. They come from Script Editor (`osascript`), so allow its notifications in System Settings ▸ Notifications if none appear |
| `mfa` | no | `"prompt"`: when the server asks for a one-time code after the password, lapin asks for it on the terminal (hidden) and sends it to openconnect. The code is never stored. Reconnects wait for you to press Enter (with a notification), since each login needs a new code; in background mode they wait for `lapin otp <profile>` instead; the sleep/network-change check is off, because openconnect can resume its session without a code |
| `reconnectOnNetworkChange` | no | Default `true`: after wake from sleep or a change of network, lapin gives openconnect 15 seconds to resume the session, pinging `keepAlive.host` (or the first entry of `hosts`). If it doesn't answer, lapin logs in again right away instead of waiting for openconnect to give up. Needs `reconnect`. Profiles with only `routes` and no `keepAlive.host` are not checked, because a subnet address may not answer pings |
| `openconnectArguments` | no | Extra `openconnect` options passed as-is, e.g. `["--reconnect-timeout=600"]` to keep resuming a dropped session for 10 minutes before logging in again |
| `certificate` | no | Client certificate file (PEM or PKCS#12) for gateways that require one, passed to `openconnect` as `--certificate`. `~` is expanded. See [client certificates](#client-certificates) |
| `certificateKey` | no | The certificate's private key when it's in a separate file, passed as `--sslkey` |
| `keepAlive` | no | Keeps the gateway from closing the session as idle (`Idle timeout is 180 minutes` in the openconnect output). `{}` pings the first entry of `hosts` (or the first route's address) once every 5 minutes. Set `host` to pick another address that goes through the VPN, and `intervalMinutes` to change how often: `{"host": "10.20.30.40", "intervalMinutes": 10}` |

lapin warns about keys it doesn't know, which are usually typos: `lapin: warning: unknown key 'keepalive' in work.json`. It shows the warning when you connect, after `lapin edit`, and in `lapin doctor`; the profile still works.

### Hooks

`onConnect` and `onDisconnect` run a command when the tunnel comes up and after it goes down, to mount a share, start an SSH tunnel, or undo it:

```json
"onConnect": "~/bin/work-up.sh",
"onDisconnect": "~/bin/work-down.sh"
```

- They run with `/bin/sh -c` as **you, never as root**. lapin isn't root, and the hooks aren't passed to openconnect's `-s` script. Use `sudo` inside the hook if you really need it.
- `onConnect` runs once lapin sees the tunnel interface carry the profile's routes or hosts, and again after each successful reconnect. `onDisconnect` runs after openconnect exits, before lapin exits or waits to reconnect, and only for sessions whose tunnel came up.
- Environment: `LAPIN_PROFILE`, `LAPIN_INTERFACE` (`utun4`), and `LAPIN_EVENT` (`connect`, `reconnect`, or `disconnect`). A leading `~` is expanded. stdin is `/dev/null`; output goes to lapin's terminal.
- A failing hook only prints a warning. A hook still running after 30 seconds is stopped, together with anything it started.

### Client certificates

If the gateway wants a client certificate, point `certificate` (and `certificateKey`, if the key is a separate file) at the files:

```json
"certificate": "~/.config/lapin/work-cert.pem",
"certificateKey": "~/.config/lapin/work-key.pem"
```

lapin checks when loading the profile that the files exist and that you can read them. `openconnect` runs as root, so it can read them too. Keep them private with `chmod 600`; `lapin doctor` warns if the private key is readable by other users. The key must not be protected by a passphrase: lapin can't answer openconnect's passphrase prompt. Certificates in the macOS keychain or on a smart card (`pkcs11:`) aren't supported yet.

List each host **exactly**. `vpn-slice` looks up each name once, when you connect, so `company.com` does not cover `jira.company.com`, and wildcards aren't supported.

## Split DNS

`hosts` takes exact names, resolved once when you connect. For a whole internal domain, list it in `domains` instead:

```json
"domains": ["company.com", "corp.internal"],
"systemDnsForGateway": true
```

While the profile is connected, every name under those domains (`jira.company.com`, `build.corp.internal`, and ones that didn't exist when you connected) is looked up through the DNS servers the gateway sends, on every lookup, so changed addresses are picked up too. Names outside them use your normal DNS. lapin does this with macOS's per-domain resolver files (`man 5 resolver`): it writes `/etc/resolver/company.com` when the tunnel comes up and removes it when it goes down. `vpn-slice` routes the VPN's DNS servers through the tunnel as before.

- **The addresses still need routes.** A name resolves through the VPN, but traffic goes through the tunnel only if its address is inside `routes`. `dscacheutil -q host -a name jira.company.com` shows the address; check it against `routes`, or add the address or its subnet.
- **Check it:** `lapin status` lists each domain with ✓ and its DNS servers while connected; `dscacheutil -q host -a name jira.company.com` should resolve while connected and fail (or give the public address) after you disconnect.
- **Other files are left alone.** lapin's files start with `# lapin <profile> <interface>`. If `/etc/resolver/company.com` already exists and isn't lapin's (another VPN client, or your own), lapin leaves it and warns; that domain then doesn't use this VPN's DNS.
- **After a crash** (`kill -9`, power loss) the files stay behind, and lookups for those domains fail until they're gone. Run `lapin cleanup`; `lapin doctor` warns about them. Connecting the same profile again also replaces them.
- **The gateway's own name** (`vpn.company.com` under `company.com`) is looked up through the VPN's DNS too while connected; lapin warns about it. Set `"systemDnsForGateway": true` to keep the Mac's DNS for that name (lapin writes a more specific `/etc/resolver/vpn.company.com`). The connection itself isn't affected either way (openconnect keeps the address it connected to).
- `hosts` still works, for single names outside your `domains`.

## Split modes

`splitMode` chooses which list set is active (Amnezia-style: each mode has its own lists; switching mode does not flip the meaning of one list).

**Include** (default) — only listed traffic through the VPN:

```json
"splitMode": "include",
"routes": ["10.20.0.0/16"],
"hosts": ["jira.company.com"],
"domains": ["company.com"],
"systemDnsForGateway": true
```

**Exclude** — everything through the VPN except the exclude lists:

```json
"splitMode": "exclude",
"routes": [],
"hosts": [],
"excludeRoutes": ["192.168.0.0/16"],
"excludeHosts": ["printer.local"],
"excludeDomains": ["youtube.com"]
```

lapin drives vpn-slice with `--route-internal --route-splits` plus `0.0.0.0/0` / `::/0`, and `%` bypasses for `excludeRoutes` and for addresses resolved from `excludeHosts` / `excludeDomains` at connect time. `excludeDomains` also get Mac DNS via `/etc/resolver`. Host/domain bypasses are best-effort: CDN addresses can change until you reconnect. Keep `keepAlive.host` set to something that answers through the tunnel if you use sleep/network-change reconnect.

## Check the tunnel

While connected, run `lapin status` in another terminal:

```text
$ lapin status
work  ● connected since 09:12 (2h 14m)
  interface  utun4  192.168.250.17
  routes     ✓ 10.20.0.0/16  via utun4
             ✗ 172.16.5.0/24  via en0
  hosts      ✓ dns0.utun4  10.20.0.2
             ✓ jira.company.com  10.20.1.5
  domains    ✓ company.com  10.20.0.2
```

For each connected profile (or only the one you name) it shows the tunnel interface and its address, how long lapin has been connected and how often it reconnected, whether each route in the profile goes through the tunnel, and the `/etc/hosts` entries `vpn-slice` added for that tunnel. It doesn't need `sudo`.

- `lapin status --verify` exits with status 1 if a route or host doesn't go through its tunnel, a profile host has no `/etc/hosts` entry, or a domain has no working resolver file. Use it in scripts. A named profile that isn't connected exits with status 4, with or without `--verify`.
- `lapin status --json` prints the same as JSON ([format below](#status-json)).
- `lapin status --watch` prints a line whenever a connection changes: connecting, connected, lost, reconnecting, gave up, disconnected. With `--json`, one JSON object per line ([format](docs/cli-interface.md#events)), for menu bar tools and scripts.

`curl ifconfig.me` should still show your normal public IP: traffic outside the profile's routes doesn't go through the VPN.

### Status JSON

```json
{
  "schemaVersion": 1,
  "profiles": [
    {
      "name": "work",
      "connected": true,
      "error": null,
      "pid": 4242,
      "startedAt": "2026-12-05T06:12:03Z",
      "sessionStartedAt": "2026-12-05T06:12:03Z",
      "reconnects": 0,
      "interface": "utun4",
      "address": "192.168.250.17",
      "routes": [{ "route": "10.20.0.0/16", "interface": "utun4", "ok": true }],
      "hosts": [{ "address": "10.20.1.5", "names": ["jira.company.com"], "interface": "utun4", "ok": true }],
      "missingHosts": [],
      "domains": [
        { "domain": "company.com", "nameservers": ["10.20.0.2"], "ok": true, "problem": null, "excluded": false },
        { "domain": "vpn.company.com", "nameservers": ["1.1.1.1"], "ok": true, "problem": null, "excluded": true }
      ],
      "verified": true
    }
  ]
}
```

- Every key is always present. Unknown values are `null`: `interface` while the tunnel is still coming up; `pid`, `startedAt`, `sessionStartedAt`, and `reconnects` for a session started by lapin 0.4 or older, which lapin can't time. In that case the interface is inferred from `/etc/hosts` and the routing table.
- Without a profile argument, `profiles` lists only connected profiles. With one, it has that profile, with `"connected": false` if it isn't.
- `routes[].interface` and `hosts[].interface` are the interfaces macOS actually uses for that subnet or address (`null` if no route matches); `ok` means it's the tunnel.
- `domains[].problem` says why a domain doesn't resolve through the tunnel: `missing` (no resolver file; the gateway may have sent no DNS servers), `foreign` (another program's file), `profile` (another connected profile's file), `interface` (written for an earlier tunnel), or `route` (a DNS server isn't routed through the tunnel). `ok` is `true` when it's `null`.
- `verified` is `true` when the profile is connected and every route, host entry, profile host, and domain goes through the tunnel; it's what `--verify` checks.
- Dates are ISO 8601 in UTC. Keys may be added in later versions without changing `schemaVersion`; it changes only if existing keys change meaning or go away.

While connected, lapin keeps this information in `~/.config/lapin/.<profile>.state` and deletes the file when it exits. A file left behind by a crash is ignored.

## Background mode

```sh
lapin up work -d     # connect, then keep running in the background
lapin logs work -f   # follow its output
lapin down work      # disconnect (or: lapin down --all)
```

`lapin up work -d` does everything `lapin work` does until the tunnel is up: it reads the password (or asks for it), sudo asks for your Mac password (or Touch ID), and you see the output. Then it returns, and the connection keeps running without a terminal: you can close it. Reconnects, keepAlive, recovery after sleep, hooks, and notifications work as in the foreground. `lapin status` and `lapin list` show it as connected in the background.

Its output (lapin's and openconnect's) goes to `~/Library/Logs/lapin/<profile>.log`, one timestamped line at a time; past 1 MB the file moves to `<profile>.log.1`. `lapin down work` disconnects it the way Ctrl+C does (routes and `/etc/hosts` entries are removed) and waits until it's done. It works for foreground connections too.

**How it gets root without a terminal.** sudo needs a terminal to ask for a password, and macOS sudo remembers your password per terminal, so a lapin running in the background can't call sudo again when it reconnects. Instead, the sudo that runs in the foreground starts a small root helper (lapin itself) that stays running. The helper can only start and stop the exact openconnect command you approved, and only when the background lapin asks over a socket in `~/.config/lapin/` that only you can use. It exits when the background lapin does, stopping openconnect first. Passwords, the keychain, and hooks never run as root.

**One-time codes.** With `"mfa": "prompt"`, `lapin up work -d` asks for the first code on the terminal as usual. When a background connection needs a new code (each reconnect does), you get a notification; send the code from any terminal:

```sh
lapin otp work           # asks for the code, hidden
lapin otp work --stdin   # reads it from stdin, for scripts and menu-bar apps
```

## Integrations

### SwiftBar and xbar

A menu bar plugin shows whether a VPN is up and lets you connect and disconnect from the menu. The icon shows connected, nothing connected, or something that needs a look (still connecting, waiting for a one-time code, or routes and hosts that don't go through the tunnel). The menu lists every profile with its interface and uptime, with Connect (`lapin up -d`, in Terminal so sudo can ask for your password), Disconnect, Enter one-time code, and Show log. It refreshes every 30 seconds.

The plugin is in the release zip and in this repository at `integrations/swiftbar/lapin.30s.sh`. Copy it into the plugin folder:

```sh
plugin="$(brew --caskroom)/lapin-vpn/$(lapin --version | awk '{print $2}')/integrations/swiftbar/lapin.30s.sh"

# SwiftBar (brew install --cask swiftbar): the folder picked on first launch
# (if this fails, its menu has Open Plugin Folder)
cp "$plugin" "$(defaults read com.ameba.SwiftBar PluginDirectory)/"

# xbar (brew install --cask xbar)
cp "$plugin" ~/Library/Application\ Support/xbar/plugins/
```

Then refresh the app's plugins. The plugin finds lapin in `PATH`, `/opt/homebrew/bin`, or `/usr/local/bin`; set `LAPIN_PATH` in the plugin's environment for another location. It reads only the documented JSON from `lapin list --json` and `lapin status --json` ([docs/cli-interface.md](docs/cli-interface.md)) and tells you to update when the format changes.

Other front-ends can use the same interface: JSON output, exit codes, `lapin status --watch --json` events, and `lapin otp --stdin`.

## Several VPNs at once

Run each profile in its own terminal:

```sh
lapin work      # terminal 1
lapin client    # terminal 2
```

Each `openconnect` creates its own tunnel interface (`utun4`, `utun5`, …). `vpn-slice` tags its `/etc/hosts` lines with that interface's name and locks the file while writing, so each tunnel adds and removes only its own entries. `lapin list` shows which profiles are connected, and `lapin status` shows each one's tunnel interface.

What lapin checks for you:

- **The same profile can't be connected twice.** A second `lapin work` is refused while the first is running. This uses a lock (`~/.config/lapin/.work.lock`) that macOS releases automatically when lapin exits, even after a crash or `kill -9`, so a profile never stays stuck as "connected".
- **Conflicts with connected profiles cause warnings.** When you connect, lapin compares the new profile with the profiles that are already connected and warns (but still connects) about:
  - **Overlapping subnets:** e.g. `10.20.0.0/16` vs `10.0.0.0/8`. macOS sends traffic in the overlap through whichever tunnel connected last, and when one tunnel disconnects it can take the shared route with it. Use the narrowest subnets you can and keep them distinct between profiles.
  - **The same host in both profiles:** `/etc/hosts` gets two entries and the first one wins. List each host in only one profile.
  - **The same domain in both profiles:** only one resolver file can exist for it, so the domain keeps resolving through the profile that connected first. A more specific domain (`dev.company.com` in one profile, `company.com` in another) is fine: macOS uses the most specific match.
  - **The same gateway and login:** most gateways allow only one session per user, so the new connection usually disconnects the other one. Profiles that use the same gateway with different accounts are fine.

Other limitations:

- **DNS servers can overlap too.** `vpn-slice` ignores the split routes the gateway pushes (it would add them only with `--route-splits`), but it always routes each VPN's DNS servers through that VPN's tunnel. If two VPNs give you the same DNS server IP (e.g. both use `10.0.0.2`), only one tunnel can reach it, and name lookups for the other profile fail. Check with `netstat -rn` while both tunnels are connected.
- **One terminal each.** Each connection runs in the foreground of its own terminal, and each `sudo` asks for your Mac password separately (unless sudo remembers it from a recent prompt).
- **Only lapin connections are checked.** VPNs started some other way (another `openconnect`, a vendor VPN app) aren't visible to these checks.

## Touch ID for sudo

`lapin` runs `openconnect` through `sudo`, so macOS must approve becoming root. Touch ID can replace typing your Mac password for that step. This is separate from the **keychain** dialog that appears when lapin reads the **VPN** password you saved with `lapin password`.

On macOS 14+, edit **`/etc/pam.d/sudo_local`** (included from `/etc/pam.d/sudo`; survives most system updates). If the file does not exist yet:

```sh
sudo cp /etc/pam.d/sudo_local.template /etc/pam.d/sudo_local
sudo nano /etc/pam.d/sudo_local
```

### Terminal.app only

Uncomment the `pam_tid` line (remove the leading `#`):

```text
auth       sufficient     pam_tid.so
```

Or in one command:

```sh
sed 's/^#auth/auth/' /etc/pam.d/sudo_local.template | sudo tee /etc/pam.d/sudo_local
```

Test: `sudo -k` then `sudo whoami`. You should get a Touch ID prompt.

### Cursor, Xcode integrated terminal, tmux, or screen

Those environments are not attached to the GUI session Touch ID needs. Install **[`pam-reattach`](https://github.com/fabianishere/pam_reattach)** first (do not add the line to `sudo_local` until this file exists):

```sh
brew install pam-reattach
ls /opt/homebrew/lib/pam/pam_reattach.so
```

Then put **both** lines in `/etc/pam.d/sudo_local` in this order (`pam_reattach` above `pam_tid`):

```text
auth       optional       /opt/homebrew/lib/pam/pam_reattach.so
auth       sufficient     pam_tid.so
```

Test again: `sudo -k` then `sudo whoami`, then `lapin <profile>`.

If `sudo` breaks with `unable to initialize PAM: No such file or directory`, a line in `sudo_local` references a missing `.so` file. Install the package (`brew install pam-reattach`) or edit `sudo_local` back to only `pam_tid.so`. While `sudo` is broken, fixing the file may require Recovery Mode if macOS refuses to overwrite `/etc/pam.d/` from a script.

`lapin doctor` reads `/etc/pam.d/sudo_local` and warns if a PAM module path (e.g. `pam_reattach`) is missing.

This applies to every `sudo` command, not only lapin. Touch ID is unavailable over SSH, with the lid closed, and without `pam_reattach` in detached terminals. It falls back to your password. To disable Touch ID for sudo: `sudo rm /etc/pam.d/sudo_local`.

Do not add a `NOPASSWD` sudoers rule for `openconnect`. `openconnect -s` runs any script as root, and `/opt/homebrew/bin` is writable by your user, so such a rule lets any program running as you get root without a password.

## Troubleshooting

| Problem | Fix |
| --- | --- |
| `run without sudo` | Run `lapin …` without `sudo`. It calls `sudo` itself. |
| `Profile 'x' not found` | `lapin create x`, or check `lapin list`. |
| `No saved password for 'x'` | Only shown without a terminal; in a terminal lapin asks for the password. Run `lapin password x` (or `… \| lapin password x --stdin`). If you changed `keychainService`/`keychainAccount`, save the password again. |
| A dialog says "lapin wants to use your confidential information…" | This is the **login keychain**, not `sudo`. Enter your **Mac login** password and click **Always Allow** on the `lapin` binary you actually run (after Homebrew, usually `/opt/homebrew/bin/lapin`). An upgrade replaces that binary and may ask again. |
| `sudo: unable to initialize PAM: No such file or directory` | `/etc/pam.d/sudo_local` points at a PAM module that is missing (often `pam_reattach`). Run `brew install pam-reattach` and check `ls /opt/homebrew/lib/pam/pam_reattach.so`, or edit `sudo_local` to only use `pam_tid.so`. |
| `Not executable: …/bin/openconnect` or `…/bin/vpn-slice` | `brew install openconnect vpn-slice`. `lapin doctor` shows which Homebrew prefix lapin uses; set `openconnectPath`/`vpnSlicePath` if the tools live elsewhere. |
| `Server asked us to submit HIP report`, then `Cookie was rejected by server` | The gateway wants a HIP report. `gp` profiles send one by default; check that `hipReport` isn't `""` and the script exists. |
| Login fails, or the gateway wants MFA/SAML | For a one-time code after the password (TOTP, SMS, RADIUS challenge), set `"mfa": "prompt"`. Browser-based SAML/SSO login and push approvals aren't supported. |
| An internal host doesn't resolve | Add its full hostname to `hosts`, then reconnect. |
| `route '…' is not a subnet` | `routes` only takes subnets or IPs. Move hostnames to `hosts`. |
| `Profile 'x' is already connected in another terminal` | Find that terminal and use it, or press Ctrl+C there first. `lapin list` shows what's connected. |
| `/etc/hosts` entries remain after a crash, `kill -9`, or power loss | Run `lapin cleanup`. It removes lines tagged `vpn-slice-utunN AUTOCREATED` whose tunnel is gone or belongs to no connected lapin profile, with one `sudo` call, and leaves the rest of the file untouched. `lapin doctor` warns when there are any. Disconnecting normally with Ctrl+C cleans them up for you. |

## Uninstall

```sh
lapin list                          # note your profiles
lapin remove <profile>              # for each profile (also deletes its keychain password)
brew uninstall lapin-vpn
rm -rf ~/.config/lapin
sudo rm -f /etc/pam.d/sudo_local    # if you enabled Touch ID for sudo and want it off
```

`brew uninstall` removes `lapin`. `openconnect` and `vpn-slice` stay installed until you uninstall them yourself.

## Roadmap

What's planned for the next releases is in [ROADMAP.md](ROADMAP.md).

## Contributing

Build, test, and release instructions are in [CONTRIBUTING.md](CONTRIBUTING.md).

## License

MIT. See [LICENSE](LICENSE).
