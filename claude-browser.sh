#!/bin/bash
# claude-browser : conversations de Claude Code. Sans argument : liste, puis reprise ou suppression.
#
# Commandes
#   conv-list         : conversations, puis reprise ou suppression (comme sans argument)
#   traces [--auto]   : efface les restes sans conversation, après un jour (--auto : sans question)
#   controle debut|fin : pour les hooks de Claude Code, signale les fichiers créés pendant une réponse
# Réglages
#   lang en|fr        : langue de claude-browser (anglais par défaut)
# Option
#   --dry-run <cmd>   : simulation, rien n'est modifié
#   --version         : version de claude-browser

set -u

VERSION="0.1.0"
APP_ID="io.github.benjaminbusselet.claude-browser"

# Sans langue système définie, les textes accentués seraient mal comparés
[ -n "${LC_ALL:-}${LC_CTYPE:-}${LANG:-}" ] || export LC_CTYPE=UTF-8

CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
TMP_DIR="${TMPDIR_CLAUDE:-/private/tmp/claude-$(id -u)}"
SESSION_SUBDIRS="file-history session-env todos plans"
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
# grâce au catalogue i18n_catalog, placé en fin de script. Choix mémorisé par « claude-browser lang fr|en ».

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

# Message d'information affiché avant chaque commande
claude_notice() {
    local v
    v=$(claude --version 2>/dev/null | awk '{ print $1 }')
    msg "Info : ces commandes lisent l'organisation interne de %s, vérifiée avec Claude Code %s." "$CLAUDE_DIR" "$CLAUDE_TESTED"
    if [ -n "$v" ] && [ "$v" != "$CLAUDE_TESTED" ]; then
        msg "Attention : ta version est %s. Si elle a changé cette organisation, des fichiers pourraient être mal visés." "$v"
    fi
    msg "Les conversations et historiques vont à la Corbeille ; les données temporaires sont supprimées directement."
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

# Une ligne « id début » par conversation ouverte ; « ? » si une fiche est illisible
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

    # Format attendu d'un id de session (évite tout motif dangereux dans rm)
    if ! [[ "$cid" =~ ^[0-9a-fA-F-]{8,}$ ]]; then
        msg "Id invalide : %s" "$cid"
        exit 1
    fi
    if conv_open | grep -qE "^($cid |\?)"; then
        msg "Conversation ouverte, gardée : %s. Ferme-la d'abord." "$cid"
        return 0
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
    msg "Seront mis à la Corbeille (données temporaires : supprimées directement) :"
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
            "$TMP_DIR"/*|"$CLAUDE_DIR"/session-env/*|"$CLAUDE_DIR"/sessions/*)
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

# --- traces ---------------------------------------------------------------

# Conversation qui existe encore : $1 id
conv_exists() { [ -n "$(find "$CLAUDE_DIR/projects" -mindepth 2 -maxdepth 2 -name "$1.jsonl" -print 2>/dev/null | head -1)" ]; }

# Restes qui n'appartiennent à aucune conversation, inutilisés depuis un jour.
# Rien de ce qui a servi depuis le lancement d'une conversation ouverte n'est touché.
traces() {
    local f id start since keep="" targets=() item
    case "${1:-}" in ""|--auto) ;; *) usage ;; esac
    since=$(($(date +%s) - 86400))
    while read -r id start; do
        if [ "$id" = "?" ]; then msg "Conversation ouverte illisible : rien effacé."; return 0; fi
        [ "$start" -lt "$since" ] && since=$start
    done < <(conv_open)
    since=$(date -r "$since" "+%Y-%m-%d %H:%M:%S")
    # Dossiers de travail des conversations gardées, un par ligne
    for f in "$CLAUDE_DIR/projects"/*/*.jsonl; do
        [ -f "$f" ] && keep="$keep$(conv_scratch "$(basename "$f" .jsonl)")"$'\n'
    done
    # Aucune conversation lisible : tout semblerait abandonné, donc rien n'est effacé
    [ -n "$keep" ] || { msg "Aucune conversation."; return 0; }

    while IFS= read -r -d '' item; do
        conv_exists "$(basename "$item")" && continue
        grep -qxF "$item" <<< "$keep" && continue
        [ -z "$(find "$item" -newermt "$since" -print 2>/dev/null | head -1)" ] && targets+=("$item")
    done < <(find "$TMP_DIR" -mindepth 2 -maxdepth 2 -type d -print0 2>/dev/null
             find "$CLAUDE_DIR/session-env" "$CLAUDE_DIR/file-history" -mindepth 1 -maxdepth 1 -type d -name "*-*-*-*-*" -print0 2>/dev/null)
    # Textes collés, que l'historique ne cite plus
    while IFS= read -r -d '' item; do
        grep -qF "$(basename "$item" .txt)" "$CLAUDE_DIR/history.jsonl" 2>/dev/null || targets+=("$item")
    done < <(find "$CLAUDE_DIR/paste-cache" -mindepth 1 -maxdepth 1 -type f -name "*.txt" ! -newermt "$since" -print0 2>/dev/null)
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

# --- contrôle -------------------------------------------------------------

# Éléments présents dans les dossiers où une commande peut laisser des fichiers. $1 : dossier de la conversation.
# Bureau, Documents et Téléchargements sont laissés de côté : macOS demanderait une autorisation.
watched() {
    local d repo parent
    for d in "$HOME" "$HOME/Applications" "$HOME/.config" "$HOME/.cache" "$HOME/.cache/gh" "$HOME/Library/Caches" \
             "$HOME/Library/Application Support" "$HOME/Library/Preferences" "$HOME/Library/LaunchAgents"; do
        find "$d" -mindepth 1 -maxdepth 1 2>/dev/null
    done
    case "$1" in "$HOME"/?*) ;; *) return 0 ;; esac
    # Projet de la conversation et projets voisins : fichiers que git ne connaît pas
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

# Appelé par Claude Code (données reçues en JSON). debut : note ce qui existe ; fin : code 2 si des éléments sont apparus,
# ce qui oblige Claude à les effacer ou à les signaler avant de rendre la main.
controle() {
    local json id cwd dir new
    json=$(cat)
    id=$(sed -nE 's/.*"session_id": ?"([0-9a-fA-F-]{8,})".*/\1/p' <<< "$json" | head -1)
    cwd=$(sed -nE 's/.*"cwd": ?"([^"]*)".*/\1/p' <<< "$json" | head -1)
    [ -n "$id" ] || return 0
    dir="$TMP_DIR/controle/$id"
    case "${1:-}" in
        debut) (umask 077; mkdir -p "$dir" && watched "$cwd" | LC_ALL=C sort -u > "$dir/avant") ;;
        fin)
            # Déjà signalé une fois pour cette réponse, ou début inconnu : ne pas insister
            grep -qE '"stop_hook_active": ?true' <<< "$json" && return 0
            [ -f "$dir/avant" ] || return 0
            # Fichiers que macOS et Claude Code recréent sans arrêt
            new=$(watched "$cwd" | LC_ALL=C sort -u | LC_ALL=C comm -13 "$dir/avant" - \
                | grep -vE '/\.DS_Store$|/\.claude\.json[^/]*$|/\.zsh_[^/]*$|/Preferences/[^/]*\.plist\.[A-Za-z0-9]+$|/Library/[^/]+/com\.apple\.([^p]|p[^y])')
            [ -n "$new" ] || return 0
            { msg "Nouveaux éléments depuis le début de cette réponse :"
              printf '  - %s\n' "${new//$'\n'/$'\n'  - }"
              msg "Vérifie l'origine de chacun. Efface ceux que tu as créés et qui ne servent plus ; ne touche pas à ceux d'un autre programme."
              msg "Puis redonne ta réponse complète, car seul ton dernier message est lu. Signale-y les fichiers que tu laisses."
            } >&2
            exit 2 ;;
        *) usage ;;
    esac
}

# --- lancement ------------------------------------------------------------

run() {
    case "$1" in
        conv-list)
            claude_notice
            [ -d "$CLAUDE_DIR" ] || { msg "Dossier introuvable : %s" "$CLAUDE_DIR"; exit 1; }
            warn_running
            conv_menu ;;
        traces) traces "${2:-}" ;;
        controle) controle "${2:-}"; return 0 ;;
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
claude-browser : conversations de Claude Code. Sans argument : liste, puis reprise ou suppression.	claude-browser: Claude Code conversations. Without arguments: list, then resume or delete.
Commandes	Commands
  conv-list         : conversations, puis reprise ou suppression (comme sans argument)	  conv-list         : conversations, then resume or delete (same as without arguments)
  traces [--auto]   : efface les restes sans conversation, après un jour (--auto : sans question)	  traces [--auto]   : delete leftovers without a conversation, after a day (--auto: no question)
  controle debut|fin : pour les hooks de Claude Code, signale les fichiers créés pendant une réponse	  controle debut|fin : for Claude Code hooks, reports the files created during an answer
  lang en|fr        : langue de claude-browser (anglais par défaut)	  lang en|fr        : claude-browser language (English by default)
Les conversations et historiques vont à la Corbeille ; les données temporaires sont supprimées directement.	Conversations and histories go to the Trash; temporary data is deleted directly.
Seront mis à la Corbeille (données temporaires : supprimées directement) :	Will be moved to the Trash (temporary data: deleted directly):
Conversation ouverte, gardée : %s. Ferme-la d'abord.	Open conversation, kept: %s. Close it first.
Nouveaux éléments depuis le début de cette réponse :	New items since the start of this answer:
Vérifie l'origine de chacun. Efface ceux que tu as créés et qui ne servent plus ; ne touche pas à ceux d'un autre programme.	Check where each one comes from. Delete those you created and no longer need; leave those of other programs alone.
Puis redonne ta réponse complète, car seul ton dernier message est lu. Signale-y les fichiers que tu laisses.	Then give your full answer again, because only your last message is read. Mention the files you leave.
Réglages	Settings
Option	Option
  --dry-run <cmd>   : simulation, rien n'est modifié	  --dry-run <cmd>   : simulation, nothing is changed
  --version         : version de claude-browser	  --version         : claude-browser version
oui	yes
Langue : français	Language: English
Confirmer ? (oui/non) 	Confirm? (yes/no)
Annulé.	Cancelled.
Attention : un processus Claude Code semble actif. Ferme-le avant de continuer.	Warning: a Claude Code process seems to be running. Close it before continuing.
[simulation] %s : supprimé	[simulation] %s: deleted
Numéro invalide : %s	Invalid number: %s
Refusé (hors de $HOME) : %s	Refused (outside $HOME): %s
Introuvable : %s	Not found: %s
[simulation] %s -> Corbeille	[simulation] %s -> Trash
Refusé par macOS : %s (donne l'accès complet au disque au Terminal, dans Réglages Système > Confidentialité et sécurité)	Refused by macOS: %s (give Full Disk Access to Terminal, in System Settings > Privacy & Security)
Info : ces commandes lisent l'organisation interne de %s, vérifiée avec Claude Code %s.	Info: these commands read the internal layout of %s, checked with Claude Code %s.
Attention : ta version est %s. Si elle a changé cette organisation, des fichiers pourraient être mal visés.	Warning: your version is %s. If it changed this layout, the wrong files could be targeted.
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
Id invalide : %s	Invalid id: %s
Aucune conversation trouvée pour : %s	No conversation found for: %s
Conversation : %s	Conversation: %s
  - sous-agents : %s	  - subagents: %s
  - history.jsonl : %s ligne(s)	  - history.jsonl: %s line(s)
Conversation ouverte illisible : rien effacé.	Unreadable open conversation: nothing deleted.
Aucune trace.	No leftovers.
Seront effacés définitivement :	Will be deleted permanently:
Terminé.	Done.
Terminé (1 élément traité).	Done (1 item processed).
Terminé (%s éléments traités).	Done (%s items processed).
Dossier introuvable : %s	Folder not found: %s
EOF
}

# Chargé comme bibliothèque (tests) : les fonctions sont définies, rien n'est lancé
if [ "${CLAUDE_BROWSER_LIB:-0}" = "1" ]; then
    # shellcheck disable=SC2317  # « exit » ne sert que si le fichier est lancé au lieu d'être chargé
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
