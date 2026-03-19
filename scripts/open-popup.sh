#!/usr/bin/env bash
# Open the which-key popup with a size clamped to the current tmux client.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PANE_ID="${1:-}"
CLIENT_WIDTH="${2:-}"
CLIENT_HEIGHT="${3:-}"
CONFIG_FILE=""

get_tmux_option() {
    local option="$1"
    local default_value="$2"
    local value
    value=$(tmux show-option -gqv "$option" 2>/dev/null || true)
    if [[ -n "$value" ]]; then
        echo "$value"
    else
        echo "$default_value"
    fi
}

extract_style_color() {
    local style="$1"
    local key="$2"
    printf '%s\n' "$style" | tr ',' '\n' | sed -n "s/^${key}=//p" | head -n1
}

shell_escape() {
    printf '%q' "$1"
}

resolve_config_file() {
    local explicit_config="$1"
    if [[ -n "$explicit_config" ]]; then
        printf '%s\n' "$explicit_config"
        return
    fi

    local local_xdg="${XDG_CONFIG_HOME:-$HOME/.config}/tmux-which-key/config.json"
    local local_home="$HOME/.tmux-which-key.json"
    if [[ -f "$local_xdg" ]]; then
        printf '%s\n' "$local_xdg"
    elif [[ -f "$local_home" ]]; then
        printf '%s\n' "$local_home"
    else
        printf '%s/configs/default.json\n' "$(cd "$SCRIPT_DIR/.." && pwd)"
    fi
}

resolve_dimension() {
    local raw="$1"
    local total="$2"
    local fallback="$3"

    [[ -z "$raw" ]] && raw="$fallback"

    if [[ "$raw" == *% ]]; then
        local percent="${raw%%%}"
        if [[ "$percent" =~ ^[0-9]+$ ]]; then
            echo $(( total * percent / 100 ))
            return
        fi
    elif [[ "$raw" =~ ^[0-9]+$ ]]; then
        echo "$raw"
        return
    fi

    echo "$fallback"
}

clamp_dimension() {
    local requested="$1"
    local available="$2"
    local minimum="$3"

    (( available < 1 )) && available=1
    (( minimum > available )) && minimum="$available"
    (( requested < minimum )) && requested="$minimum"
    (( requested > available )) && requested="$available"
    echo "$requested"
}

if [[ -z "$PANE_ID" ]]; then
    echo "Usage: open-popup.sh <pane_id> [client_width] [client_height]"
    exit 1
fi

if [[ -z "$CLIENT_WIDTH" ]]; then
    CLIENT_WIDTH=$(tmux display-message -p -t "$PANE_ID" '#{client_width}' 2>/dev/null || true)
fi
if [[ -z "$CLIENT_HEIGHT" ]]; then
    CLIENT_HEIGHT=$(tmux display-message -p -t "$PANE_ID" '#{client_height}' 2>/dev/null || true)
fi

[[ "$CLIENT_WIDTH" =~ ^[0-9]+$ ]] || CLIENT_WIDTH=100
[[ "$CLIENT_HEIGHT" =~ ^[0-9]+$ ]] || CLIENT_HEIGHT=30

popup_height=$(get_tmux_option "@which-key-popup-height" "14")
popup_width=$(get_tmux_option "@which-key-popup-width" "100")
popup_x=$(get_tmux_option "@which-key-popup-x" "C")
popup_y=$(get_tmux_option "@which-key-popup-y" "S")
config=$(get_tmux_option "@which-key-config" "")
CONFIG_FILE=$(resolve_config_file "$config")

status_style=$(get_tmux_option "status-style" "")
status_bg=$(extract_style_color "$status_style" "bg")
status_fg=$(extract_style_color "$status_style" "fg")

popup_bg=$(get_tmux_option "@which-key-popup-bg" "")
popup_fg=$(get_tmux_option "@which-key-popup-fg" "")
[[ -z "$popup_bg" ]] && popup_bg="${status_bg:-#2E3440}"
[[ -z "$popup_fg" ]] && popup_fg="${status_fg:-#D8DEE9}"

requested_width=$(resolve_dimension "$popup_width" "$CLIENT_WIDTH" "100")
requested_height=$(resolve_dimension "$popup_height" "$CLIENT_HEIGHT" "14")

# Leave a small safety margin so tmux does not reject popups on tiny clients.
available_width=$(( CLIENT_WIDTH - 2 ))
available_height=$(( CLIENT_HEIGHT - 2 ))
final_width=$(clamp_dimension "$requested_width" "$available_width" 20)
final_height=$(clamp_dimension "$requested_height" "$available_height" 8)

popup_command="$(shell_escape "$SCRIPT_DIR/which-key.sh")"
if [[ -n "$config" ]]; then
    popup_command+=" --config $(shell_escape "$config")"
fi
popup_command+=" --theme-fg $(shell_escape "$popup_fg")"
popup_command+=" --theme-bg $(shell_escape "$popup_bg")"
popup_command+=" --popup-width $(shell_escape "$final_width")"
popup_command+=" --popup-height $(shell_escape "$final_height")"
popup_command+=" $(shell_escape "$PANE_ID")"

tmux display-popup -E \
    -h "$final_height" \
    -w "$final_width" \
    -x "$popup_x" \
    -y "$popup_y" \
    -S "fg=$popup_fg" \
    -s "bg=$popup_bg" \
    "$popup_command"
