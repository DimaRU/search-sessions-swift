// Claude Code splits transcripts across sibling config roots (~/.claude for
// personal, ~/.claude-work or another overlay for work accounts). Searching
// only ~/.claude returns nothing for the other accounts, which a user reads
// as "that conversation does not exist" rather than "I did not look there".

import Foundation
import Testing

@Suite("Multiple Claude config roots")
struct MultiConfigRootTests {
    static let personal = "11111111-1111-1111-1111-111111111111"
    static let work = "22222222-2222-2222-2222-222222222222"

    static func writeSession(_ root: String, _ project: String, _ session: String, _ text: String) throws {
        let dir = join(join(root, "projects"), project)
        try makeDirs(dir)
        // cwd encodes to the project dir name, so deep hits get a Resume line
        var name = Substring(project)
        while name.hasPrefix("-home-user-") { name = name.dropFirst("-home-user-".count) }
        let cwd = "/home/user/\(name)"
        let line = "{\"type\":\"user\",\"sessionId\":\"\(session)\","
            + "\"cwd\":\"\(cwd)\","
            + "\"timestamp\":\"2026-02-01T10:00:00Z\","
            + "\"message\":{\"role\":\"user\",\"content\":"
            + "[{\"type\":\"text\",\"text\":\"\(text)\"}]}}\n"
        try write(join(dir, "\(session).jsonl"), line)
    }

    /// A synthetic home with a personal and a work root
    static func fakeHome() throws -> TempDir {
        let home = try TempDir()
        try writeSession(home.join(".claude"), "-home-user-personal", personal,
                         "personal transcript about zebrafish migration")
        try writeSession(home.join(".claude-work"), "-home-user-work-api", work,
                         "work transcript about zebrafish migration")
        return home
    }

    static func search(_ home: TempDir, _ args: [String], configDir: String? = nil,
                       sourceLocation: SourceLocation = #_sourceLocation) throws -> String {
        try runOK(args, env: ["HOME": home.path, "CLAUDE_CONFIG_DIR": configDir],
                  sourceLocation: sourceLocation)
    }

    static func writeIndex(_ root: String, _ project: String, _ session: String, _ summary: String,
                           modified: String = "2026-02-01T10:00:00Z") throws {
        let dir = join(join(root, "projects"), project)
        try makeDirs(dir)
        let index: [String: Any] = [
            "originalPath": "/home/user/\(project)",
            "entries": [[
                "sessionId": session,
                "firstPrompt": summary,
                "summary": summary,
                "messageCount": 1,
                "created": modified,
                "modified": modified,
                "projectPath": "/home/user/\(project)",
            ]],
        ]
        try write(join(dir, "sessions-index.json"), json(index))
    }

    /// A live session copied to ~/.claude.bak with `cp -r`, plus one session
    /// only the backup has
    static func homeWithStaleBackup(_ sharedText: String) throws -> TempDir {
        let home = try fakeHome()
        let shared = "88888888-8888-8888-8888-888888888888"
        for root in [".claude", ".claude.bak"] {
            try writeSession(home.join(root), "-home-user-shared", shared, sharedText)
        }
        try backdate(home.join(".claude/projects/-home-user-shared/\(shared).jsonl"))
        try writeSession(home.join(".claude.bak"), "-home-user-shared",
                         "99999999-9999-9999-9999-999999999999",
                         "only in the backup: zebrafish migration")
        return home
    }

    @Test func deepSearchReachesBothPersonalAndWorkRoots() throws {
        let home = try Self.fakeHome()
        let stdout = try Self.search(home, ["zebrafish", "--deep", "--limit", "10"])

        #expect(stdout.contains(Self.personal), "personal root missing from results:\n\(stdout)")
        #expect(stdout.contains(Self.work),
                "work root missing from results; searching only ~/.claude silently hides an entire account:\n\(stdout)")
    }

    @Test func aLowLimitDoesNotLetOneRootStarveTheOthers() throws {
        let home = try Self.fakeHome()
        // Give the first root more hits than the limit, so a plain
        // concatenation would fill --limit 2 from ~/.claude alone.
        for session in ["55555555-5555-5555-5555-555555555555", "66666666-6666-6666-6666-666666666666"] {
            try Self.writeSession(home.join(".claude"), "-home-user-personal", session,
                                  "another personal transcript about zebrafish migration")
        }
        let stdout = try Self.search(home, ["zebrafish", "--deep", "--limit", "2"])

        // Which personal session comes first depends on readdir order, so
        // only count them; the work root must get the other slot.
        let personal = [Self.personal, "55555555-5555-5555-5555-555555555555", "66666666-6666-6666-6666-666666666666"]
            .map { hits(stdout, $0) }
            .reduce(0, +)
        #expect(personal == 1 && hits(stdout, Self.work) == 1,
                "both roots should be represented at --limit 2:\n\(stdout)")
    }

    @Test func projectFilterMatchesAProjectThatExistsOnlyInTheWorkRoot() throws {
        let home = try Self.fakeHome()
        let stdout = try Self.search(home, ["zebrafish", "--deep", "--project", "work-api"])

        #expect(stdout.contains(Self.work),
                "--project must resolve across every root, not just the first:\n\(stdout)")
        #expect(!stdout.contains(Self.personal),
                "--project must still exclude non-matching projects; a root with no match must be skipped, not searched wholesale:\n\(stdout)")
    }

    @Test func aSymlinkedRootIsSearchedOnce() throws {
        let home = try Self.fakeHome()
        try FileManager.default.createSymbolicLink(
            atPath: home.join(".claude-current"), withDestinationPath: home.join(".claude"))

        let stdout = try Self.search(home, ["zebrafish", "--deep", "--limit", "10"])

        #expect(hits(stdout, Self.personal) == 1,
                "a symlinked alias of ~/.claude must not double its hits:\n\(stdout)")
    }

    @Test func aBackupRootDoesNotDuplicateSessions() throws {
        let home = try Self.fakeHome()
        let id = "33333333-3333-3333-3333-333333333333"
        for root in [".claude", ".claude.bak"] {
            try Self.writeSession(home.join(root), "-home-user-personal", id, "backed up transcript about axolotl")
            try Self.writeIndex(home.join(root), "-home-user-personal", id, "axolotl tank setup")
        }
        // An identical copy made with `cp -r` is newer than the original;
        // it must still defer to ~/.claude.
        try backdate(home.join(".claude/projects/-home-user-personal/\(id).jsonl"))

        for args in [["axolotl", "--limit", "10"], ["axolotl", "--deep", "--limit", "10"]] {
            let stdout = try Self.search(home, args)
            #expect(hits(stdout, id) == 1, "a session must be reported once across roots:\n\(stdout)")
            let resume = try resumeLine(stdout, id)
            #expect(!resume.contains("CLAUDE_CONFIG_DIR"), "the backup must not own the session, got: \(resume)")
        }
    }

    @Test func resumeCommandTargetsTheRootTheSessionCameFrom() throws {
        let home = try Self.fakeHome()
        try Self.writeIndex(home.join(".claude"), "-home-user-personal", Self.personal, "zebrafish migration plan")
        try Self.writeIndex(home.join(".claude-work"), "-home-user-work-api", Self.work, "zebrafish migration plan")

        for args in [["zebrafish", "--limit", "10"], ["zebrafish", "--deep", "--limit", "10"]] {
            let stdout = try Self.search(home, args)
            let personal = try resumeLine(stdout, Self.personal)
            #expect(personal.contains("&& claude -r ") && !personal.contains("CLAUDE_CONFIG_DIR"),
                    "the default root needs no override, got: \(personal)")
            #expect(try resumeLine(stdout, Self.work).contains("&& CLAUDE_CONFIG_DIR=$HOME/.claude-work claude -r "),
                    "a work-root session must resume with its own config dir:\n\(stdout)")
        }
    }

    @Test func claudeConfigDirOutsideHomeIsSearchedAndResumedWithoutOverride() throws {
        let home = try Self.fakeHome()
        let elsewhere = try TempDir()
        let ops = "44444444-4444-4444-4444-444444444444"
        try Self.writeSession(elsewhere.path, "-home-user-ops", ops, "ops transcript about zebrafish migration")

        let stdout = try Self.search(home, ["zebrafish", "--deep"], configDir: elsewhere.path)

        for id in [Self.personal, Self.work] {
            #expect(hits(stdout, id) == 1, "missing \(id):\n\(stdout)")
        }
        #expect(hits(stdout, ops) == 1, "CLAUDE_CONFIG_DIR outside $HOME must be searched:\n\(stdout)")
        let configured = try resumeLine(stdout, ops)
        #expect(!configured.contains("CLAUDE_CONFIG_DIR"), "claude already reads $CLAUDE_CONFIG_DIR, got: \(configured)")
        #expect(try resumeLine(stdout, Self.personal).contains("CLAUDE_CONFIG_DIR=$HOME/.claude claude -r "),
                "with CLAUDE_CONFIG_DIR set elsewhere, ~/.claude needs an override:\n\(stdout)")
    }

    @Test func claudeConfigDirPointingAtAHomeRootIsNotSearchedTwice() throws {
        let home = try Self.fakeHome()
        // Non-canonical spelling of ~/.claude-work
        let stdout = try Self.search(home, ["zebrafish", "--deep"],
                                     configDir: home.path + "/.claude/../.claude-work")

        #expect(hits(stdout, Self.work) == 1, "\(stdout)")
    }

    @Test func indexHitsAreRankedAcrossRootsNotGroupedByRoot() throws {
        let home = try Self.fakeHome()
        try Self.writeIndex(home.join(".claude"), "-home-user-personal", Self.personal,
                            "zebrafish migration plan", modified: "2026-02-01T10:00:00Z")
        try Self.writeIndex(home.join(".claude-work"), "-home-user-work-api", Self.work,
                            "zebrafish migration plan", modified: "2026-02-05T10:00:00Z")

        // Equal scores, so the newer work-root hit must outrank ~/.claude's
        let stdout = try Self.search(home, ["zebrafish", "--limit", "1"])

        #expect(stdout.contains("2 matches found"), "\(stdout)")
        #expect(hits(stdout, Self.work) == 1, "the newest hit should be shown first:\n\(stdout)")
    }

    @Test func projectFilterSearchesEveryMatchingWorktreeDir() throws {
        let home = try Self.fakeHome()
        let worktree = "77777777-7777-7777-7777-777777777777"
        try Self.writeSession(home.join(".claude-work"), "-home-user-work-api--claude-worktrees-feature-x",
                              worktree, "worktree transcript about zebrafish migration")

        let stdout = try Self.search(home, ["zebrafish", "--deep", "--project", "work-api"])

        for id in [Self.work, worktree] {
            #expect(hits(stdout, id) == 1, "missing \(id):\n\(stdout)")
        }
    }

    @Test func aStaleBackupDoesNotTakeOverALiveSession() throws {
        // ~/.claude-backup is searched before ~/.claude-work and holds only
        // the stale copy, so it reaches the session first whatever order the
        // files are read in. The live copy has grown since, but has the older
        // mtime, as after `cp -r`; the longer copy must still win.
        let home = try TempDir()
        let shared = "88888888-8888-8888-8888-888888888888"
        for root in [".claude-backup", ".claude-work"] {
            try Self.writeSession(home.join(root), "-home-user-shared", shared,
                                  "shared transcript about zebrafish migration")
            try Self.writeIndex(home.join(root), "-home-user-shared", shared, "zebrafish migration plan")
        }
        let live = home.join(".claude-work/projects/-home-user-shared/\(shared).jsonl")
        try write(live, try read(live) + "{\"type\":\"system\",\"content\":\"a later turn\"}\n")
        try backdate(live)

        for args in [["zebrafish", "--limit", "10"], ["zebrafish", "--deep", "--limit", "10"]] {
            let stdout = try Self.search(home, args)
            #expect(hits(stdout, shared) == 1, "\(stdout)")
            let resume = try resumeLine(stdout, shared)
            #expect(resume.contains("CLAUDE_CONFIG_DIR=$HOME/.claude-work claude -r "),
                    "the longer, live copy must own the session, got: \(resume)")
        }
    }

    @Test func staleBackupCopiesDoNotUseUpTheBackupRootsLimit() throws {
        let home = try Self.homeWithStaleBackup("shared transcript about zebrafish migration")
        let sharedFile = { (root: String) in
            home.join("\(root)/projects/-home-user-shared/88888888-8888-8888-8888-888888888888.jsonl")
        }
        // Two matching lines, so the stale copy alone could fill --limit 2
        for root in [".claude", ".claude.bak"] {
            let line = try read(sharedFile(root))
            try write(sharedFile(root), line + line)
        }
        try backdate(sharedFile(".claude"))

        let stdout = try Self.search(home, ["zebrafish", "--deep", "--project", "shared", "--limit", "2"])

        #expect(hits(stdout, "99999999-9999-9999-9999-999999999999") == 1,
                "the backup's own session must not be crowded out by its stale copy:\n\(stdout)")
    }

    @Test func resumeCommandQuotesAConfigDirWithASpace() throws {
        let home = try TempDir()
        let id = "12121212-1212-1212-1212-121212121212"
        try Self.writeSession(home.join(".claude work"), "-home-user-spaced", id,
                              "spaced transcript about zebrafish migration")

        let stdout = try Self.search(home, ["zebrafish", "--deep"])

        #expect(try resumeLine(stdout, id).contains("CLAUDE_CONFIG_DIR=$HOME/'.claude work' claude -r "), "\(stdout)")
    }

    @Test func aMatchOnlyInAShorterCopyIsStillShownAndResumesTheOwner() throws {
        // The copies diverged: only the shorter ~/.claude copy mentions the
        // query, the longer ~/.claude.bak copy doesn't. The match must not be
        // dropped just because the other root owns the session.
        let home = try TempDir()
        let id = "abababab-abab-abab-abab-abababababab"
        try Self.writeSession(home.join(".claude"), "-home-user-forked", id,
                              "forked transcript about zebrafish migration")
        try Self.writeSession(home.join(".claude.bak"), "-home-user-forked", id,
                              "a much longer transcript that went on to talk about something else")

        let stdout = try Self.search(home, ["zebrafish", "--deep"])

        #expect(hits(stdout, id) == 1, "\(stdout)")
        #expect(try resumeLine(stdout, id).contains("CLAUDE_CONFIG_DIR=$HOME/.claude.bak claude -r "),
                "resume must target the owning (longer) copy:\n\(stdout)")
    }

    @Test func anIndexHitFoundOnlyInABackupResumesTheLiveCopy() throws {
        // Only the backup's frozen index still mentions the query; the live
        // session has since moved on and grown.
        let home = try TempDir()
        let id = "cdcdcdcd-cdcd-cdcd-cdcd-cdcdcdcdcdcd"
        try Self.writeIndex(home.join(".claude.bak"), "-home-user-moved", id, "axolotl tank setup")
        try Self.writeSession(home.join(".claude.bak"), "-home-user-moved", id, "short")
        try Self.writeIndex(home.join(".claude"), "-home-user-moved", id, "aquarium lighting")
        try Self.writeSession(home.join(".claude"), "-home-user-moved", id, "a longer live transcript that kept going")

        let stdout = try Self.search(home, ["axolotl"])

        #expect(hits(stdout, id) == 1, "\(stdout)")
        let resume = try resumeLine(stdout, id)
        #expect(!resume.contains("CLAUDE_CONFIG_DIR"), "resume must continue the live ~/.claude copy, got: \(resume)")
    }

    @Test func aRelativeClaudeConfigDirIsSpelledOutInTheResumeCommand() throws {
        let home = try TempDir()
        let cwd = try TempDir()
        let id = "efefefef-efef-efef-efef-efefefefefef"
        try Self.writeSession(cwd.join("cfg"), "-home-user-rel", id, "relative transcript about zebrafish migration")

        let stdout = try runOK(["zebrafish", "--deep"],
                               env: ["HOME": home.path, "CLAUDE_CONFIG_DIR": "cfg"], cwd: cwd.path)

        // `cd` runs first, so a bare `cfg` would no longer resolve
        let resume = try resumeLine(stdout, id)
        let start = try #require(resume.range(of: "CLAUDE_CONFIG_DIR="), "\(resume)").upperBound
        let end = try #require(resume.range(of: " claude -r "), "\(resume)").lowerBound
        // Quoted when the path needs it, as a short Windows name (RUNNER~1) does
        let dir = resume[start..<end].trimmingCharacters(in: ["'"])
        #expect(dir != "cfg")
        // The binary may see its cwd under another name (/private/var on macOS)
        func resolved(_ path: String) -> String {
            URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        }
        #expect(resolved(dir) == resolved(cwd.join("cfg")), "\(stdout)")
    }

    @Test func resumeCommandQuotesAProjectDirWithASpace() throws {
        let home = try Self.fakeHome()
        let id = "3c3c3c3c-3c3c-3c3c-3c3c-3c3c3c3c3c3c"
        try Self.writeIndex(home.join(".claude"), "my app", id, "zebrafish migration plan")

        let stdout = try Self.search(home, ["zebrafish"])

        #expect(try resumeLine(stdout, id).hasPrefix("Resume:   cd '/home/user/my app' && claude -r "), "\(stdout)")
    }

    @Test func aStaleIndexEntryResumesTheRootThatHasTheTranscript() throws {
        // Only the backup's index lists the session; only ~/.claude still
        // has its transcript, so that is where claude can resume it.
        let home = try TempDir()
        let id = "5a5a5a5a-5a5a-5a5a-5a5a-5a5a5a5a5a5a"
        try Self.writeIndex(home.join(".claude.bak"), "-home-user-moved", id, "axolotl tank setup")
        try Self.writeSession(home.join(".claude"), "-home-user-moved", id, "the only transcript")

        let stdout = try Self.search(home, ["axolotl"])

        let resume = try resumeLine(stdout, id)
        #expect(!resume.contains("CLAUDE_CONFIG_DIR"),
                "resume must target the root holding the transcript, got: \(resume)")
    }

    @Test func resumeCommandKeepsABareHomeDirUnquoted() throws {
        let home = try TempDir()
        let id = "7e7e7e7e-7e7e-7e7e-7e7e-7e7e7e7e7e7e"
        let dir = home.join(".claude/projects/-home")
        try makeDirs(dir)
        var cwd = home.path
        #if os(Windows)
        cwd = cwd.replacingOccurrences(of: "/", with: "\\")  // as claude records it
        #endif
        let index: [String: Any] = [
            "originalPath": cwd,
            "entries": [[
                "sessionId": id,
                "firstPrompt": "zebrafish",
                "summary": "zebrafish migration plan",
                "messageCount": 1,
                "created": "2026-02-01T10:00:00Z",
                "modified": "2026-02-01T10:00:00Z",
                "projectPath": cwd,
            ]],
        ]
        try write(join(dir, "sessions-index.json"), json(index))

        let stdout = try Self.search(home, ["zebrafish"])

        #expect(try resumeLine(stdout, id).hasPrefix("Resume:   cd ~ && claude -r "), "\(stdout)")
    }

    @Test func manyShadowedCopiesDoNotStopABackupBeforeItsOwnSessions() throws {
        // Eight matching lines from sessions ~/.claude owns, more than the
        // backup may keep at --limit 2, plus one session only it has.
        let home = try TempDir()
        for n in 0..<4 {
            let id = String(repeating: String(n), count: 8) + "-0000-0000-0000-000000000000"
            for root in [".claude", ".claude.bak"] {
                try Self.writeSession(home.join(root), "-home-user-many", id, "zebrafish migration")
                let file = home.join("\(root)/projects/-home-user-many/\(id).jsonl")
                let line = try read(file)
                try write(file, line + line)
            }
        }
        try Self.writeSession(home.join(".claude.bak"), "-home-user-many",
                              "99999999-9999-9999-9999-999999999999", "only in the backup: zebrafish migration")

        let stdout = try Self.search(home, ["zebrafish", "--deep", "--limit", "2"])

        #expect(hits(stdout, "99999999-9999-9999-9999-999999999999") == 1, "\(stdout)")
    }

    @Test func anIndexHitFromABackupShowsTheOwnersCustomTitle() throws {
        let home = try TempDir()
        let id = "1e1e1e1e-1e1e-1e1e-1e1e-1e1e1e1e1e1e"
        try Self.writeIndex(home.join(".claude.bak"), "-home-user-titled", id, "axolotl tank setup")
        try Self.writeSession(home.join(".claude"), "-home-user-titled", id, "live transcript")
        let live = home.join(".claude/projects/-home-user-titled/\(id).jsonl")
        try write(live, try read(live)
            + "{\"type\":\"custom-title\",\"customTitle\":\"Live title\",\"sessionId\":\"\(id)\"}\n")

        let stdout = try Self.search(home, ["axolotl"])

        #expect(stdout.contains("Label:    Live title"), "\(stdout)")
    }

    @Test func resumeCommandQuotesAnOddSessionId() throws {
        let home = try TempDir()
        try Self.writeIndex(home.join(".claude"), "-home-user-odd", "odd;id", "zebrafish plan")

        let stdout = try Self.search(home, ["zebrafish"])

        #expect(stdout.contains("&& claude -r 'odd;id'"), "a session ID with shell syntax must be quoted:\n\(stdout)")
    }

    @Test func aNestedTranscriptCopyResumesTheLongerCopy() throws {
        // ~/.claude-backup is searched first, but ~/.claude-work's copy of
        // the nested transcript is longer, so it owns the session.
        let home = try TempDir()
        let id = "4d4d4d4d-4d4d-4d4d-4d4d-4d4d4d4d4d4d"
        for (root, extra) in [(".claude-backup", ""), (".claude-work", " and a later turn")] {
            let dir = home.join("\(root)/projects/-home-user-nested/archive")
            try makeDirs(dir)
            let line = "{\"type\":\"user\",\"sessionId\":\"\(id)\",\"cwd\":\"/home/user/nested\","
                + "\"timestamp\":\"2026-02-01T10:00:00Z\",\"message\":{\"role\":\"user\","
                + "\"content\":[{\"type\":\"text\",\"text\":\"zebrafish migration\(extra)\"}]}}\n"
            try write(join(dir, "\(id).jsonl"), line)
        }

        let stdout = try Self.search(home, ["zebrafish", "--deep"])

        #expect(try resumeLine(stdout, id).contains("CLAUDE_CONFIG_DIR=$HOME/.claude-work claude -r "), "\(stdout)")
    }
}
