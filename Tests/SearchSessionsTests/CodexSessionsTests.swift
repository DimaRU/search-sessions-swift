// Codex keeps one rollout file per thread under <CODEX_HOME>/sessions/YYYY/MM/DD,
// split across accounts the same way Claude is (~/.codex, ~/.codex-work).

import Foundation
import Testing

@Suite("Codex sessions")
struct CodexSessionsTests {
    static let personal = "01a126af-0000-7000-8000-000000000001"
    static let work = "01a126af-0000-7000-8000-000000000002"
    static let older = "01a126af-0000-7000-8000-000000000003"
    static let subagent = "01a126af-0000-7000-8000-000000000004"

    static func message(_ ts: String, _ role: String, _ kind: String, _ texts: [String]) -> [String: Any] {
        [
            "timestamp": ts,
            "type": "response_item",
            "payload": [
                "type": "message",
                "role": role,
                "content": texts.map { ["type": kind, "text": $0] },
            ] as [String: Any],
        ]
    }

    /// Writes one rollout the way codex-tui 0.16x does: session_meta first,
    /// then harness-injected user items, the typed prompt, the reply, and the
    /// event_msg copy of the prompt that every turn also records.
    static func writeRollout(_ codexHome: String, day: String, id: String, cwd: String,
                             threadSource: String, prompt: String) throws {
        let dir = join(codexHome, "sessions/2026/10/\(day)")
        try makeDirs(dir)
        let ts = "2026-10-\(day)T10:00:00.000Z"
        let records: [[String: Any]] = [
            ["timestamp": ts, "type": "session_meta",
             "payload": ["id": id, "timestamp": ts, "cwd": cwd, "thread_source": threadSource,
                         "base_instructions": ["text": "zebrafish quokka"]] as [String: Any]],
            message(ts, "developer", "input_text", ["quokka developer text"]),
            message(ts, "user", "input_text", [
                "# AGENTS.md instructions\n<INSTRUCTIONS>quokka</INSTRUCTIONS>",
                "<environment_context>quokka</environment_context>",
                "<user_instructions>quokka</user_instructions>",
                "<skill>\n<name>quokka</name>\n</skill>",
                "<turn_aborted>quokka</turn_aborted>",
            ]),
            message(ts, "user", "input_text", [prompt]),
            message(ts, "assistant", "output_text", ["ok"]),
            ["timestamp": ts, "type": "event_msg",
             "payload": ["type": "user_message", "message": prompt]],
        ]
        let body = records.map { json($0) + "\n" }.joined()
        try write(join(dir, "rollout-2026-10-\(day)T10-00-00-\(id).jsonl"), body)
    }

    /// The personal root is a git repo ignoring everything, as ~/.codex is on
    /// a machine that versions its Codex config: ripgrep honours that
    /// .gitignore and skips every rollout unless told not to.
    static func fakeHome() throws -> TempDir {
        let home = try TempDir()
        let personalRoot = home.join(".codex")
        let workRoot = home.join(".codex-work")
        try makeDirs(join(personalRoot, ".git"))
        try write(join(personalRoot, ".gitignore"), "*\n")
        let zoo = home.join("dev/zoo")
        let platform = home.join("work/billing-api")

        try writeRollout(personalRoot, day: "10", id: personal, cwd: zoo, threadSource: "user",
                         prompt: "zebrafish migration personal")
        try writeRollout(personalRoot, day: "08", id: older, cwd: zoo, threadSource: "user",
                         prompt: "zebrafish migration older")
        try writeRollout(personalRoot, day: "10", id: subagent, cwd: zoo, threadSource: "subagent",
                         prompt: "zebrafish subagent")
        try writeRollout(workRoot, day: "09", id: work, cwd: platform, threadSource: "user",
                         prompt: "zebrafish migration work")
        try write(join(personalRoot, "session_index.jsonl"),
                  json(["id": personal, "thread_name": "Old name"]) + "\n"
                  + json(["id": personal, "thread_name": "Zebrafish thread"]) + "\n")
        return home
    }

    static func runCodex(_ home: String, _ args: [String], path: String? = nil,
                         sourceLocation: SourceLocation = #_sourceLocation) throws -> String {
        var env: [String: String?] = ["HOME": home, "CODEX_HOME": nil, "CLAUDE_CONFIG_DIR": nil]
        if let path { env["PATH"] = path }
        return try runOK(["--codex"] + args, env: env, sourceLocation: sourceLocation)
    }

    static func ids(_ stdout: String) throws -> [String] {
        try parseRows(stdout).map { try #require($0["session_id"] as? String) }
    }

    /// Session ids for `query` with ripgrep and with the built-in search
    static func idsBothWays(_ home: String, _ query: String) throws -> (withRg: [String], withoutRg: [String]) {
        let noRg = try TempDir()
        let args = [query, "--format", "jsonl"]
        return (try ids(runCodex(home, args)), try ids(runCodex(home, args, path: noRg.path)))
    }

    @Test func findsTypedPromptsInEveryCodexRootNewestFirst() throws {
        let home = try Self.fakeHome()
        let stdout = try Self.runCodex(home.path, ["zebrafish", "--format", "jsonl"])

        #expect(try Self.ids(stdout) == [Self.personal, Self.work, Self.older], "\(stdout)")
    }

    @Test func harnessInjectedAndDeveloperTextIsNotAHit() throws {
        let home = try Self.fakeHome()
        let stdout = try Self.runCodex(home.path, ["quokka", "--format", "jsonl"])

        #expect(stdout.isEmpty, "matched harness text:\n\(stdout)")
    }

    @Test func projectFilterMatchesTheSessionCwd() throws {
        let home = try Self.fakeHome()
        let stdout = try Self.runCodex(home.path, ["zebrafish", "--project", "billing-api", "--format", "jsonl"])

        #expect(try Self.ids(stdout) == [Self.work], "\(stdout)")
    }

    @Test func jsonlRowCarriesProvenanceAndThreadName() throws {
        let home = try Self.fakeHome()
        let stdout = try Self.runCodex(home.path, ["zebrafish", "--format", "jsonl", "--limit", "1"])
        let row = try #require(try parseRows(stdout).first, "\(stdout)")

        #expect(row["session_id"] as? String == Self.personal)
        #expect(row["message_type"] as? String == "user")
        #expect(row["record_line"] as? Int == 4)
        #expect(row["summary"] as? String == "Zebrafish thread")
        #expect((row["config_root"] as? String)?.hasSuffix("/.codex") == true)
        #expect((row["transcript_path"] as? String)?
            .hasSuffix("sessions/2026/10/10/rollout-2026-10-10T10-00-00-\(Self.personal).jsonl") == true)
    }

    @Test func resumeLineNamesCodexHomeOnlyForANonDefaultRoot() throws {
        let home = try Self.fakeHome()
        let stdout = try Self.runCodex(home.path, ["zebrafish"])

        #expect(stdout.contains("Resume:   cd ~/dev/zoo && codex resume \(Self.personal)"), "\(stdout)")
        #expect(stdout.contains(
            "Resume:   cd ~/work/billing-api && CODEX_HOME=$HOME/.codex-work codex resume \(Self.work)"), "\(stdout)")
    }

    @Test func codexHomeOutsideTheHomeNamingIsSearched() throws {
        let home = try TempDir()
        let custom = home.join("elsewhere")
        try Self.writeRollout(custom, day: "10", id: Self.personal, cwd: home.path, threadSource: "user",
                              prompt: "zebrafish custom")

        let output = try run(["--codex", "zebrafish", "--format", "jsonl"],
                             env: ["HOME": home.path, "CODEX_HOME": custom])

        #expect(try Self.ids(output.stdout) == [Self.personal], "\(output)")
    }

    @Test func builtInSearchReturnsWhatRipgrepReturns() throws {
        let home = try Self.fakeHome()

        let (withRg, withoutRg) = try Self.idsBothWays(home.path, "zebrafish")

        #expect(withoutRg == withRg)
    }

    @Test func queryWordsNeedNotBeAdjacent() throws {
        let home = try Self.fakeHome()

        // The prompt is "zebrafish migration personal"
        let (withRg, withoutRg) = try Self.idsBothWays(home.path, "zebrafish personal")

        #expect(withRg == [Self.personal])
        #expect(withoutRg == [Self.personal])
    }

    @Test func regexMetacharactersAreSearchedLiterally() throws {
        let home = try TempDir()
        try Self.writeRollout(home.join(".codex"), day: "10", id: Self.personal, cwd: home.path,
                              threadSource: "user", prompt: "why does foo( fail to parse")

        let (withRg, withoutRg) = try Self.idsBothWays(home.path, "foo(")

        #expect(withRg == [Self.personal])
        #expect(withoutRg == [Self.personal])
    }

    @Test func aNulByteDoesNotHideTheRestOfARollout() throws {
        let home = try TempDir()
        let codex = home.join(".codex")
        try Self.writeRollout(codex, day: "10", id: Self.personal, cwd: home.path, threadSource: "user",
                              prompt: "zebrafish")
        let path = join(codex, "sessions/2026/10/10/rollout-2026-10-10T10-00-00-\(Self.personal).jsonl")
        // A NUL ahead of the prompt makes ripgrep take the file for binary
        let text = try read(path)
        let newline = try #require(text.firstIndex(of: "\n"))
        let meta = text[..<newline], rest = text[text.index(after: newline)...]
        try write(path, "\(meta)\n{\"junk\":\"\u{0}\"}\n\(rest)")

        let (withRg, withoutRg) = try Self.idsBothWays(home.path, "zebrafish")

        #expect(withRg == [Self.personal])
        #expect(withoutRg == [Self.personal])
    }

    @Test func aTypedPromptThatStartsWithMarkupIsAHit() throws {
        let home = try TempDir()
        try Self.writeRollout(home.join(".codex"), day: "10", id: Self.personal, cwd: home.path,
                              threadSource: "user", prompt: "<div class=\"zebrafish\"> will not center")

        let stdout = try Self.runCodex(home.path, ["zebrafish", "--format", "jsonl"])

        #expect(try Self.ids(stdout) == [Self.personal], "\(stdout)")
    }

    @Test func sinceAndUntilBoundCodexHits() throws {
        let home = try Self.fakeHome()

        let since = try Self.runCodex(home.path, ["zebrafish", "--since", "2026-10-09", "--format", "jsonl"])
        let until = try Self.runCodex(home.path, ["zebrafish", "--until", "2026-10-09", "--format", "jsonl"])

        #expect(try Self.ids(since) == [Self.personal, Self.work], "\(since)")
        #expect(try Self.ids(until) == [Self.work, Self.older], "\(until)")
    }

    @Test func codexCannotBeCombinedWithObsidian() throws {
        let output = try run(["--codex", "--obsidian", "/tmp", "zebrafish"])

        #expect(output.exitedNormally && output.status == 2, "\(output)")
        #expect(output.stderr.contains("cannot be used with"), "\(output)")
    }
}
