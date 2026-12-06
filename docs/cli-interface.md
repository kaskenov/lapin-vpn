# lapin's interface for programs

What scripts, the SwiftBar plugin, and the menu bar app can rely on. Human-readable output may change between releases; everything in this document changes only with a new `schemaVersion` or a major version.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Success |
| 1 | Error (profile invalid, openconnect failed, `status --verify` found a leak, …) |
| 2 | Usage error: unknown option, wrong number of arguments |
| 3 | lapin needed input (password, one-time code, confirmation) and wasn't allowed to ask |
| 4 | The profile isn't connected (`status <profile>`) |

A connection that ends returns openconnect's exit code, which can be any value.

## Non-interactive mode

`--non-interactive`, accepted by every command, means lapin never asks anything. It's implied when stdin isn't a terminal. Where lapin would ask, it fails with exit code 3 instead:

| Situation | `input` | Way around |
|---|---|---|
| Connecting without a saved password | `password` | `lapin password <profile> --stdin`, or `passwordCommand` |
| Connecting with `"mfa": "prompt"` in the foreground | `otp` | Run it in a terminal, or connect with `lapin up -d` and send codes with `lapin otp` |
| `lapin password <profile>` without `--stdin` | `password` | `--stdin` |
| `lapin up <profile> -d` when sudo has no cached credentials | `sudo` | Run it in a terminal, or `sudo -v` first |
| `lapin remove`, `lapin cleanup` | `confirmation` | `-y` |
| `lapin create`, `lapin edit` (no editor without a terminal) | `editor` | |

## JSON output

`--json` works with `status`, `list`, `show`, and `doctor`. Every document is an object with `"schemaVersion": 1`. Adding keys is a compatible change; removing or changing a key bumps `schemaVersion`. Keys are always present: unknown or unset values are `null`, not missing. Dates are ISO 8601 in UTC.

The Swift types live in `LapinCore` (`StatusReport`, `ProfileListReport`, `ShowReport`, `DoctorReport`, `ErrorReport`).

### Errors

With `--json`, a failing command prints this on stdout instead of a message on stderr, and exits with the code from the table above:

```json
{
  "error": {
    "code": "needs_input",
    "input": "password",
    "message": "No saved password for 'work'. Run 'lapin password work' first."
  },
  "schemaVersion": 1
}
```

`code` is `error`, `usage`, `needs_input`, or `not_connected`. `input` is set only for `needs_input`.

### `lapin list --json`

```json
{
  "profiles": [
    {
      "background": false,
      "connected": true,
      "error": null,
      "gateway": "vpn.example.com",
      "name": "work",
      "password": "keychain",
      "username": "me"
    }
  ],
  "schemaVersion": 1
}
```

`password` is `keychain` (saved), `command` (`passwordCommand`), or `none` (lapin asks when connecting). `background` is true for a connection started with `lapin up -d`. For a profile that can't be loaded, `error` holds the reason and `gateway`, `username`, and `password` are `null`.

### `lapin show <profile> --json`

```json
{
  "name": "work",
  "profile": { "gateway": "vpn.example.com", "routes": ["10.0.0.0/8"], "...": "..." },
  "schemaVersion": 1
}
```

`profile` is the same object `lapin show` prints: every key from `schema/profile.schema.json` with its default filled in. Never the password.

### `lapin status [profile] --json`

```json
{
  "profiles": [
    {
      "address": "10.8.0.12",
      "background": true,
      "connected": true,
      "error": null,
      "hosts": [{ "address": "10.1.2.3", "interface": "utun4", "names": ["jira.example.com"], "ok": true }],
      "interface": "utun4",
      "missingHosts": [],
      "domains": [{ "domain": "example.com", "nameservers": ["10.1.0.2"], "ok": true, "problem": null, "excluded": false }],
      "name": "work",
      "needsInput": null,
      "pid": 4242,
      "reconnects": 0,
      "routes": [{ "interface": "utun4", "ok": true, "route": "10.0.0.0/8" }],
      "sessionStartedAt": "2026-12-05T09:12:00Z",
      "startedAt": "2026-12-05T09:12:00Z",
      "verified": true
    }
  ],
  "schemaVersion": 1
}
```

Without a profile, only connected profiles are listed. `background` is true for `lapin up -d` connections (`null` for sessions started by lapin 0.4 or older). `verified` is true when every checked route/host/domain is healthy: include mode expects listed routes through the tunnel; exclude mode expects `0.0.0.0/0` through the tunnel and `%excludeRoutes` off it. Mac-DNS entries (`systemDnsForGateway` / `excludeDomains`) must use the Mac's DNS (`domains[].excluded` is true). `domains[].problem` is `null`, `missing`, `foreign`, `profile`, `interface`, or `route` (see the README's Status JSON section). `interface` is `null` while the tunnel is coming up. `needsInput` is `"otp"` while the connection waits for `lapin otp`.

### `lapin doctor --json`

```json
{
  "failures": 0,
  "ok": true,
  "profiles": [
    {
      "connected": false,
      "findings": [{ "message": "no keychain password; …", "status": "warn" }],
      "gateway": "me@vpn.example.com",
      "name": "work",
      "password": "none",
      "valid": true
    }
  ],
  "schemaVersion": 1,
  "sections": [
    { "checks": [{ "message": "openconnect: /opt/homebrew/bin/openconnect", "status": "ok" }], "title": "VPN tools (default Homebrew paths)" }
  ],
  "warnings": 1
}
```

`status` is `ok`, `warn`, or `fail`. Messages are for people; don't match on them. The exit code is 1 when `failures` is non-zero.

## Editing profiles

Without an editor, so a front-end can change profiles. All of these check the result like `lapin <profile>` does and leave the file untouched if it's invalid (exit code 1, the reason in the message). Unknown keys are written but produce a warning on stderr.

- `lapin create <profile> --from-json <file|->` writes a new profile; it fails if the profile exists. `$schema` is added if missing.
- `lapin edit <profile> --from-json <file|->` replaces an existing profile.
- `lapin set <profile> <key> <value…>` sets one key. List keys (`routes`, `hosts`, `domains`, `excludeRoutes`, `excludeHosts`, `excludeDomains`, `openconnectArguments`) take all the values, including none; boolean keys (`systemDnsForGateway`, …) take `true`/`false` (also `yes`/`no`, `on`/`off`); `keepAlive.host` and `keepAlive.intervalMinutes` set keepalive. Values are taken literally, so `lapin set work openconnectArguments --no-dtls` works.
- `lapin unset <profile> <key>` removes a key so its default applies. Removing the last `keepAlive` key turns keepalive off.

An unknown key or a value of the wrong type is a usage error (exit code 2). The file is rewritten with sorted keys and two-space indentation.

## Events

`lapin status [profile] --watch --json` prints one JSON object per line, flushed immediately, until it's stopped. It starts with the latest event of every connected profile, then prints each change:

```json
{"event":"connected","exitCode":null,"input":null,"interface":"utun4","profile":"work","reconnects":0,"schemaVersion":1,"time":"2026-12-05T09:12:04Z"}
```

| `event` | Meaning |
|---|---|
| `connecting` | lapin started logging in for the first time |
| `connected` | The tunnel is up and vpn-slice has set up routes and hosts; `interface` is set |
| `lost` | The session ended unexpectedly; lapin will log in again |
| `reconnecting` | lapin is logging in again; `reconnects` counts the attempts |
| `gave_up` | lapin stopped trying after repeated failures; `disconnected` follows |
| `needs_input` | A background connection waits for a one-time code (`input` is `otp`); send it with `lapin otp` |
| `disconnected` | lapin exited; `exitCode` is its exit code, or `null` if it ended without saying so (crash, `kill -9`) |

`lapin status --watch` without `--json` prints the same events for people.

Each connection writes its events to `~/.config/lapin/.<profile>.events`, starting afresh on every run. The file stays after lapin exits so a late reader sees how the last run ended.

## Connecting and disconnecting

- `lapin up <profile> -d` connects and returns once the tunnel is up (exit code 0), leaving the connection running in the background. With `--json` it then prints the profile's `status` document. If the connection fails before that, it exits with lapin's exit code; 3 with `"input": "sudo"` when sudo would have to ask for the Mac password and there's no terminal. Front-ends should run it in a terminal (SwiftBar: `terminal=true`) so sudo can ask.
- `lapin down <profile>` disconnects and returns when the connection is gone: 0, or 4 if it wasn't connected. `lapin down --all` disconnects every profile.
- `lapin logs <profile> [-f]` prints `~/Library/Logs/lapin/<profile>.log`.

## One-time codes

A background connection to a profile with `"mfa": "prompt"` can't ask for codes itself. When openconnect wants one, lapin records a `needs_input` event with `"input": "otp"`, shows a notification, and listens on `~/.config/lapin/.<profile>.otp`, a Unix socket only your user can open. It waits there until a code arrives or the connection is stopped; each login (the first one, and every reconnect) needs a new code.

- `lapin otp <profile> --stdin` reads the code from the first line of stdin and hands it over; `lapin otp <profile>` asks on the terminal. It exits 0 once the connection took the code, 4 if the profile isn't connected, and 1 if it isn't waiting for a code. A wrong code shows up as another `needs_input` after openconnect rejects it.
- While `lapin up <profile> -d` is still in the foreground, it asks for the first code itself.

The code is passed in memory and never written anywhere. Over the socket the sender writes `code <code>\n` and lapin answers `ok\n`; connections from other users are refused.
