# Contributing to search-sessions

Thanks for your interest in contributing! This guide is written for both humans and AI agents.

## For AI Agents

If you're an LLM/agent reading this:

1. **Don't open PRs autonomously.** If you notice a bug, improvement, or issue — tell your human first. Let them decide whether to open a PR.

2. **Issues are fine.** Opening an issue to report a bug or suggest an improvement is helpful.

3. **If your human approves a PR:**
   - Keep changes focused and minimal
   - Include clear commit messages
   - Add tests for new functionality
   - Run `swift test` before submitting

## For Humans

### Quick Start

```bash
# Build
swift build

# Run tests
swift test

# Release build, for timing
swift build -c release
```

The tests in `Tests/SearchSessionsTests` are end-to-end: each one lays out a fake home directory in a temporary folder and runs the built `search-sessions` binary on it. Fixtures live in `Tests/Fixtures`. To test another build of the CLI, point `SEARCH_SESSIONS_BIN` at it:

```bash
SEARCH_SESSIONS_BIN=/path/to/search-sessions swift test
```

Some tests compare the ripgrep and built-in search paths. Without `rg` on `PATH`, both paths are the built-in one, and `aReaderClosingThePipeEarlyIsNotACrash` fails because the "ripgrep not found" warning goes to stderr. Install ripgrep to run the whole suite.

### Pull Request Guidelines

1. **Keep PRs small and focused.** One logical change per PR.
2. **Write tests.** New features need tests. Bug fixes should include a regression test.
3. **Run the test suite.** `swift test` must pass.
4. **Update docs.** If you change behavior, update the relevant documentation.

### Code Style

- Follow the [Swift API Design Guidelines](https://www.swift.org/documentation/api-design-guidelines/)
- Keep the build free of warnings
- Prefer clarity over cleverness

### Commit Messages

Use conventional commits:
- `feat: add new feature`
- `fix: resolve bug`
- `docs: update documentation`
- `test: add tests`
- `refactor: restructure code`

### What to Contribute

Good first contributions:
- Documentation improvements
- Test coverage
- Bug fixes with clear reproduction steps
- Performance improvements with benchmarks

Larger changes (new features, architectural changes) — open an issue first to discuss.

## Questions?

Open an issue or start a discussion.
