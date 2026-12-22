// Claude Code stores a session's user-assigned title as `custom-title`
// records in its transcript; results show the last one as `Label:`.

import Foundation
import Testing

@Suite("Custom titles")
struct CustomTitleTests {
    static let projectDir = "-home-user-projects-zephyr"

    static func indexEntry(_ sessionId: String, _ summary: String, _ modified: String) -> [String: Any] {
        [
            "sessionId": sessionId,
            "firstPrompt": "zephyr widget",
            "summary": summary,
            "messageCount": 2,
            "created": modified,
            "modified": modified,
            "gitBranch": "main",
            "projectPath": "/home/user/projects/zephyr",
        ]
    }

    /// A fake `$HOME/.claude/projects/<project>/` with an index and the given
    /// transcripts copied from fixtures
    static func fakeHome(_ entries: [[String: Any]], _ sessions: [(id: String, fixture: String)]) throws -> TempDir {
        let home = try TempDir()
        let project = home.join(".claude/projects/\(projectDir)")
        try makeDirs(project)
        try write(join(project, "sessions-index.json"),
                  json(["originalPath": "/home/user/projects/zephyr", "entries": entries] as [String: Any]))
        for session in sessions {
            try copy(join(fixturesDir, session.fixture), join(project, "\(session.id).jsonl"))
        }
        return home
    }

    static func defaultHome() throws -> TempDir {
        try fakeHome(
            [
                indexEntry("titled-session", "Zephyr widget setup", "2026-03-01T09:00:30Z"),
                indexEntry("untitled-session", "Zephyr widget teardown", "2026-03-02T09:00:30Z"),
            ],
            [
                ("titled-session", "custom-title-session.jsonl"),
                ("untitled-session", "untitled-session.jsonl"),
            ]
        )
    }

    static func search(_ home: TempDir, _ args: [String], path: String? = nil,
                       sourceLocation: SourceLocation = #_sourceLocation) throws -> String {
        var env: [String: String?] = ["HOME": home.path]
        if let path { env["PATH"] = path }
        return try runOK(args, env: env, sourceLocation: sourceLocation)
    }

    /// The `Label:` line printed directly under the result whose header
    /// contains `header`; fails if no such result was printed, so nil always
    /// means "no label"
    static func label(_ stdout: String, _ header: String,
                      sourceLocation: SourceLocation = #_sourceLocation) throws -> String? {
        let all = lines(stdout)
        let start = try #require(all.firstIndex { $0.contains(header) },
                                 "no result \(header) in: \(stdout)", sourceLocation: sourceLocation)
        guard start + 1 < all.count else { return nil }
        let next = trimmed(all[start + 1])
        guard next.hasPrefix("Label:") else { return nil }
        return trimmed(String(next.dropFirst("Label:".count)))
    }

    @Test func indexSearchShowsLastCustomTitle() throws {
        let home = try Self.defaultHome()
        let stdout = try Self.search(home, ["zephyr", "widget"])

        #expect(stdout.contains("2 matches found"), "got: \(stdout)")
        #expect(try Self.label(stdout, "Zephyr widget setup") == "Final title", "got: \(stdout)")
        #expect(try Self.label(stdout, "Zephyr widget teardown") == nil)
        #expect(!stdout.contains("First title"))
        #expect(!stdout.contains("Decoy title"))
    }

    @Test func deepSearchShowsLastCustomTitle() throws {
        let home = try Self.defaultHome()
        let stdout = try Self.search(home, ["--deep", "configured"])

        #expect(stdout.contains("1 matches found"), "got: \(stdout)")
        #expect(try Self.label(stdout, "Zephyr widget setup") == "Final title", "got: \(stdout)")
        #expect(!stdout.contains("First title"))
        #expect(!stdout.contains("Decoy title"))
    }

    @Test func indexSearchIgnoresSessionIdOutsideProjectDir() throws {
        let home = try Self.fakeHome(
            [Self.indexEntry("../-other-project/titled-session", "Zephyr widget setup", "2026-03-01T09:00:30Z")],
            []
        )
        let other = home.join(".claude/projects/-other-project")
        try makeDirs(other)
        try copy(join(fixturesDir, "custom-title-session.jsonl"), join(other, "titled-session.jsonl"))

        let stdout = try Self.search(home, ["zephyr", "widget"])

        #expect(try Self.label(stdout, "Zephyr widget setup") == nil)
    }

    @Test func customTitleSurvivesInvalidUTF8Line() throws {
        let home = try Self.defaultHome()
        let transcript = home.join(".claude/projects/\(Self.projectDir)/titled-session.jsonl")
        var bytes = Array("{\"type\":\"user\",\"text\":\"".utf8) + [0xFF, 0xFE] + Array("\"}\n".utf8)
        bytes += try Data(contentsOf: URL(fileURLWithPath: transcript))
        try write(transcript, bytes: bytes)

        let stdout = try Self.search(home, ["zephyr", "widget"])

        #expect(try Self.label(stdout, "Zephyr widget setup") == "Final title", "got: \(stdout)")
    }

    /// An empty PATH hides ripgrep, forcing the built-in deep search
    @Test func deepSearchBuiltInShowsLastCustomTitle() throws {
        let home = try Self.defaultHome()
        let emptyPath = try TempDir()
        let stdout = try Self.search(home, ["--deep", "configured"], path: emptyPath.path)

        #expect(stdout.contains("1 matches found"), "got: \(stdout)")
        #expect(try Self.label(stdout, "Zephyr widget setup") == "Final title", "got: \(stdout)")
    }

    @Test func deepSearchSessionWithoutTitleHasNoLabel() throws {
        let home = try Self.defaultHome()
        let stdout = try Self.search(home, ["--deep", "torn", "down"])

        #expect(stdout.contains("1 matches found"), "got: \(stdout)")
        #expect(try Self.label(stdout, "Zephyr widget teardown") == nil)
        #expect(!stdout.contains("Label:"), "got: \(stdout)")
    }

    #if !os(Windows)  // no mkfifo
    /// Index mode must only open transcripts for the results it displays.
    /// The undisplayed session's transcript is a FIFO with no writer, so
    /// opening it would block the binary forever.
    @Test func indexSearchDoesNotReadUndisplayedTranscripts() throws {
        let home = try Self.fakeHome(
            [
                Self.indexEntry("titled-session", "Zephyr widget setup", "2026-03-02T09:00:30Z"),
                Self.indexEntry("fifo-session", "Zephyr widget setup", "2026-03-01T09:00:30Z"),
            ],
            [("titled-session", "custom-title-session.jsonl")]
        )
        let fifo = home.join(".claude/projects/\(Self.projectDir)/fifo-session.jsonl")
        try #require(mkfifo(fifo, 0o644) == 0, "mkfifo failed")

        let scratch = try TempDir()
        let outPath = scratch.join("stdout")
        FileManager.default.createFile(atPath: outPath, contents: nil)
        let out = try FileHandle(forWritingTo: URL(fileURLWithPath: outPath))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)
        process.arguments = ["--limit", "1", "zephyr", "widget"]
        process.environment = environment(["HOME": home.path])
        process.standardOutput = out
        try process.run()

        let deadline = Date().addingTimeInterval(10)
        while process.isRunning {
            if Date() > deadline {
                process.terminate()
                Issue.record("index search blocked opening an undisplayed transcript")
                return
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        try out.close()

        let stdout = try read(outPath)
        #expect(stdout.contains("showing top 1"), "got: \(stdout)")
        #expect(try Self.label(stdout, "Zephyr widget setup") == "Final title", "got: \(stdout)")
    }
    #endif
}
