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
            *) COMPREPLY=( $(compgen -W "connect create edit password list doctor remove help $(_lapin_profiles)" -- "$cur") ) ;;
        esac
        return 0
    fi

    if [ "$COMP_CWORD" -eq 2 ]; then
        case "${COMP_WORDS[1]}" in
            connect|edit|password|remove)
                COMPREPLY=( $(compgen -W "$(_lapin_profiles)" -- "$cur") )
                ;;
        esac
    fi
    return 0
}

complete -F _lapin lapin
