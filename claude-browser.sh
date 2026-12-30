#!/bin/bash
# claude-browser: Claude Code conversations. Without arguments: list, then resume or delete.
#
# Commands
#   conv-list         : conversations, then resume or delete (same as without arguments)
#   traces [--auto]   : delete leftovers without a conversation, after a day (--auto: no question)
#   check start|end   : for Claude Code hooks, reports the files created during an answer
# Settings
#   lang en|fr        : claude-browser language (English by default)
# Option
#   --dry-run <cmd>   : simulation, nothing is changed
#   --version         : claude-browser version

set -u

VERSION="0.1.0"
APP_ID="io.github.benjaminbusselet.claude-browser"

# Without a system language, accented text would be compared wrongly
[ -n "${LC_ALL:-}${LC_CTYPE:-}${LANG:-}" ] || export LC_CTYPE=UTF-8

CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
TMP_DIR="${TMPDIR_CLAUDE:-/private/tmp/claude-$(id -u)}"
SESSION_SUBDIRS="file-history session-env todos plans"
TOOLS_DATA="$HOME/Library/Application Support/$APP_ID"
# Claude Code version with which the layout of ~/.claude was checked
CLAUDE_TESTED="2.1.323"
ASSUME_YES=0
DRY_RUN=0
count=0

# Help: the header comment of this script, translated line by line
usage() {
    local line
    while IFS= read -r line; do
        printf '%s\n' "$(t "$line")"
    done < <(awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0")
    exit 1
}

# --- language -----------------------------------------------------------------
# Texts are written in English; t() translates them into French with i18n_catalog, at the end of the script.
# English is the default; "claude-browser lang fr|en" remembers the choice.

TOOLS_LANG="${TOOLS_LANG:-$(cat "$TOOLS_DATA/lang" 2>/dev/null)}"
case "$TOOLS_LANG" in fr|en) ;; *) TOOLS_LANG="en" ;; esac

# Translates a text; without a known translation, it is kept as it is
t() {
    local r
    [ "$TOOLS_LANG" = "en" ] && { printf '%s' "$1"; return 0; }
    r=$(i18n_catalog | awk -F'\t' -v k="$1" '$1 == k { print $2; exit }')
    printf '%s' "${r:-$1}"
}

# Prints a translated message; each %s is replaced by the next argument
msg() {
    local f
    f=$(t "$1")
    shift
    # shellcheck disable=SC2059  # the format comes from the translation catalog
    printf -- "$f\n" "$@"
}

# Asks a translated question (no line break)
ask() {
    local f
    f=$(t "$1")
    shift
    # shellcheck disable=SC2059
    printf -- "$f" "$@"
}

# Table header: format, then translated column titles
hdr() {
    local f="$1" a=() x
    shift
    for x in "$@"; do
        a+=("$(t "$x")")
    done
    cprintf "$f" "${a[@]}"
}

# printf whose %-N.Ms columns count characters, not bytes:
# an accented word no longer shifts the rest of the line
cprintf() {
    local fmt="$1" out="" pre spec arg w p
    shift
    local args=()
    while [[ $fmt =~ %(-?)([0-9]*)(\.([0-9]+))?([sd]) ]]; do
        spec=${BASH_REMATCH[0]}
        pre=${fmt%%"$spec"*}
        fmt=${fmt#*"$spec"}
        arg=${1-}
        shift || true
        if [ "${BASH_REMATCH[5]}" = "s" ]; then
            p=${BASH_REMATCH[4]}
            [ -n "$p" ] && arg=${arg:0:$p}
            w=${BASH_REMATCH[2]:-0}
            if [ "${#arg}" -lt "$w" ]; then
                if [ -n "${BASH_REMATCH[1]}" ]; then
                    arg="$arg$(printf '%*s' $((w - ${#arg})) '')"
                else
                    arg="$(printf '%*s' $((w - ${#arg})) '')$arg"
                fi
            fi
            out="$out$pre%s"
        else
            out="$out$pre$spec"
        fi
        args+=("$arg")
    done
    # shellcheck disable=SC2059  # format built above from the one received
    printf -- "$out$fmt" ${args[@]+"${args[@]}"}
}

lang_run() {
    case "${1:-}" in
        fr|en)
            mkdir -p "$TOOLS_DATA"
            printf '%s\n' "$1" > "$TOOLS_DATA/lang"
            TOOLS_LANG="$1"
            count=$((count + 1)) ;;
        *) usage ;;
    esac
    msg "Language: English"
}

# --- shared tools ------------------------------------------------------------

# 0 if the answer is yes; both languages are accepted
is_yes() {
    case "$1" in oui|yes) return 0 ;; esac
    return 1
}

confirm() {
    [ "$ASSUME_YES" -eq 1 ] && return 0
    ask "Confirm? (yes/no) "
    read -r answer
    is_yes "$answer" || { msg "Cancelled."; exit 0; }
}

warn_running() {
    if pgrep -fl "claude" | grep -v "$0" | grep -qv grep; then
        msg "Warning: a Claude Code process seems to be running. Close it before continuing."
    fi
}

# Quits if a number of the input ($1) is not between 1 and the maximum ($2)
check_numbers() {
    local num
    for num in $1; do
        if ! [[ "$num" =~ ^[0-9]+$ ]] || [ $((10#$num)) -lt 1 ] || [ $((10#$num)) -gt "$2" ]; then
            msg "Invalid number: %s" "$num"
            exit 1
        fi
    done
}

# Moves an item to the Trash (refused outside $HOME)
trash_item() {
    local src="$1" base dest n
    case "$src" in
        "$HOME"/?*) ;;
        *) msg "Refused (outside \$HOME): %s" "$src"; return 1 ;;
    esac
    [ -e "$src" ] || { msg "Not found: %s" "$src"; return 1; }
    base=$(basename "$src")
    dest="$HOME/.Trash/$base"
    n=1
    while [ -e "$dest" ]; do
        dest="$HOME/.Trash/$base.$n"
        n=$((n + 1))
    done
    if [ "$DRY_RUN" -eq 1 ]; then
        msg "[simulation] %s -> Trash" "$src"
        return 0
    fi
    if mv "$src" "$dest" 2>/dev/null; then
        count=$((count + 1))
    else
        msg "Refused by macOS: %s (give Full Disk Access to Terminal, in System Settings > Privacy & Security)" "$src"
        return 1
    fi
}

# Information shown before each command
claude_notice() {
    local v
    v=$(claude --version 2>/dev/null | awk '{ print $1 }')
    msg "Info: these commands read the internal layout of %s, checked with Claude Code %s." "$CLAUDE_DIR" "$CLAUDE_TESTED"
    if [ -n "$v" ] && [ "$v" != "$CLAUDE_TESTED" ]; then
        msg "Warning: your version is %s. If it changed this layout, the wrong files could be targeted." "$v"
    fi
    msg "Conversations and histories go to the Trash; temporary data is deleted directly."
    [ "$DRY_RUN" -eq 1 ] && msg "Simulation mode: nothing will be changed."
    return 0
}

# --- conversations --------------------------------------------------------

# One line per conversation, latest first: date, project, id, summary, file
# Separator \037 instead of a tab: with a tab, an empty summary would shift the columns
conv_scan() {
    local f id date project prompt
    [ -d "$CLAUDE_DIR/projects" ] && command -v jq >/dev/null || return 0
    while IFS= read -r f; do
        id=$(basename "$f" .jsonl)
        date=$(stat -f "%Sm" -t "%Y-%m-%d %H:%M" "$f")
        project=$(basename "$(dirname "$f")")
        prompt=$(jq -r 'select(.type == "ai-title") | .aiTitle' "$f" 2>/dev/null | tail -1 | cut -c1-60)
        [ -n "$prompt" ] || prompt=$(jq -r 'select(.type == "user" and (.isSidechain | not) and (.isMeta | not))
            | .message.content
            | if type == "string" then . else (map(select(.type == "text") | .text) | join(" ")) end' \
            "$f" 2>/dev/null | grep -vE '^[[:space:]]*(<|$)' | head -1 | tr '\n' ' ' | cut -c1-60)
        printf '%s\037%s\037%s\037%s\037%s\n' "$date" "$project" "$id" "$prompt" "$f"
    done < <(find "$CLAUDE_DIR/projects" -mindepth 2 -maxdepth 2 -name "*.jsonl" -print0 | xargs -0 ls -t 2>/dev/null)
}

conv_list() {
    local date project id prompt f n=0
    CONV_IDS=()
    CONV_FILES=()
    [ -d "$CLAUDE_DIR/projects" ] || { msg "No conversations."; return 0; }
    command -v jq >/dev/null || { msg "jq is required for the list."; exit 1; }
    hdr "%3s  %-16s  %-24s  %-36s  %s\n" "No." "Date" "Project" "Id" "Summary"
    printf '%.0s-' {1..145}; echo
    while IFS=$'\037' read -r date project id prompt f; do
        n=$((n + 1))
        CONV_IDS+=("$id")
        CONV_FILES+=("$f")
        cprintf "%3d  %-16s  %-24.24s  %-36s  %s\n" "$n" "$date" "$project" "$id" "$prompt"
    done < <(conv_scan)
    [ "$n" -gt 0 ] || msg "No conversations."
}

# Original folder gone: files the conversation under another folder, chosen by the user.
# $1: conversation file, $2: old folder (empty if unknown). Prints the new folder.
conv_move() {
    local file="$1" old="$2" new enc dest id base d i list=()
    msg "Original folder not found: %s" "$old" >&2
    # Choices: the closest existing parent, then its subfolders, latest first
    base="$old"
    while [ -n "$base" ] && [ ! -d "$base" ]; do base=$(dirname "$base"); done
    if [ -n "$base" ]; then
        list+=("$base")
        while IFS= read -r d; do
            list+=("$d")
        done < <(find "$base" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -exec stat -f '%m %N' {} + 2>/dev/null \
            | sort -rn | head -14 | cut -d' ' -f2-)
        msg "Nearby folders:" >&2
        for i in "${!list[@]}"; do
            printf '%3d  %s\n' $((i + 1)) "${list[$i]}" >&2
        done
    fi
    ask "Resume in which folder? No. or path (empty = %s): " "$PWD" >&2
    read -r new
    if [[ $new =~ ^[0-9]+$ ]]; then
        { [ $((10#$new)) -ge 1 ] && [ $((10#$new)) -le ${#list[@]} ]; } || { msg "Invalid number: %s" "$new" >&2; return 1; }
        new="${list[$((10#$new - 1))]}"
    fi
    new="${new:-$PWD}"
    new="${new/#\~/$HOME}"
    [ -d "$new" ] || { msg "Folder not found: %s" "$new" >&2; return 1; }
    new=$(cd "$new" && pwd -P)
    enc=$(printf '%s' "$new" | sed 's/[^A-Za-z0-9]/-/g')
    dest="$CLAUDE_DIR/projects/$enc"
    id=$(basename "$file" .jsonl)
    [ -e "$dest/$id.jsonl" ] && { msg "Already exists: %s" "$dest/$id.jsonl" >&2; return 1; }
    if [ "$DRY_RUN" -eq 1 ]; then
        msg "[simulation] %s -> %s" "$file" "$dest/" >&2
        return 0
    fi
    mkdir -p "$dest" && mv "$file" "$dest/" || return 1
    [ -d "${file%.jsonl}" ] && { mv "${file%.jsonl}" "$dest/" || return 1; }
    file="$dest/$id.jsonl"
    # Paths rewritten (old folder, or all of them if unknown): the next resume finds the folder
    OLD="$old" NEW="$new" perl -i -pe '
        BEGIN { sub esc { my $s = shift; $s =~ s/([\\"])/\\$1/g; $s } ($o, $n) = (esc($ENV{OLD}), esc($ENV{NEW})) }
        if ($o eq "") { s/"cwd":"(?:[^"\\]|\\.)*"/"cwd":"$n"/g } else { s/"cwd":"\Q$o\E"/"cwd":"$n"/g }
    ' "$file" || return 1
    msg "Conversation moved to: %s" "$new" >&2
    printf '%s' "$new"
}

# Numbered list, then an input: "r N" (resume) or "d N N N" (delete)
conv_menu() {
    local action nums num cid dir project selected=()
    conv_list
    [ ${#CONV_IDS[@]} -gt 0 ] || return 0
    ask "r N = resume, d N N = delete (empty = cancel): "
    read -r action nums
    nums=${nums//,/ }
    check_numbers "$nums" ${#CONV_IDS[@]}
    case "$action" in
        r|resume)
            # shellcheck disable=SC2086  # numbers are split on purpose
            set -- $nums
            [ $# -eq 1 ] || { msg "resume: one number only."; exit 1; }
            num=$((10#$1))
            cid="${CONV_IDS[$((num - 1))]}"
            # Session folder: the one whose encoded name is the project folder
            # (after a /cd, the conversation is filed under the new folder)
            project=$(basename "$(dirname "${CONV_FILES[$((num - 1))]}")")
            dir=$(jq -r 'select(.cwd) | .cwd' "${CONV_FILES[$((num - 1))]}" 2>/dev/null \
                | awk -v p="$project" '{ e = $0; gsub(/[^A-Za-z0-9]/, "-", e) } e == p { print; exit }')
            [ -d "$dir" ] || dir=$(conv_move "${CONV_FILES[$((num - 1))]}" "$dir") || exit 1
            [ "$DRY_RUN" -eq 1 ] && exit 0
            cd "$dir" && exec claude --resume "$cid"
            ;;
        d|delete)
            for num in $nums; do
                cid="${CONV_IDS[$((10#$num - 1))]}"
                case " ${selected[*]+${selected[*]}} " in
                    *" $cid "*) ;;
                    *) selected+=("$cid") ;;
                esac
            done
            [ ${#selected[@]} -gt 0 ] || { msg "Cancelled."; exit 0; }
            msg "Conversations to delete: %s" "${#selected[@]}"
            confirm
            ASSUME_YES=1
            for cid in "${selected[@]}"; do
                conv_one "$cid"
            done
            ;;
        *) msg "Cancelled."; exit 0 ;;
    esac
}

# Temporary work folder of a conversation: $TMP_DIR/s/<number>. The number is only written in the
# conversation; only the first mention counts, later ones may be about another conversation.
conv_scratch() {
    local f n
    for f in "$CLAUDE_DIR/projects"/*/"$1.jsonl"; do
        [ -f "$f" ] || continue
        n=$(grep -m1 -oE "$TMP_DIR/s/[0-9]+/scratchpad" "$f" | head -1)
        [ -n "$n" ] && { printf '%s' "${n%/scratchpad}"; return 0; }
    done
    return 0
}

# One "id start" line per open conversation; "?" if a record is unreadable
conv_open() {
    local f pid start id
    for f in "$CLAUDE_DIR/sessions"/*.json; do
        [ -f "$f" ] || continue
        pid=$(basename "$f" .json)
        if ! [[ "$pid" =~ ^[0-9]+$ ]] || ! kill -0 "$pid" 2>/dev/null; then continue; fi
        start=$(sed -nE 's/.*"startedAt": ?([0-9]{10})[0-9]{3}.*/\1/p' "$f" | head -1)
        id=$(sed -nE 's/.*"sessionId": ?"([0-9a-fA-F-]+)".*/\1/p' "$f" | head -1)
        if [ -n "$start" ] && [ -n "$id" ]; then echo "$id $start"; else echo "?"; fi
    done
}

conv_one() {
    local cid="$1" targets=() item agents=0 sub pid f

    # Expected format of a session id (keeps dangerous patterns out of rm)
    if ! [[ "$cid" =~ ^[0-9a-fA-F-]{8,}$ ]]; then
        msg "Invalid id: %s" "$cid"
        exit 1
    fi
    if conv_open | grep -qE "^($cid |\?)"; then
        msg "Open conversation, kept: %s. Close it first." "$cid"
        return 0
    fi

    # Main transcript and folder of the conversation (subagents included)
    if [ -d "$CLAUDE_DIR/projects" ]; then
        while IFS= read -r -d '' item; do
            targets+=("$item")
        done < <(find "$CLAUDE_DIR/projects" -mindepth 2 -maxdepth 2 \( -name "$cid.jsonl" -o -name "$cid" \) -print0)
    fi

    # Other session data
    for sub in $SESSION_SUBDIRS; do
        if [ -d "$CLAUDE_DIR/$sub" ]; then
            while IFS= read -r -d '' item; do
                targets+=("$item")
            done < <(find "$CLAUDE_DIR/$sub" -mindepth 1 -maxdepth 1 -name "$cid*" -print0)
        fi
    done

    # Process records: <pid>.json holds the sessionId, <pid>.*.key goes with it
    if [ -d "$CLAUDE_DIR/sessions" ]; then
        while IFS= read -r item; do
            pid=$(basename "$item" .json)
            for f in "$CLAUDE_DIR/sessions/$pid".*; do
                targets+=("$f")
            done
        done < <(grep -lE "\"sessionId\": ?\"$cid\"" "$CLAUDE_DIR/sessions"/*.json 2>/dev/null)
    fi

    # Temporary folder of the session
    if [ -d "$TMP_DIR" ]; then
        while IFS= read -r -d '' item; do
            targets+=("$item")
        done < <(find "$TMP_DIR" -mindepth 2 -maxdepth 2 -name "$cid" -print0)
        item=$(conv_scratch "$cid")
        [ -n "$item" ] && [ -d "$item" ] && targets+=("$item")
    fi

    local hist=0
    if [ -f "$CLAUDE_DIR/history.jsonl" ]; then
        hist=$(grep -cE "\"sessionId\": ?\"$cid\"" "$CLAUDE_DIR/history.jsonl")
    fi

    if [ ${#targets[@]} -eq 0 ] && [ "$hist" -eq 0 ]; then
        msg "No conversation found for: %s" "$cid"
        exit 1
    fi

    msg "Conversation: %s" "$cid"
    msg "Will be moved to the Trash (temporary data: deleted directly):"
    for item in ${targets[@]+"${targets[@]}"}; do
        echo "  - ${item#"$CLAUDE_DIR"/}"
        if [ -d "$item" ]; then
            agents=$((agents + $(find "$item" -type f -name "agent-*.jsonl" | wc -l)))
        fi
    done
    msg "  - subagents: %s" "$agents"
    msg "  - history.jsonl: %s line(s)" "$hist"
    confirm

    for item in ${targets[@]+"${targets[@]}"}; do
        case "$item" in
            "$TMP_DIR"/*|"$CLAUDE_DIR"/session-env/*|"$CLAUDE_DIR"/sessions/*)
                if [ "$DRY_RUN" -eq 1 ]; then msg "[simulation] %s: deleted" "$item"
                else rm -rf "$item" && count=$((count + 1)); fi ;;
            *) trash_item "$item" ;;
        esac
    done

    # Removes the lines of this session from the history; the old history goes to the Trash
    if [ "$hist" -gt 0 ] && [ "$DRY_RUN" -eq 0 ]; then
        grep -vE "\"sessionId\": ?\"$cid\"" "$CLAUDE_DIR/history.jsonl" > "$CLAUDE_DIR/history.jsonl.tmp" || true
        trash_item "$CLAUDE_DIR/history.jsonl" && mv "$CLAUDE_DIR/history.jsonl.tmp" "$CLAUDE_DIR/history.jsonl"
        rm -f "$CLAUDE_DIR/history.jsonl.tmp"
    fi
}

# --- traces ---------------------------------------------------------------

# Does the conversation still exist? $1: id
conv_exists() { [ -n "$(find "$CLAUDE_DIR/projects" -mindepth 2 -maxdepth 2 -name "$1.jsonl" -print 2>/dev/null | head -1)" ]; }

# Leftovers that belong to no conversation, unused for a day.
# Nothing used since an open conversation started is touched.
traces() {
    local f id start since keep="" targets=() item
    case "${1:-}" in ""|--auto) ;; *) usage ;; esac
    since=$(($(date +%s) - 86400))
    while read -r id start; do
        if [ "$id" = "?" ]; then msg "Unreadable open conversation: nothing deleted."; return 0; fi
        [ "$start" -lt "$since" ] && since=$start
    done < <(conv_open)
    since=$(date -r "$since" "+%Y-%m-%d %H:%M:%S")
    # Work folders of the conversations kept, one per line
    for f in "$CLAUDE_DIR/projects"/*/*.jsonl; do
        [ -f "$f" ] && keep="$keep$(conv_scratch "$(basename "$f" .jsonl)")"$'\n'
    done
    # No readable conversation: everything would look abandoned, so nothing is deleted
    [ -n "$keep" ] || { msg "No conversations."; return 0; }

    while IFS= read -r -d '' item; do
        conv_exists "$(basename "$item")" && continue
        grep -qxF "$item" <<< "$keep" && continue
        [ -z "$(find "$item" -newermt "$since" -print 2>/dev/null | head -1)" ] && targets+=("$item")
    done < <(find "$TMP_DIR" -mindepth 2 -maxdepth 2 -type d -print0 2>/dev/null
             find "$CLAUDE_DIR/session-env" "$CLAUDE_DIR/file-history" -mindepth 1 -maxdepth 1 -type d -name "*-*-*-*-*" -print0 2>/dev/null)
    # Pasted texts no longer mentioned in the history
    while IFS= read -r -d '' item; do
        grep -qF "$(basename "$item" .txt)" "$CLAUDE_DIR/history.jsonl" 2>/dev/null || targets+=("$item")
    done < <(find "$CLAUDE_DIR/paste-cache" -mindepth 1 -maxdepth 1 -type f -name "*.txt" ! -newermt "$since" -print0 2>/dev/null)
    # Empty folders left in the home folder: a single file inside, and they are kept
    while IFS= read -r -d '' item; do
        [ -z "$(find "$item" \( ! -type d -o -newermt "$since" \) -print 2>/dev/null | head -1)" ] && targets+=("$item")
    done < <(find "$HOME" -mindepth 1 -maxdepth 1 -type d -name ".claude-empty-*" -print0 2>/dev/null)
    # Test logs downloaded by gh, which fetches them again if needed
    while IFS= read -r -d '' item; do
        targets+=("$item")
    done < <(find "$HOME/.cache/gh" -mindepth 1 -maxdepth 1 -type f -name "run-log-*.zip" -print0 2>/dev/null)

    [ ${#targets[@]} -gt 0 ] || { msg "No leftovers."; return 0; }
    msg "Will be deleted permanently:"
    printf '  - %s\n' "${targets[@]}"
    [ "$DRY_RUN" -eq 1 ] && { msg "Simulation mode: nothing will be changed."; return 0; }
    [ "${1:-}" = "--auto" ] || confirm
    for item in "${targets[@]}"; do
        case "$item" in
            "$HOME"/.claude-empty-*) find "$item" -type d -empty -delete ;;
            *) rm -rf "$item" ;;
        esac && count=$((count + 1))
    done
}

# --- check ----------------------------------------------------------------

# Items in the folders where a command may leave files. $1: folder of the conversation.
# Desktop, Documents and Downloads are left out: macOS would ask for permission.
watched() {
    local d repo parent
    for d in "$HOME" "$HOME/Applications" "$HOME/.config" "$HOME/.cache" "$HOME/.cache/gh" "$HOME/Library/Caches" \
             "$HOME/Library/Application Support" "$HOME/Library/Preferences" "$HOME/Library/LaunchAgents"; do
        find "$d" -mindepth 1 -maxdepth 1 2>/dev/null
    done
    case "$1" in "$HOME"/?*) ;; *) return 0 ;; esac
    # Project of the conversation and neighbouring projects: files unknown to git
    parent=$(dirname "$1")
    case "$parent" in
        "$HOME"|"$HOME/Desktop"|"$HOME/Documents"|"$HOME/Downloads") parent="" ;;
        *) find "$parent" -mindepth 1 -maxdepth 1 2>/dev/null ;;
    esac
    repo=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null) || find "$1" -mindepth 1 -maxdepth 2 2>/dev/null
    { echo "$repo"; [ -n "$parent" ] && find "$parent" -mindepth 2 -maxdepth 2 -name .git 2>/dev/null | sed 's|/\.git$||'; } | sort -u \
        | while IFS= read -r d; do
            [ -n "$d" ] || continue
            git -C "$d" -c core.quotepath=off status --porcelain --ignored 2>/dev/null | sed -nE "s|^(\?\?\|!!) |$d/|p"
        done
}

# Called by Claude Code (JSON input). start: records what exists; end: code 2 if items appeared,
# which makes Claude delete or report them before finishing.
check() {
    local json id cwd dir new
    json=$(cat)
    id=$(sed -nE 's/.*"session_id": ?"([0-9a-fA-F-]{8,})".*/\1/p' <<< "$json" | head -1)
    cwd=$(sed -nE 's/.*"cwd": ?"([^"]*)".*/\1/p' <<< "$json" | head -1)
    [ -n "$id" ] || return 0
    dir="$TMP_DIR/check/$id"
    case "${1:-}" in
        start) (umask 077; mkdir -p "$dir" && watched "$cwd" | LC_ALL=C sort -u > "$dir/before") ;;
        end)
            # Already reported once for this answer, or unknown start: do not insist
            grep -qE '"stop_hook_active": ?true' <<< "$json" && return 0
            [ -f "$dir/before" ] || return 0
            # Files that macOS and Claude Code keep creating again
            new=$(watched "$cwd" | LC_ALL=C sort -u | LC_ALL=C comm -13 "$dir/before" - \
                | grep -vE '/\.DS_Store$|/\.claude\.json[^/]*$|/\.zsh_[^/]*$|/Preferences/[^/]*\.plist\.[A-Za-z0-9]+$|/Library/[^/]+/com\.apple\.([^p]|p[^y])')
            [ -n "$new" ] || return 0
            { msg "New items since the start of this answer:"
              printf '  - %s\n' "${new//$'\n'/$'\n'  - }"
              msg "Check where each one comes from. Delete those you created and no longer need; leave those of other programs alone."
              msg "Then give your full answer again, because only your last message is read. Mention the files you leave."
            } >&2
            exit 2 ;;
        *) usage ;;
    esac
}

# --- startup --------------------------------------------------------------

run() {
    case "$1" in
        conv-list)
            claude_notice
            [ -d "$CLAUDE_DIR" ] || { msg "Folder not found: %s" "$CLAUDE_DIR"; exit 1; }
            warn_running
            conv_menu ;;
        traces) traces "${2:-}" ;;
        check) check "${2:-}"; return 0 ;;
        lang) lang_run "${2:-}" ;;
        *) usage ;;
    esac
    case "$count" in
        0) msg "Done." ;;
        1) msg "Done (1 item processed)." ;;
        *) msg "Done (%s items processed)." "$count" ;;
    esac
}

# --- translation catalog (English -> French), separated by a tab ---

i18n_catalog() {
    cat <<'EOF'
claude-browser: Claude Code conversations. Without arguments: list, then resume or delete.	claude-browser : conversations de Claude Code. Sans argument : liste, puis reprise ou suppression.
Commands	Commandes
  conv-list         : conversations, then resume or delete (same as without arguments)	  conv-list         : conversations, puis reprise ou suppression (comme sans argument)
  traces [--auto]   : delete leftovers without a conversation, after a day (--auto: no question)	  traces [--auto]   : efface les restes sans conversation, après un jour (--auto : sans question)
  check start|end   : for Claude Code hooks, reports the files created during an answer	  check start|end   : pour les hooks de Claude Code, signale les fichiers créés pendant une réponse
  lang en|fr        : claude-browser language (English by default)	  lang en|fr        : langue de claude-browser (anglais par défaut)
Conversations and histories go to the Trash; temporary data is deleted directly.	Les conversations et historiques vont à la Corbeille ; les données temporaires sont supprimées directement.
Will be moved to the Trash (temporary data: deleted directly):	Seront mis à la Corbeille (données temporaires : supprimées directement) :
Open conversation, kept: %s. Close it first.	Conversation ouverte, gardée : %s. Ferme-la d'abord.
New items since the start of this answer:	Nouveaux éléments depuis le début de cette réponse :
Check where each one comes from. Delete those you created and no longer need; leave those of other programs alone.	Vérifie l'origine de chacun. Efface ceux que tu as créés et qui ne servent plus ; ne touche pas à ceux d'un autre programme.
Then give your full answer again, because only your last message is read. Mention the files you leave.	Puis redonne ta réponse complète, car seul ton dernier message est lu. Signale-y les fichiers que tu laisses.
Settings	Réglages
Option	Option
  --dry-run <cmd>   : simulation, nothing is changed	  --dry-run <cmd>   : simulation, rien n'est modifié
  --version         : claude-browser version	  --version         : version de claude-browser
Language: English	Langue : français
Confirm? (yes/no) 	Confirmer ? (oui/non) 
Cancelled.	Annulé.
Warning: a Claude Code process seems to be running. Close it before continuing.	Attention : un processus Claude Code semble actif. Ferme-le avant de continuer.
[simulation] %s: deleted	[simulation] %s : supprimé
Invalid number: %s	Numéro invalide : %s
Refused (outside $HOME): %s	Refusé (hors de $HOME) : %s
Not found: %s	Introuvable : %s
[simulation] %s -> Trash	[simulation] %s -> Corbeille
Refused by macOS: %s (give Full Disk Access to Terminal, in System Settings > Privacy & Security)	Refusé par macOS : %s (donne l'accès complet au disque au Terminal, dans Réglages Système > Confidentialité et sécurité)
Info: these commands read the internal layout of %s, checked with Claude Code %s.	Info : ces commandes lisent l'organisation interne de %s, vérifiée avec Claude Code %s.
Warning: your version is %s. If it changed this layout, the wrong files could be targeted.	Attention : ta version est %s. Si elle a changé cette organisation, des fichiers pourraient être mal visés.
Simulation mode: nothing will be changed.	Mode simulation : rien ne sera modifié.
No conversations.	Aucune conversation.
jq is required for the list.	jq requis pour la liste.
No.	N°
Date	Date
Project	Projet
Id	Id
Summary	Résumé
r N = resume, d N N = delete (empty = cancel): 	r N = resume, d N N = delete (vide = annuler) : 
resume: one number only.	resume : un seul numéro.
Original folder not found: %s	Dossier d'origine introuvable : %s
Nearby folders:	Dossiers proches :
Resume in which folder? No. or path (empty = %s): 	Reprendre dans quel dossier ? N° ou chemin (vide = %s) : 
Already exists: %s	Existe déjà : %s
[simulation] %s -> %s	[simulation] %s -> %s
Conversation moved to: %s	Conversation déplacée vers : %s
Conversations to delete: %s	Conversations à supprimer : %s
Invalid id: %s	Id invalide : %s
No conversation found for: %s	Aucune conversation trouvée pour : %s
Conversation: %s	Conversation : %s
  - subagents: %s	  - sous-agents : %s
  - history.jsonl: %s line(s)	  - history.jsonl : %s ligne(s)
Unreadable open conversation: nothing deleted.	Conversation ouverte illisible : rien effacé.
No leftovers.	Aucune trace.
Will be deleted permanently:	Seront effacés définitivement :
Done.	Terminé.
Done (1 item processed).	Terminé (1 élément traité).
Done (%s items processed).	Terminé (%s éléments traités).
Folder not found: %s	Dossier introuvable : %s
EOF
}

# Loaded as a library (tests): functions are defined, nothing runs
if [ "${CLAUDE_BROWSER_LIB:-0}" = "1" ]; then
    # shellcheck disable=SC2317  # "exit" only matters if the file is run instead of loaded
    return 0 2>/dev/null || exit 0
fi

if [ "${1:-}" = "--version" ]; then
    printf 'claude-browser %s\n' "$VERSION"
    exit 0
fi

if [ "${1:-}" = "--dry-run" ]; then
    DRY_RUN=1
    shift
fi

[ $# -gt 0 ] || set -- conv-list
run "$@"
