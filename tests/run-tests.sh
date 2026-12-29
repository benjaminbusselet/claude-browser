#!/bin/bash
# Tests de claude-tools. Chaque test tourne dans un dossier perso temporaire, avec de fausses conversations :
# rien n'est touché sur le vrai Mac. Usage : tests/run-tests.sh
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
SCRIPT="$ROOT/claude-tools.sh"
pass=0
fail=0

ok()  { pass=$((pass + 1)); printf '  ok    %s\n' "$1"; }
ko()  { fail=$((fail + 1)); printf '  ÉCHEC %s\n' "$1"; }
check() {   # check "description" commande...
    local d="$1"
    shift
    if "$@" >/dev/null 2>&1; then ok "$d"; else ko "$d"; fi
}

# Dossier perso temporaire, détruit en fin de test
new_home() {
    T=$(mktemp -d)
    mkdir -p "$T/.claude/projects/-p" "$T/.Trash" "$T/tmpc"
}
end_home() { rm -rf "$T"; }

# Lance le script dans le dossier perso temporaire, en anglais
run() { HOME="$T" CLAUDE_CONFIG_DIR="$T/.claude" TMPDIR_CLAUDE="$T/tmpc" TOOLS_LANG="${LANG_TEST:-en}" "$SCRIPT" "$@" 2>&1; }

# Fausse conversation : $1 id
fake_conv() {
    printf '{"type":"user","message":{"content":"bonjour %s"}}\n' "$1" > "$T/.claude/projects/-p/$1.jsonl"
    mkdir -p "$T/.claude/projects/-p/$1/subagents"
    printf '{"display":"x","sessionId":"%s"}\n' "$1" >> "$T/.claude/history.jsonl"
}

echo "1. Syntaxe et qualité"
check "syntaxe du script" bash -n "$SCRIPT"
check "syntaxe des tests" bash -n "$0"
if command -v shellcheck >/dev/null; then
    check "shellcheck sans remarque" shellcheck -s bash "$SCRIPT" "$0"
else
    echo "  (shellcheck absent : vérification sautée)"
fi

echo "2. Traductions"
cat_ok=$(perl -ne 'if (/^i18n_catalog\(\) \{/ .. /^\}/) { if (/^([^\t]*)\t(.*)$/) { my ($k, $v) = ($1, $2); my $a = () = $k =~ /%s/g; my $b = () = $v =~ /%s/g; print "écart : $k\n" if $a != $b; } }' "$SCRIPT")
check "même nombre de %s dans chaque traduction" test -z "$cat_ok"
missing=$(perl -e '
    local $/; my $s = <>;
    my %cat; if ($s =~ /^i18n_catalog\(\) \{\n(.*?)^\}/ms) { for (split /\n/, $1) { $cat{$1} = 1 if /^([^\t]*)\t/ } }
    while ($s =~ /(?<![\w-])(?:msg|ask) "((?:[^"\\]|\\.)*)"/g) {
        my $k = $1; next if $k =~ /\$/; $k =~ s/\\(["\$`\\])/$1/g;
        next if $k !~ /[A-Za-zÀ-ÿ]{3,}/;
        next if $k =~ /^\s*-\s+[~\w.\/*]+$/;     # simple nom de fichier : identique dans les deux langues
        print "sans traduction : $k\n" unless $cat{$k};
    }' "$SCRIPT")
check "chaque message a une traduction anglaise" test -z "$missing"

echo "3. Liste et suppression d'une conversation"
new_home
check "aide en anglais" grep -q "Commands (run with Claude Code closed, except traces)" <<< "$(run --help)"
fake_conv aaaaaaaa-1111
fake_conv bbbbbbbb-2222
check "--version affiche la version" grep -q "^claude-tools [0-9]*\.[0-9]*\.[0-9]*$" <<< "$(run --version)"
if command -v jq >/dev/null; then
    list=$(echo "" | run conv-list)
    check "les deux conversations sont listées" test "$(grep -c -E 'aaaaaaaa-1111|bbbbbbbb-2222' <<< "$list")" -eq 2
    n=$(awk '/aaaaaaaa-1111/ { print $1 }' <<< "$list")
    printf 'd %s\nyes\n' "$n" | run conv-list >/dev/null
    check "conversation supprimée : transcript à la Corbeille" test -e "$T/.Trash/aaaaaaaa-1111.jsonl"
    check "conversation supprimée : dossier à la Corbeille" test -d "$T/.Trash/aaaaaaaa-1111"
    check "l'autre conversation reste" test -e "$T/.claude/projects/-p/bbbbbbbb-2222.jsonl"
    check "historique : lignes de la conversation retirées" bash -c "! grep -q aaaaaaaa-1111 '$T/.claude/history.jsonl'"
    check "historique : lignes de l'autre conversation gardées" grep -q bbbbbbbb-2222 "$T/.claude/history.jsonl"
    check "numéro invalide : refusé" grep -q "Invalid number: 9" <<< "$(printf 'd 9\n' | run conv-list)"
else
    echo "  (jq absent : tests de liste sautés)"
fi
end_home

echo "3b. Reprise quand le dossier d'origine a disparu"
new_home
if command -v jq >/dev/null; then
    # Conversation rangée sous « /disparu/projet », dossier absent ; faux « claude » qui note où il est lancé
    mkdir -p "$T/.claude/projects/-disparu-projet/dddddddd-4444/subagents" "$T/bin" "$T/neuf"
    printf '{"type":"user","cwd":"/disparu/projet","message":{"content":"salut"}}\n' > "$T/.claude/projects/-disparu-projet/dddddddd-4444.jsonl"
    # shellcheck disable=SC2016  # le faux « claude » développe lui-même $* et $(pwd)
    printf '#!/bin/bash\necho "claude $* dans $(pwd -P)"\n' > "$T/bin/claude"
    chmod +x "$T/bin/claude"
    neuf=$(cd "$T/neuf" && pwd -P)
    enc=$(printf '%s' "$neuf" | sed 's/[^A-Za-z0-9]/-/g')
    out=$(printf 'r 1\n%s\n' "$T/neuf" | PATH="$T/bin:$PATH" run conv-list)
    check "reprise lancée dans le nouveau dossier" grep -q "claude --resume dddddddd-4444 dans $neuf" <<< "$out"
    check "conversation rangée sous le nouveau dossier" test -e "$T/.claude/projects/$enc/dddddddd-4444.jsonl"
    check "dossier lié déplacé aussi" test -d "$T/.claude/projects/$enc/dddddddd-4444/subagents"
    check "chemin réécrit dans la conversation" grep -q "\"cwd\":\"$neuf\"" "$T/.claude/projects/$enc/dddddddd-4444.jsonl"
    out=$(printf 'r 1\n' | PATH="$T/bin:$PATH" run conv-list)
    check "reprise suivante : plus de question" grep -q "claude --resume dddddddd-4444 dans $neuf" <<< "$out"
    mkdir -p "$T/.claude/projects/-disparu-x"
    printf '{"cwd":"/disparu/x"}\n' > "$T/.claude/projects/-disparu-x/eeeeeeee-5555.jsonl"
    touch -t 203001010000 "$T/.claude/projects/-disparu-x/eeeeeeee-5555.jsonl"
    out=$(printf 'r 1\n/nulle/part\n' | PATH="$T/bin:$PATH" run conv-list)
    check "nouveau dossier absent : refusé" grep -q "Folder not found: /nulle/part" <<< "$out"
    # Choix dans la liste des dossiers proches : parent existant de « /disparu/proche/x » = $T/proche
    mkdir -p "$T/proche/vieux" "$T/proche/recent" "$T/proche/.cache"
    touch -t 202001010000 "$T/proche/vieux"
    proche=$(cd "$T/proche" && pwd -P)
    p2="$T/.claude/projects/$(printf '%s' "$proche/x" | sed 's/[^A-Za-z0-9]/-/g')"
    mkdir -p "$p2"
    printf '{"cwd":"%s"}\n' "$proche/x" > "$p2/ffffffff-6666.jsonl"
    touch -t 203101010000 "$p2/ffffffff-6666.jsonl"
    out=$(printf 'r 1\n9\n' | PATH="$T/bin:$PATH" run conv-list)
    liste=$(grep -E '^ +[0-9]+  /' <<< "$out" | sed 's/^ *//')
    check "liste : parent en 1, récent avant ancien" test "$liste" = "$(printf '1  %s\n2  %s\n3  %s' "$proche" "$proche/recent" "$proche/vieux")"
    check "liste : dossiers cachés exclus" bash -c "! grep -q '/.cache' <<< \"\$1\"" _ "$out"
    check "numéro hors liste : refusé" grep -q "Invalid number: 9" <<< "$out"
    out=$(printf 'r 1\n2\n' | PATH="$T/bin:$PATH" run conv-list)
    check "choix par numéro : reprise dans ce dossier" grep -q "claude --resume ffffffff-6666 dans $proche/recent" <<< "$out"
fi
end_home

echo "4. Tout à la Corbeille, caches, simulation"
new_home
fake_conv cccccccc-3333
mkdir -p "$T/.claude/cache/x" "$T/tmpc/y"
run --dry-run conv --all <<< "yes" >/dev/null
check "simulation : rien n'est déplacé" test -e "$T/.claude/projects/-p/cccccccc-3333.jsonl"
run conv --all <<< "yes" >/dev/null
check "conv --all : projets à la Corbeille" test -d "$T/.Trash/-p"
check "conv --all : historique à la Corbeille" test -e "$T/.Trash/history.jsonl"
run claude-cache <<< "yes" >/dev/null
check "claude-cache : cache vidé" test -z "$(ls -A "$T/.claude/cache")"
check "claude-cache : dossier temporaire vidé" test -z "$(ls -A "$T/tmpc")"
check "id invalide : refusé" bash -c "HOME='$T' CLAUDE_TOOLS_LIB=1 TOOLS_LANG=en bash -c 'source \"$SCRIPT\"; ASSUME_YES=1; conv_one \"../x\"' | grep -q 'Invalid id'"
end_home

echo "4b. Traces"
new_home
S="$T/tmpc/s"
mkdir -p "$S/11/scratchpad" "$S/22/scratchpad" "$S/33/scratchpad" "$S/44/scratchpad" "$T/tmpc/-p/aaaaaaaa-1111/tasks" \
    "$T/.claude/sessions" "$T/.claude-empty-vide/shell" "$T/.claude-empty-plein" "$T/.cache/gh/1a" "$T/perso"
touch "$S/11/scratchpad/x" "$S/22/scratchpad/recent" "$S/33/scratchpad/x" "$T/.claude-empty-plein/x" "$T/.cache/gh/run-log-1-2.zip" "$T/perso/x"
find "$S" "$T/tmpc/-p" "$T"/.claude-empty-* "$T/perso" ! -name recent -exec touch -t 202001010000 {} +
# Conversation ouverte (ce test) : son dossier, cité en premier, est gardé ; 11, cité ensuite, ne l'est pas
fake_conv aaaaaaaa-1111
printf '%s\n' "$S/33/scratchpad" "$S/11/scratchpad" >> "$T/.claude/projects/-p/aaaaaaaa-1111.jsonl"
printf '{"pid":%s,"sessionId":"aaaaaaaa-1111","startedAt":%s000}' "$$" "$(date +%s)" > "$T/.claude/sessions/$$.json"
run --dry-run traces >/dev/null
check "simulation : traces gardées" test -d "$S/11"
echo non | run traces >/dev/null
check "réponse « non » : traces gardées" test -d "$S/11"
run traces --auto >/dev/null
check "dossier temporaire inactif effacé" test ! -e "$S/11"
check "dossier inactif, fichier récent : gardé" test -e "$S/22/scratchpad/recent"
check "conversation ouverte : dossiers gardés" test -e "$S/33/scratchpad/x" -a -d "$T/tmpc/-p/aaaaaaaa-1111"
check "dossier .claude-empty vide effacé" test ! -e "$T/.claude-empty-vide"
check "dossier .claude-empty avec un fichier : gardé" test -e "$T/.claude-empty-plein/x"
check "journal GitHub effacé, reste du cache gardé" test ! -e "$T/.cache/gh/run-log-1-2.zip" -a -d "$T/.cache/gh/1a"
check "conversations et autres dossiers intacts" test -e "$T/perso/x" -a -e "$T/.claude/projects/-p/aaaaaaaa-1111.jsonl"
mkdir -p "$S/55"; touch -t 202001010000 "$S/55"
printf '{"pid":%s}' "$$" > "$T/.claude/sessions/$$.json"
run traces --auto >/dev/null
check "conversation ouverte illisible : rien effacé" test -d "$S/55"
rm "$T/.claude/sessions/$$.json"
HOME="$T" CLAUDE_CONFIG_DIR="$T/.claude" TMPDIR_CLAUDE="$T/tmpc" CLAUDE_TOOLS_LIB=1 bash -c "source '$SCRIPT'; ASSUME_YES=1; conv_one aaaaaaaa-1111" >/dev/null 2>&1
check "conversation supprimée : son dossier temporaire aussi" test ! -e "$S/33" -a -e "$S/22"
end_home

echo "5. Sans Claude Code, menu"
new_home
rm -rf "$T/.claude"
check "dossier manquant signalé" grep -q "Folder not found" <<< "$(run conv-list)"
out=$(printf '1\n\n6\n' | HOME="$T" CLAUDE_CONFIG_DIR="$T/.claude" TOOLS_LANG=en "$SCRIPT" 2>&1)
check "menu : une tâche interrompue ramène au menu" test "$(grep -c "choose an action" <<< "$out")" -eq 2
check "menu : « Quitter » ferme le script" grep -q "Goodbye." <<< "$out"
end_home

echo
printf 'Résultat : %s réussi(s), %s échec(s)\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
