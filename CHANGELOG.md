# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Swift port of [search-sessions](https://github.com/sinzin91/search-sessions) 0.3.1, including the unreleased Codex search (`--codex`) and `--format jsonl`. Same command line, text output and jsonl rows.
- End-to-end test suite in Swift Testing (`swift test`), ported from the Rust integration tests.
- Windows build and tests in CI. `Platform.swift` uses Foundation in place of the C library, so the same code builds on every platform. The home directory falls back to `%USERPROFILE%`, and ripgrep is looked up as `rg.exe` on `%PATH%`. Windows paths work in ripgrep output, `CLAUDE_CONFIG_DIR`, `CODEX_HOME` and `--obsidian`; they are printed with `/`.

### Changed

- Timestamps are parsed with Foundation's `Date.ISO8601FormatStyle`. Compared with the Rust version, for timestamps read from transcripts: a lowercase `t` between date and time no longer parses, `+HHMM` offsets (without a colon) now do, and an impossible date such as `2026-02-30` rolls over into the next month. `--since`, `--until` and `--date` still reject a day that does not exist.
- The "ripgrep not found" warning says "Swift fallback".
- Closing stdout early (`| head`) ends text output with exit code 0, as jsonl output already did.
- A failed write to stdout other than a closed pipe reports Foundation's error description instead of `strerror`'s.
- Deep search reads the text of tool results instead of their JSON. Snippets no longer show `\n`, `\"` and `[{"text":...`, JSON keys such as `type` no longer match, and the built-in search finds quotes and backslashes in tool output. With ripgrep such queries still miss: it searches the raw JSON, with the query as a regex.

### Known differences

- The built-in deep search (without ripgrep) is 3–5x slower than the Rust version's; see [docs/benchmarks.md](docs/benchmarks.md).
- Lowercasing does not apply the Greek final-sigma rule, so a query with `ς` can match differently.

For the history of the Rust version, see its [changelog](https://github.com/sinzin91/search-sessions/blob/main/CHANGELOG.md).
