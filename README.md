# claude-tools

**Manage Claude Code conversations and caches from the terminal, in a single shell script.**

[Version française](README.fr.md)

> Status: **0.1.0**. Tested on macOS 27.2.1 with Claude Code 2.1.323. Use `--dry-run` first.

## What it does

| Command | Action |
|---|---|
| `conv-list` | Lists conversations (date, project, summary), then resumes one or moves some to the Trash |
| `conv --all` | Moves all conversations to the Trash |
| `claude-cache` | Empties `cache/`, `debug/`, `backups/` and the Claude Code temporary folder |
| `traces` | Deletes temporary files unused for a day: Claude Code session folders, empty `~/.claude-empty-*` folders, GitHub test logs. Sessions in use are kept. `--auto`: no question, for a `SessionStart` or `SessionEnd` hook |
| `lang en/fr` | Interface language (English by default) |

Run `./claude-tools.sh -h` for the full list. Without arguments, a keyboard menu opens.

## Safety first

- **Trash, not delete**: conversations and histories go to the Trash. Only caches and temporary files are deleted directly.
- **Confirmation**: every action lists what it will touch and asks before acting.
- **Dry run**: `./claude-tools.sh --dry-run <command>` changes nothing.
- **Close Claude Code first** (except for `traces`): a warning is shown if it seems to be running.

## Requirements

- macOS with the built-in `bash` 3.2.
- [`jq`](https://jqlang.org) for `conv-list`.

## Install

```sh
git clone https://github.com/benjaminbusselet/claude-tools.git
cd claude-tools
./claude-tools.sh            # keyboard menu
```

Optional shortcut in `~/.zshrc`: `alias tools='/path/to/claude-tools/claude-tools.sh'`

## Known limitations

- The commands read the internal layout of `~/.claude`, checked with Claude Code 2.1.323. Another version may change it (a warning is shown).

## Tests

```sh
tests/run-tests.sh
```

Every test runs in a temporary home folder with fake conversations: your Mac is never touched.

## License

[MIT](LICENSE). Not affiliated with Anthropic. Claude is a trademark of Anthropic.
