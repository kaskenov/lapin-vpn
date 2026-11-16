# lapin

A small macOS CLI for **split-tunnel VPN** connections. It wraps [`openconnect`](https://www.infradead.org/openconnect/) and [`vpn-slice`](https://github.com/dlenski/vpn-slice) so that only the subnets and hosts you list go through the VPN. Everything else uses your normal connection.

```sh
lapin create work     # describe the VPN once
lapin password work   # save its password in the keychain
lapin work            # connect; Ctrl+C disconnects
```

- **Several profiles:** keep one JSON file per VPN in `~/.config/lapin/`.
- **Password in the keychain:** the VPN password is stored in your login keychain and passed to `openconnect` through stdin, so it never appears in `ps`, in shell history or in a file.
- **Clean disconnect:** Ctrl+C makes `openconnect` and `vpn-slice` remove their routes and `/etc/hosts` entries before `lapin` exits.

## Requirements

- macOS on Apple Silicon. On Intel Macs, Homebrew installs to `/usr/local/bin`, so set the paths in your profile ([see below](#profile-format)).
- Xcode (to build)
- [Homebrew](https://brew.sh)
- An administrator account (for `sudo`)

## Installation

### 1. Install dependencies

```sh
brew install openconnect vpn-slice
```

Check that they're in place:

```sh
openconnect --version
vpn-slice --version
```

### 2. Build

Use Xcode (open `lapin.xcodeproj`, choose **Product ▸ Build**) or the terminal:

```sh
cd path/to/lapin
xcodebuild -project lapin.xcodeproj -scheme lapin -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build
```

Or with Swift Package Manager, which only needs the Command Line Tools (`xcode-select --install`), not full Xcode:

```sh
cd path/to/lapin
swift build -c release    # binary: .build/release/lapin
```

If you build this way, copy `.build/release/lapin` in the next step instead.

### 3. Install the binary

```sh
sudo mkdir -p /usr/local/bin
sudo cp build/Build/Products/Release/lapin /usr/local/bin/lapin
rm -rf build
```

Check it:

```sh
lapin help
```

> **While developing**, you can link to Xcode's Debug build instead, so every ⌘B updates the command right away:
> ```sh
> sudo ln -sf ~/Library/Developer/Xcode/DerivedData/lapin-*/Build/Products/Debug/lapin /usr/local/bin/lapin
> ```
> The DerivedData path changes if Xcode recreates it; if that happens, run the command again.

### 4. Create your first profile

```sh
lapin create work
```

This creates `~/.config/lapin/work.json` from a template and opens it in `nano` (or `$EDITOR` if you've set it). Fill in your VPN details (see [Profile format](#profile-format)), save with **Ctrl+O, Enter** and exit with **Ctrl+X**.

### 5. Save the password

```sh
lapin password work
```

What you type isn't shown. The password is stored in your login keychain.

### 6. Connect

```sh
lapin work
```

Run it **without** `sudo`. It asks for your Mac password when it starts `openconnect` (or for Touch ID, see [below](#optional-use-touch-id-instead-of-typing-your-mac-password)). Leave the terminal open while you need the VPN, and press **Ctrl+C** to disconnect.

## Commands

| Command | Description |
| --- | --- |
| `lapin [profile]` | Connect (same as `lapin connect`) |
| `lapin connect [profile]` | Connect using `~/.config/lapin/<profile>.json`; Ctrl+C disconnects |
| `lapin create [profile]` | Create a profile from the template and open it in the editor |
| `lapin edit [profile]` | Open an existing profile in the editor |
| `lapin password [profile]` | Save the profile's VPN password in the keychain |
| `lapin list` | Show all profiles, whether a password is saved, and which are connected |
| `lapin remove <profile>` | Delete the profile and its saved password (asks first; refused while connected) |
| `lapin help`, `-h`, `--help` | Show help |
| `lapin --version`, `-v` | Show the version |

`[profile]` defaults to `default`. The command names (`connect`, `create`, `edit`, `password`, `list`, `remove`, `help`) can't be used as profile names.

## Profile format

`~/.config/lapin/<profile>.json`:

```json
{
  "host": "vpn.company.com",
  "username": "your.name",
  "keychainService": "lapin.work",
  "keychainAccount": "your.name",
  "routes": ["10.20.0.0/16", "172.16.5.0/24"],
  "hosts": ["jira.company.com", "git.company.com"]
}
```

| Key | Required | Description |
| --- | --- | --- |
| `host` | yes | VPN gateway address |
| `username` | yes | VPN login |
| `keychainService` | yes | Keychain item service name. Keep it unique per profile (the template uses `lapin.<profile>`) |
| `keychainAccount` | yes | Keychain item account name, usually your username |
| `routes` | yes | Subnets to send through the VPN: IPv4/IPv6 CIDR like `10.20.0.0/16`, or a single IP. Checked when the profile is loaded |
| `hosts` | yes | Hostnames to resolve with the VPN's DNS. Each one is added to `/etc/hosts` and routed through the VPN. Can be `[]` |
| `protocol` | no | `openconnect` protocol: `gp` (GlobalProtect, default), `anyconnect`, `nc`, `pulse`, `fortinet`, `f5`, `array` |
| `openconnectPath` | no | Default `/opt/homebrew/bin/openconnect` |
| `vpnSlicePath` | no | Default `/opt/homebrew/bin/vpn-slice` |
| `hipReport` | no | Script that answers GlobalProtect HIP checks (`--csd-wrapper`). For `gp` it defaults to openconnect's `/opt/homebrew/opt/openconnect/libexec/openconnect/hipreport.sh`; `""` turns it off |
| `reconnect` | no | Default `true`: when the connection drops and openconnect gives up (e.g. `Cookie was rejected by server`), log in again with the saved password. Retries with a growing delay (up to 60s) and stops after 10 failed tries in a row. A connection that fails within its first minute isn't retried |
| `openconnectArguments` | no | Extra `openconnect` options passed as-is, e.g. `["--reconnect-timeout=600"]` to keep resuming a dropped session for 10 minutes before logging in again |

Note on `hosts`: list each host **exactly**. `vpn-slice` looks up each name once, when you connect, so `company.com` does **not** cover `jira.company.com`, and wildcards aren't supported.

## Checking that it works

While connected, run these in another terminal:

```sh
netstat -rn | grep utun          # only your subnets should go through the utun interface
grep vpn-slice /etc/hosts        # the entries added for your hosts
curl ifconfig.me                 # should be your normal public IP (traffic not going through the VPN)
```

## Running several profiles at once

This works: run each profile in its own terminal:

```sh
lapin work      # terminal 1
lapin client    # terminal 2
```

Each `openconnect` creates its own tunnel interface (`utun4`, `utun5`, …). `vpn-slice` tags its `/etc/hosts` lines with that interface's name and locks the file while writing, so each tunnel adds and removes only its own entries. `lapin list` shows which profiles are connected.

What lapin checks for you:

- **The same profile can't be connected twice.** A second `lapin work` is refused while the first is running. This uses a lock (`~/.config/lapin/.work.lock`) that macOS releases automatically when lapin exits, even after a crash or `kill -9`, so a profile never stays stuck as "connected".
- **Conflicts with connected profiles cause warnings.** When you connect, lapin compares the new profile with the profiles that are already connected and warns (but still connects) about:
  - **Overlapping subnets:** e.g. `10.20.0.0/16` vs `10.0.0.0/8`. macOS sends traffic in the overlap through whichever tunnel connected last, and when one tunnel disconnects it can take the shared route with it. Use the narrowest subnets you can and keep them distinct between profiles.
  - **The same host in both profiles:** `/etc/hosts` gets two entries and the first one wins. List each host in only one profile.
  - **The same gateway and login:** most gateways allow only one session per user, so the new connection usually disconnects the other one. Profiles that use the same gateway *with different accounts* are fine.

Other limitations:

- **DNS servers can overlap too.** `vpn-slice` ignores the split routes the gateway pushes (it would add them only with `--route-splits`), but it always routes each VPN's DNS servers through that VPN's tunnel. If two VPNs give you the same DNS server IP (e.g. both use `10.0.0.2`), only one tunnel can reach it, and name lookups for the other profile fail. Check with `netstat -rn` while both tunnels are connected.
- **One terminal each.** Each connection runs in the foreground of its own terminal, and each `sudo` asks for your Mac password separately (unless sudo remembers it from a recent prompt).
- **Only lapin connections are checked.** VPNs started some other way (another `openconnect`, a vendor VPN app) aren't visible to these checks.

## Troubleshooting

| Problem | Fix |
| --- | --- |
| `run without sudo` | Run `lapin …` without `sudo`. It calls `sudo` itself. |
| `Profile 'x' not found` | `lapin create x`, or check `lapin list`. |
| `No saved password for 'x'` | `lapin password x`. If you changed `keychainService`/`keychainAccount`, save the password again. |
| A dialog says "lapin wants to use your confidential information…" | Click **Always Allow**. After a rebuild it may ask again; if it keeps failing, run `lapin password x` again. |
| `Not executable: /opt/homebrew/bin/…` | `brew install openconnect vpn-slice`, or set `openconnectPath`/`vpnSlicePath`. |
| `Server asked us to submit HIP report`, then `Cookie was rejected by server` | The gateway wants a HIP report. `gp` profiles send one by default; check that `hipReport` isn't `""` and the script exists. |
| Login fails, or the gateway wants MFA/SAML | `lapin` only supports username/password login (`--passwd-on-stdin`). |
| An internal host doesn't resolve | Add its full hostname to `hosts`, then reconnect. |
| `route '…' is not a subnet` | `routes` only takes subnets or IPs. Move hostnames to `hosts`. |
| `Profile 'x' is already connected in another terminal` | Find that terminal and use it, or press Ctrl+C there first. `lapin list` shows what's connected. |
| `/etc/hosts` entries remain after a crash or `kill -9` | Remove lines ending in `vpn-slice-utunN AUTOCREATED` with `sudo nano /etc/hosts`. Disconnecting normally with Ctrl+C cleans them up for you. |

### Optional: use Touch ID instead of typing your Mac password

`openconnect` needs root, so `sudo` always asks for permission, but it can accept your fingerprint instead of your password. macOS ships a template for this, and the file it creates survives system updates:

```sh
sed 's/^#auth/auth/' /etc/pam.d/sudo_local.template | sudo tee /etc/pam.d/sudo_local
```

This applies to every `sudo` command, not just lapin. It falls back to your password over SSH, when the lid is closed, and in `tmux`/`screen` unless you also install [`pam-reattach`](https://github.com/fabianishere/pam_reattach). To undo it: `sudo rm /etc/pam.d/sudo_local`.

> **Don't use a `NOPASSWD` sudoers rule for `openconnect`.** `openconnect -s` runs any script as root, and `/opt/homebrew/bin` is writable by your user. So such a rule lets any program running as you get root without a password.

## Uninstall

```sh
lapin list                               # note your profiles
lapin remove <profile>                   # for each profile (also deletes its keychain password)
sudo rm /usr/local/bin/lapin
rm -rf ~/.config/lapin
sudo rm -f /etc/pam.d/sudo_local          # if you enabled Touch ID for sudo and want it off
```

## License

MIT. See [LICENSE](LICENSE).
