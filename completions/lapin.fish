function __lapin_profiles
    for file in ~/.config/lapin/*.json
        string replace -r '^.*/(.*)\.json$' '$1' -- $file
    end
end

function __lapin_needs_profile
    set -l tokens (commandline -opc)
    test (count $tokens) -eq 2
    and contains -- $tokens[2] connect up down logs otp create edit password remove show copy rename status set unset
end

complete -c lapin -f

complete -c lapin -n __fish_use_subcommand -a connect -d 'Connect to a profile'
complete -c lapin -n __fish_use_subcommand -a up -d 'Connect; -d keeps it running in the background'
complete -c lapin -n __fish_use_subcommand -a down -d 'Disconnect a profile'
complete -c lapin -n __fish_use_subcommand -a logs -d "Show a background connection's log"
complete -c lapin -n __fish_use_subcommand -a otp -d 'Send a one-time code to a background connection'
complete -c lapin -n __fish_use_subcommand -a create -d 'Create a profile from the template'
complete -c lapin -n __fish_use_subcommand -a edit -d 'Open a profile in the editor'
complete -c lapin -n __fish_use_subcommand -a password -d 'Save the VPN password in the keychain'
complete -c lapin -n __fish_use_subcommand -a show -d 'Print a profile with defaults filled in'
complete -c lapin -n __fish_use_subcommand -a copy -d 'Copy a profile and its saved password'
complete -c lapin -n __fish_use_subcommand -a rename -d 'Rename a profile and move its saved password'
complete -c lapin -n __fish_use_subcommand -a list -d 'Show profiles, saved passwords, and connections'
complete -c lapin -n __fish_use_subcommand -a status -d 'Show tunnel, routes, and hosts of connected profiles'
complete -c lapin -n __fish_use_subcommand -a doctor -d 'Check tools, sudo, and profiles'
complete -c lapin -n __fish_use_subcommand -a cleanup -d 'Remove stale vpn-slice entries from /etc/hosts'
complete -c lapin -n __fish_use_subcommand -a remove -d 'Delete a profile and its saved password'
complete -c lapin -n __fish_use_subcommand -a set -d 'Change one key of a profile'
complete -c lapin -n __fish_use_subcommand -a unset -d 'Remove a key from a profile'
complete -c lapin -n __fish_use_subcommand -a help -d 'Show help'
complete -c lapin -n __fish_use_subcommand -a '(__lapin_profiles)' -d Profile

complete -c lapin -n __fish_use_subcommand -s h -l help -d 'Show help'
complete -c lapin -n __fish_use_subcommand -s v -l version -d 'Show the version'

complete -c lapin -n __lapin_needs_profile -a '(__lapin_profiles)' -d Profile
complete -c lapin -n '__fish_seen_subcommand_from create edit' -l from-json -r -d 'Write the profile from JSON (- for stdin)'
complete -c lapin -n '__fish_seen_subcommand_from set unset; and test (count (commandline -opc)) -eq 3' -a 'gateway username keychainService keychainAccount routes hosts domains splitMode systemDnsForGateway excludeRoutes excludeHosts excludeDomains protocol openconnectPath vpnSlicePath hipReport reconnect reconnectOnNetworkChange mfa openconnectArguments keepAlive.host keepAlive.intervalMinutes passwordCommand onConnect onDisconnect notifications certificate certificateKey' -d Key
complete -c lapin -n '__fish_seen_subcommand_from password' -l stdin -d 'Read the password from stdin'
complete -c lapin -n '__fish_seen_subcommand_from otp' -l stdin -d 'Read the code from stdin'
complete -c lapin -n '__fish_seen_subcommand_from status' -l verify -d 'Fail unless everything goes through the tunnel'
complete -c lapin -n '__fish_seen_subcommand_from status' -l json -d 'Machine-readable output'
complete -c lapin -n '__fish_seen_subcommand_from status' -l watch -d 'Print connection events as they happen'
complete -c lapin -n '__fish_seen_subcommand_from cleanup remove' -s y -l yes -d "Don't ask before removing"
complete -c lapin -n '__fish_seen_subcommand_from connect up' -s d -l detach -d 'Keep running in the background once connected'
complete -c lapin -n '__fish_seen_subcommand_from down' -l all -d 'Disconnect every profile'
complete -c lapin -n '__fish_seen_subcommand_from logs' -s f -l follow -d 'Follow the log'
complete -c lapin -n '__fish_seen_subcommand_from list show doctor connect up' -l json -d 'Machine-readable output'
complete -c lapin -l non-interactive -d 'Never ask; fail with exit code 3 instead'
