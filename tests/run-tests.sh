#!/bin/bash
# Tests de claude-browser. Chaque test tourne dans un dossier perso temporaire, avec de fausses conversations :
# rien n'est touché sur le vrai Mac. Usage : tests/run-tests.sh
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
SCRIPT="$ROOT/claude-browser.sh"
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
check "aide en anglais" grep -q "then resume or delete (same as without arguments)" <<< "$(run --help)"
fake_conv aaaaaaaa-1111
fake_conv bbbbbbbb-2222
check "--version affiche la version" grep -q "^claude-browser [0-9]*\.[0-9]*\.[0-9]*$" <<< "$(run --version)"
if command -v jq >/dev/null; then
    list=$(echo "" | run)
    check "sans argument : les deux conversations sont listées" test "$(grep -c -E 'aaaaaaaa-1111|bbbbbbbb-2222' <<< "$list")" -eq 2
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

echo "4. Suppression complète d'une conversation"
new_home
C="$T/.claude"; ID=aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa; AUTRE=bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb
S="$T/tmpc/s"
delete() { HOME="$T" CLAUDE_CONFIG_DIR="$C" TMPDIR_CLAUDE="$T/tmpc" CLAUDE_BROWSER_LIB=1 TOOLS_LANG=en bash -c "source '$SCRIPT'; ASSUME_YES=1; DRY_RUN=${2:-0}; conv_one '$1'" 2>&1; }
for id in "$ID" "$AUTRE"; do
    fake_conv "$id"
    mkdir -p "$C/session-env/$id" "$C/file-history/$id" "$T/tmpc/-p/$id/images" "$T/tmpc/controle/$id" "$C/sessions"
done
mkdir -p "$S/33/scratchpad" "$S/22/scratchpad"
printf '%s\n' "$S/33/scratchpad" "$S/22/scratchpad" >> "$C/projects/-p/$ID.jsonl"
printf '%s\n' "$S/22/scratchpad" >> "$C/projects/-p/$AUTRE.jsonl"
printf '{"pid":%s,"sessionId":"%s","startedAt":%s000}' "$$" "$ID" "$(date +%s)" > "$C/sessions/$$.json"
check "conversation ouverte : refusée" grep -q "Open conversation, kept" <<< "$(delete "$ID")"
check "conversation ouverte : intacte" test -e "$C/projects/-p/$ID.jsonl" -a -d "$S/33"
rm "$C/sessions/$$.json"
delete "$ID" 1 >/dev/null
check "simulation : rien n'est supprimé" test -e "$C/projects/-p/$ID.jsonl" -a -d "$S/33"
printf '{"pid":999999,"sessionId":"%s","startedAt":1}' "$ID" > "$C/sessions/999999.json"
delete "$ID" >/dev/null
check "conversation et copies de fichiers à la Corbeille" test -e "$T/.Trash/$ID.jsonl" -a -d "$T/.Trash/$ID"
check "plus rien au nom de la conversation" test -z "$(find "$C" "$T/tmpc" -name "*$ID*")$(grep -rl "$ID" "$C")"
check "dossier de travail effacé, celui de l'autre gardé" test ! -e "$S/33" -a -d "$S/22"
check "autre conversation intacte" test -e "$C/projects/-p/$AUTRE.jsonl" -a -d "$C/session-env/$AUTRE" -a -d "$T/tmpc/-p/$AUTRE"
check "id invalide : refusé" grep -q "Invalid id" <<< "$(delete ../x)"
for cmd in "conv --all" claude-cache; do
    # shellcheck disable=SC2086  # découpage voulu
    run $cmd <<< "yes" >/dev/null
    check "commande retirée : $cmd" test -e "$C/projects/-p/$AUTRE.jsonl"
done
end_home

echo "5. Traces"
new_home
C="$T/.claude"; S="$T/tmpc/s"; MORT=cccccccc-3333-4333-8333-cccccccccccc
fake_conv "$ID"
printf '%s\n' "$S/33/scratchpad" "$S/11/scratchpad" >> "$C/projects/-p/$ID.jsonl"
mkdir -p "$S/11/scratchpad" "$S/22/scratchpad" "$S/33/scratchpad" "$T/tmpc/-p/$ID" "$T/tmpc/-p/$MORT" "$C/session-env/$ID" "$C/session-env/$MORT" \
    "$C/file-history/$MORT" "$C/paste-cache" "$C/sessions" "$T/.claude-empty-vide/shell" "$T/.claude-empty-plein" "$T/.cache/gh/1a" "$T/perso"
touch "$S/22/scratchpad/recent" "$C/paste-cache/cite.txt" "$C/paste-cache/oublie.txt" "$T/.claude-empty-plein/x" "$T/.cache/gh/run-log-1-2.zip" "$T/perso/x"
echo '{"contentHash":"cite"}' >> "$C/history.jsonl"
find "$T" ! -name recent -exec touch -t 202001010000 {} +
run --dry-run traces >/dev/null
check "simulation : traces gardées" test -d "$S/11"
echo non | run traces >/dev/null
check "réponse « non » : traces gardées" test -d "$S/11"
printf '{"pid":%s}' "$$" > "$C/sessions/$$.json"
run traces --auto >/dev/null
check "conversation ouverte illisible : rien effacé" test -d "$S/11"
printf '{"pid":%s,"sessionId":"x-1","startedAt":1500000000000}' "$$" > "$C/sessions/$$.json"
run traces --auto >/dev/null
check "utilisé depuis l'ouverture d'une conversation : gardé" test -d "$S/11"
rm "$C/sessions/$$.json"
mv "$C/projects" "$C/ailleurs"
run traces --auto >/dev/null
check "aucune conversation lisible : rien effacé" test -d "$S/11"
mv "$C/ailleurs" "$C/projects"
run traces --auto >/dev/null
check "dossier de travail sans conversation : effacé" test ! -e "$S/11"
check "dossier utilisé récemment : gardé" test -e "$S/22/scratchpad/recent"
check "conversation gardée : ses dossiers restent" test -d "$S/33" -a -d "$T/tmpc/-p/$ID" -a -d "$C/session-env/$ID" -a -e "$C/projects/-p/$ID.jsonl"
check "conversation disparue : ses restes sont effacés" test -z "$(find "$C" "$T/tmpc" -name "$MORT")"
check "texte collé : effacé s'il n'est plus cité" test -e "$C/paste-cache/cite.txt" -a ! -e "$C/paste-cache/oublie.txt"
check ".claude-empty : vide effacé, non vide gardé" test ! -e "$T/.claude-empty-vide" -a -e "$T/.claude-empty-plein/x"
check "journal GitHub effacé, reste du cache gardé" test ! -e "$T/.cache/gh/run-log-1-2.zip" -a -d "$T/.cache/gh/1a"
check "autres dossiers intacts" test -e "$T/perso/x"
end_home

echo "6. Contrôle des fichiers créés pendant une réponse"
new_home
T=$(cd "$T" && pwd -P)
mkdir -p "$T/dev/a" "$T/dev/b" "$T/Library/Caches" "$T/Library/Preferences"
git -C "$T/dev/a" init -q; git -C "$T/dev/b" init -q; echo "ignore/" > "$T/dev/a/.gitignore"
J="{\"session_id\":\"$ID\",\"cwd\":\"$T/dev/a\",\"stop_hook_active\":false}"
run controle fin <<< "$J"; check "début inconnu : rien signalé" test $? -eq 0
run controle debut <<< "$J"
out=$(run controle fin <<< "$J"); check "rien de nouveau : rien signalé" test $? -eq 0 -a -z "$out"
mkdir -p "$T/dev/a/ignore" "$T/Library/Caches/com.apple.python" "$T/Library/Caches/com.apple.autre"
touch "$T/oublié" "$T/dev/a/essai.txt" "$T/dev/a/ignore/x" "$T/dev/b/voisin" "$T/.claude.json.tmp" "$T/Library/Preferences/x.plist.AbC123"
out=$(run controle fin <<< "$J"); check "nouveaux fichiers : Claude doit continuer (code 2)" test $? -eq 2
for f in oublié dev/a/essai.txt dev/a/ignore/ dev/b/voisin Library/Caches/com.apple.python; do
    check "signalé : $f" grep -qxF "  - $T/$f" <<< "$out"
done
check "fichiers habituels de macOS et de Claude Code : pas signalés" test "$(grep -c '^  - ' <<< "$out")" -eq 5
run controle fin <<< "${J/false/true}" >/dev/null; check "déjà signalé : pas de boucle" test $? -eq 0
end_home

echo "7. Sans Claude Code"
new_home
rm -rf "$T/.claude"
check "dossier manquant signalé" grep -q "Folder not found" <<< "$(run conv-list)"
run lang fr >/dev/null
check "langue mémorisée" test "$(cat "$T/Library/Application Support/io.github.benjaminbusselet.claude-browser/lang")" = fr
end_home

echo
printf 'Résultat : %s réussi(s), %s échec(s)\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
