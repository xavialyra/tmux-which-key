#!/usr/bin/env bash
# tmux-which-key - LazyVim-style which-key popup for tmux
# Usage: which-key.sh [--config <path>] <pane_id>

set -uo pipefail

PLUGIN_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG_FILE=""
PANE_ID=""
THEME_FG=""
THEME_BG=""
POPUP_WIDTH=""
POPUP_HEIGHT=""
STATUS_MESSAGE=""
POPUP_CHROME_HEIGHT=2
MIN_CONTENT_HEIGHT=6

# Parse arguments
while [[ $# -gt 0 ]]; do
    case "$1" in
        --config)
            CONFIG_FILE="$2"
            shift 2
            ;;
        --theme-fg)
            THEME_FG="$2"
            shift 2
            ;;
        --theme-bg)
            THEME_BG="$2"
            shift 2
            ;;
        --popup-width)
            POPUP_WIDTH="$2"
            shift 2
            ;;
        --popup-height)
            POPUP_HEIGHT="$2"
            shift 2
            ;;
        *)
            PANE_ID="$1"
            shift
            ;;
    esac
done

# Resolve config file: explicit > XDG > user home > plugin default
if [[ -z "$CONFIG_FILE" ]]; then
    local_xdg="${XDG_CONFIG_HOME:-$HOME/.config}/tmux-which-key/config.json"
    local_home="$HOME/.tmux-which-key.json"
    if [[ -f "$local_xdg" ]]; then
        CONFIG_FILE="$local_xdg"
    elif [[ -f "$local_home" ]]; then
        CONFIG_FILE="$local_home"
    else
        CONFIG_FILE="$PLUGIN_DIR/configs/default.json"
    fi
fi

S_BOLD=$'\033[1m'
S_DIM=$'\033[2m'
C_R=$'\033[0m'

if [[ -z "$PANE_ID" ]]; then
    echo "Usage: which-key.sh [--config <path>] <pane_id>"
    exit 1
fi

if [[ ! -f "$CONFIG_FILE" ]]; then
    echo "Config not found: $CONFIG_FILE"
    exit 1
fi

# Read entire config into memory once
CONFIG=$(cat "$CONFIG_FILE")

# Navigation stack (jq path indices)
NAV_STACK=()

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

to_lower() {
    printf '%s' "${1,,}"
}

ansi_fg() {
    local color
    color=$(to_lower "$1")

    case "$color" in
        "")
            printf ''
            ;;
        default)
            printf '\033[39m'
            ;;
        \#??????)
            local r g b
            r=$((16#${color:1:2}))
            g=$((16#${color:3:2}))
            b=$((16#${color:5:2}))
            printf '\033[38;2;%d;%d;%dm' "$r" "$g" "$b"
            ;;
        colour[0-9]*|color[0-9]*)
            printf '\033[38;5;%dm' "${color##*r}"
            ;;
        black) printf '\033[30m' ;;
        red) printf '\033[31m' ;;
        green) printf '\033[32m' ;;
        yellow) printf '\033[33m' ;;
        blue) printf '\033[34m' ;;
        magenta) printf '\033[35m' ;;
        cyan) printf '\033[36m' ;;
        white) printf '\033[37m' ;;
        brightblack|bright-black|grey|gray) printf '\033[90m' ;;
        brightred|bright-red) printf '\033[91m' ;;
        brightgreen|bright-green) printf '\033[92m' ;;
        brightyellow|bright-yellow) printf '\033[93m' ;;
        brightblue|bright-blue) printf '\033[94m' ;;
        brightmagenta|bright-magenta) printf '\033[95m' ;;
        brightcyan|bright-cyan) printf '\033[96m' ;;
        brightwhite|bright-white) printf '\033[97m' ;;
        *) printf '\033[39m' ;;
    esac
}

is_hex_color() {
    [[ $(to_lower "$1") =~ ^#[0-9a-f]{6}$ ]]
}

clamp_channel() {
    local value="$1"
    if (( value < 0 )); then
        value=0
    elif (( value > 255 )); then
        value=255
    fi
    printf '%d' "$value"
}

mix_hex_colors() {
    local base
    base=$(to_lower "$1")
    local target
    target=$(to_lower "$2")
    local percent="$3"

    if ! is_hex_color "$base" || ! is_hex_color "$target"; then
        printf '%s' "$base"
        return
    fi

    local br bg bb tr tg tb
    br=$((16#${base:1:2}))
    bg=$((16#${base:3:2}))
    bb=$((16#${base:5:2}))
    tr=$((16#${target:1:2}))
    tg=$((16#${target:3:2}))
    tb=$((16#${target:5:2}))

    local rr gg bb2
    rr=$(( (br * (100 - percent) + tr * percent + 50) / 100 ))
    gg=$(( (bg * (100 - percent) + tg * percent + 50) / 100 ))
    bb2=$(( (bb * (100 - percent) + tb * percent + 50) / 100 ))

    printf '#%02x%02x%02x' \
        "$(clamp_channel "$rr")" \
        "$(clamp_channel "$gg")" \
        "$(clamp_channel "$bb2")"
}

hex_is_dark() {
    local color
    color=$(to_lower "$1")
    if ! is_hex_color "$color"; then
        return 0
    fi

    local r g b luminance
    r=$((16#${color:1:2}))
    g=$((16#${color:3:2}))
    b=$((16#${color:5:2}))
    luminance=$(( (r * 299 + g * 587 + b * 114) / 1000 ))
    (( luminance < 140 ))
}

init_colors() {
    local base_fg="$THEME_FG"
    local base_bg="$THEME_BG"
    local status_style=""

    [[ -z "$base_fg" ]] && base_fg=$(get_tmux_option "@which-key-popup-fg" "")
    [[ -z "$base_bg" ]] && base_bg=$(get_tmux_option "@which-key-popup-bg" "")
    if [[ -z "$base_fg" || -z "$base_bg" ]]; then
        status_style=$(get_tmux_option "status-style" "")
    fi
    [[ -z "$base_fg" ]] && base_fg=$(extract_style_color "$status_style" "fg")
    [[ -z "$base_bg" ]] && base_bg=$(extract_style_color "$status_style" "bg")
    [[ -z "$base_fg" ]] && base_fg="#D8DEE9"
    [[ -z "$base_bg" ]] && base_bg="#2E3440"

    local desc="$base_fg"
    local sep="$base_fg"
    local hdr="$base_fg"
    local grp="$base_fg"
    local key="$base_fg"
    local muted="$base_fg"
    local warn="#bf616a"

    if is_hex_color "$base_fg" && is_hex_color "$base_bg"; then
        local contrast_target
        if hex_is_dark "$base_bg"; then
            contrast_target="#ffffff"
        else
            contrast_target="#000000"
        fi
        hdr=$(mix_hex_colors "$base_fg" "$contrast_target" 18)
        grp=$(mix_hex_colors "$base_fg" "$contrast_target" 10)
        key=$(mix_hex_colors "$base_fg" "$contrast_target" 28)
        sep=$(mix_hex_colors "$base_fg" "$base_bg" 68)
        muted=$(mix_hex_colors "$base_fg" "$base_bg" 44)
        warn=$(mix_hex_colors "#bf616a" "$contrast_target" 12)
    fi

    C_KEY="${S_BOLD}$(ansi_fg "$key")"
    C_GRP="${S_BOLD}$(ansi_fg "$grp")"
    C_DESC="$(ansi_fg "$desc")"
    C_SEP="${S_DIM}$(ansi_fg "$sep")"
    C_HDR="${S_BOLD}$(ansi_fg "$hdr")"
    C_MUTED="${S_DIM}$(ansi_fg "$muted")"
    C_WARN="${S_BOLD}$(ansi_fg "$warn")"
}

format_key_label() {
    local key="$1"
    case "$key" in
        " ")
            echo "<Space>"
            ;;
        "")
            echo ""
            ;;
        Escape|Esc)
            echo "<Esc>"
            ;;
        Backspace|BSpace)
            echo "<BS>"
            ;;
        Enter|CR|Return)
            echo "<CR>"
            ;;
        Tab)
            echo "<Tab>"
            ;;
        C-*|M-*|S-*)
            echo "<$key>"
            ;;
        *)
            echo "$key"
            ;;
    esac
}

get_current_path() {
    local path=".items"
    local idx
    for idx in "${NAV_STACK[@]}"; do
        path="${path}[${idx}].items"
    done
    echo "$path"
}

# Get current items as tab-separated lines: key\ttype\tdescription\tcommand\timmediate
# Single jq call per menu level instead of per-item
get_current_items() {
    local path
    path=$(get_current_path)
    echo "$CONFIG" | jq -r "${path}[]? | [.key, .type, .description, (.command // \"\"), (if .immediate then \"true\" else \"false\" end)] | @tsv" 2>/dev/null
}

get_context_label() {
    local path=".items"
    local label="root"
    local idx
    for idx in "${NAV_STACK[@]}"; do
        label=$(echo "$CONFIG" | jq -r "${path}[${idx}].description")
        path="${path}[${idx}].items"
    done
    echo "$label"
}

get_sequence_label() {
    local trigger
    trigger=$(get_tmux_option "@which-key-trigger" "Space")

    local parts=("$(format_key_label "$trigger")")
    local path=".items"
    local idx key
    for idx in "${NAV_STACK[@]}"; do
        key=$(echo "$CONFIG" | jq -r "${path}[${idx}].key")
        parts+=("$(format_key_label "$key")")
        path="${path}[${idx}].items"
    done

    local IFS=" "
    echo "${parts[*]}"
}

render_aligned_status_line() {
    local width="$1"
    local left="$2"
    local right="$3"

    if (( width < 1 )); then
        printf '\n'
        return
    fi

    local gap=2
    local left_limit=$(( width - ${#right} - gap ))
    if (( left_limit < 0 )); then
        left_limit=0
    fi

    local left_display right_display
    left_display=$(truncate_text "$left" "$left_limit")
    right_display=$(truncate_text "$right" "$width")

    local spaces=$(( width - ${#left_display} - ${#right_display} ))
    if (( spaces < 1 )); then
        spaces=1
    fi

    printf "%s%s%s" "$C_MUTED" "$left_display" "$C_R"
    printf "%*s" "$spaces" ""
    printf "%s%s%s\n" "$C_SEP" "$right_display" "$C_R"
}

repeat_char() {
    local char="$1"
    local count="$2"
    local i
    for ((i = 0; i < count; i++)); do
        printf "%s" "$char"
    done
}

read_escape_sequence() {
    local seq=""
    local next=""

    while IFS= read -rsn1 -t 0.01 next; do
        seq+="$next"
    done

    printf '%s' "$seq"
}

truncate_text() {
    local text="$1"
    local limit="$2"

    if (( limit <= 0 )); then
        printf ''
    elif (( ${#text} <= limit )); then
        printf '%s' "$text"
    elif (( limit == 1 )); then
        printf '…'
    else
        printf '%s…' "${text:0:$((limit - 1))}"
    fi
}

render_menu() {
    clear

    local sequence
    sequence=$(get_sequence_label)

    local term_cols popup_rows term_rows content_cols
    term_cols="${POPUP_WIDTH:-$(tput cols 2>/dev/null || echo 100)}"
    popup_rows="${POPUP_HEIGHT:-$(tput lines 2>/dev/null || echo 16)}"
    [[ "$term_cols" =~ ^[0-9]+$ ]] || term_cols=100
    [[ "$popup_rows" =~ ^[0-9]+$ ]] || popup_rows=16
    (( term_cols < 20 )) && term_cols=20
    (( popup_rows < MIN_CONTENT_HEIGHT + POPUP_CHROME_HEIGHT )) && popup_rows=$(( MIN_CONTENT_HEIGHT + POPUP_CHROME_HEIGHT ))
    term_rows=$(( popup_rows - POPUP_CHROME_HEIGHT ))
    (( term_rows < MIN_CONTENT_HEIGHT )) && term_rows=$MIN_CONTENT_HEIGHT
    content_cols=$(( term_cols - 2 ))
    (( content_cols < 10 )) && content_cols=10

    local compact_mode=0 ultra_compact=0
    (( content_cols < 72 || term_rows < 12 )) && compact_mode=1
    (( content_cols < 48 || term_rows < 10 )) && ultra_compact=1

    local header_lines=0 footer_lines=3
    if (( compact_mode )); then
        header_lines=0
        footer_lines=2
    fi
    if (( ultra_compact )); then
        header_lines=0
        footer_lines=1
    fi

    # Parse all items in one jq call
    local keys=() types=() descs=() labels=()
    while IFS=$'\t' read -r key type desc _cmd; do
        keys+=("$key")
        types+=("$type")
        descs+=("$desc")
        labels+=("$(format_key_label "$key")")
    done < <(get_current_items)

    local total=${#keys[@]}
    if [[ $total -eq 0 ]]; then
        printf "  %s(empty)%s\n" "$C_DESC" "$C_R"
        return
    fi

    local max_key_width=0
    local label
    for label in "${labels[@]}"; do
        if [[ ${#label} -gt $max_key_width ]]; then
            max_key_width=${#label}
        fi
    done

    local gutter=2 indent=1 prefix_width=2 min_desc_width=10 max_cols=3
    if (( compact_mode )); then
        gutter=1
        min_desc_width=6
    fi
    if (( ultra_compact )); then
        indent=0
        gutter=1
        prefix_width=1
        min_desc_width=4
        max_cols=2
    fi

    local reserved_rows=$(( header_lines + footer_lines ))
    local max_rows_available=$(( term_rows - reserved_rows ))
    (( max_rows_available < 1 )) && max_rows_available=1

    local num_cols=1 col_width desc_width num_rows
    local try_cols
    for ((try_cols = max_cols; try_cols >= 1; try_cols--)); do
        col_width=$(( (content_cols - indent - (gutter * (try_cols - 1))) / try_cols ))
        desc_width=$(( col_width - max_key_width - prefix_width - 2 ))
        (( desc_width < 1 )) && desc_width=1
        num_rows=$(( (total + try_cols - 1) / try_cols ))
        if (( desc_width >= min_desc_width && num_rows <= max_rows_available )); then
            num_cols=$try_cols
            break
        fi
    done

    col_width=$(( (content_cols - indent - (gutter * (num_cols - 1))) / num_cols ))
    local num_rows=$(( (total + num_cols - 1) / num_cols ))
    local desc_width=$(( col_width - max_key_width - prefix_width - 2 ))
    (( desc_width < min_desc_width )) && desc_width=$min_desc_width

    for ((row = 0; row < num_rows; row++)); do
        (( indent > 0 )) && printf "%*s" "$indent" ""
        for ((col = 0; col < num_cols; col++)); do
            local i=$((col * num_rows + row))
            if [[ $i -lt $total ]]; then
                local k="${labels[$i]}" t="${types[$i]}" d="${descs[$i]}"
                local prefix="" dc="$C_DESC"
                if [[ "$t" == "group" ]]; then
                    prefix="+"
                    dc="$C_GRP"
                fi
                local truncated
                truncated=$(truncate_text "$d" "$desc_width")
                printf "%s%-*s%s %s%s %-*s%s" \
                    "$C_KEY" "$max_key_width" "$k" "$C_R" \
                    "$dc" "$prefix" "$desc_width" "$truncated" "$C_R"
                if (( col < num_cols - 1 )); then
                    printf "%*s" "$gutter" ""
                fi
            else
                printf "%*s" "$col_width" ""
                if (( col < num_cols - 1 )); then
                    printf "%*s" "$gutter" ""
                fi
            fi
        done
        printf "\n"
    done

    # Footer
    if (( ! ultra_compact )); then
        printf "%s" "$C_SEP"
        repeat_char "─" "$content_cols"
        printf "%s\n" "$C_R"
    fi

    local footer=""
    if [[ ${#NAV_STACK[@]} -gt 0 ]]; then
        footer="<Esc> close  <BS> back"
    else
        footer="<Esc> close"
    fi

    local footer_left="$sequence"
    if [[ -n "$STATUS_MESSAGE" ]]; then
        local status_limit=$(( content_cols - ${#footer_left} - ${#footer} - 5 ))
        (( status_limit < 8 )) && status_limit=8
        footer_left+="  $(truncate_text "$STATUS_MESSAGE" "$status_limit")"
    fi
    if (( compact_mode )); then
        render_aligned_status_line "$content_cols" "$footer_left" "$footer"
    else
        printf " "
        render_aligned_status_line $(( content_cols - 1 )) "$footer_left" "$footer"
    fi
}

handle_key() {
    local keypress="$1"
    local i=0

    while IFS=$'\t' read -r key type desc command immediate; do
        if [[ "$key" == "$keypress" ]]; then
            STATUS_MESSAGE=""
            case "$type" in
                group)
                    NAV_STACK+=("$i")
                    return 0
                    ;;
                action)
                    tmux send-keys -t "$PANE_ID" -l "$command"
                    if [[ "$immediate" == "true" ]]; then
                        tmux send-keys -t "$PANE_ID" Enter
                    fi
                    exit 0
                    ;;
                popup)
                    local pane_path
                    pane_path=$(tmux display-message -t "$PANE_ID" -p '#{pane_current_path}')
                    tmux run-shell -b "sleep 0.1 && tmux display-popup -E -h 80% -w 80% -d '$pane_path' '$command'"
                    exit 0
                    ;;
                tmux)
                    case "$command" in
                        choose-*|command-prompt*|customize-mode*|copy-mode*)
                            tmux run-shell -b "sleep 0.1 && tmux $command"
                            ;;
                        *)
                            tmux $command
                            ;;
                    esac
                    exit 0
                    ;;
                script)
                    tmux run-shell "$command"
                    exit 0
                    ;;
            esac
        fi
        ((i++))
    done < <(get_current_items)

    STATUS_MESSAGE="No mapping for $(format_key_label "$keypress")"
    return 1
}

# Initialize colors after helper functions are defined.
init_colors

# Main loop
while true; do
    render_menu

    IFS= read -rsn1 keypress

    # Escape
    if [[ "$keypress" == $'\x1b' ]]; then
        seq1=$(read_escape_sequence)
        if [[ -z "$seq1" ]]; then
            if [[ ${#NAV_STACK[@]} -gt 0 ]]; then
                unset 'NAV_STACK[${#NAV_STACK[@]}-1]'
            else
                exit 0
            fi
        fi
        continue
    fi

    # Backspace
    if [[ "$keypress" == $'\x7f' || "$keypress" == $'\x08' ]]; then
        if [[ ${#NAV_STACK[@]} -gt 0 ]]; then
            unset 'NAV_STACK[${#NAV_STACK[@]}-1]'
        else
            exit 0
        fi
        continue
    fi

    # Regular key
    if [[ -n "$keypress" ]]; then
        handle_key "$keypress"
    fi
done
