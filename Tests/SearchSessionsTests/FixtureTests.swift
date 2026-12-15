// Checks that the fixtures still hold the shapes and words the end-to-end
// tests rely on.

import Foundation
import Testing

private func fixture(_ name: String) throws -> String {
    try read(join(fixturesDir, name))
}

private func object(_ line: String) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
}

@Suite("Fixtures")
struct FixtureTests {
    @Test func sessionsIndexParsing() throws {
        let parsed = try object(fixture("sessions-index.json"))
        let entries = try #require(parsed["entries"] as? [[String: Any]])

        #expect(entries.count == 2)
        #expect(entries[0]["sessionId"] as? String == "test-session-1")
        #expect(entries[0]["summary"] as? String == "Discussing Kubernetes RBAC configuration")
    }

    @Test func claudeSessionFormat() throws {
        let lines = lines(try fixture("claude-session.jsonl"))
        #expect(lines.count == 5)

        #expect(try object(lines[0])["type"] as? String == "summary")
        let user = try object(lines[1])
        #expect(user["type"] as? String == "user")
        #expect(user["sessionId"] as? String == "test-session-1")
        #expect(try object(lines[2])["type"] as? String == "assistant")
    }

    @Test func claudeMessageContentExtraction() throws {
        let user = try object(lines(try fixture("claude-session.jsonl"))[1])
        let message = try #require(user["message"] as? [String: Any])
        let content = try #require(message["content"] as? [[String: Any]], "Content should be array")

        #expect(content.count == 1)
        #expect(content[0]["type"] as? String == "text")
        #expect((content[0]["text"] as? String)?.contains("RBAC") == true)
    }

    @Test func openclawSessionFormat() throws {
        let lines = lines(try fixture("openclaw-session.jsonl"))
        #expect(lines.count == 5)

        let header = try object(lines[0])
        #expect(header["type"] as? String == "session")
        #expect(header["id"] as? String == "test-openclaw-1")
        #expect(header["cwd"] as? String == "/home/user/projects/myapp")

        let message = try object(lines[1])
        #expect(message["type"] as? String == "message")
        #expect((message["message"] as? [String: Any])?["role"] as? String == "user")
    }

    @Test func openclawMessageContentExtraction() throws {
        let message = try #require(try object(lines(try fixture("openclaw-session.jsonl"))[1])["message"]
            as? [String: Any])

        #expect(message["role"] as? String == "user")
        let content = try #require(message["content"] as? [[String: Any]], "Content should be array")
        #expect((content[0]["text"] as? String)?.contains("security audit") == true)
    }

    @Test func andSemanticsInFixtures() throws {
        let claude = try fixture("claude-session.jsonl")
        let openclaw = try fixture("openclaw-session.jsonl")

        #expect(claude.contains("Kubernetes") && claude.contains("RBAC"))
        #expect(openclaw.contains("security") && openclaw.contains("audit"))
    }

    @Test func obsidianVaultFixtureExists() {
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: join(fixturesDir, "obsidian-vault"), isDirectory: &isDirectory))
        #expect(isDirectory.boolValue, "Obsidian vault should be a directory")
    }

    @Test func obsidianVaultHasMarkdownFiles() {
        let vault = join(fixturesDir, "obsidian-vault")
        #expect(FileManager.default.fileExists(atPath: join(vault, "Daily Notes.md")))
        #expect(FileManager.default.fileExists(atPath: join(vault, "Projects.md")))
    }

    @Test func obsidianVaultContent() throws {
        let daily = try fixture("obsidian-vault/Daily Notes.md")
        let projects = try fixture("obsidian-vault/Projects.md")

        for word in ["authentication", "OAuth2", "Kubernetes", "Redis"] {
            #expect(daily.contains(word), "Daily Notes.md should mention \(word)")
        }
        #expect(projects.contains("Obsidian"))
        #expect(projects.contains("RBAC"))
    }
}
