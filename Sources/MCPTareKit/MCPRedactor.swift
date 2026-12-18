import Foundation

/// Redacts credentials, tokens, URL query secrets, and distinctive configured values from MCP diagnostics.
public enum MCPRedactor {
    public static func endpoint(_ value: String) -> String {
        if var components = URLComponents(string: value), components.scheme != nil {
            if components.user != nil { components.user = "[redacted]" }
            if components.password != nil { components.password = "[redacted]" }
            if let items = components.queryItems {
                components.queryItems = items.map { item in
                    item.value == nil
                        ? URLQueryItem(name: "[redacted]", value: nil)
                        : URLQueryItem(name: item.name, value: "[redacted]")
                }
            }
            if components.fragment != nil { components.fragment = "[redacted]" }
            return components.string ?? "[endpoint redacted]"
        }
        return redactFallbackEndpoint(value)
    }

    private static func isURIScheme(_ s: Substring) -> Bool {
        guard let first = s.first, first.isASCII, first.isLetter else { return false }
        return s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "+.-".contains($0)) }
    }

    private static func redactFallbackEndpoint(_ value: String) -> String {
        guard let schemeRange = value.range(of: "://"),
              isURIScheme(value[..<schemeRange.lowerBound]) else { return value }
        let schemePrefix = value[..<schemeRange.upperBound]
        let rest = value[schemeRange.upperBound...]

        let beforeFragment: Substring
        let fragmentSuffix: String
        if let hash = rest.firstIndex(of: "#") {
            beforeFragment = rest[..<hash]
            fragmentSuffix = "#[redacted]"
        } else {
            beforeFragment = rest
            fragmentSuffix = ""
        }

        let beforeQuery: Substring
        let querySuffix: String
        if let qmark = beforeFragment.firstIndex(of: "?") {
            beforeQuery = beforeFragment[..<qmark]
            let rawQuery = beforeFragment[beforeFragment.index(after: qmark)...]
            if rawQuery.isEmpty {
                querySuffix = "?"
            } else {
                let redactedItems = rawQuery.split(separator: "&", omittingEmptySubsequences: false).map { part -> String in
                    if let eq = part.firstIndex(of: "=") {
                        let key = part[..<eq]
                        return key.isEmpty ? "[redacted]" : "\(key)=[redacted]"
                    }
                    return part.isEmpty ? "" : "[redacted]"
                }
                querySuffix = "?" + redactedItems.joined(separator: "&")
            }
        } else {
            beforeQuery = beforeFragment
            querySuffix = ""
        }

        let authority: Substring
        let pathPart: Substring
        if let slash = beforeQuery.firstIndex(of: "/") {
            authority = beforeQuery[..<slash]
            pathPart = beforeQuery[slash...]
        } else {
            authority = beforeQuery
            pathPart = ""
        }

        let redactedAuthority: String
        if let at = authority.lastIndex(of: "@") {
            redactedAuthority = "[redacted]" + authority[at...]
        } else {
            redactedAuthority = String(authority)
        }

        return "\(schemePrefix)\(redactedAuthority)\(pathPart)\(querySuffix)\(fragmentSuffix)"
    }

    public static func namesCredential(_ name: String) -> Bool {
        name.range(of: "token|secret|password|passwd|credential|authorization|api.?key|cookie",
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    public static func mayBeCredential(_ value: String) -> Bool {
        let v = value.trimmingCharacters(in: .whitespaces)
        guard v.count >= 4, !["true", "false", "null", "none"].contains(v.lowercased()) else { return false }
        return !v.allSatisfy(\.isNumber)
    }

    public static func distinctive(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespaces).count >= 8
    }

    public static func redact(
        _ value: String,
        url: String?,
        args: [String],
        serverEnv: [String: String],
        headers: [String: String],
        environment: [String: String],
        placeholders: [String: String] = [:],
        bracedOnly: Bool = false,
        homePath: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> String {
        let text = redactCore(
            value, url: url, args: args, serverEnv: serverEnv, headers: headers,
            environment: environment, placeholders: placeholders, bracedOnly: bracedOnly, homePath: homePath
        )
        return String(text.prefix(2400))
    }

    private static func redactCore(
        _ value: String,
        url: String?,
        args: [String],
        serverEnv: [String: String],
        headers: [String: String],
        environment: [String: String],
        placeholders: [String: String] = [:],
        bracedOnly: Bool = false,
        homePath: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> String {
        var text = value
        let login = environment.merging(placeholders) { _, v in v }
        var launch = login
        for (key, val) in serverEnv {
            launch[key] = MCPEnvExpansion.expand(val, env: login, bracedOnly: bracedOnly, homePath: homePath)
        }
        var named = environment.filter { namesCredential($0.key) }.map(\.value)
        var plain: [String] = []
        for (key, val) in serverEnv {
            let forms = [val, MCPEnvExpansion.expand(val, env: login, bracedOnly: bracedOnly, homePath: homePath)]
            if namesCredential(key) { named += forms } else { plain += forms }
        }
        for (key, val) in headers {
            let forms = [val, MCPEnvExpansion.expand(val, env: launch, bracedOnly: bracedOnly, homePath: homePath)]
            if namesCredential(key) { named += forms } else { plain += forms }
        }
        for (index, arg) in args.enumerated() {
            let forms = [arg, MCPEnvExpansion.expand(arg, env: launch, bracedOnly: bracedOnly, homePath: homePath)]
            if index > 0, args[index - 1].hasPrefix("-"), !args[index - 1].contains("="), namesCredential(args[index - 1]) {
                named += forms
                continue
            }
            if arg.hasPrefix("-"), let eq = arg.firstIndex(of: "="), namesCredential(String(arg[..<eq])) {
                let given = String(arg[arg.index(after: eq)...])
                named += [given, MCPEnvExpansion.expand(given, env: launch, bracedOnly: bracedOnly, homePath: homePath)]
            }
            plain += forms
        }
        let credentials = headers.filter { ["authorization", "proxy-authorization"].contains($0.key.lowercased()) }
            .values.flatMap { [$0, MCPEnvExpansion.expand($0, env: launch, bracedOnly: bracedOnly, homePath: homePath)] }
            .compactMap { header -> String? in
                let parts = header.split(maxSplits: 1, whereSeparator: \.isWhitespace)
                return parts.count == 2 ? String(parts[1]) : nil
            }
        func credentialParameter(_ name: String) -> Bool {
            name.range(of: "token|secret|password|passwd|credential|authorization|api[-_]?key|signature|^(auth|key|sig)$",
                       options: [.regularExpression, .caseInsensitive]) != nil
        }
        var endpointValues: [String] = []
        var endpointDistinctive: [String] = []
        let urlCandidates = [url, url.map { MCPEnvExpansion.expand($0, env: launch, bracedOnly: bracedOnly, homePath: homePath) }].compactMap { $0 }
        for raw in urlCandidates {
            if let parts = URLComponents(string: raw), parts.scheme != nil {
                endpointValues += [parts.password, parts.percentEncodedPassword].compactMap { $0 }
                endpointDistinctive += [parts.user, parts.percentEncodedUser].compactMap { $0 }
                for item in parts.queryItems ?? [] {
                    if let val = item.value {
                        if credentialParameter(item.name) { endpointValues.append(val) }
                    } else {
                        endpointDistinctive.append(item.name)
                    }
                }
                for item in parts.percentEncodedQueryItems ?? [] {
                    if let val = item.value {
                        let decodedName = item.name.removingPercentEncoding ?? item.name
                        if credentialParameter(decodedName) { endpointValues.append(val) }
                    } else {
                        endpointDistinctive.append(item.name)
                    }
                }
            } else if let schemeRange = raw.range(of: "://"), isURIScheme(raw[..<schemeRange.lowerBound]) {
                let rest = raw[schemeRange.upperBound...]
                let beforeFragment = rest.firstIndex(of: "#").map { rest[..<$0] } ?? rest
                let beforeQuery: Substring
                if let qmark = beforeFragment.firstIndex(of: "?") {
                    beforeQuery = beforeFragment[..<qmark]
                    let rawQuery = beforeFragment[beforeFragment.index(after: qmark)...]
                    for part in rawQuery.split(separator: "&", omittingEmptySubsequences: true) {
                        if let eq = part.firstIndex(of: "=") {
                            let name = String(part[..<eq])
                            let decodedName = name.removingPercentEncoding ?? name
                            let val = String(part[part.index(after: eq)...])
                            if credentialParameter(name) || credentialParameter(decodedName) {
                                endpointValues.append(val)
                                if let decodedVal = val.removingPercentEncoding { endpointValues.append(decodedVal) }
                            }
                        } else {
                            let bare = String(part)
                            endpointDistinctive.append(bare)
                            if let decoded = bare.removingPercentEncoding { endpointDistinctive.append(decoded) }
                        }
                    }
                } else {
                    beforeQuery = beforeFragment
                }
                let authority = beforeQuery.firstIndex(of: "/").map { beforeQuery[..<$0] } ?? beforeQuery
                if let at = authority.lastIndex(of: "@") {
                    let userinfo = authority[..<at]
                    if let colon = userinfo.firstIndex(of: ":") {
                        let user = String(userinfo[..<colon])
                        let pass = String(userinfo[userinfo.index(after: colon)...])
                        endpointDistinctive.append(user)
                        if let decodedUser = user.removingPercentEncoding { endpointDistinctive.append(decodedUser) }
                        endpointValues.append(pass)
                        if let decodedPass = pass.removingPercentEncoding { endpointValues.append(decodedPass) }
                    } else {
                        let user = String(userinfo)
                        endpointDistinctive.append(user)
                        if let decodedUser = user.removingPercentEncoding { endpointDistinctive.append(decodedUser) }
                    }
                }
            }
        }
        let secrets = (named + credentials + endpointValues).filter(mayBeCredential)
            + (plain + endpointDistinctive).filter(distinctive)
        for secret in Set(secrets).filter({ !$0.isEmpty }).sorted(by: { $0.count > $1.count }) {
            text = text.replacingOccurrences(of: secret, with: "[redacted]")
        }
        return redactInlinePatterns(text)
    }

    public static func redact(_ value: String, spec: MCPServerSpec, environment: [String: String]) -> String {
        String(redactUnbounded(value, spec: spec, environment: environment).prefix(2400))
    }

    /// Redacts `value` using `spec` and `environment` without prefix truncation, so callers can safely slice a tail afterward.
    public static func redactUnbounded(_ value: String, spec: MCPServerSpec, environment: [String: String]) -> String {
        let home = (environment["HOME"]?.isEmpty == false)
            ? environment["HOME"]!
            : FileManager.default.homeDirectoryForCurrentUser.path
        var placeholders: [String: String] = ["userHome": home, "pathSeparator": "/"]
        if let project = spec.projectPath {
            placeholders["workspaceFolder"] = project
            placeholders["workspaceFolderBasename"] = URL(fileURLWithPath: project).lastPathComponent
            placeholders["CLAUDE_PROJECT_DIR"] = project
        }
        return redactCore(value, url: spec.url, args: spec.args, serverEnv: spec.env, headers: spec.headers,
                          environment: environment, placeholders: placeholders,
                          bracedOnly: spec.agent == .claude, homePath: home)
    }

    /// Redacts `value` before taking its trailing `maxLength` characters so secrets spanning the boundary are never split.
    public static func redactTail(_ value: String, maxLength: Int = 2000, spec: MCPServerSpec, environment: [String: String]) -> String {
        let full = redactUnbounded(value, spec: spec, environment: environment)
        guard maxLength > 0 else { return "" }
        return String(full.suffix(maxLength))
    }

    /// Returns a copy of `spec` safe for CLI display or JSON export by redacting plaintext credentials,
    /// URL userinfo/query secrets, and credential flags while preserving pure environment placeholders.
    public static func redactSpec(_ spec: MCPServerSpec) -> MCPServerSpec {
        let bracedOnly = spec.agent == .claude
        var copy = spec
        if let url = copy.url {
            copy.url = endpoint(url)
        }
        var redactedEnv: [String: String] = [:]
        for (key, val) in copy.env {
            if isPlaceholderOnly(val, bracedOnly: bracedOnly) {
                redactedEnv[key] = val
            } else if namesCredential(key) && mayBeCredential(val) {
                redactedEnv[key] = "[redacted]"
            } else {
                redactedEnv[key] = redactInlinePatterns(val)
            }
        }
        copy.env = redactedEnv

        var redactedHeaders: [String: String] = [:]
        for (key, val) in copy.headers {
            let lower = key.lowercased()
            if lower == "authorization" || lower == "proxy-authorization" {
                let parts = val.split(maxSplits: 1, whereSeparator: \.isWhitespace)
                if parts.count == 2 {
                    let scheme = String(parts[0])
                    let secret = String(parts[1])
                    if isPlaceholderOnly(secret, bracedOnly: bracedOnly) {
                        redactedHeaders[key] = val
                    } else {
                        redactedHeaders[key] = "\(scheme) [redacted]"
                    }
                } else if isPlaceholderOnly(val, bracedOnly: bracedOnly) {
                    redactedHeaders[key] = val
                } else {
                    redactedHeaders[key] = "[redacted]"
                }
            } else if isPlaceholderOnly(val, bracedOnly: bracedOnly) {
                redactedHeaders[key] = val
            } else if namesCredential(key) && mayBeCredential(val) {
                redactedHeaders[key] = "[redacted]"
            } else {
                redactedHeaders[key] = redactInlinePatterns(val)
            }
        }
        copy.headers = redactedHeaders

        var redactedArgs: [String] = []
        redactedArgs.reserveCapacity(copy.args.count)
        for (index, arg) in copy.args.enumerated() {
            if index > 0, copy.args[index - 1].hasPrefix("-"), !copy.args[index - 1].contains("="),
               namesCredential(copy.args[index - 1]) {
                if isPlaceholderOnly(arg, bracedOnly: bracedOnly) || !mayBeCredential(arg) {
                    redactedArgs.append(arg)
                } else {
                    redactedArgs.append("[redacted]")
                }
                continue
            }
            if arg.hasPrefix("-"), let eq = arg.firstIndex(of: "=") {
                let flag = String(arg[..<eq])
                let given = String(arg[arg.index(after: eq)...])
                if namesCredential(flag) {
                    if isPlaceholderOnly(given, bracedOnly: bracedOnly) || !mayBeCredential(given) {
                        redactedArgs.append(arg)
                    } else {
                        redactedArgs.append("\(flag)=[redacted]")
                    }
                    continue
                }
            }
            redactedArgs.append(redactInlinePatterns(arg))
        }
        copy.args = redactedArgs
        return copy
    }

    private static func isPlaceholderOnly(_ value: String, bracedOnly: Bool) -> Bool {
        let matches = MCPEnvExpansion.matches(in: value, bracedOnly: bracedOnly)
        guard !matches.isEmpty,
              matches.allSatisfy({ $0.fallback.map { !mayBeCredential($0) } ?? true }) else { return false }
        var remainder = value
        for m in matches.reversed() {
            remainder.replaceSubrange(m.full, with: "")
        }
        return remainder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func redactInlinePatterns(_ input: String) -> String {
        var text = input
        if let regex = try? NSRegularExpression(pattern: #"(?i)[A-Za-z][A-Za-z0-9+.-]*://[^\s<>\"']+"#) {
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
                if let range = Range(match.range, in: text) {
                    let matched = String(text[range])
                    let lower = matched.lowercased()
                    let isWebScheme = lower.hasPrefix("http://") || lower.hasPrefix("https://")
                        || lower.hasPrefix("ws://") || lower.hasPrefix("wss://")
                    if isWebScheme || hasAuthorityUserInfoOrQuery(matched) {
                        text.replaceSubrange(range, with: endpoint(matched))
                    }
                }
            }
        }
        let patterns = [
            #"(?i)((?:"|')[A-Za-z0-9_-]*(?:token|secret|password|passwd|api[_-]?key|credentials?|authorization|cookie)(?:"|')\s*:\s*)(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^\s,;}\]]+)"#,
            #"(?im)((?:authorization|proxy-authorization|cookie|set-cookie|x-api-key)\s*[:=]\s*)[^\r\n]+"#,
            #"(?i)(bearer\s+)[A-Za-z0-9._~+/=-]+"#,
            #"(?i)((?:token|secret|password|passwd|api[_-]?key|credential)\s*[=:]\s*)(?:(?:bearer|basic|token)\s+)?(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^\s,;]+)"#,
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1[redacted]")
            }
        }
        return text
    }

    private static func hasAuthorityUserInfoOrQuery(_ uri: String) -> Bool {
        guard let schemeRange = uri.range(of: "://") else { return false }
        let rest = uri[schemeRange.upperBound...]
        let beforeFragment = rest.firstIndex(of: "#").map { rest[..<$0] } ?? rest
        if beforeFragment.contains("?") { return true }
        let authority = beforeFragment.firstIndex(of: "/").map { beforeFragment[..<$0] } ?? beforeFragment
        return authority.contains("@")
    }
}
