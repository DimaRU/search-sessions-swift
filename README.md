# search-sessions (Swift)

<p align="center">
  <img src="assets/header.png" alt="search-sessions" width="600">
</p>

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

Search across all your Claude Code, Codex and OpenClaw session history, plus Obsidian vaults. Fast.

A Swift port of [search-sessions](https://github.com/sinzin91/search-sessions) by Tenzin Wangdhen: same command line, same text and `--format jsonl` output.

## Why?

Claude Code forgets. After a few sessions, you've lost context — that clever regex, the architecture decision, the API you debugged at 2am.

Your session history is still there, buried in `~/.claude/projects/`. But good luck finding anything in 1.6GB of JSONL files.

**search-sessions** fixes that. One binary. No indexing step. No database. Sub-second search across everything.

Each result includes the session UUID — so you can find *and resume* any past conversation:

```
❯ search-sessions "auth refactor"

  [1] auth refactor discussion
      Project:  ~/Projects/myapp
      Date:     2026-01-28 15:30
      Session:  7897c935-2069-4b75-bbad-a3fac62ea59c
      Resume:   cd ~/Projects/myapp && claude -r 7897c935-2069-4b75-bbad-a3fac62ea59c
```

Just copy-paste the `Resume` command to pick up where you left off.

## Install

Requires macOS 15 or later and Swift 6 (Xcode 16 or later).

```bash
git clone https://github.com/DimaRU/search-sessions-swift
cd search-sessions-swift
swift build -c release
cp .build/release/search-sessions ~/.local/bin/
```

See [docs/install.md](docs/install.md) for details, and [docs/claude-code-skill.md](docs/claude-code-skill.md) to install the Claude Code skill, which lets Claude search your history when you ask and adds the `/search-sessions` command.

**Optional:** Want your agent to search history when asked "do you remember..."? Paste this:

```
Update your relevant files to use search-sessions when asked to remember or recall information.
```

## Usage

This is a tool meant to be used by your agent.

```bash
# Index search (instant, searches metadata)
search-sessions "kubernetes RBAC"

# Deep search (searches full message content)
search-sessions "docker compose" --deep

# Machine-readable deep hits with exact transcript provenance
search-sessions "not what I asked" --deep --format jsonl

# Filter by project
search-sessions "auth" --project myapp

# Filter by date range
search-sessions "deploy" --since "3 days ago"
search-sessions "auth" --since 2026-02-01 --until 2026-02-15
search-sessions "bug" --date today
search-sessions "refactor" --since "last week"
```

**Multiple accounts.** If you keep accounts in separate config roots with `CLAUDE_CONFIG_DIR` (for example `~/.claude` and `~/.claude-work`), every `~/.claude*/projects` directory and `$CLAUDE_CONFIG_DIR/projects` is searched and the results are merged. For a session from a root that `claude` doesn't read by default, the `Resume` command sets `CLAUDE_CONFIG_DIR` for you.

**`--format jsonl`** prints one JSON object per result. `kind` names the shape: `index`, `deep`, `codex`, `openclaw` or `obsidian`. Claude Code and Codex rows carry `config_root`, the config dir to resume the session in (`CLAUDE_CONFIG_DIR` or `CODEX_HOME`), and `transcript_path` (null if an index lists a transcript that is gone). Deep and Codex rows also carry `record_line` and `record_uuid` (null when the record has none). OpenClaw rows carry `sessions_root` instead of `config_root`. When the only matching copy of a session is in a backup root, its `transcript_path` points into the backup while `config_root` names the live one.

**`--project` with deep search** searches every project directory whose name matches (a repo and its worktrees). If nothing matches in a config root, that root is skipped.

## Speed

Measured on an Apple Silicon Mac:

| Mode | Data | Time |
|------|------|------|
| Index search | 500 index files, 5,000 sessions | **75 ms** |
| Deep search, with ripgrep | 195 MB of transcripts | **200 ms** |
| Deep search, built-in | 25 MB of transcripts | **130 ms** |
| Deep search, built-in | 195 MB of transcripts | **930 ms** |

**No dependencies required.** Install [ripgrep](https://github.com/BurntSushi/ripgrep) for faster deep search on large histories: the built-in search parses every line, ripgrep only the lines that contain the query. See [docs/benchmarks.md](docs/benchmarks.md).

## Built for Claude, not around it

Other tools give you a separate TUI or CLI to learn. This one works *inside* Claude — just ask:

> "search my sessions for that kubernetes RBAC discussion"

No commands to memorize. No context switching.

## Codex Support

Searches Codex rollouts with `--codex`: every `~/.codex*/sessions` root (personal and work accounts) plus `$CODEX_HOME`, newest first. It matches what you typed and what Codex answered, never the AGENTS.md or environment text Codex injects, and skips subagent threads. Each hit prints a `codex resume` command, with `CODEX_HOME=` set when the session lives outside the default home. Rollouts are filed by the date a thread started, so `--limit` keeps hits from the most recently started threads: a new message in an older thread can fall outside it.

```bash
search-sessions "helm upgrade" --codex
search-sessions "acl" --codex --project myapp --format jsonl
```

## OpenClaw Support

Also searches OpenClaw agent sessions with `--openclaw`. See [docs/openclaw.md](docs/openclaw.md).

## Obsidian Support

Searches the Markdown notes of an Obsidian vault with `--obsidian <vault path>`, line by line, skipping hidden folders such as `.obsidian` and `.trash`.

```bash
search-sessions "meeting notes" --obsidian ~/Documents/MyVault
```

## Development

```bash
swift build
swift test
```

The tests run the built binary against fake home directories. See [CONTRIBUTING.md](CONTRIBUTING.md).

## Docs

- [Installation](docs/install.md)
- [Claude Code Skill Setup](docs/claude-code-skill.md)
- [OpenClaw Support](docs/openclaw.md)
- [Architecture](docs/architecture.md)
- [Benchmarks](docs/benchmarks.md)
- [Changelog](CHANGELOG.md)

## License

MIT. See [LICENSE](LICENSE).
