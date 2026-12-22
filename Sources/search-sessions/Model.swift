// Result types, harness descriptions and config-root discovery.

import Foundation

let maxSnippetLen = 200
let defaultLimit = 20
let maxMatchesPerSession = 2

struct IndexMatch {
    var sessionId: String
    var projectPath: String
    var firstPrompt: String
    var summary: String
    var gitBranch: String
    var created: String
    var modified: String
    var messageCount: UInt64
    var matchedField: String
    var score: Double
    var sessionFile: String?
    var customTitle: String?
    /// Claude config dir the session resumes in
    var configRoot: String
    /// Set when the session lives outside the root `claude` reads by default
    var configDir: String?

    /// Field order matches the Rust struct, so rows are byte-identical
    func jsonFields() -> [(String, JSON)] {
        [
            ("session_id", .string(sessionId)),
            ("project_path", .string(projectPath)),
            ("first_prompt", .string(firstPrompt)),
            ("summary", .string(summary)),
            ("git_branch", .string(gitBranch)),
            ("created", .string(created)),
            ("modified", .string(modified)),
            ("message_count", .number(.uint(messageCount))),
            ("matched_field", .string(matchedField)),
            ("score", .number(.float(score))),
            ("transcript_path", sessionFile.map(JSON.string) ?? .null),
            ("custom_title", customTitle.map(JSON.string) ?? .null),
            ("config_root", .string(configRoot)),
        ]
    }
}

struct DeepMatch {
    var sessionId: String
    var projectPath: String
    var messageType: String
    var snippet: String
    var timestamp: String
    var summary: String?
    var firstPrompt: String?
    var customTitle: String?
    var configDir: String?
    var transcriptPath: String
    /// Claude config dir the session resumes in (Claude Code and Codex hits)
    var configRoot: String?
    /// OpenClaw sessions dir searched (OpenClaw hits only)
    var sessionsRoot: String?
    var recordLine: Int
    var recordUuid: String?

    func jsonFields() -> [(String, JSON)] {
        var fields: [(String, JSON)] = [
            ("session_id", .string(sessionId)),
            ("project_path", .string(projectPath)),
            ("message_type", .string(messageType)),
            ("snippet", .string(snippet)),
            ("timestamp", .string(timestamp)),
            ("summary", summary.map(JSON.string) ?? .null),
            ("first_prompt", firstPrompt.map(JSON.string) ?? .null),
            ("custom_title", customTitle.map(JSON.string) ?? .null),
            ("transcript_path", .string(transcriptPath)),
        ]
        if let configRoot { fields.append(("config_root", .string(configRoot))) }
        if let sessionsRoot { fields.append(("sessions_root", .string(sessionsRoot))) }
        fields.append(("record_line", .number(.uint(UInt64(recordLine)))))
        fields.append(("record_uuid", recordUuid.map(JSON.string) ?? .null))
        return fields
    }
}

struct ObsidianMatch {
    var filePath: String
    var fileName: String
    var snippet: String
    var lineNumber: Int

    func jsonFields() -> [(String, JSON)] {
        [
            ("file_path", .string(filePath)),
            ("file_name", .string(fileName)),
            ("snippet", .string(snippet)),
            ("line_number", .number(.uint(UInt64(lineNumber)))),
        ]
    }
}

struct SessionIndexEntry {
    var sessionId = ""
    var firstPrompt = ""
    var summary = ""
    var messageCount: UInt64 = 0
    var created = ""
    var modified = ""
    var gitBranch = ""
    var projectPath = ""
}

/// Which harness a deep search read, for the header and the resume command
enum Source {
    case claudeCode, codex, openClaw

    var harness: Harness? {
        switch self {
        case .claudeCode: return .claude
        case .codex: return .codex
        case .openClaw: return nil
        }
    }
}

/// A harness that keeps one config root per account and resumes by session id
struct Harness {
    /// Env var naming the config root the harness reads
    var envVar: String
    /// Config root under the home directory used when `envVar` is unset;
    /// siblings that start with it are other accounts' roots
    var defaultRoot: String
    /// Command that resumes a session by id from the config root it reads
    var resume: String

    static let claude = Harness(envVar: "CLAUDE_CONFIG_DIR", defaultRoot: ".claude", resume: "claude -r")
    static let codex = Harness(envVar: "CODEX_HOME", defaultRoot: ".codex", resume: "codex resume")
}

// ─── Config roots ───────────────────────────────────────────────────

/// `$<envVar>/<subdir>`, `~/<defaultRoot>/<subdir>`, then every sibling
/// `~/<defaultRoot>*/<subdir>` that is a directory, deduplicated on the
/// canonical path (a symlinked root must not be read twice), siblings sorted.
func configRoots(_ harness: Harness, _ subdir: String) -> [String] {
    var roots: [String] = []
    var seen: Set<String> = []
    func push(_ dir: String) {
        if isDir(dir) && seen.insert(canonicalize(dir) ?? dir).inserted {
            roots.append(dir)
        }
    }

    if let configured = env(harness.envVar), !configured.isEmpty {
        push(pathJoin(pathAbsolute(configured), subdir))
    }

    if let home = homeDir() {
        push(pathJoin(pathJoin(home, harness.defaultRoot), subdir))
        if let entries = readDir(home) {
            let siblings = entries
                .filter { pathFileName($0)?.hasPrefix(harness.defaultRoot) ?? false }
                .map { pathJoin($0, subdir) }
                .filter(isDir)
                .sorted(by: pathLess)
            siblings.forEach(push)
        }
    }
    return roots
}

func claudeProjectsDirs() -> [String] { configRoots(.claude, "projects") }
func codexSessionsDirs() -> [String] { configRoots(.codex, "sessions") }

/// Config root to pass as the harness's env var when resuming a session
/// found under `sessionsDir`, or nil if the harness already reads that root.
func resumeConfigDir(_ harness: Harness, _ sessionsDir: String) -> String? {
    guard let root = pathParent(sessionsDir) else { return nil }
    let defaultRoot: String
    if let dir = env(harness.envVar), !dir.isEmpty {
        // The resume command cds into the project first, which would make a
        // relative config dir point somewhere else; spell it out.
        if !pathIsAbsolute(forwardSlashes(dir)) { return root }
        defaultRoot = dir
    } else {
        guard let home = homeDir() else { return nil }
        defaultRoot = pathJoin(home, harness.defaultRoot)
    }
    return (canonicalize(root) ?? root) == (canonicalize(defaultRoot) ?? defaultRoot) ? nil : root
}

func configRootForProjects(_ base: String) -> String {
    pathParent(base) ?? base
}

func openclawSessionsDir(_ agent: String) -> String {
    guard let home = homeDir() else {
        err("Cannot determine home directory")
        exit(101)
    }
    return pathJoin(pathJoin(pathJoin(pathJoin(home, ".openclaw"), "agents"), agent), "sessions")
}

// ─── Shell quoting ──────────────────────────────────────────────────

/// `s` as a single shell word, quoted only when it has to be
func shellQuote(_ s: String) -> String {
    let safe = !s.isEmpty && s.unicodeScalars.allSatisfy { c in
        c.isASCII && (c.properties.isAlphabetic || ("0"..."9").contains(c) || "/._-+:@%,".unicodeScalars.contains(c))
    }
    return safe ? s : "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
}

/// A path as a shell word that bash, zsh and fish all read back unchanged
func shellPath(_ path: String) -> String {
    if let home = homeDir(), path.hasPrefix(home) {
        let rest = path.dropFirst(home.count)
        if rest.hasPrefix("/") { return "$HOME/" + shellQuote(String(rest.dropFirst())) }
    }
    return shellQuote(path)
}

/// The copy-pasteable resume command printed under each result
func resumeCommand(_ harness: Harness, projectShort: String, sessionId: String, configDir: String?) -> String {
    let cd: String
    if projectShort == "~" {
        cd = "~"
    } else if projectShort.hasPrefix("~/") {
        cd = "~/" + shellQuote(String(projectShort.dropFirst(2)))
    } else {
        cd = shellQuote(projectShort)
    }
    if let configDir {
        return "cd \(cd) && \(harness.envVar)=\(shellPath(configDir)) \(harness.resume) \(shellQuote(sessionId))"
    }
    return "cd \(cd) && \(harness.resume) \(shellQuote(sessionId))"
}

func formatProjectPath(_ path: String) -> String {
    let slashed = forwardSlashes(path)
    if let home = homeDir(), slashed.hasPrefix(home) {
        return "~" + slashed.dropFirst(home.count)
    }
    return path
}

/// Rust's truncate: whole string if it fits in `maxLen` bytes, else the
/// first `maxLen` chars
func truncate(_ s: String, _ maxLen: Int) -> String {
    s.utf8.count <= maxLen ? s : prefixScalars(s, maxLen)
}
