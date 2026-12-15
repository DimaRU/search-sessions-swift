// Text and jsonl output.

private let separator = String(repeating: "=", count: 60)

private func printHeader(_ title: String, total: Int, limit: Int) {
    out()
    out(separator)
    out("  \(title)")
    out(total > limit ? "  \(total) matches found (showing top \(limit))" : "  \(total) matches found")
    out(separator)
    out()
}

func printIndexResults(_ matches: [IndexMatch], query: String, limit: Int) {
    printHeader("INDEX SEARCH: \"\(query)\"", total: matches.count, limit: limit)
    let displayed = matches.prefix(limit)
    if displayed.isEmpty {
        out("  No matches found in session metadata.")
        out("  Tip: Try --deep to search full message content.")
        out()
        return
    }
    for (i, m) in displayed.enumerated() {
        let projectShort = formatProjectPath(m.projectPath)
        out("  [\(i + 1)] \(m.summary.isEmpty ? "(no summary)" : m.summary)")
        if let title = m.customTitle { out("      Label:    \(title)") }
        out("      Project:  \(projectShort)")
        if !m.gitBranch.isEmpty { out("      Branch:   \(m.gitBranch)") }
        out("      Date:     \(formatDate(m.created))")
        out("      Messages: \(m.messageCount)")
        out("      Matched:  \(m.matchedField)")
        if !m.firstPrompt.isEmpty && m.matchedField != "firstPrompt" {
            let suffix = m.firstPrompt.utf8.count > 100 ? "..." : ""
            out("      Prompt:   \(truncate(m.firstPrompt, 100))\(suffix)")
        }
        out("      Session:  \(m.sessionId)")
        if !m.sessionId.isEmpty {
            out("      Resume:   " + resumeCommand(.claude, projectShort: projectShort, sessionId: m.sessionId, configDir: m.configDir))
        }
        out()
    }
    out(separator)
    out("  Tip: Use --deep to search inside message content.")
    out(separator)
    out()
}

func printDeepResults(_ matches: [DeepMatch], query: String, limit: Int, source: Source) {
    let sourceName = switch source {
    case .claudeCode: "CLAUDE CODE"
    case .codex: "CODEX"
    case .openClaw: "OPENCLAW"
    }
    printHeader("DEEP SEARCH (\(sourceName)): \"\(query)\"", total: matches.count, limit: limit)
    let displayed = matches.prefix(limit)
    if displayed.isEmpty {
        out("  No matches found in session message content.")
        out()
        return
    }
    for (i, m) in displayed.enumerated() {
        let projectShort = formatProjectPath(m.projectPath)
        let role = m.messageType == "user" ? "USER" : "ASST"
        let label: String
        if let summary = m.summary, !summary.isEmpty {
            label = summary
        } else if let prompt = m.firstPrompt, !prompt.isEmpty {
            label = truncate(prompt, 120)
        } else {
            label = "(no summary)"
        }
        out("  [\(i + 1)] [\(role)] \(label)")
        if let title = m.customTitle { out("      Label:    \(title)") }
        out("      Project:  \(projectShort)")
        out("      Date:     \(formatDate(m.timestamp))")
        out("      Snippet:  \(splitWhitespace(m.snippet).joined(separator: " "))")
        out("      Session:  \(m.sessionId)")
        if let harness = source.harness, m.projectPath != "unknown", !m.sessionId.isEmpty {
            out("      Resume:   " + resumeCommand(harness, projectShort: projectShort, sessionId: m.sessionId, configDir: m.configDir))
        }
        out()
    }
    out(separator)
    out()
}

func printObsidianResults(_ matches: [ObsidianMatch], query: String, limit: Int, vaultPath: String) {
    printHeader("OBSIDIAN SEARCH (\(pathFileName(vaultPath) ?? "")): \"\(query)\"", total: matches.count, limit: limit)
    let displayed = matches.prefix(limit)
    if displayed.isEmpty {
        out("  No matches found in vault.")
        out()
        return
    }
    for (i, m) in displayed.enumerated() {
        out("  [\(i + 1)] \(m.fileName)")
        out("      File:     \(formatProjectPath(m.filePath))")
        out("      Line:     \(m.lineNumber)")
        out("      Snippet:  \(splitWhitespace(m.snippet).joined(separator: " "))")
        out()
    }
    out(separator)
    out()
}

/// One `--format jsonl` row per result: `kind` first, then the result's
/// fields in declaration order, as serde's flatten writes them
func printJsonl(_ kind: String, _ rows: [[(String, JSON)]], limit: Int) {
    for fields in rows.prefix(limit) {
        var line: [UInt8] = []
        line.append(UInt8(ascii: "{"))
        writeJSONString("kind", to: &line)
        line.append(UInt8(ascii: ":"))
        writeJSONString(kind, to: &line)
        for (key, value) in fields {
            line.append(UInt8(ascii: ","))
            writeJSONString(key, to: &line)
            line.append(UInt8(ascii: ":"))
            value.write(to: &line)
        }
        line.append(UInt8(ascii: "}"))
        out(String(decoding: line, as: UTF8.self))
    }
}
