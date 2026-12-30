# claude-browser

**Manage Claude Code conversations from the terminal, without leftovers, in a single shell script.**

[Version française](README.fr.md)

> Status: **0.1.0**. Tested on macOS 27.2.1 with Claude Code 2.1.323. Use `--dry-run` first.

## What it does

| Command | Action |
|---|---|
| `conv-list` | Lists conversations (date, project, summary), then resumes one or deletes some. Same as without arguments |
| `lang en/fr` | Interface language (English by default) |

Run `./claude-browser.sh -h` for the full list.

Deleting a conversation also erases:

- its temporary folders, session data and pasted texts;
- what conversations already deleted left behind;
- empty `~/.claude-empty-*` folders and GitHub test logs.

Other existing conversations are never touched, whatever their age. An open conversation is never deleted.

## Safety first

- **Trash, not delete**: conversations and histories go to the Trash. Only temporary data is deleted directly.
- **Confirmation**: every action lists what it will touch and asks before acting.
- **Dry run**: `./claude-browser.sh --dry-run <command>` changes nothing.
- **Close Claude Code first**: a warning is shown if it seems to be running.

## Requirements

- macOS with the built-in `bash` 3.2.
- [`jq`](https://jqlang.org) for `conv-list`.

## Install

```sh
git clone https://github.com/benjaminbusselet/claude-browser.git
cd claude-browser
./claude-browser.sh            # conversations
```

Optional shortcut in `~/.zshrc`: `alias browser='/path/to/claude-browser/claude-browser.sh'`

## Known limitations

- The commands read the internal layout of `~/.claude`, checked with Claude Code 2.1.323. Another version may change it (a warning is shown).

## Tests

```sh
tests/run-tests.sh
```

Every test runs in a temporary home folder with fake conversations: your Mac is never touched.

## License

[MIT](LICENSE). Not affiliated with Anthropic. Claude is a trademark of Anthropic.
