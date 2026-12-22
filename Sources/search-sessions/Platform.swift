// File system, environment, process and output helpers. Paths are plain
// strings handled with the same rules as Rust's std::path, so printed paths
// (transcript_path, config_root, Resume lines) come out identical.

// Only Foundation: the C library is used just for what it has no
// counterpart of, `signal(SIGPIPE, SIG_IGN)` in CLI.swift and `exit`.

import Foundation

// ─── Environment ────────────────────────────────────────────────────

private let environment = ProcessInfo.processInfo.environment

func env(_ name: String) -> String? {
    #if os(Windows)
    // Windows variable names are case-insensitive (`Path`, not `PATH`)
    return environment.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    #else
    return environment[name]
    #endif
}

/// dirs::home_dir: $HOME unless empty, else the system's idea of it
/// (the password database, %USERPROFILE% on Windows)
func homeDir() -> String? {
    var home = env("HOME") ?? ""
    if home.isEmpty { home = FileManager.default.homeDirectoryForCurrentUser.path }
    if home.isEmpty { return nil }
    return forwardSlashes(home)
}

// ─── Paths ──────────────────────────────────────────────────────────

/// Paths use `/` inside the program. Windows accepts it, but ripgrep and
/// the environment hand back `\`; elsewhere `\` is an ordinary character.
func forwardSlashes(_ path: String) -> String {
    #if os(Windows)
    return path.replacingOccurrences(of: "\\", with: "/")
    #else
    return path
    #endif
}

/// Length in bytes of a leading drive letter and colon (`C:`): 2 or 0,
/// always 0 outside Windows
func drivePrefixLength(_ path: some Collection<UInt8>) -> Int {
    #if os(Windows)
    let head = Array(path.prefix(2))
    guard head.count == 2, head[1] == UInt8(ascii: ":") else { return 0 }
    let letter = head[0] | 0x20
    return letter >= UInt8(ascii: "a") && letter <= UInt8(ascii: "z") ? 2 : 0
    #else
    return 0
    #endif
}

/// Path::is_absolute, for a path with forward slashes
func pathIsAbsolute(_ path: String) -> Bool {
    path.utf8.dropFirst(drivePrefixLength(path.utf8)).first == UInt8(ascii: "/")
}

/// PathBuf::join
func pathJoin(_ base: String, _ part: String) -> String {
    if part.hasPrefix("/") || base.isEmpty { return part }
    return base.hasSuffix("/") ? base + part : base + "/" + part
}

private func trimTrailingSlashes(_ p: Substring) -> Substring {
    var p = p
    while p.count > 1 && p.hasSuffix("/") { p = p.dropLast() }
    return p
}

/// Path::parent
func pathParent(_ path: String) -> String? {
    let p = trimTrailingSlashes(Substring(path))
    if p.isEmpty || p == "/" { return nil }
    guard let slash = p.lastIndex(of: "/") else { return "" }
    var parent = p[..<slash]
    while parent.hasSuffix("/") { parent = parent.dropLast() }
    if parent.isEmpty { return "/" }
    return String(parent)
}

/// Path::file_name
func pathFileName(_ path: String) -> String? {
    let p = trimTrailingSlashes(Substring(path))
    if p.isEmpty || p == "/" { return nil }
    let name = p.lastIndex(of: "/").map { p[p.index(after: $0)...] } ?? p
    if name == ".." || name == "." { return nil }
    return String(name)
}

/// Path::file_stem and Path::extension
func pathStemAndExtension(_ path: String) -> (stem: String?, ext: String?) {
    guard let name = pathFileName(path) else { return (nil, nil) }
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, nil) }
    return (String(name[..<dot]), String(name[name.index(after: dot)...]))
}

func pathStem(_ path: String) -> String? { pathStemAndExtension(path).stem }
func pathExtension(_ path: String) -> String? { pathStemAndExtension(path).ext }

/// Path::with_file_name
func pathWithFileName(_ path: String, _ name: String) -> String {
    guard let parent = pathParent(path) else { return name }
    return pathJoin(parent, name)
}

/// Path::strip_prefix, for the plain prefixes this program uses
func pathStripPrefix(_ path: String, _ prefix: String) -> String? {
    let base = prefix.hasSuffix("/") ? String(prefix.dropLast()) : prefix
    if path == base { return "" }
    guard path.hasPrefix(base + "/") else { return nil }
    return String(path.dropFirst(base.count + 1))
}

/// std::path::absolute on POSIX: join with the cwd, drop `.` and repeated
/// separators, keep `..` and a trailing slash. On Windows a drive letter or
/// the `//` of a network path stays in front.
func pathAbsolute(_ path: String) -> String {
    let path = forwardSlashes(path)
    let joined = pathIsAbsolute(path)
        ? path : pathJoin(forwardSlashes(FileManager.default.currentDirectoryPath), path)
    var root = String(joined.prefix(drivePrefixLength(joined.utf8))) + "/"
    #if os(Windows)
    if joined.hasPrefix("//") { root = "//" }
    #endif
    let parts = joined.dropFirst(root.count - 1)
        .split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }
    var result = root + parts.joined(separator: "/")
    if joined.hasSuffix("/") && result != root { result += "/" }
    return result
}

/// Path's Ord: component-wise, not a plain string compare
func pathLess(_ a: String, _ b: String) -> Bool {
    func components(_ p: String) -> [(Int, [UInt8])] {
        var out: [(Int, [UInt8])] = []
        if p.hasPrefix("/") { out.append((0, [])) }
        let parts = p.split(separator: "/", omittingEmptySubsequences: true)
        for (i, part) in parts.enumerated() {
            if part == "." {
                if i == 0 && !p.hasPrefix("/") { out.append((1, [])) }
                continue
            }
            out.append(part == ".." ? (2, []) : (3, Array(part.utf8)))
        }
        return out
    }
    let ca = components(a), cb = components(b)
    for (x, y) in zip(ca, cb) {
        if x.0 != y.0 { return x.0 < y.0 }
        if x.1 != y.1 { return x.1.lexicographicallyPrecedes(y.1) }
    }
    return ca.count < cb.count
}

func bytesLess(_ a: String, _ b: String) -> Bool {
    a.utf8.lexicographicallyPrecedes(b.utf8)
}

// ─── File system ────────────────────────────────────────────────────

enum EntryType { case file, directory, symlink, other }

private func attributes(_ path: String) -> [FileAttributeKey: Any]? {
    try? FileManager.default.attributesOfItem(atPath: path)
}

private func fileExists(_ path: String) -> (exists: Bool, directory: Bool) {
    var directory: ObjCBool = false
    let exists = FileManager.default.fileExists(atPath: path, isDirectory: &directory)
    return (exists, directory.boolValue)
}

func isDir(_ path: String) -> Bool { fileExists(path) == (true, true) }
func isFile(_ path: String) -> Bool { fileExists(path) == (true, false) }
func exists(_ path: String) -> Bool { fileExists(path).exists }


/// Size of the file, following a symlink
func fileSize(_ path: String) -> UInt64? {
    var attrs = attributes(path)
    if attrs?[.type] as? FileAttributeType == .typeSymbolicLink, let target = canonicalize(path) {
        attrs = attributes(target)
    }
    return (attrs?[.size] as? NSNumber)?.uint64Value
}

/// fs::canonicalize. Unlike realpath, macOS drops a `/private` prefix; the
/// result is only compared, never printed.
func canonicalize(_ path: String) -> String? {
    guard exists(path) else { return nil }
    return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
}

/// fs::read_dir: names in the order the OS returns them, as joined paths
func readDir(_ dir: String) -> [String]? {
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return nil }
    return names.map { pathJoin(dir, $0) }
}

private let entryTypeKeys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]

/// readDir with each entry's DirEntry::file_type, which does not follow
/// symlinks. The types come with the listing (getattrlistbulk on macOS):
/// asking for each file's attributes separately is ~35 µs a file.
func readDirWithTypes(_ dir: String) -> [(path: String, type: EntryType)]? {
    guard let urls = try? FileManager.default.contentsOfDirectory(
        at: URL(fileURLWithPath: dir, isDirectory: true), includingPropertiesForKeys: entryTypeKeys)
    else { return nil }
    return urls.map { url in
        let values = try? url.resourceValues(forKeys: Set(entryTypeKeys))
        let type: EntryType
        if values?.isSymbolicLink == true { type = .symlink }
        else if values?.isDirectory == true { type = .directory }
        else if values?.isRegularFile == true { type = .file }
        else { type = .other }
        return (pathJoin(dir, url.lastPathComponent), type)
    }
}

func readFile(_ path: String) -> [UInt8]? {
    guard let data = FileManager.default.contents(atPath: path) else { return nil }
    return [UInt8](data)
}

/// BufRead::lines over raw bytes: split on \n, drop one trailing \r, no
/// empty line after a final \n. The body returns false to stop.
func forEachLine(_ bytes: [UInt8], _ body: (Int, ArraySlice<UInt8>) -> Bool) {
    var start = 0
    var index = 0
    while start < bytes.count {
        let end = bytes[start...].firstIndex(of: 0x0A) ?? bytes.count
        var line = bytes[start..<end]
        if line.last == 0x0D { line = line.dropLast() }
        if !body(index, line) { return }
        index += 1
        start = end + 1
    }
}

func utf8(_ line: ArraySlice<UInt8>) -> String? {
    String(validating: line, as: UTF8.self)
}

// ─── Text ───────────────────────────────────────────────────────────

/// str::split_whitespace
func splitWhitespace(_ s: String) -> [String] {
    var words: [String] = []
    var current = String.UnicodeScalarView()
    for scalar in s.unicodeScalars {
        if scalar.properties.isWhitespace {
            if !current.isEmpty { words.append(String(current)); current = .init() }
        } else {
            current.append(scalar)
        }
    }
    if !current.isEmpty { words.append(String(current)) }
    return words
}

func trimWhitespace(_ s: String, leading: Bool = true, trailing: Bool = true) -> String {
    var scalars = Substring(s).unicodeScalars
    if leading { while let f = scalars.first, f.properties.isWhitespace { scalars.removeFirst() } }
    if trailing { while let l = scalars.last, l.properties.isWhitespace { scalars.removeLast() } }
    return String(scalars)
}

/// Byte offset of `needle` in `haystack`, like str::find
func byteFind(_ haystack: [UInt8], _ needle: [UInt8]) -> Int? {
    if needle.isEmpty { return 0 }
    if needle.count > haystack.count { return nil }
    return haystack.withUnsafeBufferPointer { h in
        needle.withUnsafeBufferPointer { n in
            let first = n[0], last = h.count - n.count
            var i = 0
            while i <= last {
                guard let found = h[i...last].firstIndex(of: first) else { return nil }
                if n.count == 1 || memEqual(h.baseAddress! + found + 1, n.baseAddress! + 1, n.count - 1) {
                    return found
                }
                i = found + 1
            }
            return nil
        }
    }
}

private func memEqual(_ a: UnsafePointer<UInt8>, _ b: UnsafePointer<UInt8>, _ count: Int) -> Bool {
    for k in 0..<count where a[k] != b[k] { return false }
    return true
}

func byteContains(_ haystack: String, _ needle: String) -> Bool {
    byteFind(Array(haystack.utf8), Array(needle.utf8)) != nil
}

/// Rust's `s.chars().take(n)`: chars are Unicode scalars, not graphemes
func prefixScalars(_ s: String, _ n: Int) -> String {
    String(String.UnicodeScalarView(s.unicodeScalars.prefix(n)))
}

// ─── Output ─────────────────────────────────────────────────────────

/// A write that failed because the reader went away
private func isBrokenPipe(_ error: Error) -> Bool {
    var error: NSError? = error as NSError
    while let e = error {
        #if os(Windows)
        // ERROR_BROKEN_PIPE, ERROR_NO_DATA
        if e.code == 109 || e.code == 232 { return true }
        #else
        if e.domain == NSPOSIXErrorDomain && e.code == Int(POSIXError.EPIPE.rawValue) { return true }
        #endif
        error = e.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return false
}

/// println!; a reader closing the pipe (`| head -1`) ends the run quietly
func out(_ line: String = "") {
    do {
        try FileHandle.standardOutput.write(contentsOf: Data((line + "\n").utf8))
    } catch {
        if isBrokenPipe(error) { exit(0) }
        err("ERROR: failed to write search result: \(error.localizedDescription)")
        exit(1)
    }
}

/// eprintln!
func err(_ line: String = "") {
    try? FileHandle.standardError.write(contentsOf: Data((line + "\n").utf8))
}

// ─── ripgrep ────────────────────────────────────────────────────────

/// `rg` as execvp would find it on PATH (`rg.exe` on %PATH% on Windows)
private func findOnPath(_ name: String) -> String? {
    #if os(Windows)
    let (separator, fallback, file) = (Character(";"), "", name + ".exe")
    #else
    let (separator, fallback, file) = (Character(":"), "/bin:/usr/bin", name)
    #endif
    for dir in (env("PATH") ?? fallback).split(separator: separator, omittingEmptySubsequences: false) {
        let dir = dir.isEmpty ? "." : forwardSlashes(String(dir))
        let candidate = pathJoin(dir, file)
        if isFile(candidate) && FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
    }
    return nil
}

struct ProcessOutput {
    var stdout: [UInt8]
    /// nil when killed by a signal
    var code: Int32?
}

enum RunError: Error, CustomStringConvertible {
    case notFound
    case launch(String)
    var description: String {
        switch self {
        case .notFound: return "No such file or directory (os error 2)"
        case .launch(let m): return m
        }
    }
}

/// Command::output: stdin closed, stderr captured and dropped
func runRipgrep(_ args: [String]) -> Result<ProcessOutput, RunError> {
    guard let exe = findOnPath("rg") else { return .failure(.notFound) }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: exe)
    process.arguments = args
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    do {
        try process.run()
    } catch {
        return .failure(.launch(String(describing: error)))
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let code: Int32? = process.terminationReason == .exit ? process.terminationStatus : nil
    return .success(ProcessOutput(stdout: [UInt8](data), code: code))
}

nonisolated(unsafe) private var ripgrepAvailable: Bool?
nonisolated(unsafe) private var ripgrepWarningShown = false

func isRipgrepAvailable() -> Bool {
    if let known = ripgrepAvailable { return known }
    let available: Bool
    switch runRipgrep(["--version"]) {
    case .success(let output): available = output.code == 0
    case .failure: available = false
    }
    ripgrepAvailable = available
    return available
}

func warnRipgrepNotAvailable() {
    guard !ripgrepWarningShown else { return }
    ripgrepWarningShown = true
    err("WARNING: ripgrep (rg) not found. Using slower Swift fallback.")
    err("         Install ripgrep for 3-5x faster deep search: brew install ripgrep")
    err()
}

/// process::exit, under a name ParsableCommand's own `exit` does not shadow
func terminate(_ code: Int32) -> Never {
    exit(code)
}
