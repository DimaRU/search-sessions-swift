# Benchmarks

Release build (`swift build -c release`) on an Apple Silicon Mac, files in the page cache. Times are medians of 5–9 runs.

## Results

| Mode | Data | Time |
|------|------|------|
| **Index search** | 500 `sessions-index.json` files, 5,000 sessions | 75 ms |
| **Deep search, with ripgrep** (query with no match) | 195 MB of transcripts | 200 ms |
| **Deep search, built-in** (query with no match) | 25 MB of transcripts | 130 ms |
| **Deep search, built-in** (query with no match) | 195 MB of transcripts | 930 ms |
| **Deep search, built-in**, common word, default `--limit 20` | 195 MB of transcripts | 140 ms |
| **Deep search, built-in**, `--project` matching one project | 195 MB of transcripts | 135 ms |

A query with no match is the worst case: every transcript is read to the end.

## Analysis

**Index search** reads only the small index files.

**Deep search time grows with the size of the history**, about 5 ms per MB without ripgrep. A profile of the built-in search shows where it goes: parsing JSON (57%), validating UTF-8 (18%) and lowercasing message text (17%). ripgrep removes most of that by handing over only the lines that contain the query; with a common word that is in almost every line, it saves little.

**What makes deep search faster** without changing the code:
- Install ripgrep.
- Keep `--limit` low: the search stops once it has enough results.
- Narrow with `--project`: only that project's directories are read.

`--since`, `--until` and `--date` do not save time: a record's date is checked after the record is parsed.

**Compiler settings do not help.** `-Ounchecked` and `-enforce-exclusivity=unchecked` were within noise of the default `-O`; full LTO (`--experimental-lto-mode=full`) made deep search about 1.8x slower. A profile-guided build (`-profile-use`) crashed the Swift 6.4.2 compiler.

## Foundation instead of the C library

`Platform.swift` was moved from libc (`stat`, `opendir`, `realpath`, `memmem`, `write`) to Foundation. On the data above (500 projects, 5,500 files, 197 MB; 11 runs each, alternating), times did not change beyond noise, except the built-in search for a common word: 93 → 111 ms, the fixed cost of walking the directories.

The first attempt asked `FileManager.attributesOfItem` for each file's type: about 35 µs a file, +185 ms on every built-in deep search (93 → 278 ms for a common word). `contentsOfDirectory(at:includingPropertiesForKeys:)` returns the types with the listing and removed that.

## Compared with the Rust version

On the same data, the original Rust build took 14 ms for index search, 254 ms for the 195 MB built-in deep search and 40 ms for the 25 MB one: the Swift build is 3–5x slower without ripgrep.

## OpenClaw performance (Rust version)

Tested on 14 sessions, 15 MB of JSONL, with the Rust version; not yet measured for this one:

| Query type | Time |
|------------|------|
| Specific queries | ~50 ms |
| Common words | ~130 ms |
