---
description: "Search across all past Claude Code sessions by metadata or full message content"
argument-hint: '"query" [--deep] [--limit N] [--project FILTER] [--openclaw] [--agent NAME]'
allowed-tools: Bash(search-sessions *)
---

# Search Sessions

Search across all past Claude Code and OpenClaw session history.

## Prerequisites

The `search-sessions` binary must be installed and on PATH. Build it from this repository with `swift build -c release` and copy `.build/release/search-sessions` onto your PATH.

## Modes

- **Index search (default)**: Searches session metadata (summary, firstPrompt, projectPath, gitBranch). Near-instant.
- **Deep search (`--deep`)**: Searches actual message text. Sub-second on typical histories; faster with ripgrep installed.

## Options

- `--deep` — Search full message content instead of just metadata
- `--limit N` — Maximum results to show (default: 20)
- `--project FILTER` — Filter to sessions from projects matching this substring
- `--openclaw` — Search OpenClaw sessions instead of Claude Code
- `--agent NAME` — OpenClaw agent to search (default: main)

## Examples

```bash
# Index search (instant)
/search-sessions "kubernetes RBAC"

# Deep search
/search-sessions "auth flow" --deep

# Filter by project
/search-sessions "billing" --project myapp

# Limit results
/search-sessions "docker compose" --deep --limit 5

# OpenClaw sessions
/search-sessions "security audit" --openclaw
```

## Output

Results include session UUID for resuming:

```
[1] Kubernetes RBAC configuration
    Project:  ~/Projects/myapp
    Date:     2026-01-28 15:30
    Session:  7897c935-2069-4b75-bbad-a3fac62ea59c
```

User can resume with: `claude --resume 7897c935-2069-4b75-bbad-a3fac62ea59c`

## Task

Run `search-sessions` with these arguments, passing the query as one quoted argument:

$ARGUMENTS

Present the results to the user. If index search returned no results, suggest trying `--deep`. If deep search returned no results, suggest refining the query.
