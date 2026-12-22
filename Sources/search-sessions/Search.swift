// Index, deep (Claude Code, OpenClaw, Codex) and Obsidian search.

// ─── Shared ─────────────────────────────────────────────────────────

func lowercasedTerms(_ query: String) -> [String] {
    splitWhitespace(query).map { $0.lowercased() }
}

func matchesAllTerms(_ textLower: String, _ terms: [String]) -> Bool {
    let haystack = Array(textLower.utf8)
    return terms.allSatisfy { byteFind(haystack, Array($0.utf8)) != nil }
}

/// The text around the first hit. Offsets come from the lowercased text and
/// are applied to the original, then widened to char boundaries, as in Rust.
func getSnippet(_ text: String, _ query: String, _ context: Int) -> String {
    let textBytes = Array(text.utf8)
    let lowerBytes = Array(text.lowercased().utf8)
    var idx = byteFind(lowerBytes, Array(query.lowercased().utf8))
    if idx == nil {
        for term in splitWhitespace(query) {
            idx = byteFind(lowerBytes, Array(term.lowercased().utf8))
            if idx != nil { break }
        }
    }
    guard let idx else { return truncate(text, maxSnippetLen) }

    func isBoundary(_ i: Int) -> Bool { i >= textBytes.count || textBytes[i] & 0xC0 != 0x80 }
    var start = max(0, idx - context)
    var end = min(idx + query.utf8.count + context, textBytes.count)
    if start >= textBytes.count { start = textBytes.count }
    while start > 0 && !isBoundary(start) { start -= 1 }
    while end < textBytes.count && !isBoundary(end) { end += 1 }

    var result = start > 0 ? "..." : ""
    result += String(decoding: textBytes[start..<end], as: UTF8.self)
    if end < textBytes.count { result += "..." }
    return result
}

/// Shared content array extraction (Claude Code and OpenClaw)
func extractContentArray(_ content: JSON) -> String {
    switch content {
    case .string(let s):
        return s
    case .array(let items):
        var texts: [String] = []
        for item in items {
            switch item.str("type") {
            case "text":
                if let t = item.str("text") { texts.append(t) }
            case "tool_result":
                // A string or an array of blocks, like the message itself
                if let c = item["content"] { texts.append(extractContentArray(c)) }
            default:
                break
            }
        }
        return texts.joined(separator: " ")
    default:
        return content.serialized
    }
}

func extractTextClaude(_ record: JSON) -> String {
    guard let content = record["message"]?["content"] else { return "" }
    return extractContentArray(content)
}

func extractTextOpenClaw(_ record: JSON) -> (role: String, text: String) {
    guard let message = record["message"] else { return ("", "") }
    let role = message.str("role") ?? ""
    guard let content = message["content"] else { return (role, "") }
    return (role, extractContentArray(content))
}

/// Fields of one ripgrep output line, /path/to/file:LINE:text. The colon of
/// a Windows drive letter does not end the path.
func splitRgLine(_ line: ArraySlice<UInt8>)
    -> (path: String, number: ArraySlice<UInt8>, text: ArraySlice<UInt8>)? {
    let colon = UInt8(ascii: ":")
    guard let first = line.dropFirst(drivePrefixLength(line)).firstIndex(of: colon) else { return nil }
    let rest = line[(first + 1)...]
    guard let second = rest.firstIndex(of: colon) else { return nil }
    let path = forwardSlashes(String(decoding: line[..<first], as: UTF8.self))
    return (path, rest[..<second], rest[(second + 1)...])
}

/// One ripgrep output line from a transcript: /path/to/file:LINE:json
func parseRgLine(_ line: ArraySlice<UInt8>) -> (path: String, line: Int, record: JSON)? {
    guard let (path, digits, text) = splitRgLine(line) else { return nil }
    guard let number = parseUsize(digits) else { return nil }
    guard let record = JSON.parse(text) else { return nil }
    return (path, number, record)
}

/// usize::from_str: digits with an optional leading `+`
func parseUsize(_ bytes: some Collection<UInt8>) -> Int? {
    var text = String(decoding: bytes, as: UTF8.self)
    if text.hasPrefix("+") { text.removeFirst() }
    guard !text.isEmpty, text.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return nil }
    return Int(text)
}

/// Every non-alphanumeric char → '-', as Claude Code names project folders
func encodeProjectFolder(_ path: String) -> String {
    String(String.UnicodeScalarView(path.unicodeScalars.map { c in
        c.isASCII && (c.properties.isAlphabetic || ("0"..."9").contains(c)) ? c : "-"
    }))
}

/// Every .jsonl under `base`, not following symlinks, in readdir order
func findJsonlFiles(_ base: String, excludeSubagents: Bool, excludeDeleted: Bool) -> [String] {
    var files: [String] = []
    func walk(_ dir: String) {
        guard let entries = readDirWithTypes(dir) else { return }
        for (path, type) in entries {
            switch type {
            case .directory:
                if excludeSubagents && pathFileName(path) == "subagents" { continue }
                walk(path)
            case .file where pathExtension(path) == "jsonl":
                if excludeDeleted && path.contains(".deleted.") { continue }
                if pathFileName(path) == "sessions-index.json" { continue }
                files.append(path)
            default:
                continue
            }
        }
    }
    walk(base)
    return files
}

// ─── Index search (Claude Code only) ────────────────────────────────

/// `<base>/*/sessions-index.json`, sorted
func findAllIndexFiles(_ base: String) -> [String] {
    (readDir(base) ?? [])
        .filter(isDir)
        .map { pathJoin($0, "sessions-index.json") }
        .filter(exists)
        .sorted(by: pathLess)
}

/// sessions-index.json with serde's rules: a field of the wrong type fails
/// the whole file, a missing one takes its default
func loadIndex(_ path: String) -> (originalPath: String, entries: [SessionIndexEntry]) {
    let failed = ("", [SessionIndexEntry]())
    guard let bytes = readFile(path), String(validating: bytes, as: UTF8.self) != nil,
          case .object(let root)? = JSON.parse(bytes)
    else { return failed }

    func string(_ v: JSON?) -> String?? {
        guard let v else { return .some(nil) }
        guard case .string(let s) = v else { return nil }
        return .some(s)
    }

    guard let original = string(root["originalPath"]) else { return failed }
    var entries: [SessionIndexEntry] = []
    if let rawEntries = root["entries"] {
        guard case .array(let items) = rawEntries else { return failed }
        for item in items {
            guard case .object(let fields) = item else { return failed }
            var entry = SessionIndexEntry()
            let stringFields: [(String, WritableKeyPath<SessionIndexEntry, String>)] = [
                ("sessionId", \.sessionId), ("firstPrompt", \.firstPrompt), ("summary", \.summary),
                ("created", \.created), ("modified", \.modified), ("gitBranch", \.gitBranch),
                ("projectPath", \.projectPath),
            ]
            for (key, keyPath) in stringFields {
                guard let value = string(fields[key]) else { return failed }
                if let value { entry[keyPath: keyPath] = value }
            }
            if let count = fields["messageCount"] {
                guard case .number(.uint(let n)) = count else { return failed }
                entry.messageCount = n
            }
            entries.append(entry)
        }
    }

    let originalPath = (original ?? "").isEmpty
        ? (pathParent(path).flatMap(pathFileName) ?? "")
        : original!
    return (originalPath, entries)
}

func scoreIndexEntry(_ entry: SessionIndexEntry, _ terms: [String]) -> (Double, String) {
    let fields: [(String, String, Double)] = [
        ("summary", entry.summary.lowercased(), 3),
        ("firstPrompt", entry.firstPrompt.lowercased(), 2),
        ("gitBranch", entry.gitBranch.lowercased(), 1),
        ("projectPath", entry.projectPath.lowercased(), 1),
    ]
    var total = 0.0
    var bestField = ""
    var bestScore = 0.0
    for term in terms {
        let termLower = term.lowercased()
        var found = false
        for (name, value, weight) in fields where byteContains(value, termLower) {
            found = true
            total += weight
            if weight > bestScore {
                bestScore = weight
                bestField = name
            }
        }
        if !found { return (0, "") }
    }
    return (total, bestField)
}

/// Transcript for an index entry; the id must be a bare file name
func indexSessionFile(_ indexPath: String, _ sessionId: String) -> String? {
    guard !sessionId.isEmpty, !forwardSlashes(sessionId).contains("/"), sessionId != ".", sessionId != ".." else { return nil }
    return pathWithFileName(indexPath, sessionId + ".jsonl")
}

func indexOrder(_ a: IndexMatch, _ b: IndexMatch) -> Bool {
    if a.score != b.score { return a.score > b.score }
    return bytesLess(b.modified, a.modified)
}

/// sort_by is stable; Swift's sort makes no such promise
func stableSorted<T>(_ items: [T], by less: (T, T) -> Bool) -> [T] {
    items.enumerated()
        .sorted { a, b in
            if less(a.element, b.element) { return true }
            if less(b.element, a.element) { return false }
            return a.offset < b.offset
        }
        .map(\.element)
}

func searchIndex(_ query: String, projectFilter: String?, base: String, dateRange: DateRange) -> [IndexMatch] {
    let terms = splitWhitespace(query)
    var matches: [IndexMatch] = []
    for indexPath in findAllIndexFiles(base) {
        let (originalPath, entries) = loadIndex(indexPath)
        if let filter = projectFilter, !byteContains(originalPath.lowercased(), filter.lowercased()) {
            continue
        }
        for entry in entries {
            let (score, field) = scoreIndexEntry(entry, terms)
            guard score > 0 else { continue }
            if dateRange.isActive && !dateRange.contains(entry.created) && !dateRange.contains(entry.modified) {
                continue
            }
            matches.append(IndexMatch(
                sessionId: entry.sessionId,
                projectPath: entry.projectPath.isEmpty ? originalPath : entry.projectPath,
                firstPrompt: entry.firstPrompt,
                summary: entry.summary,
                gitBranch: entry.gitBranch,
                created: entry.created,
                modified: entry.modified,
                messageCount: entry.messageCount,
                matchedField: field,
                score: score,
                sessionFile: indexSessionFile(indexPath, entry.sessionId),
                customTitle: nil,
                configRoot: configRootForProjects(base),
                configDir: nil
            ))
        }
    }
    return stableSorted(matches, by: indexOrder)
}

func buildIndexLookup(_ base: String) -> [String: SessionIndexEntry] {
    var lookup: [String: SessionIndexEntry] = [:]
    for indexPath in findAllIndexFiles(base) {
        for entry in loadIndex(indexPath).entries where !entry.sessionId.isEmpty {
            lookup[entry.sessionId] = entry
        }
    }
    return lookup
}

/// The user-assigned title; Claude Code appends a `custom-title` record on
/// each rename, so the last one wins
func readCustomTitle(_ path: String) -> String? {
    guard let bytes = readFile(path) else { return nil }
    let marker = Array("custom-title".utf8)
    var title: String?
    forEachLine(bytes) { _, line in
        guard byteFind(Array(line), marker) != nil,
              let record = JSON.parse(line),
              record.str("type") == "custom-title",
              let t = record.str("customTitle")
        else { return true }
        let cleaned = splitWhitespace(t).joined(separator: " ")
        if !cleaned.isEmpty { title = cleaned }
        return true
    }
    return title
}

final class TitleCache {
    private var titles: [String: String?] = [:]
    func title(_ path: String) -> String? {
        if let cached = titles[path] { return cached }
        let title = readCustomTitle(path)
        titles[path] = .some(title)
        return title
    }
}

// ─── Deep search: Claude Code ───────────────────────────────────────

/// Every project directory in one root whose name matches --project; an
/// empty result means the filter matched nothing in this root
func resolveSearchPaths(_ base: String, _ projectFilter: String?) -> [String] {
    guard let filter = projectFilter else { return [base] }
    let filterLower = filter.lowercased()
    return (readDir(base) ?? [])
        .filter(isDir)
        .filter { byteContains((pathFileName($0) ?? "").lowercased(), filterLower) }
        .sorted(by: pathLess)
}

nonisolated(unsafe) private var projectDirCache: [String: String] = [:]

/// The cwd Claude Code was launched in, which the project folder encodes,
/// rather than a later cwd after a `cd`
func resolveProjectDir(_ jsonlPath: String, _ fallbackCwd: String) -> String {
    guard let folderDir = pathParent(jsonlPath), let folderName = pathFileName(folderDir) else {
        return fallbackCwd
    }
    if encodeProjectFolder(fallbackCwd) == folderName { return fallbackCwd }
    if let hit = projectDirCache[folderDir] { return hit }

    var resolved: String?
    if let bytes = readFile(jsonlPath) {
        forEachLine(bytes) { _, line in
            guard utf8(line) != nil else { return false }
            if let record = JSON.parse(line), let cwd = record.str("cwd"), !cwd.isEmpty,
               encodeProjectFolder(cwd) == folderName {
                resolved = cwd
                return false
            }
            return true
        }
    }
    guard let resolved else { return fallbackCwd }
    projectDirCache[folderDir] = resolved
    return resolved
}

/// Most hits for sessions another root owns that one root's search keeps
func unownedCap(_ limit: Int) -> Int {
    limit.multipliedReportingOverflow(by: maxMatchesPerSession).overflow ? Int.max : limit * maxMatchesPerSession
}

/// Turns candidate records from one Claude root into DeepMatches, with the
/// per-session and owned/unowned limits
private struct ClaudeScan {
    let query: String
    let terms: [String]
    let limit: Int
    let base: String
    let dateRange: DateRange
    let owned: (String) -> Bool
    let ownsAny: Bool
    let indexLookup: [String: SessionIndexEntry]
    var matches: [DeepMatch] = []
    var ownedHits = 0
    var unownedHits = 0
    var perSession: [String: Int] = [:]
    let titles = TitleCache()

    var done: Bool { ownedHits >= limit || (!ownsAny && unownedHits >= unownedCap(limit)) }

    mutating func consider(_ path: String, _ recordLine: Int, _ record: JSON) {
        let recordType = record.str("type") ?? ""
        guard recordType == "user" || recordType == "assistant" else { return }
        let sessionId = record.str("sessionId") ?? ""
        let isOwned = owned(sessionId)
        if !isOwned && unownedHits >= unownedCap(limit) { return }
        let count = perSession[sessionId, default: 0]
        if count >= maxMatchesPerSession { return }

        let text = extractTextClaude(record)
        if text.isEmpty || !matchesAllTerms(text.lowercased(), terms) { return }
        let snippet = getSnippet(text, query, 80)

        let entry = indexLookup[sessionId]
        let projectPath: String
        if let cwd = record.str("cwd"), !cwd.isEmpty {
            projectPath = resolveProjectDir(path, cwd)
        } else {
            projectPath = entry?.projectPath ?? "unknown"
        }
        let timestamp = record.str("timestamp") ?? ""
        if !dateRange.contains(timestamp) { return }

        matches.append(DeepMatch(
            sessionId: sessionId,
            projectPath: projectPath,
            messageType: recordType,
            snippet: snippet,
            timestamp: timestamp,
            summary: entry?.summary,
            firstPrompt: entry?.firstPrompt,
            customTitle: titles.title(path),
            configDir: nil,
            transcriptPath: path,
            configRoot: configRootForProjects(base),
            sessionsRoot: nil,
            recordLine: recordLine,
            recordUuid: record.str("uuid")
        ))
        perSession[sessionId] = count + 1
        if isOwned { ownedHits += 1 } else { unownedHits += 1 }
    }
}

/// `owned` says whether this root owns a session id. Hits for sessions
/// another root owns don't count toward `limit`; at most `unownedCap(limit)`
/// of them are kept, and a root that owns nothing stops once it has them.
func searchDeepClaude(
    _ query: String, limit: Int, projectFilter: String?, base: String, dateRange: DateRange,
    owned: @escaping (String) -> Bool, ownsAny: Bool
) -> [DeepMatch] {
    let searchPaths = resolveSearchPaths(base, projectFilter)
    let useRipgrep = isRipgrepAvailable()
    if !useRipgrep { warnRipgrepNotAvailable() }
    if searchPaths.isEmpty { return [] }

    var scan = ClaudeScan(
        query: query, terms: lowercasedTerms(query), limit: limit, base: base, dateRange: dateRange,
        owned: owned, ownsAny: ownsAny, indexLookup: buildIndexLookup(base)
    )

    if useRipgrep {
        let args = ["--no-heading", "--line-number", "--ignore-case",
                    "--glob", "*.jsonl", "--glob", "!**/subagents/**", "--glob", "!**/sessions-index.json",
                    query] + searchPaths
        switch runRipgrep(args) {
        case .success(let output):
            if output.code != 0 && output.code != 1 {
                err("WARNING: ripgrep returned unexpected exit code: \(output.code.map { "Some(\($0))" } ?? "None")")
            }
            let stdout = Array(String(decoding: output.stdout, as: UTF8.self).utf8)
            forEachLine(stdout) { _, line in
                if scan.done { return false }
                if let (path, number, record) = parseRgLine(line) { scan.consider(path, number, record) }
                return true
            }
            return scan.matches
        case .failure(let error):
            err("WARNING: Failed to run ripgrep: \(error). Using Swift fallback.")
        }
    }

    let files = searchPaths.flatMap { findJsonlFiles($0, excludeSubagents: true, excludeDeleted: false) }
    for path in files {
        guard let bytes = readFile(path) else { continue }
        var stop = false
        forEachLine(bytes) { index, line in
            if scan.done { stop = true; return false }
            if let record = JSON.parse(line) { scan.consider(path, index + 1, record) }
            return true
        }
        if stop { break }
    }
    return scan.matches
}

// ─── Session ownership across config roots ──────────────────────────

/// The longest copy owns a session; ties go to the earlier root
func sessionOwner(_ copies: [(root: Int, length: UInt64)]) -> Int? {
    var best: (root: Int, length: UInt64)?
    for copy in copies {
        guard let current = best else { best = copy; continue }
        // max_by keeps the last of equal elements; the ordering puts the
        // earlier root higher, so ties resolve to it
        if copy.length > current.length || (copy.length == current.length && copy.root <= current.root) {
            best = copy
        }
    }
    return best?.root
}

/// Owner of every session with a transcript in more than one root, for deep search
func sessionOwners(_ bases: [String], _ projectFilter: String?) -> [String: Int] {
    if bases.count < 2 { return [:] }
    var copies: [String: [(Int, String)]] = [:]
    for (root, base) in bases.enumerated() {
        for dir in resolveSearchPaths(base, projectFilter) {
            for path in findJsonlFiles(dir, excludeSubagents: true, excludeDeleted: false) {
                guard let id = pathStem(path) else { continue }
                copies[id, default: []].append((root, path))
            }
        }
    }
    var owners: [String: Int] = [:]
    for (id, c) in copies {
        if c.allSatisfy({ $0.0 == c[0].0 }) {
            owners[id] = c[0].0
        } else if let owner = sessionOwner(c.map { ($0.0, fileSize($0.1) ?? 0) }) {
            owners[id] = owner
        }
    }
    return owners
}

/// Owners of just the sessions index search matched
func indexOwners(_ bases: [String], _ hits: [(Int, IndexMatch)]) -> [String: Int] {
    if bases.count < 2 { return [:] }
    var owners: [String: Int] = [:]
    for (_, hit) in hits {
        if owners[hit.sessionId] != nil { continue }
        guard let project = hit.sessionFile.flatMap(pathParent).flatMap(pathFileName) else { continue }
        let fileName = hit.sessionId + ".jsonl"
        let copies = bases.enumerated().compactMap { root, base in
            fileSize(pathJoin(pathJoin(base, project), fileName)).map { (root: root, length: $0) }
        }
        if let owner = sessionOwner(copies) { owners[hit.sessionId] = owner }
    }
    return owners
}

/// Keep one root's hits per session: the owner's if it matched, else the
/// first root that did; `retarget` points each kept hit at the owner
func pickSessionHits<T>(
    _ hits: [(Int, T)], sessionId: (T) -> String, owners: [String: Int],
    retarget: (inout T, Int, Int) -> Void
) -> [(Int, T)] {
    var shown: [String: Int] = [:]
    for (root, hit) in hits {
        let id = sessionId(hit)
        if shown[id] == nil { shown[id] = root }
        if owners[id] == root { shown[id] = root }
    }
    return hits.compactMap { root, hit in
        let id = sessionId(hit)
        guard id.isEmpty || shown[id] == root else { return nil }
        var hit = hit
        retarget(&hit, root, owners[id] ?? root)
        return (root, hit)
    }
}

// ─── Deep search: OpenClaw ──────────────────────────────────────────

private struct OpenClawMeta { var cwd: String; var timestamp: String }

private func loadOpenClawMetadata(_ base: String) -> [String: OpenClawMeta] {
    var metadata: [String: OpenClawMeta] = [:]
    for path in readDir(base) ?? [] {
        guard pathExtension(path) == "jsonl", !path.contains(".deleted.") else { continue }
        guard let sessionId = pathStem(path), !sessionId.isEmpty else { continue }
        // fs::read_to_string: any invalid UTF-8 in the file loses its header
        guard let bytes = readFile(path), let text = String(validating: bytes, as: UTF8.self) else { continue }
        var firstLine = Substring(text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        if firstLine.hasSuffix("\r") { firstLine = firstLine.dropLast() }
        guard !text.isEmpty, let record = JSON.parse(String(firstLine)), record.str("type") == "session" else { continue }
        metadata[sessionId] = OpenClawMeta(cwd: record.str("cwd") ?? "", timestamp: record.str("timestamp") ?? "")
    }
    return metadata
}

func searchDeepOpenClaw(_ query: String, limit: Int, base: String, dateRange: DateRange) -> [DeepMatch] {
    let terms = lowercasedTerms(query)
    let metadata = loadOpenClawMetadata(base)
    var matches: [DeepMatch] = []
    var perSession: [String: Int] = [:]

    func consider(_ path: String, _ recordLine: Int, _ record: JSON) {
        guard record.str("type") == "message" else { return }
        let sessionId = pathStem(path) ?? ""
        let count = perSession[sessionId, default: 0]
        if count >= maxMatchesPerSession { return }
        let (role, text) = extractTextOpenClaw(record)
        if text.isEmpty || (role != "user" && role != "assistant") { return }
        if !matchesAllTerms(text.lowercased(), terms) { return }
        let snippet = getSnippet(text, query, 80)
        let ownTimestamp = record.str("timestamp") ?? ""
        let timestamp = !ownTimestamp.isEmpty ? ownTimestamp : (metadata[sessionId]?.timestamp ?? "")
        let cwd = metadata[sessionId]?.cwd ?? ""
        if !dateRange.contains(timestamp) { return }
        matches.append(DeepMatch(
            sessionId: sessionId, projectPath: cwd.isEmpty ? "unknown" : cwd, messageType: role,
            snippet: snippet, timestamp: timestamp, summary: nil, firstPrompt: nil, customTitle: nil,
            configDir: nil, transcriptPath: path, configRoot: nil, sessionsRoot: base,
            recordLine: recordLine, recordUuid: record.str("uuid")
        ))
        perSession[sessionId] = count + 1
    }

    if isRipgrepAvailable() {
        let args = ["--no-heading", "--line-number", "--ignore-case",
                    "--glob", "*.jsonl", "--glob", "!*.deleted.*", query, base]
        switch runRipgrep(args) {
        case .success(let output):
            if output.code != 0 && output.code != 1 {
                err("WARNING: ripgrep returned unexpected exit code: \(output.code.map { "Some(\($0))" } ?? "None")")
            }
            forEachLine(Array(String(decoding: output.stdout, as: UTF8.self).utf8)) { _, line in
                if matches.count >= limit { return false }
                if let (path, number, record) = parseRgLine(line) { consider(path, number, record) }
                return true
            }
            return matches
        case .failure(let error):
            err("WARNING: Failed to run ripgrep: \(error). Using Swift fallback.")
        }
    } else {
        warnRipgrepNotAvailable()
    }

    for path in findJsonlFiles(base, excludeSubagents: false, excludeDeleted: true) {
        guard let bytes = readFile(path) else { continue }
        var stop = false
        forEachLine(bytes) { index, line in
            if matches.count >= limit { stop = true; return false }
            if let record = JSON.parse(line) { consider(path, index + 1, record) }
            return true
        }
        if stop { break }
    }
    return matches
}

// ─── Deep search: Codex ─────────────────────────────────────────────

/// How each piece of text Codex itself injects as user input begins
let codexInjectedPrefixes = [
    "# AGENTS.md instructions", "<user_instructions>", "<environment_context>", "<skill>",
    "<user_shell_command>", "<turn_aborted>", "<subagent_notification>",
    "<agent_message_board_notification>", "<codex_internal_context", "<goal_context>",
    "<recommended_plugins>", "<hook_prompt", "<image name=", "<image>", "</image>",
]

/// Text of a Codex user or assistant turn, without harness-injected text
func extractTextCodex(_ record: JSON) -> (role: String, text: String)? {
    guard record.str("type") == "response_item", let payload = record["payload"],
          payload.str("type") == "message", let role = payload.str("role"),
          role == "user" || role == "assistant",
          let content = payload["content"]?.array
    else { return nil }
    let text = content
        .filter { ["input_text", "output_text"].contains($0.str("type")) }
        .compactMap { $0.str("text") }
        .filter { text in
            let trimmed = trimWhitespace(text, trailing: false)
            return role != "user" || !codexInjectedPrefixes.contains { trimmed.hasPrefix($0) }
        }
        .joined(separator: " ")
    return text.isEmpty ? nil : (role, text)
}

private struct CodexMeta { var id: String; var cwd: String; var isSubagent: Bool }

private func loadCodexMeta(_ path: String) -> CodexMeta? {
    guard let bytes = readFile(path) else { return nil }
    let end = bytes.firstIndex(of: 0x0A).map { $0 + 1 } ?? bytes.count
    guard let record = JSON.parse(bytes[..<end]), record.str("type") == "session_meta",
          let payload = record["payload"]
    else { return nil }
    return CodexMeta(
        id: payload.str("id") ?? "", cwd: payload.str("cwd") ?? "",
        isSubagent: payload.str("thread_source") == "subagent"
    )
}

/// Thread names from session_index.jsonl; the last line for an id wins
private func loadCodexThreadNames(_ codexHome: String) -> [String: String] {
    var names: [String: String] = [:]
    guard let bytes = readFile(pathJoin(codexHome, "session_index.jsonl")) else { return names }
    forEachLine(bytes) { _, line in
        guard utf8(line) != nil else { return false }
        if let entry = JSON.parse(line), let id = entry.str("id"), let name = entry.str("thread_name") {
            names[id] = name
        }
        return true
    }
    return names
}

/// The longest query term, JSON-escaped, for ripgrep to prefilter lines;
/// like max_by_key, the last of equally long terms
func codexPrefilterTerm(_ query: String) -> String? {
    var best: String?
    for term in splitWhitespace(query) where best == nil || term.utf8.count >= best!.utf8.count {
        best = term
    }
    return best.map { String(jsonString($0).dropFirst().dropLast()) }
}

/// The UUID that ends `rollout-<timestamp>-<uuid>.jsonl`
func codexIdFromPath(_ path: String) -> String {
    let stem = Array((pathStem(path) ?? "").utf8)
    let start = max(0, stem.count - 36)
    return String(validating: stem[start...], as: UTF8.self) ?? String(decoding: stem, as: UTF8.self)
}

private final class CodexScan {
    let query: String
    let terms: [String]
    let projectFilter: String?
    let dateRange: DateRange
    let codexHome: String
    let configDir: String?
    let threadNames: [String: String]
    var metas: [String: CodexMeta?] = [:]
    var perSession: [String: Int] = [:]

    init(query: String, projectFilter: String?, sessionsDir: String, dateRange: DateRange) {
        self.query = query
        terms = lowercasedTerms(query)
        self.projectFilter = projectFilter?.lowercased()
        self.dateRange = dateRange
        codexHome = pathParent(sessionsDir) ?? sessionsDir
        configDir = resumeConfigDir(.codex, sessionsDir)
        threadNames = loadCodexThreadNames(codexHome)
    }

    func consider(_ path: String, _ recordLine: Int, _ record: JSON) -> DeepMatch? {
        guard let (role, text) = extractTextCodex(record), matchesAllTerms(text.lowercased(), terms) else { return nil }
        let timestamp = record.str("timestamp") ?? ""
        guard dateRange.contains(timestamp) else { return nil }

        let meta: CodexMeta?
        if let cached = metas[path] {
            meta = cached
        } else {
            meta = loadCodexMeta(path)
            metas[path] = .some(meta)
        }
        // Subagent threads are the model talking to itself
        if meta?.isSubagent == true { return nil }
        let cwd = meta?.cwd ?? ""
        if let filter = projectFilter, !byteContains(cwd.lowercased(), filter) { return nil }
        let sessionId = meta.map(\.id).flatMap { $0.isEmpty ? nil : $0 } ?? codexIdFromPath(path)

        let count = perSession[sessionId, default: 0]
        guard count < maxMatchesPerSession else { return nil }
        perSession[sessionId] = count + 1

        return DeepMatch(
            sessionId: sessionId, projectPath: cwd.isEmpty ? "unknown" : cwd, messageType: role,
            snippet: getSnippet(text, query, 80), timestamp: timestamp,
            summary: threadNames[sessionId], firstPrompt: nil, customTitle: nil,
            configDir: configDir, transcriptPath: path, configRoot: codexHome, sessionsRoot: nil,
            recordLine: recordLine, recordUuid: record.str("uuid")
        )
    }
}

/// Deep search one Codex sessions/ root, newest rollout first
func searchDeepCodex(_ query: String, limit: Int, projectFilter: String?, sessionsDir: String, dateRange: DateRange) -> [DeepMatch] {
    let scan = CodexScan(query: query, projectFilter: projectFilter, sessionsDir: sessionsDir, dateRange: dateRange)
    var matches: [DeepMatch] = []

    var rgOutput: ProcessOutput?
    if let term = codexPrefilterTerm(query), isRipgrepAvailable() {
        // --no-ignore: ~/.codex is often a git repo ignoring `*`. --text: a
        // stray NUL byte must not make ripgrep drop the rest of a rollout.
        let args = ["--no-heading", "--line-number", "--ignore-case", "--no-ignore", "--text",
                    "--sortr=path", "--glob", "*.jsonl", "--fixed-strings", "-e", term, sessionsDir]
        switch runRipgrep(args) {
        case .success(let output) where output.code == 0 || output.code == 1:
            rgOutput = output
        case .success(let output):
            err("WARNING: ripgrep returned unexpected exit code: \(output.code.map { "Some(\($0))" } ?? "None"). Using Swift fallback.")
        case .failure(let error):
            err("WARNING: Failed to run ripgrep: \(error). Using Swift fallback.")
        }
    } else if !isRipgrepAvailable() {
        warnRipgrepNotAvailable()
    }

    if let rgOutput {
        forEachLine(Array(String(decoding: rgOutput.stdout, as: UTF8.self).utf8)) { _, line in
            if matches.count >= limit { return false }
            if let (path, number, record) = parseRgLine(line), let hit = scan.consider(path, number, record) {
                matches.append(hit)
            }
            return true
        }
        return matches
    }

    let files = findJsonlFiles(sessionsDir, excludeSubagents: false, excludeDeleted: false)
        .sorted { pathLess($1, $0) }
    for path in files {
        guard let bytes = readFile(path) else { continue }
        var stop = false
        forEachLine(bytes) { index, line in
            if matches.count >= limit { stop = true; return false }
            if let record = JSON.parse(line), let hit = scan.consider(path, index + 1, record) {
                matches.append(hit)
            }
            return true
        }
        if stop { break }
    }
    return matches
}

// ─── Obsidian ───────────────────────────────────────────────────────

private func findMarkdownFiles(_ base: String) -> [String] {
    var files: [String] = []
    func walk(_ dir: String) {
        for (path, type) in readDirWithTypes(dir) ?? [] {
            switch type {
            case .directory:
                if pathFileName(path)?.hasPrefix(".") == true { continue }
                walk(path)
            case .file where pathExtension(path) == "md":
                files.append(path)
            default:
                continue
            }
        }
    }
    walk(base)
    return files
}

func searchObsidian(_ query: String, limit: Int, base: String) -> [ObsidianMatch] {
    let terms = lowercasedTerms(query)
    var matches: [ObsidianMatch] = []
    var perFile: [String: Int] = [:]

    if isRipgrepAvailable() {
        let args = ["--no-heading", "--line-number", "--ignore-case", "--glob", "*.md",
                    "--glob", "!.obsidian/**", "--glob", "!.git/**", "--glob", "!.trash/**", query, base]
        switch runRipgrep(args) {
        case .success(let output):
            if output.code != 0 && output.code != 1 {
                err("WARNING: ripgrep returned unexpected exit code: \(output.code.map { "Some(\($0))" } ?? "None")")
            }
            forEachLine(Array(String(decoding: output.stdout, as: UTF8.self).utf8)) { _, line in
                if matches.count >= limit { return false }
                guard let (path, digits, text) = splitRgLine(line) else { return true }
                let number = parseUsize(digits) ?? 0
                let content = String(decoding: text, as: UTF8.self)
                let count = perFile[path, default: 0]
                if count >= maxMatchesPerSession { return true }
                if !matchesAllTerms(content.lowercased(), terms) { return true }
                matches.append(ObsidianMatch(
                    filePath: path, fileName: pathStem(path) ?? "",
                    snippet: getSnippet(content, query, 80), lineNumber: number
                ))
                perFile[path] = count + 1
                return true
            }
            return matches
        case .failure(let error):
            err("WARNING: Failed to run ripgrep: \(error). Using Swift fallback.")
        }
    } else {
        warnRipgrepNotAvailable()
    }

    for path in findMarkdownFiles(forwardSlashes(base)) {
        guard let bytes = readFile(path) else { continue }
        var stop = false
        forEachLine(bytes) { index, raw in
            if matches.count >= limit { stop = true; return false }
            guard let line = utf8(raw) else { return true }
            if perFile[path, default: 0] >= maxMatchesPerSession { return false }
            if !matchesAllTerms(line.lowercased(), terms) { return true }
            matches.append(ObsidianMatch(
                filePath: path, fileName: pathStem(path) ?? "",
                snippet: getSnippet(line, query, 80), lineNumber: index + 1
            ))
            perFile[path, default: 0] += 1
            return true
        }
        if stop { break }
    }
    return matches
}
