# Claude Code Skill Setup

This repository includes a [skill](https://code.claude.com/docs/en/skills) for Claude Code: [`SKILL.md`](../SKILL.md). Once it is installed, Claude searches your history when you ask about past work, and you can run it yourself as `/search-sessions`.

## 1. Install the binary

The skill runs `search-sessions` by name, so the binary must be on the `PATH` that Claude Code sees. Build and install it as described in [install.md](install.md), then check:

```bash
search-sessions --help
```

## 2. Install the skill

A skill is a directory with a `SKILL.md` in it. Where you put the directory decides who can use it:

| Scope | Location | Available in |
|-------|----------|--------------|
| Personal | `~/.claude/skills/search-sessions/SKILL.md` | All your projects on this machine |
| Project | `.claude/skills/search-sessions/SKILL.md` | That repository; commit it to share it with your team |

The personal scope suits this tool best, since it searches the sessions of all projects. If both exist, the personal one is used.

Run the commands below from the root of your `search-sessions-swift` clone.

**Personal**, macOS or Linux:

```bash
mkdir -p ~/.claude/skills/search-sessions
cp SKILL.md ~/.claude/skills/search-sessions/
```

**Personal**, Windows (PowerShell):

```powershell
New-Item -ItemType Directory -Force "$HOME\.claude\skills\search-sessions"
Copy-Item SKILL.md "$HOME\.claude\skills\search-sessions\"
```

**Project**:

```bash
mkdir -p /path/to/project/.claude/skills/search-sessions
cp SKILL.md /path/to/project/.claude/skills/search-sessions/
```

Everyone who uses the project skill needs the binary on their own machine.

If you keep several accounts with `CLAUDE_CONFIG_DIR`, install the personal skill in each config directory, for example `~/.claude-work/skills/search-sessions/`.

## 3. Check that it loaded

Run `/skills` in Claude Code and look for `search-sessions`. Claude Code picks up new and edited skills in a running session; if this one is missing, run `/reload-skills` or restart Claude Code.

To check the file itself (Claude Code 2.1.233 or later):

```bash
claude plugin validate ~/.claude/skills
```

## Usage

Ask in your own words, and Claude loads the skill when the request matches its description:

> Find the session where we discussed kubernetes RBAC

Or run it directly. Everything after the name is passed to Claude along with the skill:

```
/search-sessions "kubernetes RBAC"
/search-sessions "auth flow" --deep
/search-sessions "billing" --project myapp --since "last week"
```

[`SKILL.md`](../SKILL.md) lists the options.

## Optional settings

Add these to the frontmatter of your installed copy, between the `---` lines:

- Let Claude run the search without asking for permission while the skill is in use:

  ```yaml
  allowed-tools: Bash(search-sessions *)
  ```

- Run the skill only when you type `/search-sessions`, never on Claude's own initiative:

  ```yaml
  disable-model-invocation: true
  ```

## Update

After `git pull`, rebuild the binary and copy both it and `SKILL.md` again. Copying replaces `SKILL.md`, so repeat any changes you made to its frontmatter.

## Move from the old slash command

Earlier versions of this page created `~/.claude/commands/search-sessions.md`. The skill takes precedence over a command with the same name, so the old file is no longer needed:

```bash
rm ~/.claude/commands/search-sessions.md
```

If you copied the binary to `~/.claude/bin` for that command, put it on your `PATH` instead (step 1).

## Uninstall

```bash
rm -r ~/.claude/skills/search-sessions
```

## Troubleshooting

- **`/search-sessions` is not in the menu.** Check that the path is exactly `skills/search-sessions/SKILL.md`: a `SKILL.md` directly in `skills/` is not a skill directory. Then run `/reload-skills`.
- **Claude doesn't use the skill by itself.** Mention "session history" or "past conversations" in the request, or type `/search-sessions`. Check that `disable-model-invocation` is not set.
- **`search-sessions: command not found`.** The directory with the binary is not on the `PATH` Claude Code was started with. Fix `PATH` in your shell profile and restart Claude Code from a new terminal.
