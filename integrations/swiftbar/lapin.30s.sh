#!/bin/sh
# lapin VPN status for SwiftBar and xbar: connected profiles, connect and disconnect.
# It only reads `lapin list --json` and `lapin status --json` (docs/cli-interface.md).
#
# <xbar.title>lapin</xbar.title>
# <xbar.version>1</xbar.version>
# <xbar.author>kaskenov</xbar.author>
# <xbar.desc>Split-tunnel VPN profiles from lapin: state, connect, disconnect.</xbar.desc>
# <xbar.dependencies>lapin</xbar.dependencies>
# <xbar.abouturl>https://github.com/kaskenov/lapin-vpn</xbar.abouturl>
# <swiftbar.hideAbout>true</swiftbar.hideAbout>
# <swiftbar.hideRunInTerminal>true</swiftbar.hideRunInTerminal>
# <swiftbar.hideLastUpdated>true</swiftbar.hideLastUpdated>
# <swiftbar.hideDisablePlugin>true</swiftbar.hideDisablePlugin>

LAPIN=""
for candidate in "${LAPIN_PATH:-}" "$(command -v lapin 2>/dev/null)" /opt/homebrew/bin/lapin /usr/local/bin/lapin; do
    if [ -n "$candidate" ] && [ -x "$candidate" ]; then
        LAPIN=$candidate
        break
    fi
done

LAPIN_LIST=""
LAPIN_STATUS=""
if [ -n "$LAPIN" ]; then
    LAPIN_LIST=$("$LAPIN" list --json --non-interactive 2>/dev/null)
    LAPIN_STATUS=$("$LAPIN" status --json --non-interactive 2>/dev/null)
fi
export LAPIN LAPIN_LIST LAPIN_STATUS

exec /usr/bin/osascript -l JavaScript - <<'EOF'
ObjC.import('Foundation')

function run() {
    const environment = $.NSProcessInfo.processInfo.environment
    const get = (key) => {
        const value = environment.objectForKey(key)
        return value.isNil() ? '' : ObjC.unwrap(value)
    }
    const lapin = get('LAPIN')
    const swiftBar = get('SWIFTBAR') !== ''
    const parse = (text) => {
        try { return JSON.parse(text) } catch (error) { return null }
    }
    // Menu text can't contain '|', which starts the parameters.
    // Profile lines get refresh=true: SwiftBar disables a line without an action once it updates
    // the menu in place, and a disabled line doesn't open its submenu.
    const text = (value) => String(value).replace(/\|/g, '¦')
    const quote = (value) => '"' + String(value).replace(/\\/g, '\\\\').replace(/"/g, '\\"') + '"'
    const command = (title, path, args, terminal) =>
        `${title} | bash=${quote(path)} ` + args.map((arg, index) => `param${index + 1}=${quote(arg)}`).join(' ') +
        ` terminal=${terminal} refresh=true`
    const lapinAction = (title, args, terminal) => command(title, lapin, args, terminal)

    function header(state, connected) {
        const images = { connected: 'lock.shield.fill', none: 'shield', problem: 'exclamationmark.shield.fill' }
        const marks = { connected: '●', none: '○', problem: '!' }
        const count = connected > 1 ? String(connected) : ''
        return swiftBar ? `${count} | sfimage=${images[state]}` : `VPN ${marks[state]}${count}`
    }

    function uptime(iso) {
        const start = Date.parse(iso)
        if (isNaN(start)) return ''
        let minutes = Math.max(0, Math.floor((Date.now() - start) / 60000))
        if (minutes < 60) return `${minutes}m`
        const hours = Math.floor(minutes / 60)
        minutes %= 60
        return hours < 24 ? `${hours}h ${minutes}m` : `${Math.floor(hours / 24)}d ${hours % 24}h`
    }

    if (lapin === '') {
        return [
            header('problem', 0), '---',
            'lapin is not installed',
            'Install: brew install kaskenov/tap/lapin-vpn | href=https://github.com/kaskenov/lapin-vpn',
        ].join('\n')
    }

    const list = parse(get('LAPIN_LIST'))
    const status = parse(get('LAPIN_STATUS'))
    if (!list || list.schemaVersion !== 1 || !Array.isArray(list.profiles)) {
        return [
            header('problem', 0), '---',
            "lapin's output isn't understood; update lapin and this plugin",
            lapinAction('Run lapin doctor', ['doctor'], true),
        ].join('\n')
    }

    const statuses = {}
    if (status && status.schemaVersion === 1 && Array.isArray(status.profiles)) {
        for (const entry of status.profiles) statuses[entry.name] = entry
    }

    const lines = []
    let connected = 0
    let problem = false
    for (const profile of list.profiles) {
        const name = text(profile.name)
        if (profile.error) {
            lines.push(`${name}: can't be loaded | color=red refresh=true`)
            lines.push(`--${text(profile.error)}`)
            lines.push('--' + lapinAction('Edit…', ['edit', profile.name], true))
            continue
        }
        if (!profile.connected) {
            lines.push(`${name} | refresh=true`)
            lines.push('--' + lapinAction('Connect', ['up', profile.name, '-d'], true))
            continue
        }

        connected += 1
        const entry = statuses[profile.name] || {}
        let detail
        let warning = false
        if (entry.needsInput === 'otp') {
            detail = 'waiting for a one-time code'
            warning = true
        } else if (!entry.interface) {
            detail = 'connecting…'
            warning = true
        } else {
            detail = `connected (${text(entry.interface)}) · ${uptime(entry.sessionStartedAt || entry.startedAt)}`
            if (entry.verified === false) {
                detail += ' · some routes or hosts bypass the tunnel'
                warning = true
            }
        }
        problem = problem || warning
        lines.push(`${name}: ${detail} | refresh=true` + (warning ? ' color=orange' : ''))
        if (entry.needsInput === 'otp') {
            lines.push('--' + lapinAction('Enter one-time code…', ['otp', profile.name], true))
        }
        if (entry.address) lines.push(`--Address ${text(entry.address)}`)
        if (entry.reconnects > 0) lines.push(`--Reconnected ${entry.reconnects} times`)
        lines.push('--' + lapinAction('Disconnect', ['down', profile.name], false))
        if (profile.background) {
            const log = `${get('HOME')}/Library/Logs/lapin/${profile.name}.log`
            lines.push('--' + command('Show log', '/usr/bin/open', [log], false))
        }
    }

    if (list.profiles.length === 0) {
        lines.push('No profiles yet')
        lines.push(lapinAction('Create a profile…', ['create'], true))
    }

    const state = problem ? 'problem' : connected > 0 ? 'connected' : 'none'
    const footer = ['---']
    if (connected > 1) footer.push(lapinAction('Disconnect all', ['down', '--all'], false))
    footer.push('Refresh | refresh=true')
    return [header(state, connected), '---', ...lines, ...footer].join('\n')
}
EOF
