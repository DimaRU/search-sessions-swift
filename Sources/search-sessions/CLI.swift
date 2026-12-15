import ArgumentParser
import Foundation

enum OutputFormat: String, ExpressibleByArgument, CaseIterable {
    case text, jsonl
}

/// Usage errors exit 2 and name the conflict the way clap does, so scripts
/// and tests written against the Rust build keep working
struct UsageError: Error, CustomStringConvertible {
    var description: String
}

@main
struct SearchSessions: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "search-sessions",
        abstract: "Search Claude Code, Codex, OpenClaw session history, or Obsidian vaults"
    )

    @Argument(help: "Search query (words are ANDed together)")
    var query: [String] = []

    @Flag(help: "Search full message content (slower)")
    var deep = false

    @Flag(help: "Search OpenClaw sessions instead of Claude Code")
    var openclaw = false

    @Flag(help: "Search Codex sessions (every ~/.codex*/sessions and $CODEX_HOME) instead of Claude Code")
    var codex = false

    @Option(help: "Search an Obsidian vault directory")
    var obsidian: String?

    @Option(help: "Maximum results to show")
    var limit: Int = defaultLimit

    @Option(help: "Filter to sessions from projects matching this substring")
    var project: String?

    @Option(help: "OpenClaw agent to search")
    var agent: String = "main"

    @Option(help: #"Filter results from this date/time (e.g. "today", "yesterday", "3 days ago", "last week", "2026-02-20")"#)
    var since: String?

    @Option(help: #"Filter results until this date/time (e.g. "today", "yesterday", "2026-02-24")"#)
    var until: String?

    @Option(help: #"Shorthand for --since <date> --until <date+1day> (e.g. "today", "2026-02-20")"#)
    var date: String?

    @Option(help: "Output format (text for humans, jsonl for automation)")
    var format: OutputFormat = .text

    /// Checked in run(), not validate(): ArgumentParser wraps errors thrown
    /// from validate() and exits 1, where clap exits 2
    func checkUsage() throws(UsageError) {
        if codex && openclaw {
            throw UsageError(description: "the argument '--codex' cannot be used with '--openclaw'")
        }
        if codex && obsidian != nil {
            throw UsageError(description: "the argument '--codex' cannot be used with '--obsidian <OBSIDIAN>'")
        }
        if limit < 0 {
            throw UsageError(description: "invalid value '\(limit)' for '--limit <LIMIT>': invalid digit found in string")
        }
    }

    static func main() {
        #if !os(Windows)
        signal(SIGPIPE, SIG_IGN)
        #endif
        do {
            var command = try parseAsRoot()
            try command.run()
        } catch let error as UsageError {
            err("error: \(error)")
            err()
            err("For more information, try '--help'.")
            terminate(2)
        } catch {
            let code = exitCode(for: error)
            if code == .validationFailure {
                err(fullMessage(for: error))
                terminate(2)
            }
            exit(withError: error)
        }
    }

    mutating func run() throws {
        try checkUsage()
        let query = query.joined(separator: " ")
        if query.isEmpty {
            err("ERROR: No search query provided")
            terminate(1)
        }

        let dateRange: DateRange
        do {
            dateRange = try buildDateRange(since: since, until: until, date: date)
        } catch {
            err("ERROR: \(error.message)")
            terminate(1)
        }

        if let vault = obsidian {
            if !exists(vault) {
                err("ERROR: Obsidian vault directory not found: \(vault)")
                terminate(1)
            }
            if !isDir(vault) {
                err("ERROR: Obsidian vault path is not a directory: \(vault)")
                terminate(1)
            }
            let matches = searchObsidian(query, limit: limit, base: vault)
            if format == .jsonl {
                printJsonl("obsidian", matches.map { $0.jsonFields() }, limit: limit)
            } else {
                printObsidianResults(matches, query: query, limit: limit, vaultPath: vault)
            }
        } else if openclaw {
            let base = openclawSessionsDir(agent)
            if !exists(base) {
                err("ERROR: OpenClaw sessions directory not found: \(base)")
                err("       Make sure OpenClaw is installed and has session history.")
                terminate(1)
            }
            if !deep {
                err("NOTE: OpenClaw mode uses deep search by default (no index files).")
            }
            let matches = searchDeepOpenClaw(query, limit: limit, base: base, dateRange: dateRange)
            if format == .jsonl {
                printJsonl("openclaw", matches.map { $0.jsonFields() }, limit: limit)
            } else {
                printDeepResults(matches, query: query, limit: limit, source: .openClaw)
            }
        } else if codex {
            runCodex(query, dateRange)
        } else {
            runClaude(query, dateRange)
        }
    }

    /// Deep search only: Codex keeps no searchable index
    private func runCodex(_ query: String, _ dateRange: DateRange) {
        let roots = codexSessionsDirs()
        if roots.isEmpty {
            err("ERROR: no Codex sessions directory found under \(homeDir() ?? "") or $CODEX_HOME")
            terminate(1)
        }
        let found = roots.flatMap {
            searchDeepCodex(query, limit: limit, projectFilter: project, sessionsDir: $0, dateRange: dateRange)
        }
        // Each root returned its newest hits; rank the merge by recency
        let matches = stableSorted(found) { bytesLess($1.timestamp, $0.timestamp) }
        if format == .jsonl {
            printJsonl("codex", matches.map { $0.jsonFields() }, limit: limit)
        } else {
            printDeepResults(matches, query: query, limit: limit, source: .codex)
        }
    }

    /// Transcripts are split across config roots (~/.claude, ~/.claude-work,
    /// ...), so every root is searched and the results merged
    private func runClaude(_ query: String, _ dateRange: DateRange) {
        let bases = claudeProjectsDirs()
        if bases.isEmpty {
            let pattern = homeDir().map { pathJoin(pathJoin($0, ".claude*"), "projects") }
                ?? "~/.claude*/projects (home directory unknown)"
            err("ERROR: no Claude projects directory found (looked in $CLAUDE_CONFIG_DIR/projects and \(pattern))")
            terminate(1)
        }
        let resumeDirs = bases.map { resumeConfigDir(.claude, $0) }

        if deep {
            let owners = sessionOwners(bases, project)
            if let filter = project, bases.allSatisfy({ resolveSearchPaths($0, filter).isEmpty }) {
                err("NOTE: --project \(rustDebugString(filter)) matched no project directory in any config root.")
            }
            var found: [(Int, DeepMatch)] = []
            for (root, base) in bases.enumerated() {
                let owned: (String) -> Bool = { id in owners[id].map { $0 == root } ?? true }
                let ownsAny = owners.isEmpty || owners.values.contains(root)
                found += searchDeepClaude(
                    query, limit: limit, projectFilter: project, base: base, dateRange: dateRange,
                    owned: owned, ownsAny: ownsAny
                ).map { (root, $0) }
            }
            // A root's own sessions go ahead of copies it shows for another
            // root's sessions; then round-robin across roots, since deep hits
            // carry no comparable score
            var own = bases.map { _ in [DeepMatch]() }
            var copies = bases.map { _ in [DeepMatch]() }
            let picked = pickSessionHits(found, sessionId: { $0.sessionId }, owners: owners) { m, _, owner in
                m.configDir = resumeDirs[owner]
                m.configRoot = configRootForProjects(bases[owner])
            }
            for (root, hit) in picked {
                if let owner = owners[hit.sessionId], owner != root {
                    copies[root].append(hit)
                } else {
                    own[root].append(hit)
                }
            }
            let perRoot = zip(own, copies).map { $0 + $1 }
            var matches: [DeepMatch] = []
            var round = 0
            while true {
                var progressed = false
                for hits in perRoot where round < hits.count {
                    matches.append(hits[round])
                    progressed = true
                }
                if !progressed { break }
                round += 1
            }
            if format == .jsonl {
                printJsonl("deep", matches.map { $0.jsonFields() }, limit: limit)
            } else {
                printDeepResults(matches, query: query, limit: limit, source: .claudeCode)
            }
        } else {
            var merged: [(Int, IndexMatch)] = []
            for (root, base) in bases.enumerated() {
                merged += searchIndex(query, projectFilter: project, base: base, dateRange: dateRange).map { (root, $0) }
            }
            // Rank globally rather than grouped by root
            merged = stableSorted(merged) { indexOrder($0.1, $1.1) }
            let owners = indexOwners(bases, merged)
            var matches = pickSessionHits(merged, sessionId: { $0.sessionId }, owners: owners) { m, root, owner in
                m.configDir = resumeDirs[owner]
                m.configRoot = configRootForProjects(bases[owner])
                // Read the custom title from the owner's transcript
                if owner != root, let file = m.sessionFile, let rel = pathStripPrefix(file, bases[root]) {
                    m.sessionFile = pathJoin(bases[owner], rel)
                }
            }.map(\.1)
            // Titles live in the transcripts, so only read them for displayed results
            for i in matches.indices.prefix(limit) {
                // An index can list a session whose transcript is gone
                matches[i].sessionFile = matches[i].sessionFile.flatMap { isFile($0) ? $0 : nil }
                if let path = matches[i].sessionFile {
                    matches[i].customTitle = readCustomTitle(path)
                }
            }
            if format == .jsonl {
                printJsonl("index", matches.map { $0.jsonFields() }, limit: limit)
            } else {
                printIndexResults(matches, query: query, limit: limit)
            }
        }
    }
}

/// `{:?}` of a str, for messages copied from the Rust build
func rustDebugString(_ s: String) -> String {
    var result = "\""
    for scalar in s.unicodeScalars {
        switch scalar {
        case "\"": result += "\\\""
        case "\\": result += "\\\\"
        case "\n": result += "\\n"
        case "\r": result += "\\r"
        case "\t": result += "\\t"
        case "\0": result += "\\0"
        default:
            if scalar.properties.generalCategory == .control {
                result += "\\u{\(String(scalar.value, radix: 16))}"
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
    }
    return result + "\""
}
