// Helpers shared by the end-to-end tests: each test lays out a fake home in
// a temporary directory and runs the built `search-sessions` binary on it.

import Foundation
import Testing
#if os(Windows)
import WinSDK
#endif

/// Tests/Fixtures
let fixturesDir: String = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("Fixtures")
    .path

/// The binary under test: $SEARCH_SESSIONS_BIN, else the one `swift test`
/// built into the same products directory as this test bundle
let binaryPath: String = {
    if let path = ProcessInfo.processInfo.environment["SEARCH_SESSIONS_BIN"], !path.isEmpty {
        return path
    }
    #if os(Windows)
    // #dsohandle is the module's base address, which is what an HMODULE is.
    // The test module sits in the products directory, next to the binary.
    let module = HMODULE(mutating: #dsohandle.assumingMemoryBound(to: HINSTANCE__.self))
    var buffer = [WCHAR](repeating: 0, count: 32_768)
    let length = Int(GetModuleFileNameW(module, &buffer, DWORD(buffer.count)))
    guard length > 0, length < buffer.count else {
        fatalError("cannot locate the test module; set SEARCH_SESSIONS_BIN")
    }
    return URL(fileURLWithPath: String(decoding: buffer[..<length], as: UTF16.self))
        .deletingLastPathComponent().appendingPathComponent("search-sessions.exe").path
    #else
    // The file this code was loaded from: .../debug/<package>PackageTests.xctest
    // (a bundle on macOS, an executable on Linux). Swift Testing runs it from
    // a helper process, so neither Bundle.main nor Bundle.allBundles names it.
    var info = Dl_info()
    guard dladdr(#dsohandle, &info) != 0, let file = info.dli_fname else {
        fatalError("cannot locate the test bundle; set SEARCH_SESSIONS_BIN")
    }
    var url = URL(fileURLWithPath: String(cString: file))
    while url.path != "/" && url.pathExtension != "xctest" {
        url.deleteLastPathComponent()
    }
    guard url.pathExtension == "xctest" else {
        fatalError("test bundle \(String(cString: file)) is not inside an .xctest; set SEARCH_SESSIONS_BIN")
    }
    return url.deletingLastPathComponent().appendingPathComponent("search-sessions").path
    #endif
}()

// ─── Temporary directories ──────────────────────────────────────────

/// A directory removed when the value goes away
final class TempDir: Sendable {
    let path: String

    init() throws {
        var temporary = NSTemporaryDirectory()
        #if os(Windows)
        // The program prints paths with forward slashes
        temporary = temporary.replacingOccurrences(of: "\\", with: "/")
        #endif
        path = (temporary as NSString)
            .appendingPathComponent("search-sessions-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(atPath: path)
    }

    func join(_ relative: String) -> String {
        (path as NSString).appendingPathComponent(relative)
    }
}

func join(_ base: String, _ relative: String) -> String {
    (base as NSString).appendingPathComponent(relative)
}

func makeDirs(_ path: String) throws {
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
}

func write(_ path: String, _ text: String) throws {
    try Data(text.utf8).write(to: URL(fileURLWithPath: path))
}

func write(_ path: String, bytes: [UInt8]) throws {
    try Data(bytes).write(to: URL(fileURLWithPath: path))
}

func read(_ path: String) throws -> String {
    try String(contentsOfFile: path, encoding: .utf8)
}

func copy(_ from: String, _ to: String) throws {
    try FileManager.default.copyItem(atPath: from, toPath: to)
}

/// Make a transcript older than its copies, the way `cp -r` (without -p)
/// leaves the original behind the backup it made
func backdate(_ path: String) throws {
    try FileManager.default.setAttributes(
        [.modificationDate: Date().addingTimeInterval(-86_400)], ofItemAtPath: path)
}

/// Compact JSON with sorted keys and unescaped slashes, like serde_json's
/// `to_string`
func json(_ object: Any) -> String {
    let data = try! JSONSerialization.data(
        withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
    return String(decoding: data, as: UTF8.self)
}

func parseRows(_ stdout: String) throws -> [[String: Any]] {
    try lines(stdout).map { line in
        let object = try JSONSerialization.jsonObject(with: Data(line.utf8))
        return try #require(object as? [String: Any], "each line must be one JSON object: \(line)")
    }
}

/// str::lines: no empty line after a trailing newline
func lines(_ text: String) -> [String] {
    var result = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    if result.last == "" { result.removeLast() }
    return result
}

func trimmed(_ s: String) -> String {
    s.trimmingCharacters(in: .whitespaces)
}

// ─── Running the binary ─────────────────────────────────────────────

struct Output: CustomStringConvertible {
    var status: Int32
    var exitedNormally: Bool
    var stdout: String
    var stderr: String

    var success: Bool { exitedNormally && status == 0 }

    var description: String {
        "exit \(exitedNormally ? "\(status)" : "signal \(status)")\n--- stdout\n\(stdout)\n--- stderr\n\(stderr)"
    }
}

#if os(Windows)
private let pathDirsWithoutRipgrep: [String] = {
    let path = ProcessInfo.processInfo.environment
        .first { $0.key.caseInsensitiveCompare("PATH") == .orderedSame }?.value ?? ""
    return path.split(separator: ";").map(String.init).filter {
        !FileManager.default.fileExists(atPath: $0 + "\\rg.exe")
    }
}()
#endif

/// The environment for a run: the test's own, with `changes` applied; a nil
/// value removes the variable
func environment(_ changes: [String: String?]) -> [String: String] {
    var env = ProcessInfo.processInfo.environment
    for (key, value) in changes {
        #if os(Windows)
        // Names are case-insensitive: setting PATH must replace `Path`
        for name in env.keys where name.caseInsensitiveCompare(key) == .orderedSame {
            env[name] = nil
        }
        // Tests replace PATH to hide ripgrep, but the Swift runtime DLLs are
        // found through it too, so keep the directories without rg.exe
        if key == "PATH", let value {
            env[key] = ([value] + pathDirsWithoutRipgrep).joined(separator: ";")
            continue
        }
        #endif
        env[key] = value
    }
    return env
}

/// Command::output: stdin closed, stdout and stderr captured. Output goes to
/// files rather than pipes, so a chatty stderr cannot stall the child.
func run(_ args: [String], env changes: [String: String?] = [:], cwd: String? = nil) throws -> Output {
    let scratch = try TempDir()
    let outPath = scratch.join("stdout"), errPath = scratch.join("stderr")
    FileManager.default.createFile(atPath: outPath, contents: nil)
    FileManager.default.createFile(atPath: errPath, contents: nil)
    let out = try FileHandle(forWritingTo: URL(fileURLWithPath: outPath))
    let err = try FileHandle(forWritingTo: URL(fileURLWithPath: errPath))

    let process = Process()
    process.executableURL = URL(fileURLWithPath: binaryPath)
    process.arguments = args
    process.environment = environment(changes)
    if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = out
    process.standardError = err
    try process.run()
    process.waitUntilExit()
    try out.close()
    try err.close()

    return Output(
        status: process.terminationStatus,
        exitedNormally: process.terminationReason == .exit,
        stdout: String(decoding: try Data(contentsOf: URL(fileURLWithPath: outPath)), as: UTF8.self),
        stderr: String(decoding: try Data(contentsOf: URL(fileURLWithPath: errPath)), as: UTF8.self)
    )
}

/// Run and require success; returns stdout
func runOK(_ args: [String], env changes: [String: String?] = [:], cwd: String? = nil,
           sourceLocation: SourceLocation = #_sourceLocation) throws -> String {
    let output = try run(args, env: changes, cwd: cwd)
    try #require(output.success, "binary failed: \(output)", sourceLocation: sourceLocation)
    return output.stdout
}

// ─── Reading text output ────────────────────────────────────────────

/// Number of results printed for `sessionId` (one `Session:` line each)
func hits(_ stdout: String, _ sessionId: String) -> Int {
    lines(stdout).filter { trimmed($0) == "Session:  \(sessionId)" }.count
}

/// The `Resume:` line printed for `sessionId`
func resumeLine(_ stdout: String, _ sessionId: String,
                sourceLocation: SourceLocation = #_sourceLocation) throws -> String {
    try #require(
        lines(stdout).map(trimmed).first { $0.hasPrefix("Resume:") && $0.hasSuffix(sessionId) },
        "no Resume line for \(sessionId):\n\(stdout)",
        sourceLocation: sourceLocation
    )
}
