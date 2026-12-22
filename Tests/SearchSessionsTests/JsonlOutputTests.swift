// `--format jsonl` is a public schema: each row names the mode that produced
// it (`kind`) and where its record lives, so a caller can open or resume it
// without searching again.

import Foundation
import Testing

@Suite("JSONL output")
struct JsonlOutputTests {
    static let personal = "11111111-1111-1111-1111-111111111111"
    static let work = "22222222-2222-2222-2222-222222222222"

    static func record(_ session: String, _ kind: String, uuid: String?, _ text: String) -> String {
        var record: [String: Any] = [
            "type": kind,
            "sessionId": session,
            "cwd": "/home/user/app",
            "timestamp": "2026-02-01T10:00:00Z",
            "message": ["role": kind, "content": [["type": "text", "text": text]]],
        ]
        if let uuid { record["uuid"] = uuid }
        return json(record) + "\n"
    }

    /// A personal session whose match is on line 3 with a uuid, and a work
    /// session whose matching record has no uuid
    static func fakeHome() throws -> TempDir {
        let home = try TempDir()
        let personalDir = home.join(".claude/projects/-home-user-app")
        try makeDirs(personalDir)
        try write(join(personalDir, "\(personal).jsonl"), [
            record(personal, "user", uuid: "u-1", "set up the tank"),
            record(personal, "assistant", uuid: "u-2", "the tank is ready"),
            record(personal, "user", uuid: "u-3", "zebrafish migration plan"),
        ].joined())
        let workDir = home.join(".claude-work/projects/-home-user-app")
        try makeDirs(workDir)
        try write(join(workDir, "\(work).jsonl"), record(work, "user", uuid: nil, "zebrafish migration at work"))
        return home
    }

    /// Run with `HOME=home`; `path` replaces PATH, so an empty directory
    /// hides ripgrep and forces the built-in search
    static func runRows(_ home: String, _ args: [String], path: String? = nil,
                        sourceLocation: SourceLocation = #_sourceLocation) throws -> [[String: Any]] {
        var env: [String: String?] = ["HOME": home, "CLAUDE_CONFIG_DIR": nil]
        if let path { env["PATH"] = path }
        let stdout = try runOK(args + ["--format", "jsonl"], env: env, sourceLocation: sourceLocation)
        return try parseRows(stdout)
    }

    static func row(_ rows: [[String: Any]], _ session: String,
                    sourceLocation: SourceLocation = #_sourceLocation) throws -> [String: Any] {
        try #require(rows.first { $0["session_id"] as? String == session },
                     "no row for \(session): \(rows)", sourceLocation: sourceLocation)
    }

    @Test func deepRowNamesTheExactRecordWithAndWithoutRipgrep() throws {
        let home = try Self.fakeHome()
        let noRg = try TempDir()
        let args = ["zebrafish", "--deep"]

        let withRg = try Self.runRows(home.path, args)
        let withoutRg = try Self.runRows(home.path, args, path: noRg.path)

        for rows in [withRg, withoutRg] {
            let row = try Self.row(rows, Self.personal)
            #expect(row["kind"] as? String == "deep")
            #expect(row["record_line"] as? Int == 3, "\(row)")
            #expect(row["record_uuid"] as? String == "u-3", "\(row)")
            #expect(row["message_type"] as? String == "user")
            #expect(row["transcript_path"] as? String
                    == home.join(".claude/projects/-home-user-app/\(Self.personal).jsonl"))
            #expect(row["config_root"] as? String == home.join(".claude"))
            #expect(row["sessions_root"] == nil, "\(row)")
        }
    }

    /// A home whose one session holds a tool result with `content`
    static func toolResultHome(_ content: Any) throws -> TempDir {
        let home = try TempDir()
        let dir = home.join(".claude/projects/-home-user-app")
        try makeDirs(dir)
        try write(join(dir, "\(personal).jsonl"), json([
            "type": "user",
            "sessionId": personal,
            "cwd": "/home/user/app",
            "timestamp": "2026-02-01T10:00:00Z",
            "message": ["role": "user", "content": [["type": "tool_result", "content": content]]],
        ] as [String: Any]) + "\n")
        return home
    }

    @Test func toolResultsAreSearchedAsTextNotJson() throws {
        let noRg = try TempDir()
        let text = "one\r\ntwo\nzebrafish \"quoted\" C:\\dir\\x"

        // Tool output is either a string or an array of blocks
        for content in [text, [["type": "text", "text": text]]] as [Any] {
            let home = try Self.toolResultHome(content)
            let hidden = try run(["zebrafish", "--deep"],
                                 env: ["HOME": home.path, "CLAUDE_CONFIG_DIR": nil, "PATH": noRg.path])
            try #require(hidden.stderr.contains("ripgrep (rg) not found"), "PATH must hide ripgrep: \(hidden)")

            for path in [nil, noRg.path] {
                let rows = try Self.runRows(home.path, ["zebrafish", "--deep"], path: path)
                #expect(try Self.row(rows, Self.personal)["snippet"] as? String == text)

                // A key of the block, not something the tool printed
                let keys = try Self.runRows(home.path, ["type", "--deep"], path: path)
                #expect(keys.isEmpty, "\(keys)")
            }

            // ripgrep reads the query as a regex over the raw JSON
            let backslash = try Self.runRows(home.path, ["C:\\dir", "--deep"], path: noRg.path)
            #expect(backslash.count == 1, "\(backslash)")

            let stdout = try runOK(["zebrafish", "--deep"], env: ["HOME": home.path, "CLAUDE_CONFIG_DIR": nil])
            #expect(stdout.contains("Snippet:  one two zebrafish \"quoted\" C:\\dir\\x\n"), "\(stdout)")
        }
    }

    @Test func deepRowNamesItsOwnConfigRootAndANullUuidWhenAbsent() throws {
        let home = try Self.fakeHome()
        let rows = try Self.runRows(home.path, ["zebrafish", "--deep"])

        let row = try Self.row(rows, Self.work)
        #expect(row["config_root"] as? String == home.join(".claude-work"))
        #expect(row["record_uuid"] is NSNull, "\(row)")
    }

    @Test func indexRowNamesItsConfigRootAndTranscriptAndKeepsTheFullPrompt() throws {
        let home = try Self.fakeHome()
        let prompt = "zebrafish " + String(repeating: "x", count: 300)
        let index: [String: Any] = [
            "originalPath": "/home/user/app",
            "entries": [[
                "sessionId": Self.work,
                "firstPrompt": prompt,
                "summary": "zebrafish plan",
                "messageCount": 1,
                "created": "2026-02-01T10:00:00Z",
                "modified": "2026-02-01T10:00:00Z",
                "projectPath": "/home/user/app",
            ]],
        ]
        try write(home.join(".claude-work/projects/-home-user-app/sessions-index.json"), json(index))

        let rows = try Self.runRows(home.path, ["zebrafish"])

        let row = try Self.row(rows, Self.work)
        #expect(row["kind"] as? String == "index")
        #expect(row["config_root"] as? String == home.join(".claude-work"))
        #expect(row["transcript_path"] as? String
                == home.join(".claude-work/projects/-home-user-app/\(Self.work).jsonl"))
        #expect(row["first_prompt"] as? String == prompt, "JSON output must not truncate")
        #expect(row["config_dir"] == nil, "\(row)")
    }

    @Test func openclawRowNamesItsSessionsRoot() throws {
        let home = try TempDir()
        let sessions = home.join(".openclaw/agents/main/sessions")
        try makeDirs(sessions)
        try copy(join(fixturesDir, "openclaw-session.jsonl"), join(sessions, "test-openclaw-1.jsonl"))

        let rows = try Self.runRows(home.path, ["configure", "--openclaw"])

        let row = try Self.row(rows, "test-openclaw-1")
        #expect(row["kind"] as? String == "openclaw")
        #expect(row["sessions_root"] as? String == sessions)
        #expect(row["config_root"] == nil, "\(row)")
        #expect(row["record_line"] as? Int == 2)
        #expect(row["record_uuid"] is NSNull, "\(row)")
    }

    @Test func obsidianRowNamesTheFileAndLine() throws {
        let home = try TempDir()
        let vault = join(fixturesDir, "obsidian-vault")

        let rows = try Self.runRows(home.path, ["RBAC", "--obsidian", vault])

        try #require(rows.count == 1, "\(rows)")
        #expect(rows[0]["kind"] as? String == "obsidian")
        #expect(rows[0]["file_path"] as? String == join(vault, "Projects.md"))
        #expect(rows[0]["line_number"] as? Int == 15)
    }

    @Test func aReaderClosingThePipeEarlyIsNotACrash() throws {
        let home = try Self.fakeHome()
        let scratch = try TempDir()
        let errPath = scratch.join("stderr")
        try write(errPath, "")
        let err = try FileHandle(forWritingTo: URL(fileURLWithPath: errPath))

        let pipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)
        process.arguments = ["zebrafish", "--deep", "--format", "jsonl"]
        process.environment = environment(["HOME": home.path, "CLAUDE_CONFIG_DIR": nil])
        process.standardOutput = pipe
        process.standardError = err
        try process.run()
        // Close the read end before the first row is written, like `| head -0`
        try pipe.fileHandleForReading.close()
        process.waitUntilExit()
        try err.close()

        let stderr = try read(errPath)
        #expect(process.terminationReason == .exit && process.terminationStatus == 0,
                "exit \(process.terminationStatus), stderr: \(stderr)")
        #expect(stderr.isEmpty, "\(stderr)")
    }
}
