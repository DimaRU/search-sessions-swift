# Architecture

## Claude Code session storage

Claude Code stores session data in `~/.claude/projects/`:

```
~/.claude/projects/
├── -Users-you-Projects-foo/
│   ├── sessions-index.json      # Metadata: summaries, dates, branches
│   ├── abc123.jsonl             # Full session transcript
│   └── def456.jsonl
├── -Users-you-Projects-bar/
│   ├── sessions-index.json
│   └── ...
```

- **`sessions-index.json`**: Small JSON files with session metadata — `summary`, `firstPrompt`, `created`, `modified`, `gitBranch`, `projectPath`, `messageCount`
- **`*.jsonl`**: One JSON record per line — user messages, assistant responses, tool calls, file snapshots

Claude Code can keep separate accounts in separate config roots via `CLAUDE_CONFIG_DIR` (for example `~/.claude` and `~/.claude-work`). search-sessions searches every `~/.claude*/projects` directory plus `$CLAUDE_CONFIG_DIR/projects` and merges the results.

## Source layout

| File | What it holds |
|------|---------------|
| `CLI.swift` | Command line (swift-argument-parser) and the top-level flow of each mode |
| `Search.swift` | Index, deep (Claude Code, OpenClaw, Codex) and Obsidian search |
| `Model.swift` | Result types, config-root discovery, resume commands, shell quoting |
| `Output.swift` | Text and `--format jsonl` output |
| `Dates.swift` | Timestamp parsing and `--since` / `--until` / `--date` ranges |
| `JSON.swift` | JSON parser and printer |
| `Platform.swift` | Paths, directory walking, running `rg`, writing to stdout |

## Search architecture

**Index search**:
- Reads all `sessions-index.json` files
- Scores entries with weighted AND-matching (summary 3x, firstPrompt 2x, branch/path 1x)
- Sorts by score then recency

**Deep search**, with ripgrep when it is on `PATH`:
- With ripgrep: `rg` finds the candidate lines, and only those are parsed
- Without it: every `.jsonl` line is parsed by the built-in search
- Every query word must appear in the message text (words need not be adjacent)
- Generates snippets and cross-references with index metadata

## JSON

`JSON.swift` has its own parser and printer rather than `JSONSerialization` or `Codable`. The `--format jsonl` rows are a public schema, and the printer keeps them stable: fields in a fixed order, `/` and non-ASCII text unescaped, numbers printed in their shortest form (`3.0`, `1e16`). It matches what the original Rust version printed, byte for byte.

## Date range filtering

The `--since`, `--until`, and `--date` flags filter results by session timestamp. `parseHumanDate` in `Dates.swift` accepts:

- **Relative keywords**: `today`, `yesterday`
- **Relative offsets**: `N days ago`, `N weeks ago`, `N months ago` (a month is 30 days)
- **Named ranges**: `last week`, `last month`
- **Absolute dates**: `YYYY-MM-DD` (a day that does not exist, such as `2026-02-30`, is an error), ISO 8601 timestamps

All relative dates resolve to UTC start-of-day boundaries. The `--date` flag is shorthand for `--since <date> --until <date+1day>`.

When `--until` receives a date-only value (not a precise timestamp), it automatically advances to the start of the *next* day so that the entire day is included.

Timestamps in transcripts are parsed with Foundation's `Date.ISO8601FormatStyle`, and the `Date:` line shows them in the offset they were written in. Date filtering applies to both index and deep search modes. Sessions whose timestamps can't be parsed are excluded when a date filter is active.

## Why ripgrep (when available)?

Ripgrep is purpose-built for fast text search: SIMD string matching, memory-mapped I/O, and parallel file reading. The built-in search spends most of its time parsing JSON (see [benchmarks](benchmarks.md)), and ripgrep spares it the lines that cannot match.

Two side effects: ripgrep reads files in parallel, so with several matching sessions the order of results can change from run to run; and outside `--codex` it reads the query as a regular expression, so characters such as `(` or `.` mean something different than in the built-in search.
