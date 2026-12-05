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
| Connecting with `"mfa": "prompt"` | `otp` | Run it in a terminal |
| `lapin password <profile>` without `--stdin` | `password` | `--stdin` |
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
      "connected": true,
      "error": null,
      "host": "vpn.example.com",
      "name": "work",
      "password": "keychain",
      "username": "me"
    }
  ],
  "schemaVersion": 1
}
```

`password` is `keychain` (saved), `command` (`passwordCommand`), or `none` (lapin asks when connecting). For a profile that can't be loaded, `error` holds the reason and `host`, `username`, and `password` are `null`.

### `lapin show <profile> --json`

```json
{
  "name": "work",
  "profile": { "host": "vpn.example.com", "routes": ["10.0.0.0/8"], "...": "..." },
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
      "connected": true,
      "error": null,
      "hosts": [{ "address": "10.1.2.3", "interface": "utun4", "names": ["jira.example.com"], "ok": true }],
      "interface": "utun4",
      "missingHosts": [],
      "name": "work",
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

Without a profile, only connected profiles are listed. `verified` is true when every route, host entry, and profile host goes through the tunnel. `interface` is `null` while the tunnel is coming up.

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
