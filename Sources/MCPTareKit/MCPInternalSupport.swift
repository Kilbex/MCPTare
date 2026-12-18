import Darwin
import Foundation

/// Bounded, depth-checked JSON/JSONC and pipe utilities shared across MCPTareKit.
public enum MCPJSONSupport {
    /// Depth limit guarding Foundation's recursive JSON parser on worker threads.
    public static let maxDepth = 128

    /// Returns true when nesting of `{` and `[` outside strings exceeds `limit`.
    public static func nestsTooDeep(_ data: Data, limit: Int = maxDepth) -> Bool {
        data.withUnsafeBytes { raw in
            var depth = 0
            var inString = false
            var escaped = false
            for byte in raw {
                if inString {
                    if escaped { escaped = false }
                    else if byte == 0x5C { escaped = true }
                    else if byte == 0x22 { inString = false }
                } else {
                    switch byte {
                    case 0x22: inString = true
                    case 0x7B, 0x5B:
                        depth += 1
                        if depth > limit { return true }
                    case 0x7D, 0x5D:
                        if depth > 0 { depth -= 1 }
                    default:
                        break
                    }
                }
            }
            return false
        }
    }

    /// Parses one UTF-8 JSON object while refusing non-UTF-8 encodings (such as UTF-16/UTF-32) and excessively nested input.
    public static func parseObject(_ data: Data) -> [String: Any]? {
        guard !data.isEmpty,
              !data.contains(0),
              String(data: data, encoding: .utf8) != nil,
              !nestsTooDeep(data) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any]
    }

    /// Strips `//` comments, `/* */` comments, and trailing commas outside strings (JSONC).
    public static func stripJSONC(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        var chars = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .unicodeScalars.map(Character.init)
        var i = 0
        var inString = false
        while i < chars.count {
            let c = chars[i]
            if inString {
                out.append(c)
                if c == "\\" && i + 1 < chars.count { out.append(chars[i + 1]); i += 2; continue }
                if c == "\"" { inString = false }
                i += 1
                continue
            }
            if c == "\"" { inString = true; out.append(c); i += 1; continue }
            if c == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
                while i < chars.count && chars[i] != "\n" { i += 1 }
                continue
            }
            if c == "/" && i + 1 < chars.count && chars[i + 1] == "*" {
                let start = i
                i += 2
                out.append(" ")
                while i + 1 < chars.count && !(chars[i] == "*" && chars[i + 1] == "/") {
                    if chars[i] == "\n" { out.append("\n") }
                    i += 1
                }
                guard i + 1 < chars.count else { return out + String(chars[start...]) }
                i += 2
                continue
            }
            out.append(c)
            i += 1
        }
        chars = out.unicodeScalars.map(Character.init)
        out = ""
        inString = false
        i = 0
        while i < chars.count {
            let c = chars[i]
            if inString {
                out.append(c)
                if c == "\\" && i + 1 < chars.count { out.append(chars[i + 1]); i += 2; continue }
                if c == "\"" { inString = false }
                i += 1
                continue
            }
            if c == "\"" { inString = true; out.append(c); i += 1; continue }
            if c == "," {
                var j = i + 1
                while j < chars.count, chars[j] == " " || chars[j] == "\n" || chars[j] == "\t" || chars[j] == "\r" { j += 1 }
                if j < chars.count, chars[j] == "}" || chars[j] == "]" { i += 1; continue }
            }
            out.append(c)
            i += 1
        }
        return out
    }

    /// Reads a regular file (following symlinks) up to `maxBytes`, refusing FIFOs, sockets, and oversized
    /// files, stripping any UTF-8 BOM, and returning UTF-8 text.
    public static func readBoundedUTF8(at url: URL, maxBytes: Int = 8 << 20) -> String? {
        guard maxBytes >= 0, !url.path.utf8.contains(0) else { return nil }
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size >= 0,
              st.st_size <= Int64(maxBytes) else { return nil }
        let flags = fcntl(fd, F_GETFL)
        if flags != -1 {
            _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
        }
        var data = Data()
        data.reserveCapacity(min(Int(st.st_size), maxBytes))
        var chunk = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            let count = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                if data.count + count > maxBytes { return nil }
                data.append(contentsOf: chunk[..<count])
                continue
            }
            if count == 0 { break }
            if errno == EINTR { continue }
            return nil
        }
        let body = data.starts(with: [0xEF, 0xBB, 0xBF]) ? Data(data.dropFirst(3)) : data
        return String(data: body, encoding: .utf8)
    }

    public static func parseJSONCObject(at url: URL, maxBytes: Int = 8 << 20) -> [String: Any]? {
        guard let text = readBoundedUTF8(at: url, maxBytes: maxBytes) else { return nil }
        let stripped = Data(stripJSONC(text).utf8)
        return parseObject(stripped)
    }
}

/// Non-blocking pipe reader that never throws ObjC exceptions or blocks dispatch workers.
public final class MCPPipeDrain: @unchecked Sendable {
    public enum Read: Sendable { case data(Data), wouldBlock, ended }
    private let lock = NSLock()
    private let fd: Int32
    private var closed = false

    public init(_ handle: FileHandle) {
        fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        if flags != -1 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
    }

    public func read() -> Read {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return .ended }
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count > 0 { return .data(Data(buffer[..<count])) }
            if count == 0 { return .ended }
            if errno == EINTR { continue }
            return errno == EAGAIN || errno == EWOULDBLOCK ? .wouldBlock : .ended
        }
    }

    public func close() {
        lock.lock()
        closed = true
        lock.unlock()
    }
}

/// Environment variable placeholder matching and expansion matching agent conventions.
public enum MCPEnvExpansion {
    private static let anyForm = try? NSRegularExpression(pattern: #"\$\{(?:env:)?([A-Za-z_][A-Za-z0-9_]*)(?::-([^}]*))?\}|\$([A-Za-z_][A-Za-z0-9_]*)"#)
    private static let bracedOnly = try? NSRegularExpression(pattern: #"\$\{([A-Za-z_][A-Za-z0-9_]*)(?::-([^}]*))?\}"#)

    public static func matches(in s: String, bracedOnly onlyBraced: Bool = false) -> [(full: Range<String.Index>, name: String, fallback: String?)] {
        guard let re = onlyBraced ? bracedOnly : anyForm else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { match in
            var nameRange = match.range(at: 1)
            if nameRange.location == NSNotFound, match.numberOfRanges > 3 { nameRange = match.range(at: 3) }
            guard let range = Range(nameRange, in: s), let full = Range(match.range, in: s) else { return nil }
            let fallback = match.range(at: 2).location != NSNotFound ? Range(match.range(at: 2), in: s).map { String(s[$0]) } : nil
            return (full, String(s[range]), fallback)
        }
    }

    public static func references(in s: String, bracedOnly onlyBraced: Bool = false) -> [String] {
        Array(Set(matches(in: s, bracedOnly: onlyBraced).map(\.name))).sorted()
    }

    public static func expand(_ s: String, env: [String: String], bracedOnly onlyBraced: Bool = false, homePath: String = FileManager.default.homeDirectoryForCurrentUser.path) -> String {
        let source = s.replacingOccurrences(of: "${/}", with: "/")
        var out = source
        for m in matches(in: source, bracedOnly: onlyBraced).reversed() {
            if let value = env[m.name], !value.isEmpty {
                out.replaceSubrange(m.full, with: value)
            } else if let fallback = m.fallback {
                out.replaceSubrange(m.full, with: fallback)
            } else if let value = env[m.name] {
                out.replaceSubrange(m.full, with: value)
            } else if source[m.full] == "${userHome}" {
                out.replaceSubrange(m.full, with: homePath)
            }
        }
        return out
    }
}

/// Lightweight local process-table lookup used when stopping launcher trees cleanly.
public enum MCPProcessTable {
    public enum IdentityState: Sendable, Equatable { case same, different, exited }

    public static func snapshot() -> [MCPProcessRow] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-axo", "pid=,ppid=,command="]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do { try proc.run() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return parsePSOutput(String(decoding: data, as: UTF8.self))
    }

    public static func parsePSOutput(_ text: String) -> [MCPProcessRow] {
        var rows: [MCPProcessRow] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let trimmed = raw.drop(while: \.isWhitespace)
            guard !trimmed.isEmpty else { continue }
            let pidEnd = trimmed.firstIndex(where: \.isWhitespace) ?? trimmed.endIndex
            guard let pid = Int32(trimmed[..<pidEnd]) else { continue }
            let afterPid = trimmed[pidEnd...].drop(while: \.isWhitespace)
            let ppidEnd = afterPid.firstIndex(where: \.isWhitespace) ?? afterPid.endIndex
            guard let ppid = Int32(afterPid[..<ppidEnd]) else { continue }
            let command = String(afterPid[ppidEnd...].drop(while: \.isWhitespace))
            rows.append(MCPProcessRow(pid: pid, ppid: ppid, args: command))
        }
        return rows
    }

    public static func identityStates(_ targets: [(pid: Int32, command: String)]) -> [Int32: IdentityState] {
        guard !targets.isEmpty else { return [:] }
        let rows = snapshot()
        let byPid = Dictionary(rows.map { ($0.pid, $0.args) }, uniquingKeysWith: { first, _ in first })
        var out: [Int32: IdentityState] = [:]
        for target in targets {
            guard let current = byPid[target.pid] else {
                out[target.pid] = .exited
                continue
            }
            out[target.pid] = current == target.command ? .same : .different
        }
        return out
    }
}
