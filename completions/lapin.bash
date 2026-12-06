# bash completion for lapin. Works with the bash 3.2 that ships with macOS.

_lapin_profiles() {
    local file
    for file in "$HOME"/.config/lapin/*.json; do
        [ -e "$file" ] || continue
        file="${file##*/}"
        printf '%s\n' "${file%.json}"
    done
}

_lapin() {
    local cur="${COMP_WORDS[COMP_CWORD]}"
    COMPREPLY=()

    if [ "$COMP_CWORD" -eq 1 ]; then
        case "$cur" in
            -*) COMPREPLY=( $(compgen -W "--help --version -h -v" -- "$cur") ) ;;
            *) COMPREPLY=( $(compgen -W "connect up down logs otp create edit password show copy rename list status doctor cleanup remove set unset help $(_lapin_profiles)" -- "$cur") ) ;;
        esac
        return 0
    fi

    case "${COMP_WORDS[1]}" in
        create|edit)
            case "$cur" in
                -*) COMPREPLY=( $(compgen -W "--from-json" -- "$cur") ) ;;
                *) [ "$COMP_CWORD" -eq 2 ] && COMPREPLY=( $(compgen -W "$(_lapin_profiles)" -- "$cur") ) ;;
            esac
            ;;
        copy|rename)
            [ "$COMP_CWORD" -eq 2 ] && COMPREPLY=( $(compgen -W "$(_lapin_profiles)" -- "$cur") )
            ;;
        set|unset)
            [ "$COMP_CWORD" -eq 2 ] && COMPREPLY=( $(compgen -W "$(_lapin_profiles)" -- "$cur") )
            [ "$COMP_CWORD" -eq 3 ] && COMPREPLY=( $(compgen -W "gateway username keychainService keychainAccount routes hosts domains splitMode systemDnsForGateway excludeRoutes excludeHosts excludeDomains protocol openconnectPath vpnSlicePath hipReport reconnect reconnectOnNetworkChange mfa openconnectArguments keepAlive.host keepAlive.intervalMinutes passwordCommand onConnect onDisconnect notifications certificate certificateKey" -- "$cur") )
            ;;
        connect|up|show)
            case "$cur" in
                -*) COMPREPLY=( $(compgen -W "--json $( [ "${COMP_WORDS[1]}" = show ] || echo -d )" -- "$cur") ) ;;
                *) COMPREPLY=( $(compgen -W "$(_lapin_profiles)" -- "$cur") ) ;;
            esac
            ;;
        remove)
            case "$cur" in
                -*) COMPREPLY=( $(compgen -W "-y" -- "$cur") ) ;;
                *) COMPREPLY=( $(compgen -W "$(_lapin_profiles)" -- "$cur") ) ;;
            esac
            ;;
        down)
            case "$cur" in
                -*) COMPREPLY=( $(compgen -W "--all" -- "$cur") ) ;;
                *) COMPREPLY=( $(compgen -W "$(_lapin_profiles)" -- "$cur") ) ;;
            esac
            ;;
        logs)
            case "$cur" in
                -*) COMPREPLY=( $(compgen -W "-f" -- "$cur") ) ;;
                *) COMPREPLY=( $(compgen -W "$(_lapin_profiles)" -- "$cur") ) ;;
            esac
            ;;
        otp)
            case "$cur" in
                -*) COMPREPLY=( $(compgen -W "--stdin" -- "$cur") ) ;;
                *) COMPREPLY=( $(compgen -W "$(_lapin_profiles)" -- "$cur") ) ;;
            esac
            ;;
        list|doctor)
            COMPREPLY=( $(compgen -W "--json" -- "$cur") )
            ;;
        status)
            case "$cur" in
                -*) COMPREPLY=( $(compgen -W "--verify --json --watch" -- "$cur") ) ;;
                *) COMPREPLY=( $(compgen -W "$(_lapin_profiles)" -- "$cur") ) ;;
            esac
            ;;
        cleanup)
            [ "$COMP_CWORD" -eq 2 ] && COMPREPLY=( $(compgen -W "-y" -- "$cur") )
            ;;
        password)
            case "$cur" in
                -*) COMPREPLY=( $(compgen -W "--stdin" -- "$cur") ) ;;
                *) COMPREPLY=( $(compgen -W "$(_lapin_profiles)" -- "$cur") ) ;;
            esac
            ;;
    esac
    return 0
}

complete -F _lapin lapin
