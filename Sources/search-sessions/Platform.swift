// File system, environment, process and output helpers. Paths are plain
// strings handled with the same rules as Rust's std::path, so printed paths
// (transcript_path, config_root, Resume lines) come out identical.

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import ucrt
#endif

// ─── Environment ────────────────────────────────────────────────────

#if os(Windows)
/// Windows variable names are case-insensitive (`Path`, not `PATH`)
func env(_ name: String) -> String? {
    ProcessInfo.processInfo.environment
        .first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
}

/// $HOME unless empty, else %USERPROFILE%, with `/` as the separator
func homeDir() -> String? {
    for name in ["HOME", "USERPROFILE"] {
        if let home = env(name), !home.isEmpty { return home.replacingOccurrences(of: "\\", with: "/") }
    }
    return nil
}
#else
func env(_ name: String) -> String? {
    guard let value = getenv(name) else { return nil }
    return String(cString: value)
}

/// dirs::home_dir: $HOME unless empty, else the password database
func homeDir() -> String? {
    if let home = env("HOME"), !home.isEmpty { return home }
    guard let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir else { return nil }
    return String(cString: dir)
}
#endif

// ─── Paths ──────────────────────────────────────────────────────────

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
/// separators, keep `..` and a trailing slash
func pathAbsolute(_ path: String) -> String {
    let joined = path.hasPrefix("/") ? path : pathJoin(FileManager.default.currentDirectoryPath, path)
    let parts = joined.split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }
    var result = "/" + parts.joined(separator: "/")
    if joined.hasSuffix("/") && result != "/" { result += "/" }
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

#if os(Windows)
// No stat/opendir/realpath here: Foundation stands in for them.

private func attributes(_ path: String) -> [FileAttributeKey: Any]? {
    try? FileManager.default.attributesOfItem(atPath: path)
}

func isDir(_ path: String) -> Bool {
    var directory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
}

func isFile(_ path: String) -> Bool {
    var directory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && !directory.boolValue
}

func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

/// DirEntry::file_type, which does not follow symlinks
func entryType(_ path: String) -> EntryType? {
    guard let type = attributes(path)?[.type] as? FileAttributeType else { return nil }
    switch type {
    case .typeRegular: return .file
    case .typeDirectory: return .directory
    case .typeSymbolicLink: return .symlink
    default: return .other
    }
}

func fileSize(_ path: String) -> UInt64? {
    (attributes(path)?[.size] as? NSNumber)?.uint64Value
}

/// fs::canonicalize
func canonicalize(_ path: String) -> String? {
    guard exists(path) else { return nil }
    return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
}

/// fs::read_dir: names in the order the OS returns them, as joined paths
func readDir(_ dir: String) -> [String]? {
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return nil }
    return names.map { pathJoin(dir, $0) }
}
#else
private func statMode(_ path: String, follow: Bool) -> mode_t? {
    var st = stat()
    let rc = follow ? stat(path, &st) : lstat(path, &st)
    return rc == 0 ? st.st_mode : nil
}

func isDir(_ path: String) -> Bool { statMode(path, follow: true).map { $0 & S_IFMT == S_IFDIR } ?? false }
func isFile(_ path: String) -> Bool { statMode(path, follow: true).map { $0 & S_IFMT == S_IFREG } ?? false }
func exists(_ path: String) -> Bool { statMode(path, follow: true) != nil }

/// DirEntry::file_type, which does not follow symlinks
func entryType(_ path: String) -> EntryType? {
    guard let mode = statMode(path, follow: false) else { return nil }
    switch mode & S_IFMT {
    case S_IFREG: return .file
    case S_IFDIR: return .directory
    case S_IFLNK: return .symlink
    default: return .other
    }
}

func fileSize(_ path: String) -> UInt64? {
    var st = stat()
    return stat(path, &st) == 0 ? UInt64(st.st_size) : nil
}

/// fs::canonicalize
func canonicalize(_ path: String) -> String? {
    guard let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
}

/// fs::read_dir: names in the order the OS returns them, as joined paths
func readDir(_ dir: String) -> [String]? {
    guard let handle = opendir(dir) else { return nil }
    defer { closedir(handle) }
    var paths: [String] = []
    while let entry = readdir(handle) {
        let name = withUnsafePointer(to: &entry.pointee.d_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) }
        }
        if name == "." || name == ".." { continue }
        paths.append(pathJoin(dir, name))
    }
    return paths
}
#endif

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
    #if os(Windows)
    // No memmem in the Windows C runtime
    let first = needle[0]
    for i in 0...(haystack.count - needle.count)
        where haystack[i] == first && haystack[i..<(i + needle.count)].elementsEqual(needle) {
        return i
    }
    return nil
    #else
    return haystack.withUnsafeBytes { h in
        needle.withUnsafeBytes { n in
            guard let found = memmem(h.baseAddress, h.count, n.baseAddress, n.count) else { return nil }
            return h.baseAddress!.distance(to: UnsafeRawPointer(found))
        }
    }
    #endif
}

func byteContains(_ haystack: String, _ needle: String) -> Bool {
    byteFind(Array(haystack.utf8), Array(needle.utf8)) != nil
}

/// Rust's `s.chars().take(n)`: chars are Unicode scalars, not graphemes
func prefixScalars(_ s: String, _ n: Int) -> String {
    String(String.UnicodeScalarView(s.unicodeScalars.prefix(n)))
}

// ─── Output ─────────────────────────────────────────────────────────

private func writeAll(_ fd: Int32, _ text: String) -> Bool {
    var bytes = Array(text.utf8)
    return bytes.withUnsafeMutableBytes { buffer in
        var offset = 0
        while offset < buffer.count {
            #if os(Windows)
            let n = Int(_write(fd, buffer.baseAddress! + offset, UInt32(buffer.count - offset)))
            #else
            let n = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
            #endif
            if n < 0 {
                if errno == EINTR { continue }
                return false
            }
            offset += n
        }
        return true
    }
}

/// println!; a reader closing the pipe (`| head -1`) ends the run quietly
func out(_ line: String = "") {
    if !writeAll(1, line + "\n") {
        if errno == EPIPE { exit(0) }
        _ = writeAll(2, "ERROR: failed to write search result: \(String(cString: strerror(errno)))\n")
        exit(1)
    }
}

/// eprintln!
func err(_ line: String = "") {
    _ = writeAll(2, line + "\n")
}

// ─── ripgrep ────────────────────────────────────────────────────────

#if os(Windows)
/// `rg.exe` in a directory of %PATH%
private func findOnPath(_ name: String) -> String? {
    for dir in (env("PATH") ?? "").split(separator: ";") {
        let candidate = pathJoin(String(dir).replacingOccurrences(of: "\\", with: "/"), name + ".exe")
        if isFile(candidate) { return candidate }
    }
    return nil
}
#else
/// `rg` as execvp would find it on PATH
private func findOnPath(_ name: String) -> String? {
    let path = env("PATH") ?? "/bin:/usr/bin"
    for dir in path.split(separator: ":", omittingEmptySubsequences: false) {
        let candidate = pathJoin(dir.isEmpty ? "." : String(dir), name)
        if isFile(candidate) && access(candidate, X_OK) == 0 { return candidate }
    }
    return nil
}
#endif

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
