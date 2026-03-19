#!/usr/bin/env bash
# tmux-which-key - LazyVim-style which-key popup for tmux
# Plugin entry point (sourced by TPM)

CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

get_tmux_option() {
    local option="$1"
    local default_value="$2"
    local value
    value=$(tmux show-option -gqv "$option")
    if [[ -n "$value" ]]; then
        echo "$value"
    else
        echo "$default_value"
    fi
}

shell_escape() {
    printf '%q' "$1"
}

main() {
    local trigger
    trigger=$(get_tmux_option "@which-key-trigger" "Space")
    local script_cmd
    script_cmd="$(shell_escape "bash") $(shell_escape "$CURRENT_DIR/scripts/open-popup.sh")"
    script_cmd+=" '#{pane_id}' '#{client_width}' '#{client_height}'"

    tmux bind-key "$trigger" run-shell "$script_cmd"
}

main
