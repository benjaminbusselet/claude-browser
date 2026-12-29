# Changelog

All notable changes to this project are documented in this file.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

- `traces`: deletes temporary files unused for a day, by hand or from a Claude Code hook (`--auto`).
- `conv-list`: resumes a conversation whose original folder is gone, from another folder.

### Fixed

- `conv-list`: deleting a conversation also deletes its working folder, which Claude Code now keeps elsewhere.
- `conv-list`: a conversation without a summary no longer shifts the columns.

## [0.1.0] - 2026-11-28

### Added

- `conv-list`, `conv --all`, `claude-cache`, `lang`, `--dry-run`, keyboard menu, English and French. Moved from [core-eraser](https://github.com/benjaminbusselet/core-eraser).
