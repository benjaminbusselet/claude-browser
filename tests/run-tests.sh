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
check "aide en anglais" grep -q "Commands (run with Claude Code closed)" <<< "$(run --help)"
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

echo "5. Sans Claude Code, menu"
new_home
rm -rf "$T/.claude"
check "dossier manquant signalé" grep -q "Folder not found" <<< "$(run conv-list)"
out=$(printf '1\n\n5\n' | HOME="$T" CLAUDE_CONFIG_DIR="$T/.claude" TOOLS_LANG=en "$SCRIPT" 2>&1)
check "menu : une tâche interrompue ramène au menu" test "$(grep -c "choose an action" <<< "$out")" -eq 2
check "menu : « Quitter » ferme le script" grep -q "Goodbye." <<< "$out"
end_home

echo
printf 'Résultat : %s réussi(s), %s échec(s)\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
