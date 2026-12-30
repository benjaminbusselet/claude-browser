# Changelog

All notable changes to this project are documented in this file.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Changed

- Renamed from `claude-tools` to `claude-browser`.
- Without arguments, the list of conversations opens directly.
- Deleting a conversation also deletes its temporary folders and session data. An open conversation is refused.

### Added

- `traces`: deletes leftovers that belong to no conversation, by hand or from a Claude Code hook (`--auto`).
- `controle`: for Claude Code hooks, makes Claude delete or report the files it created during an answer.
- `conv-list`: resumes a conversation whose original folder is gone, from another folder.

### Fixed

- `conv-list`: a conversation without a summary no longer shifts the columns.

### Removed

- Keyboard menu, `conv --all` and `claude-cache`.

## [0.1.0] - 2026-11-28

### Added

- `conv-list`, `conv --all`, `claude-cache`, `lang`, `--dry-run`, keyboard menu, English and French. Moved from [core-eraser](https://github.com/benjaminbusselet/core-eraser).
