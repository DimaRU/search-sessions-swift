// Help text, argument errors, date flags and Obsidian mode, run against the
// test process's own environment, as a user would.

import Foundation
import Testing

@Suite("Command line")
struct CLITests {
    @Test func helpFlag() throws {
        let stdout = try run(["--help"]).stdout

        #expect(stdout.contains("Search Claude Code"))
        #expect(stdout.contains("--openclaw"))
        #expect(stdout.contains("--deep"))
        #expect(stdout.contains("--limit"))
    }

    @Test func emptyQueryError() throws {
        let stderr = try run([]).stderr

        #expect(stderr.contains("No search query provided") || stderr.contains("error"), "\(stderr)")
    }

    @Test func missingDirectoryError() throws {
        // Fails where ~/.claude/projects does not exist, as in CI
        let output = try run(["test", "query"])

        // Either finds results or explains the missing directory
        #expect(output.stdout.contains("matches found")
                || output.stderr.contains("not found")
                || output.stderr.contains("ERROR"), "\(output)")
    }
}

@Suite("Date range flags")
struct DateRangeTests {
    @Test func helpShowsDateFlags() throws {
        let stdout = try run(["--help"]).stdout

        #expect(stdout.contains("--since"), "Help should mention --since")
        #expect(stdout.contains("--until"), "Help should mention --until")
        #expect(stdout.contains("--date"), "Help should mention --date")
    }

    @Test func invalidDateError() throws {
        let stderr = try run(["test", "--since", "not-a-date"]).stderr

        #expect(stderr.contains("Cannot parse date"), "Should show parse error, got: \(stderr)")
    }

    /// A valid date must not fail to parse (the run may still fail on a
    /// missing sessions directory, which is fine)
    @Test(arguments: [
        ["--date", "2026-02-01"],
        ["--since", "yesterday"],
        ["--since", "3 days ago"],
        ["--since", "last week"],
    ])
    func dateIsAccepted(_ flag: [String]) throws {
        let stderr = try run(["test"] + flag).stderr

        #expect(!stderr.contains("Cannot parse date"), "\(flag) should be accepted, got: \(stderr)")
    }
}

@Suite("Obsidian mode")
struct ObsidianTests {
    static let vault = join(fixturesDir, "obsidian-vault")

    @Test func helpShowsObsidianFlag() throws {
        #expect(try run(["--help"]).stdout.contains("--obsidian"), "Help should mention --obsidian flag")
    }

    @Test func obsidianSearchFindsResults() throws {
        let stdout = try run(["--obsidian", Self.vault, "authentication"]).stdout

        #expect(stdout.contains("OBSIDIAN SEARCH"), "Should show Obsidian search header, got: \(stdout)")
        #expect(stdout.contains("matches found"), "Should find matches, got: \(stdout)")
    }

    @Test func obsidianSearchAndSemantics() throws {
        // Both terms must match, as they do in Projects.md
        let stdout = try run(["--obsidian", Self.vault, "Kubernetes", "RBAC"]).stdout

        #expect(stdout.contains("matches found"), "Should find AND matches, got: \(stdout)")
    }

    @Test func obsidianMissingVaultError() throws {
        let stderr = try run(["--obsidian", "/nonexistent/vault", "test"]).stderr

        #expect(stderr.contains("not found") || stderr.contains("ERROR"),
                "Should show error for missing vault, got: \(stderr)")
    }

    @Test func obsidianFileInsteadOfDirectoryError() throws {
        let stderr = try run(["--obsidian", join(Self.vault, "Daily Notes.md"), "test"]).stderr

        #expect(stderr.contains("not a directory") || stderr.contains("ERROR"),
                "Should show error for file instead of directory, got: \(stderr)")
    }
}
