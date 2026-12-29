#!/bin/bash
# claude-tools : conversations et caches de Claude Code. Sans argument : menu au clavier.
#
# Commandes (à lancer avec Claude Code fermé, sauf traces)
#   conv-list         : conversations, puis reprise ou mise à la Corbeille
#   conv --all        : toutes les conversations à la Corbeille
#   claude-cache      : vide cache/, debug/, backups/ et le dossier temporaire de Claude Code
#   traces [--auto]   : efface les fichiers temporaires inactifs depuis un jour (--auto : sans question)
# Réglages
#   lang [en|fr]      : langue de claude-tools (anglais par défaut)
# Option
#   --dry-run <cmd>   : simulation, rien n'est modifié
#   --version         : version de claude-tools

set -u

VERSION="0.1.0"
APP_ID="io.github.benjaminbusselet.claude-tools"

# Sans langue système définie, les textes accentués seraient mal comparés
[ -n "${LC_ALL:-}${LC_CTYPE:-}${LANG:-}" ] || export LC_CTYPE=UTF-8

CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
TMP_DIR="${TMPDIR_CLAUDE:-/private/tmp/claude-$(id -u)}"
SESSION_SUBDIRS="file-history session-env sessions shell-snapshots todos paste-cache plans"
CACHE_SUBDIRS="cache debug backups"
TOOLS_DATA="$HOME/Library/Application Support/$APP_ID"
# Version de Claude Code avec laquelle l'organisation de ~/.claude a été vérifiée
CLAUDE_TESTED="2.1.323"
ASSUME_YES=0
DRY_RUN=0
count=0

# Aide : l'en-tête commenté du script, traduit ligne par ligne
usage() {
    local line
    while IFS= read -r line; do
        printf '%s\n' "$(t "$line")"
    done < <(awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0")
    exit 1
}

# --- langue -------------------------------------------------------------------
# Les textes sont écrits en français dans le script ; t() les traduit en anglais (langue par défaut)
# grâce au catalogue i18n_catalog, placé en fin de script. Choix mémorisé par « claude-tools lang fr|en ».

TOOLS_LANG="${TOOLS_LANG:-$(cat "$TOOLS_DATA/lang" 2>/dev/null)}"
case "$TOOLS_LANG" in fr|en) ;; *) TOOLS_LANG="en" ;; esac

# Traduit un texte écrit en français ; sans traduction connue, le texte est gardé tel quel
t() {
    local r
    [ "$TOOLS_LANG" = "fr" ] && { printf '%s' "$1"; return 0; }
    r=$(i18n_catalog | awk -F'\t' -v k="$1" '$1 == k { print $2; exit }')
    printf '%s' "${r:-$1}"
}

# Affiche un message traduit ; chaque %s est remplacé par l'argument suivant
msg() {
    local f
    f=$(t "$1")
    shift
    # shellcheck disable=SC2059  # le format vient du catalogue de traductions
    printf -- "$f\n" "$@"
}

# Pose une question traduite (sans retour à la ligne)
ask() {
    local f
    f=$(t "$1")
    shift
    # shellcheck disable=SC2059
    printf -- "$f" "$@"
}

# En-tête de tableau : format, puis titres de colonnes traduits
hdr() {
    local f="$1" a=() x
    shift
    for x in "$@"; do
        a+=("$(t "$x")")
    done
    cprintf "$f" "${a[@]}"
}

# printf dont les colonnes %-N.Ms comptent les caractères, pas les octets :
# un mot accentué ne décale plus la suite de la ligne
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
    # shellcheck disable=SC2059  # format construit ci-dessus à partir du format reçu
    printf -- "$out$fmt" ${args[@]+"${args[@]}"}
}

lang_run() {
    case "${1:-}" in
        fr|en)
            mkdir -p "$TOOLS_DATA"
            printf '%s\n' "$1" > "$TOOLS_DATA/lang"
            TOOLS_LANG="$1"
            count=$((count + 1)) ;;
        "")
            MS_LABELS=("English" "Français")
            menu_select || return 0
            if [ "$MS_CHOICE" -eq 0 ]; then lang_run en; else lang_run fr; fi
            return 0 ;;
        *) usage ;;
    esac
    msg "Langue : français"
}

# --- outils communs -----------------------------------------------------------

# 0 si la réponse vaut « oui » (ou « yes ») ; les deux langues sont acceptées
is_yes() {
    case "$1" in oui|yes|"$(t "oui")") return 0 ;; esac
    return 1
}

confirm() {
    [ "$ASSUME_YES" -eq 1 ] && return 0
    ask "Confirmer ? (oui/non) "
    read -r answer
    is_yes "$answer" || { msg "Annulé."; exit 0; }
}

warn_running() {
    if pgrep -fl "claude" | grep -v "$0" | grep -qv grep; then
        msg "Attention : un processus Claude Code semble actif. Ferme-le avant de continuer."
    fi
}

# Vide le contenu d'un dossier sans supprimer le dossier lui-même
empty_dir() {
    [ -d "$1" ] || return 0
    if [ "$DRY_RUN" -eq 1 ]; then
        msg "[simulation] %s : vidé" "$1"
        return 0
    fi
    find "$1" -mindepth 1 -maxdepth 1 -exec rm -rf {} + && count=$((count + 1))
}

# Quitte si un numéro de la saisie ($1) n'est pas entre 1 et le maximum ($2)
check_numbers() {
    local num
    for num in $1; do
        if ! [[ "$num" =~ ^[0-9]+$ ]] || [ $((10#$num)) -lt 1 ] || [ $((10#$num)) -gt "$2" ]; then
            msg "Numéro invalide : %s" "$num"
            exit 1
        fi
    done
}

# Déplace un élément à la Corbeille (refuse hors de $HOME)
trash_item() {
    local src="$1" base dest n
    case "$src" in
        "$HOME"/?*) ;;
        *) msg "Refusé (hors de \$HOME) : %s" "$src"; return 1 ;;
    esac
    [ -e "$src" ] || { msg "Introuvable : %s" "$src"; return 1; }
    base=$(basename "$src")
    dest="$HOME/.Trash/$base"
    n=1
    while [ -e "$dest" ]; do
        dest="$HOME/.Trash/$base.$n"
        n=$((n + 1))
    done
    if [ "$DRY_RUN" -eq 1 ]; then
        msg "[simulation] %s -> Corbeille" "$src"
        return 0
    fi
    if mv "$src" "$dest" 2>/dev/null; then
        count=$((count + 1))
    else
        msg "Refusé par macOS : %s (donne l'accès complet au disque au Terminal, dans Réglages Système > Confidentialité et sécurité)" "$src"
        return 1
    fi
}

# Met à la Corbeille le contenu d'un dossier, sans le dossier lui-même
trash_contents() {
    local item
    [ -d "$1" ] || return 0
    while IFS= read -r -d '' item; do
        trash_item "$item"
    done < <(find "$1" -mindepth 1 -maxdepth 1 -print0)
}

# Message d'information affiché avant chaque commande
claude_notice() {
    local v
    v=$(claude --version 2>/dev/null | awk '{ print $1 }')
    msg "Info : ces commandes lisent l'organisation interne de %s, vérifiée avec Claude Code %s." "$CLAUDE_DIR" "$CLAUDE_TESTED"
    if [ -n "$v" ] && [ "$v" != "$CLAUDE_TESTED" ]; then
        msg "Attention : ta version est %s. Si elle a changé cette organisation, des fichiers pourraient être mal visés." "$v"
    fi
    msg "Les conversations et historiques vont à la Corbeille ; les caches sont supprimés directement."
    [ "$DRY_RUN" -eq 1 ] && msg "Mode simulation : rien ne sera modifié."
    return 0
}

# --- conversations --------------------------------------------------------

# Une ligne par conversation, la plus récente d'abord : date, projet, id, résumé, fichier
# Séparateur \037 et non tabulation : avec une tabulation, un résumé vide décalerait les colonnes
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
    [ -d "$CLAUDE_DIR/projects" ] || { msg "Aucune conversation."; return 0; }
    command -v jq >/dev/null || { msg "jq requis pour la liste."; exit 1; }
    hdr "%3s  %-16s  %-24s  %-36s  %s\n" "N°" "Date" "Projet" "Id" "Résumé"
    printf '%.0s-' {1..145}; echo
    while IFS=$'\037' read -r date project id prompt f; do
        n=$((n + 1))
        CONV_IDS+=("$id")
        CONV_FILES+=("$f")
        cprintf "%3d  %-16s  %-24.24s  %-36s  %s\n" "$n" "$date" "$project" "$id" "$prompt"
    done < <(conv_scan)
    [ "$n" -gt 0 ] || msg "Aucune conversation."
}

# Dossier d'origine disparu : range la conversation sous un autre dossier, choisi par l'utilisateur.
# $1 : fichier de la conversation, $2 : ancien dossier (vide s'il est inconnu). Affiche le nouveau dossier.
conv_move() {
    local file="$1" old="$2" new enc dest id base d i list=()
    msg "Dossier d'origine introuvable : %s" "$old" >&2
    # Choix proposés : le plus proche parent qui existe, puis ses sous-dossiers, les plus récents d'abord
    base="$old"
    while [ -n "$base" ] && [ ! -d "$base" ]; do base=$(dirname "$base"); done
    if [ -n "$base" ]; then
        list+=("$base")
        while IFS= read -r d; do
            list+=("$d")
        done < <(find "$base" -mindepth 1 -maxdepth 1 -type d ! -name '.*' -exec stat -f '%m %N' {} + 2>/dev/null \
            | sort -rn | head -14 | cut -d' ' -f2-)
        msg "Dossiers proches :" >&2
        for i in "${!list[@]}"; do
            printf '%3d  %s\n' $((i + 1)) "${list[$i]}" >&2
        done
    fi
    ask "Reprendre dans quel dossier ? N° ou chemin (vide = %s) : " "$PWD" >&2
    read -r new
    if [[ $new =~ ^[0-9]+$ ]]; then
        { [ $((10#$new)) -ge 1 ] && [ $((10#$new)) -le ${#list[@]} ]; } || { msg "Numéro invalide : %s" "$new" >&2; return 1; }
        new="${list[$((10#$new - 1))]}"
    fi
    new="${new:-$PWD}"
    new="${new/#\~/$HOME}"
    [ -d "$new" ] || { msg "Dossier introuvable : %s" "$new" >&2; return 1; }
    new=$(cd "$new" && pwd -P)
    enc=$(printf '%s' "$new" | sed 's/[^A-Za-z0-9]/-/g')
    dest="$CLAUDE_DIR/projects/$enc"
    id=$(basename "$file" .jsonl)
    [ -e "$dest/$id.jsonl" ] && { msg "Existe déjà : %s" "$dest/$id.jsonl" >&2; return 1; }
    if [ "$DRY_RUN" -eq 1 ]; then
        msg "[simulation] %s -> %s" "$file" "$dest/" >&2
        return 0
    fi
    mkdir -p "$dest" && mv "$file" "$dest/" || return 1
    [ -d "${file%.jsonl}" ] && { mv "${file%.jsonl}" "$dest/" || return 1; }
    file="$dest/$id.jsonl"
    # Chemins réécrits (ancien dossier, ou tous s'il est inconnu) : la reprise suivante retrouve le dossier
    OLD="$old" NEW="$new" perl -i -pe '
        BEGIN { sub esc { my $s = shift; $s =~ s/([\\"])/\\$1/g; $s } ($o, $n) = (esc($ENV{OLD}), esc($ENV{NEW})) }
        if ($o eq "") { s/"cwd":"(?:[^"\\]|\\.)*"/"cwd":"$n"/g } else { s/"cwd":"\Q$o\E"/"cwd":"$n"/g }
    ' "$file" || return 1
    msg "Conversation déplacée vers : %s" "$new" >&2
    printf '%s' "$new"
}

# Liste numérotée, puis une saisie : "r N" (resume) ou "d N N N" (delete)
conv_menu() {
    local action nums num cid dir project selected=()
    conv_list
    [ ${#CONV_IDS[@]} -gt 0 ] || return 0
    ask "r N = resume, d N N = delete (vide = annuler) : "
    read -r action nums
    nums=${nums//,/ }
    check_numbers "$nums" ${#CONV_IDS[@]}
    case "$action" in
        r|resume)
            # shellcheck disable=SC2086  # découpage voulu des numéros saisis
            set -- $nums
            [ $# -eq 1 ] || { msg "resume : un seul numéro."; exit 1; }
            num=$((10#$1))
            cid="${CONV_IDS[$((num - 1))]}"
            # Dossier de la session : celui dont le nom encodé est le dossier de projet
            # (après un /cd, la conversation est rangée sous le nouveau dossier)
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
            [ ${#selected[@]} -gt 0 ] || { msg "Annulé."; exit 0; }
            msg "Conversations à supprimer : %s" "${#selected[@]}"
            confirm
            ASSUME_YES=1
            for cid in "${selected[@]}"; do
                conv_one "$cid"
            done
            ;;
        *) msg "Annulé."; exit 0 ;;
    esac
}

conv_all() {
    local sub
    msg "Dossier : %s" "$CLAUDE_DIR"
    msg "Seront mis à la Corbeille :"
    msg "  - projects/* : dossiers de projet complets (memory/ compris)"
    echo "  - $SESSION_SUBDIRS"
    msg "  - history.jsonl"
    confirm

    # Dossiers de projet complets (transcripts, sessions, memory/)
    trash_contents "$CLAUDE_DIR/projects"

    # Données annexes des sessions
    for sub in $SESSION_SUBDIRS; do
        trash_contents "$CLAUDE_DIR/$sub"
    done

    # Historique des prompts
    [ -f "$CLAUDE_DIR/history.jsonl" ] && trash_item "$CLAUDE_DIR/history.jsonl"
}

# Dossier de travail temporaire d'une conversation : $TMP_DIR/s/<numéro>. Le numéro n'est écrit que dans la
# conversation ; seule la première mention compte, les suivantes peuvent parler d'une autre conversation.
conv_scratch() {
    local f n
    for f in "$CLAUDE_DIR/projects"/*/"$1.jsonl"; do
        [ -f "$f" ] || continue
        n=$(grep -m1 -oE "$TMP_DIR/s/[0-9]+/scratchpad" "$f" | head -1)
        [ -n "$n" ] && { printf '%s' "${n%/scratchpad}"; return 0; }
    done
    return 0
}

conv_one() {
    local cid="$1" targets=() item agents=0 sub pid f

    # Format attendu d'un id de session (évite tout motif dangereux dans rm)
    if ! [[ "$cid" =~ ^[0-9a-fA-F-]{8,}$ ]]; then
        msg "Id invalide : %s" "$cid"
        exit 1
    fi

    # Transcript principal et dossier de la conversation (sous-agents compris)
    if [ -d "$CLAUDE_DIR/projects" ]; then
        while IFS= read -r -d '' item; do
            targets+=("$item")
        done < <(find "$CLAUDE_DIR/projects" -mindepth 2 -maxdepth 2 \( -name "$cid.jsonl" -o -name "$cid" \) -print0)
    fi

    # Données annexes de la session
    for sub in $SESSION_SUBDIRS; do
        if [ -d "$CLAUDE_DIR/$sub" ]; then
            while IFS= read -r -d '' item; do
                targets+=("$item")
            done < <(find "$CLAUDE_DIR/$sub" -mindepth 1 -maxdepth 1 -name "$cid*" -print0)
        fi
    done

    # Registre des processus : <pid>.json contient le sessionId, <pid>.*.key l'accompagne
    if [ -d "$CLAUDE_DIR/sessions" ]; then
        while IFS= read -r item; do
            pid=$(basename "$item" .json)
            for f in "$CLAUDE_DIR/sessions/$pid".*; do
                targets+=("$f")
            done
        done < <(grep -lE "\"sessionId\": ?\"$cid\"" "$CLAUDE_DIR/sessions"/*.json 2>/dev/null)
    fi

    # Dossier temporaire de la session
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
        msg "Aucune conversation trouvée pour : %s" "$cid"
        exit 1
    fi

    msg "Conversation : %s" "$cid"
    msg "Seront mis à la Corbeille (dossier temporaire : supprimé directement) :"
    for item in ${targets[@]+"${targets[@]}"}; do
        echo "  - ${item#"$CLAUDE_DIR"/}"
        if [ -d "$item" ]; then
            agents=$((agents + $(find "$item" -type f -name "agent-*.jsonl" | wc -l)))
        fi
    done
    msg "  - sous-agents : %s" "$agents"
    msg "  - history.jsonl : %s ligne(s)" "$hist"
    confirm

    for item in ${targets[@]+"${targets[@]}"}; do
        case "$item" in
            "$TMP_DIR"/*)
                if [ "$DRY_RUN" -eq 1 ]; then msg "[simulation] %s : supprimé" "$item"
                else rm -rf "$item" && count=$((count + 1)); fi ;;
            *) trash_item "$item" ;;
        esac
    done

    # Retire les lignes de cette session de l'historique ; l'ancien historique va à la Corbeille
    if [ "$hist" -gt 0 ] && [ "$DRY_RUN" -eq 0 ]; then
        grep -vE "\"sessionId\": ?\"$cid\"" "$CLAUDE_DIR/history.jsonl" > "$CLAUDE_DIR/history.jsonl.tmp" || true
        trash_item "$CLAUDE_DIR/history.jsonl" && mv "$CLAUDE_DIR/history.jsonl.tmp" "$CLAUDE_DIR/history.jsonl"
        rm -f "$CLAUDE_DIR/history.jsonl.tmp"
    fi
}

# --- caches ---------------------------------------------------------------

claude_cache() {
    local sub
    msg "Seront vidés définitivement (caches, recréés par Claude Code) :"
    for sub in $CACHE_SUBDIRS; do
        echo "  - $CLAUDE_DIR/$sub"
    done
    echo "  - $TMP_DIR"
    confirm

    for sub in $CACHE_SUBDIRS; do
        empty_dir "$CLAUDE_DIR/$sub"
    done
    empty_dir "$TMP_DIR"
}

# --- traces ---------------------------------------------------------------

# Fichiers temporaires laissés par Claude Code. Ceux des conversations ouvertes sont gardés.
traces() {
    local f pid id since start keep=() targets=() item
    case "${1:-}" in ""|--auto) ;; *) usage ;; esac
    since=$(($(date +%s) - 86400))
    # Conversations ouvertes : rien de ce qui a servi depuis leur lancement n'est touché
    for f in "$CLAUDE_DIR/sessions"/*.json; do
        [ -f "$f" ] || continue
        pid=$(basename "$f" .json)
        if ! [[ "$pid" =~ ^[0-9]+$ ]] || ! kill -0 "$pid" 2>/dev/null; then continue; fi
        start=$(sed -nE 's/.*"startedAt": ?([0-9]{10})[0-9]{3}.*/\1/p' "$f" | head -1)
        id=$(sed -nE 's/.*"sessionId": ?"([0-9a-fA-F-]+)".*/\1/p' "$f" | head -1)
        # Conversation ouverte illisible : ne rien effacer
        if [ -z "$start" ] || [ -z "$id" ]; then msg "Conversation ouverte illisible : rien effacé."; return 0; fi
        [ "$start" -lt "$since" ] && since=$start
        keep+=("/$id" "$(conv_scratch "$id")")
    done
    since=$(date -r "$since" "+%Y-%m-%d %H:%M:%S")

    while IFS= read -r -d '' item; do
        for f in ${keep[@]+"${keep[@]}"}; do
            [ -n "$f" ] && [[ "$item" == *"$f" ]] && continue 2
        done
        [ -z "$(find "$item" -newermt "$since" -print 2>/dev/null | head -1)" ] && targets+=("$item")
    done < <(find "$TMP_DIR" -mindepth 2 -maxdepth 2 -type d -print0 2>/dev/null)
    # Dossiers vides laissés dans le dossier perso : un seul fichier dedans, et ils sont gardés
    while IFS= read -r -d '' item; do
        [ -z "$(find "$item" \( ! -type d -o -newermt "$since" \) -print 2>/dev/null | head -1)" ] && targets+=("$item")
    done < <(find "$HOME" -mindepth 1 -maxdepth 1 -type d -name ".claude-empty-*" -print0 2>/dev/null)
    # Journaux de tests téléchargés par gh, qui les reprend au besoin
    while IFS= read -r -d '' item; do
        targets+=("$item")
    done < <(find "$HOME/.cache/gh" -mindepth 1 -maxdepth 1 -type f -name "run-log-*.zip" -print0 2>/dev/null)

    [ ${#targets[@]} -gt 0 ] || { msg "Aucune trace."; return 0; }
    msg "Seront effacés définitivement :"
    printf '  - %s\n' "${targets[@]}"
    [ "$DRY_RUN" -eq 1 ] && { msg "Mode simulation : rien ne sera modifié."; return 0; }
    [ "${1:-}" = "--auto" ] || confirm
    for item in "${targets[@]}"; do
        case "$item" in
            "$HOME"/.claude-empty-*) find "$item" -type d -empty -delete ;;
            *) rm -rf "$item" ;;
        esac && count=$((count + 1))
    done
}

# --- menu -----------------------------------------------------------------
# Au clavier dans un vrai terminal ; par numéros sinon (tests, saisie redirigée).

# Dessine le menu à choix unique (MS_LABELS, ligne courante $cur)
ms_draw() {
    local i mark
    for i in "${!MS_LABELS[@]}"; do
        if [ "$i" -eq "$cur" ]; then mark=">"; else mark=" "; fi
        printf "\033[2K %s %s\n" "$mark" "${MS_LABELS[$i]}"
    done
    printf "\033[2K %s\n" "$(t "Flèches : se déplacer   Entrée : choisir   q : retour")"
}

# Menu à choix unique. Entrée : MS_LABELS. Sortie : MS_CHOICE (indice). Renvoie 1 pour revenir.
menu_select() {
    local key rest n=${#MS_LABELS[@]} cur=0 i words=()
    if [ ! -t 0 ]; then
        for i in "${!MS_LABELS[@]}"; do
            printf "%3d  %s\n" $((i + 1)) "${MS_LABELS[$i]}"
        done
        ask "Numéro (vide = retour) : "
        read -r key || return 1
        [ -n "$key" ] || return 1
        read -r -a words <<< "$key"
        [ ${#words[@]} -eq 1 ] || { msg "Un seul numéro."; exit 1; }
        check_numbers "$key" "$n"
        MS_CHOICE=$((10#$key - 1))
        return 0
    fi
    printf "\033[?25l"
    ms_draw
    while IFS= read -rsn1 key; do
        # Touche fléchée : Échap [ A ou Échap [ B ; Échap seule = retour
        if [ "$key" = $'\033' ]; then
            read -rsn2 -t 1 rest || rest=""
            key="$key$rest"
        fi
        case "$key" in
            $'\033[A') cur=$(( (cur - 1 + n) % n )) ;;
            $'\033[B') cur=$(( (cur + 1) % n )) ;;
            "") MS_CHOICE=$cur; printf "\033[?25h"; return 0 ;;
            q|$'\033') printf "\033[?25h"; return 1 ;;
        esac
        printf "\033[%dA" $((n + 1))
        ms_draw
    done
    printf "\033[?25h"
    return 1
}

# Entrées du menu : "commande|libellé" ; la dernière ferme le script
MENU=("conv-list|Conversations : reprendre ou supprimer" "conv --all|Toutes les conversations à la Corbeille"
      "claude-cache|Vider les caches de Claude Code" "traces|Effacer les fichiers temporaires inactifs" "lang|Langue : English / Français" "quit|Quitter")

menu() {
    local entry words=()
    while true; do
        MS_LABELS=()
        for entry in "${MENU[@]}"; do
            MS_LABELS+=("$(t "${entry#*|}")")
        done
        msg "claude-tools : choisis une action"
        if ! menu_select || [ "$MS_CHOICE" -eq $((${#MENU[@]} - 1)) ]; then
            msg "Au revoir."
            exit 0
        fi
        entry="${MENU[$MS_CHOICE]}"
        read -r -a words <<< "${entry%%|*}"
        # Sous-shell : une tâche qui s'arrête (annulation, erreur) ramène au menu au lieu de fermer le script
        ( run "${words[@]}" )
        # La tâche « lang » a pu changer la langue
        case "$(cat "$TOOLS_DATA/lang" 2>/dev/null)" in fr) TOOLS_LANG=fr ;; en) TOOLS_LANG=en ;; esac
        echo
        ask "Entrée : retour au menu "
        read -r _ || exit 0
    done
}

run() {
    case "$1" in
        conv-list|conv|claude-cache)
            claude_notice
            [ -d "$CLAUDE_DIR" ] || { msg "Dossier introuvable : %s" "$CLAUDE_DIR"; exit 1; }
            warn_running ;;
    esac
    case "$1" in
        conv-list) conv_menu ;;
        conv)
            [ $# -eq 2 ] && [ "$2" = "--all" ] || usage
            conv_all ;;
        claude-cache) claude_cache ;;
        traces) traces "${2:-}" ;;
        lang) lang_run "${2:-}" ;;
        *) usage ;;
    esac
    case "$count" in
        0) msg "Terminé." ;;
        1) msg "Terminé (1 élément traité)." ;;
        *) msg "Terminé (%s éléments traités)." "$count" ;;
    esac
}

# --- catalogue des traductions (français -> anglais), séparées par une tabulation ---

i18n_catalog() {
    cat <<'EOF'
claude-tools : conversations et caches de Claude Code. Sans argument : menu au clavier.	claude-tools: Claude Code conversations and caches. Without arguments: keyboard menu.
Commandes (à lancer avec Claude Code fermé, sauf traces)	Commands (run with Claude Code closed, except traces)
  conv-list         : conversations, puis reprise ou mise à la Corbeille	  conv-list         : conversations, then resume or move to the Trash
  conv --all        : toutes les conversations à la Corbeille	  conv --all        : all conversations to the Trash
  claude-cache      : vide cache/, debug/, backups/ et le dossier temporaire de Claude Code	  claude-cache      : empty cache/, debug/, backups/ and the Claude Code temporary folder
  traces [--auto]   : efface les fichiers temporaires inactifs depuis un jour (--auto : sans question)	  traces [--auto]   : delete temporary files unused for a day (--auto: no question)
Réglages	Settings
  lang [en|fr]      : langue de claude-tools (anglais par défaut)	  lang [en|fr]      : claude-tools language (English by default)
Option	Option
  --dry-run <cmd>   : simulation, rien n'est modifié	  --dry-run <cmd>   : simulation, nothing is changed
  --version         : version de claude-tools	  --version         : claude-tools version
oui	yes
Langue : français	Language: English
Confirmer ? (oui/non) 	Confirm? (yes/no)
Annulé.	Cancelled.
Attention : un processus Claude Code semble actif. Ferme-le avant de continuer.	Warning: a Claude Code process seems to be running. Close it before continuing.
[simulation] %s : vidé	[simulation] %s: emptied
[simulation] %s : supprimé	[simulation] %s: deleted
Numéro invalide : %s	Invalid number: %s
Un seul numéro.	One number only.
Refusé (hors de $HOME) : %s	Refused (outside $HOME): %s
Introuvable : %s	Not found: %s
[simulation] %s -> Corbeille	[simulation] %s -> Trash
Refusé par macOS : %s (donne l'accès complet au disque au Terminal, dans Réglages Système > Confidentialité et sécurité)	Refused by macOS: %s (give Full Disk Access to Terminal, in System Settings > Privacy & Security)
Info : ces commandes lisent l'organisation interne de %s, vérifiée avec Claude Code %s.	Info: these commands read the internal layout of %s, checked with Claude Code %s.
Attention : ta version est %s. Si elle a changé cette organisation, des fichiers pourraient être mal visés.	Warning: your version is %s. If it changed this layout, the wrong files could be targeted.
Les conversations et historiques vont à la Corbeille ; les caches sont supprimés directement.	Conversations and histories go to the Trash; caches are deleted directly.
Mode simulation : rien ne sera modifié.	Simulation mode: nothing will be changed.
Aucune conversation.	No conversations.
jq requis pour la liste.	jq is required for the list.
N°	No.
Date	Date
Projet	Project
Id	Id
Résumé	Summary
r N = resume, d N N = delete (vide = annuler) : 	r N = resume, d N N = delete (empty = cancel):
resume : un seul numéro.	resume: one number only.
Dossier d'origine introuvable : %s	Original folder not found: %s
Dossiers proches :	Nearby folders:
Reprendre dans quel dossier ? N° ou chemin (vide = %s) : 	Resume in which folder? No. or path (empty = %s):
Existe déjà : %s	Already exists: %s
[simulation] %s -> %s	[simulation] %s -> %s
Conversation déplacée vers : %s	Conversation moved to: %s
Conversations à supprimer : %s	Conversations to delete: %s
Dossier : %s	Folder: %s
Seront mis à la Corbeille :	Will be moved to the Trash:
  - projects/* : dossiers de projet complets (memory/ compris)	  - projects/*: full project folders (memory/ included)
Id invalide : %s	Invalid id: %s
Aucune conversation trouvée pour : %s	No conversation found for: %s
Conversation : %s	Conversation: %s
Seront mis à la Corbeille (dossier temporaire : supprimé directement) :	Will be moved to the Trash (temporary folder: deleted directly):
  - sous-agents : %s	  - subagents: %s
  - history.jsonl : %s ligne(s)	  - history.jsonl: %s line(s)
Seront vidés définitivement (caches, recréés par Claude Code) :	Will be emptied permanently (caches, recreated by Claude Code):
Flèches : se déplacer   Entrée : choisir   q : retour	Arrows: move   Enter: choose   q: back
Numéro (vide = retour) : 	Number (empty = back):
Conversations : reprendre ou supprimer	Conversations: resume or delete
Toutes les conversations à la Corbeille	All conversations to the Trash
Vider les caches de Claude Code	Empty the Claude Code caches
Effacer les fichiers temporaires inactifs	Delete unused temporary files
Conversation ouverte illisible : rien effacé.	Unreadable open conversation: nothing deleted.
Aucune trace.	No leftovers.
Seront effacés définitivement :	Will be deleted permanently:
Langue : English / Français	Language: English / Français
Quitter	Quit
claude-tools : choisis une action	claude-tools: choose an action
Au revoir.	Goodbye.
Entrée : retour au menu 	Enter: back to the menu
Terminé.	Done.
Terminé (1 élément traité).	Done (1 item processed).
Terminé (%s éléments traités).	Done (%s items processed).
Dossier introuvable : %s	Folder not found: %s
EOF
}

# Chargé comme bibliothèque (tests) : les fonctions sont définies, rien n'est lancé
if [ "${CLAUDE_TOOLS_LIB:-0}" = "1" ]; then
    # shellcheck disable=SC2317  # « exit » ne sert que si le fichier est lancé au lieu d'être chargé
    return 0 2>/dev/null || exit 0
fi

# Le curseur, masqué par le menu au clavier, est toujours réaffiché en sortant
[ -t 1 ] && trap 'printf "\033[?25h"' EXIT

if [ "${1:-}" = "--version" ]; then
    printf 'claude-tools %s\n' "$VERSION"
    exit 0
fi

if [ "${1:-}" = "--dry-run" ]; then
    DRY_RUN=1
    shift
fi

if [ $# -eq 0 ]; then
    menu
else
    run "$@"
fi
