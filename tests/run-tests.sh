#!/bin/bash
# Tests of claude-browser. Each test runs in a temporary home folder, with fake conversations:
# nothing is touched on the real Mac. Usage: tests/run-tests.sh
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
SCRIPT="$ROOT/claude-browser.sh"
pass=0
fail=0

ok()  { pass=$((pass + 1)); printf '  ok    %s\n' "$1"; }
ko()  { fail=$((fail + 1)); printf '  FAILED %s\n' "$1"; }
check() {   # check "description" command...
    local d="$1"
    shift
    if "$@" >/dev/null 2>&1; then ok "$d"; else ko "$d"; fi
}

# Temporary home folder, deleted at the end of the test
new_home() {
    T=$(mktemp -d)
    mkdir -p "$T/.claude/projects/-p" "$T/.Trash" "$T/tmpc"
}
end_home() { rm -rf "$T"; }

# Runs the script in the temporary home folder, in English
run() { HOME="$T" CLAUDE_CONFIG_DIR="$T/.claude" TMPDIR_CLAUDE="$T/tmpc" TOOLS_LANG="${LANG_TEST:-en}" "$SCRIPT" "$@" 2>&1; }

# Fake conversation: $1 id
fake_conv() {
    printf '{"type":"user","message":{"content":"hello %s"}}\n' "$1" > "$T/.claude/projects/-p/$1.jsonl"
    mkdir -p "$T/.claude/projects/-p/$1/subagents"
    printf '{"display":"x","sessionId":"%s"}\n' "$1" >> "$T/.claude/history.jsonl"
}

echo "1. Syntax and quality"
check "script syntax" bash -n "$SCRIPT"
check "tests syntax" bash -n "$0"
if command -v shellcheck >/dev/null; then
    check "shellcheck without remarks" shellcheck -s bash "$SCRIPT" "$0"
else
    echo "  (shellcheck missing: check skipped)"
fi

echo "2. Translations"
cat_ok=$(perl -ne 'if (/^i18n_catalog\(\) \{/ .. /^\}/) { if (/^([^\t]*)\t(.*)$/) { my ($k, $v) = ($1, $2); my $a = () = $k =~ /%s/g; my $b = () = $v =~ /%s/g; print "gap: $k\n" if $a != $b; } }' "$SCRIPT")
check "same number of %s in each translation" test -z "$cat_ok"
missing=$(perl -e '
    local $/; my $s = <>;
    my %cat; if ($s =~ /^i18n_catalog\(\) \{\n(.*?)^\}/ms) { for (split /\n/, $1) { $cat{$1} = 1 if /^([^\t]*)\t/ } }
    while ($s =~ /(?<![\w-])(?:msg|ask) "((?:[^"\\]|\\.)*)"/g) {
        my $k = $1; next if $k =~ /\$/; $k =~ s/\\(["\$`\\])/$1/g;
        next if $k !~ /[A-Za-zÀ-ÿ]{3,}/;
        next if $k =~ /^\s*-\s+[~\w.\/*]+$/;     # plain file name: the same in both languages
        print "no translation: $k\n" unless $cat{$k};
    }' "$SCRIPT")
check "every message has a French translation" test -z "$missing"

echo "3. Listing and deleting a conversation"
new_home
check "help in English" grep -q "then resume or delete (same as without arguments)" <<< "$(run --help)"
fake_conv aaaaaaaa-1111
fake_conv bbbbbbbb-2222
check "--version prints the version" grep -q "^claude-browser [0-9]*\.[0-9]*\.[0-9]*$" <<< "$(run --version)"
if command -v jq >/dev/null; then
    list=$(echo "" | run)
    check "without arguments: both conversations are listed" test "$(grep -c -E 'aaaaaaaa-1111|bbbbbbbb-2222' <<< "$list")" -eq 2
    n=$(awk '/aaaaaaaa-1111/ { print $1 }' <<< "$list")
    printf 'd %s\nyes\n' "$n" | run conv-list >/dev/null
    check "deleted conversation: transcript in the Trash" test -e "$T/.Trash/aaaaaaaa-1111.jsonl"
    check "deleted conversation: folder in the Trash" test -d "$T/.Trash/aaaaaaaa-1111"
    check "the other conversation stays" test -e "$T/.claude/projects/-p/bbbbbbbb-2222.jsonl"
    check "history: lines of the conversation removed" bash -c "! grep -q aaaaaaaa-1111 '$T/.claude/history.jsonl'"
    check "history: lines of the other conversation kept" grep -q bbbbbbbb-2222 "$T/.claude/history.jsonl"
    check "invalid number: refused" grep -q "Invalid number: 9" <<< "$(printf 'd 9\n' | run conv-list)"
else
    echo "  (jq missing: list tests skipped)"
fi
end_home

echo "3b. Resuming when the original folder is gone"
new_home
if command -v jq >/dev/null; then
    # Conversation filed under "/gone/project", missing folder; fake "claude" that notes where it runs
    mkdir -p "$T/.claude/projects/-gone-project/dddddddd-4444/subagents" "$T/bin" "$T/new"
    printf '{"type":"user","cwd":"/gone/project","message":{"content":"hi"}}\n' > "$T/.claude/projects/-gone-project/dddddddd-4444.jsonl"
    # shellcheck disable=SC2016  # the fake "claude" expands $* and $(pwd) itself
    printf '#!/bin/bash\necho "claude $* in $(pwd -P)"\n' > "$T/bin/claude"
    chmod +x "$T/bin/claude"
    new=$(cd "$T/new" && pwd -P)
    enc=$(printf '%s' "$new" | sed 's/[^A-Za-z0-9]/-/g')
    out=$(printf 'r 1\n%s\n' "$T/new" | PATH="$T/bin:$PATH" run conv-list)
    check "resumed in the new folder" grep -q "claude --resume dddddddd-4444 in $new" <<< "$out"
    check "conversation filed under the new folder" test -e "$T/.claude/projects/$enc/dddddddd-4444.jsonl"
    check "linked folder moved too" test -d "$T/.claude/projects/$enc/dddddddd-4444/subagents"
    check "path rewritten in the conversation" grep -q "\"cwd\":\"$new\"" "$T/.claude/projects/$enc/dddddddd-4444.jsonl"
    out=$(printf 'r 1\n' | PATH="$T/bin:$PATH" run conv-list)
    check "next resume: no more question" grep -q "claude --resume dddddddd-4444 in $new" <<< "$out"
    mkdir -p "$T/.claude/projects/-gone-x"
    printf '{"cwd":"/gone/x"}\n' > "$T/.claude/projects/-gone-x/eeeeeeee-5555.jsonl"
    touch -t 203001010000 "$T/.claude/projects/-gone-x/eeeeeeee-5555.jsonl"
    out=$(printf 'r 1\n/no/where\n' | PATH="$T/bin:$PATH" run conv-list)
    check "missing new folder: refused" grep -q "Folder not found: /no/where" <<< "$out"
    # Choice in the list of nearby folders: existing parent of "/gone/near/x" = $T/near
    mkdir -p "$T/near/old" "$T/near/recent" "$T/near/.cache"
    touch -t 202001010000 "$T/near/old"
    near=$(cd "$T/near" && pwd -P)
    p2="$T/.claude/projects/$(printf '%s' "$near/x" | sed 's/[^A-Za-z0-9]/-/g')"
    mkdir -p "$p2"
    printf '{"cwd":"%s"}\n' "$near/x" > "$p2/ffffffff-6666.jsonl"
    touch -t 203101010000 "$p2/ffffffff-6666.jsonl"
    out=$(printf 'r 1\n9\n' | PATH="$T/bin:$PATH" run conv-list)
    list=$(grep -E '^ +[0-9]+  /' <<< "$out" | sed 's/^ *//')
    check "list: parent first, recent before old" test "$list" = "$(printf '1  %s\n2  %s\n3  %s' "$near" "$near/recent" "$near/old")"
    check "list: hidden folders excluded" bash -c "! grep -q '/.cache' <<< \"\$1\"" _ "$out"
    check "number outside the list: refused" grep -q "Invalid number: 9" <<< "$out"
    out=$(printf 'r 1\n2\n' | PATH="$T/bin:$PATH" run conv-list)
    check "choice by number: resumed in that folder" grep -q "claude --resume ffffffff-6666 in $near/recent" <<< "$out"
fi
end_home

echo "4. Deleting everything of a conversation"
new_home
C="$T/.claude"; ID=aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa; OTHER=bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb
S="$T/tmpc/s"
delete() { HOME="$T" CLAUDE_CONFIG_DIR="$C" TMPDIR_CLAUDE="$T/tmpc" CLAUDE_BROWSER_LIB=1 TOOLS_LANG=en bash -c "source '$SCRIPT'; ASSUME_YES=1; DRY_RUN=${2:-0}; conv_one '$1'" 2>&1; }
for id in "$ID" "$OTHER"; do
    fake_conv "$id"
    mkdir -p "$C/session-env/$id" "$C/file-history/$id" "$T/tmpc/-p/$id/images" "$T/tmpc/check/$id" "$C/sessions"
done
mkdir -p "$S/33/scratchpad" "$S/22/scratchpad"
printf '%s\n' "$S/33/scratchpad" "$S/22/scratchpad" >> "$C/projects/-p/$ID.jsonl"
printf '%s\n' "$S/22/scratchpad" >> "$C/projects/-p/$OTHER.jsonl"
printf '{"pid":%s,"sessionId":"%s","startedAt":%s000}' "$$" "$ID" "$(date +%s)" > "$C/sessions/$$.json"
check "open conversation: refused" grep -q "Open conversation, kept" <<< "$(delete "$ID")"
check "open conversation: untouched" test -e "$C/projects/-p/$ID.jsonl" -a -d "$S/33"
rm "$C/sessions/$$.json"
delete "$ID" 1 >/dev/null
check "dry run: nothing deleted" test -e "$C/projects/-p/$ID.jsonl" -a -d "$S/33"
printf '{"pid":999999,"sessionId":"%s","startedAt":1}' "$ID" > "$C/sessions/999999.json"
delete "$ID" >/dev/null
check "conversation and file copies in the Trash" test -e "$T/.Trash/$ID.jsonl" -a -d "$T/.Trash/$ID"
check "nothing left under the name of the conversation" test -z "$(find "$C" "$T/tmpc" -name "*$ID*")$(grep -rl "$ID" "$C")"
check "work folder deleted, the one of the other kept" test ! -e "$S/33" -a -d "$S/22"
check "other conversation untouched" test -e "$C/projects/-p/$OTHER.jsonl" -a -d "$C/session-env/$OTHER" -a -d "$T/tmpc/-p/$OTHER"
check "invalid id: refused" grep -q "Invalid id" <<< "$(delete ../x)"
for cmd in "conv --all" claude-cache "traces --auto" "check end"; do
    # shellcheck disable=SC2086  # split on purpose
    out=$(run $cmd <<< "yes")
    check "command removed: $cmd" grep -q "^Commands" <<< "$out"
done
end_home

echo "5. Four conversations: deleted, old, open, already gone"
if command -v jq >/dev/null; then
    new_home
    C="$T/.claude"; S="$T/tmpc/s"
    OLD=$OTHER; OPEN=dddddddd-4444-4444-8444-dddddddddddd; GONE=cccccccc-3333-4333-8333-cccccccccccc
    # Every kind of file of a conversation: $1 id, $2 number of its work folder
    full_conv() {
        fake_conv "$1"
        mkdir -p "$S/$2/scratchpad" "$T/tmpc/-p/$1/tasks" "$C/session-env/$1" "$C/file-history/$1" "$C/todos" "$C/paste-cache" "$C/sessions"
        touch "$S/$2/scratchpad/x" "$C/todos/$1-agent-$1.json" "$C/paste-cache/paste$2.txt"
        printf '{"type":"system","content":"%s"}\n' "$S/$2/scratchpad" >> "$C/projects/-p/$1.jsonl"
        printf '{"display":"x","pastedContents":{"1":{"contentHash":"paste%s"},"2":{"contentHash":"shared"}},"sessionId":"%s"}\n' "$2" "$1" >> "$C/history.jsonl"
    }
    # Files and contents of a conversation, to compare before and after
    state() {
        find "$C" "$T/tmpc" \( -path "*$1*" -o -path "$S/$2*" -o -name "paste$2.txt" -o -name shared.txt \) -exec ls -ldT {} + | sort
        cat "$C/projects/-p/$1.jsonl"; grep "$1" "$C/history.jsonl"
    }
    full_conv "$ID" 11; full_conv "$OLD" 22; full_conv "$OPEN" 33; full_conv "$GONE" 44
    rm "$C/projects/-p/$GONE.jsonl"
    # A second work folder, mentioned later in the old conversation (resumed one)
    mkdir -p "$S/23/scratchpad"; printf '%s\n' "$S/23/scratchpad" >> "$C/projects/-p/$OLD.jsonl"
    mkdir -p "$S/55/scratchpad" "$S/66/scratchpad" "$T/.claude-empty-void/shell" "$T/.claude-empty-full" "$T/.cache/gh/1a" "$T/personal" "$C/projects/-p/memory"
    touch "$C/paste-cache/shared.txt" "$C/paste-cache/forgotten.txt" "$T/.claude-empty-full/x" "$T/.cache/gh/run-log-1-2.zip" "$T/personal/x"
    printf '{"pid":999999,"sessionId":"%s","startedAt":1}' "$GONE" > "$C/sessions/999999.json"
    find "$T" -exec touch -t 202001010000 {} +
    # Being used by the open conversation, not mentioned anywhere yet
    touch "$S/66/scratchpad/recent" "$C/paste-cache/recent.txt"
    printf '{"pid":%s,"sessionId":"%s","startedAt":%s000}' "$$" "$OPEN" "$(date +%s)" > "$C/sessions/$$.json"
    del_id() { n=$(run conv-list < /dev/null | awk -v id="$1" 'index($0, id) { print $1; exit }'); printf 'd %s\n%s\n' "$n" "$2" | run ${3:+"$3"} conv-list; }
    all() { find "$T" -exec ls -ldT {} + | sort; }

    old1=$(state "$OLD" 22); open1=$(state "$OPEN" 33); all1=$(all)
    del_id "$ID" yes --dry-run >/dev/null
    check "dry run: nothing changed" test "$all1" = "$(all)"
    del_id "$ID" no >/dev/null
    check "answer 'no': nothing changed" test "$all1" = "$(all)"
    mv "$C/sessions/$$.json" "$T/record"; printf '{"pid":%s}' "$$" > "$C/sessions/$$.json"
    out=$(HOME="$T" CLAUDE_CONFIG_DIR="$C" TMPDIR_CLAUDE="$T/tmpc" CLAUDE_BROWSER_LIB=1 TOOLS_LANG=en bash -c "source '$SCRIPT'; leftovers" 2>&1)
    check "unreadable open conversation: leftovers kept" test -d "$S/44" -a -n "$out"
    mv "$T/record" "$C/sessions/$$.json"
    del_id "$ID" yes >/dev/null
    for id in "deleted $ID 11" "already gone $GONE 44"; do
        num=${id##* }; id=${id% *}; name=${id% *}; id=${id##* }
        check "$name: nothing left" test -z "$(find "$C" "$T/tmpc" -name "*$id*")$(grep -rl "$id" "$C")"
        check "$name: work folder and pasted text deleted" test ! -e "$S/$num" -a ! -e "$C/paste-cache/paste$num.txt"
    done
    check "deleted: transcript in the Trash" test -e "$T/.Trash/$ID.jsonl"
    check "already gone: process record deleted" test ! -e "$C/sessions/999999.json"
    check "old: nothing changed" test "$old1" = "$(state "$OLD" 22)" -a -d "$S/23"
    check "open: nothing changed" test "$open1" = "$(state "$OPEN" 33)" -a -e "$C/sessions/$$.json"
    check "pasted text shared with another conversation: kept" test -e "$C/paste-cache/shared.txt"
    check "files being used by an open conversation: kept" test -e "$S/66/scratchpad/recent" -a -e "$C/paste-cache/recent.txt"
    check "files without a conversation: deleted" test ! -e "$S/55" -a ! -e "$C/paste-cache/forgotten.txt"
    check ".claude-empty: empty deleted, not empty kept" test ! -e "$T/.claude-empty-void" -a -e "$T/.claude-empty-full/x"
    check "GitHub log deleted, rest of the cache kept" test ! -e "$T/.cache/gh/run-log-1-2.zip" -a -d "$T/.cache/gh/1a"
    check "other folders untouched" test -e "$T/personal/x" -a -d "$C/projects/-p/memory"
    check "open conversation: refused from the list" grep -q "Open conversation, kept" <<< "$(del_id "$OPEN" yes)"
    end_home
else
    echo "  (jq missing: skipped)"
fi

echo "6. Without Claude Code"
new_home
rm -rf "$T/.claude"
check "missing folder reported" grep -q "Folder not found" <<< "$(run conv-list)"
run lang fr >/dev/null
check "language remembered" test "$(cat "$T/Library/Application Support/io.github.benjaminbusselet.claude-browser/lang")" = fr
end_home

echo
printf 'Result: %s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
