# CLAUDE.md

Swift CLI that searches Claude Code, Codex and OpenClaw session history and Obsidian vaults. A port of the Rust [search-sessions](https://github.com/sinzin91/search-sessions); this Swift version is now the primary one.

## Build and test

```bash
swift build                 # debug
swift build -c release      # for timing
swift test                  # end-to-end tests, needs `rg` on PATH (see below)
```

- Install ripgrep (`brew install ripgrep`) before running tests. Without it, `aReaderClosingThePipeEarlyIsNotACrash` fails (the "ripgrep not found" warning goes to stderr) and the tests that compare the ripgrep and built-in paths only exercise the built-in one.
- Tests in `Tests/SearchSessionsTests` run the built binary against fake homes in temporary directories; fixtures are in `Tests/Fixtures`. `Support.swift` finds the binary next to the test bundle via `Bundle`; `SEARCH_SESSIONS_BIN=<path>` overrides it.
- To compare with the Rust version, build it (a local clone may sit at `../search-sessions`, `cargo build`) and run `SEARCH_SESSIONS_BIN=../search-sessions/target/debug/search-sessions swift test`. All tests passed against it when the port was made.
- macOS and Windows are built and tested in CI (`macos-15`; `windows-latest`, Swift 6.4.4). The tests use Foundation only, except for `mkfifo`: it has no counterpart, and only a FIFO shows that a transcript was opened needlessly. That test is left out on Windows. Paths use `/` inside the program: pass anything that comes from ripgrep or the environment through `forwardSlashes`. The Linux (Glibc) branches have never been compiled.

## Layout

`Sources/search-sessions/`: `CLI.swift` (arguments, flow of each mode), `Search.swift` (all searches), `Model.swift` (result types, config roots, resume commands), `Output.swift` (text and jsonl), `Dates.swift`, `JSON.swift`, `Platform.swift` (paths, readdir, running `rg`, stdout). See `docs/architecture.md`.

## Decisions already made

- Swift is the primary version. Matching the Rust version byte for byte is no longer a goal; differences go in `CHANGELOG.md` under the change that makes them.
- Dates: transcript timestamps are parsed with `Date.ISO8601FormatStyle`; the `Date:` line shows a timestamp in the offset it was written in; a day that does not exist in `--since`/`--until`/`--date` is an error; days are UTC; a month is 30 days.
- ripgrep stays optional. Making it required was considered and not done: it would make the query a regex outside `--codex`, make result order vary run to run, and need `--fixed-strings`, result sorting and test changes.
- `Platform.swift` uses only Foundation, so one code path serves macOS, Linux and Windows. The C library is called only for what Foundation lacks: `signal(SIGPIPE, SIG_IGN)` in `CLI.swift` and `exit`. Keep it that way; a file's type comes with the directory listing (`readDirWithTypes`), because `attributesOfItem` per file costs ~35 µs and made the built-in deep search up to 3x slower.
- Performance work is stopped. The built-in deep search is 3–5x slower than Rust's (JSON parsing ~57% of the time). Measured dead ends: `-Ounchecked` and `-enforce-exclusivity=unchecked` change nothing, full LTO is ~1.8x slower, `-profile-use` crashes the Swift 6.4.2 compiler. Figures are in `docs/benchmarks.md`.

## Things that must not change by accident

- `--format jsonl` is a public schema: `kind` first, then fields in the order of each `jsonFields()`; `JSON.swift` prints like serde_json did (no escaped `/` or non-ASCII, shortest floats). Don't switch it to `JSONEncoder`.
- Usage errors exit with code 2 and say "cannot be used with", as clap did. Checks live in `checkUsage()` called from `run()`: ArgumentParser wraps errors thrown from `validate()` and exits 1.
- Inside `ParsableCommand`, `exit` resolves to ArgumentParser's static method; use `terminate(_:)` from `Platform.swift`.
- Swift 6 language mode: module-level mutable caches are `nonisolated(unsafe)`; the program is single-threaded.

## Git

- Conventional commits (`feat:`, `fix:`, `docs:`, `test:`, `refactor:`).
- `origin` is `github.com/DimaRU/search-sessions-swift` (private). The machine's git credentials (osxkeychain, `~/.git-credentials`) have no access to it, so a plain `git push` gets 403 unless `gh auth setup-git` has been run. For a single push without changing global config:
  ```bash
  git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push
  ```
