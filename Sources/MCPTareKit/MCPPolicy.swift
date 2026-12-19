import Darwin
import Foundation

/// Safety and resolution rules applied before spawning a stdio server or contacting an HTTP/SSE endpoint.
public enum MCPCheckPolicyRules {
    /// Stable stat fingerprint for an executable file, following symlinks.
    public static func programIdentity(_ path: String) -> String? {
        var info = stat()
        guard !path.utf8.contains(0), stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return "\(info.st_dev):\(info.st_ino):\(info.st_size):\(info.st_ctimespec.tv_sec):\(info.st_ctimespec.tv_nsec)"
    }

    /// Literal scheme + host + port origin from a URL template, refusing variable/userinfo authorities.
    public static func fixedOrigin(_ template: String?) -> String? {
        guard let template, let split = template.range(of: "://") else { return nil }
        let scheme = template[..<split.lowerBound].lowercased()
        guard scheme == "https" || scheme == "http" else { return nil }
        let authority = template[split.upperBound...].prefix { !"/?#".contains($0) }
        guard !authority.isEmpty, authority.last != ":",
              authority.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-._[]:".contains($0)) }),
              let url = URL(string: "\(scheme)://\(authority)", encodingInvalidCharacters: false),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              (1...65535).contains(url.port ?? 80) else { return nil }
        return MCPRedirectPolicy.origin(url)
    }

    /// Validates a remote destination and HTTP header names when approval or inherited credentials apply.
    public static func remoteRefusal(url: String?, headers: [String: String], inheritedOrigin: String? = nil) -> String? {
        guard let origin = fixedOrigin(url),
              inheritedOrigin.map({ $0 == origin }) ?? true else {
            return MCPTareLocalization.string("Use a fixed HTTP or HTTPS destination with no user information or variables in its scheme, host or port. Then rescan.")
        }
        for name in headers.keys {
            guard !name.isEmpty,
                  name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "!#$%&'*+-.^_`|~".contains($0)) }) else {
                return MCPTareLocalization.string("Correct the invalid HTTP header name in this server's configuration.")
            }
            if name.lowercased() == "host" {
                return MCPTareLocalization.string("Remove the custom Host header so the request goes to the reviewed destination.")
            }
        }
        return nil
    }

    /// Returns a refusal message if a command, argument, cwd, or environment entry contains a NUL scalar.
    public static func launchRefusal(executable: String, args: [String], cwd: String?, env: [String: String]) -> String? {
        let nul: (String) -> Bool = { $0.unicodeScalars.contains("\u{0}") }
        guard nul(executable) || args.contains(where: nul) || (cwd.map(nul) ?? false)
                || env.contains(where: { nul($0.key) || nul($0.value) }) else { return nil }
        return MCPTareLocalization.string("the command line or environment holds a NUL character, which a process cannot be started with")
    }

    /// Resolves an executable command on the provided environment PATH or relative to the working/source folder.
    public static func executable(
        _ command: String,
        environment: [String: String],
        workingDirectory: String? = nil,
        sourceDirectory: String? = nil,
        serverName: String? = nil,
        fallbackHome: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> String? {
        func expandTilde(_ value: String) -> String {
            let home = (environment["HOME"]?.isEmpty == false) ? environment["HOME"]! : fallbackHome
            if value == "~" { return home }
            if value.hasPrefix("~/") { return home + value.dropFirst() }
            return value
        }
        let expanded = expandTilde(command)
        guard !expanded.isEmpty, !expanded.utf8.contains(0) else { return nil }
        let base = URL(fileURLWithPath: workingDirectory ?? FileManager.default.currentDirectoryPath, isDirectory: true)
        func resolve(_ path: String, relativeTo root: URL = base) -> String? {
            let candidate = URL(fileURLWithPath: path, relativeTo: root).standardizedFileURL.path
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory),
                  !isDirectory.boolValue,
                  FileManager.default.isExecutableFile(atPath: candidate) else { return nil }
            return candidate
        }
        if expanded.contains("/") {
            if workingDirectory == nil, !expanded.hasPrefix("/"), let sourceDirectory {
                let sourceURL = URL(fileURLWithPath: sourceDirectory, isDirectory: true)
                if let serverName,
                   !serverName.isEmpty,
                   serverName != ".",
                   serverName != "..",
                   !serverName.contains("/"),
                   !serverName.contains("\\"),
                   !serverName.utf8.contains(0),
                   let hit = resolve(expanded, relativeTo: sourceURL.appending(path: serverName, directoryHint: .isDirectory)) {
                    return hit
                }
                if let hit = resolve(expanded, relativeTo: sourceURL) { return hit }
            }
            return resolve(expanded)
        }
        guard let path = environment["PATH"] else { return nil }
        for directory in path.split(separator: ":", omittingEmptySubsequences: false) {
            let dir = directory.isEmpty ? "" : expandTilde(String(directory))
            if let candidate = resolve(dir.isEmpty ? expanded : dir + "/" + expanded) { return candidate }
        }
        return nil
    }
}
