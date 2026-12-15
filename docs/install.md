# Installation

## From source

### Prerequisites

- macOS 15 or later
- Swift 6: Xcode 16 or later, or the command line tools (`xcode-select --install`)
- [ripgrep](https://github.com/BurntSushi/ripgrep) (optional): faster deep search on large histories

### Build

```bash
git clone https://github.com/DimaRU/search-sessions-swift
cd search-sessions-swift
swift build -c release
```

The binary is at `.build/release/search-sessions`. The first build downloads [swift-argument-parser](https://github.com/apple/swift-argument-parser), the only dependency.

### Add to PATH

```bash
cp .build/release/search-sessions ~/.local/bin/
# or
sudo cp .build/release/search-sessions /usr/local/bin/
```

## Optional: Install ripgrep

Deep search works without ripgrep, using a built-in search that parses every transcript line. With ripgrep, only the lines that contain the query are parsed, which is several times faster on large histories:

```bash
brew install ripgrep
```

The binary looks for `rg` on `PATH` when it runs. If it is not found, deep search prints a one-line warning to stderr and uses the built-in search.

## Platforms

Only macOS is built and tested. The code has Linux branches (Glibc), but no Linux build has been run.
