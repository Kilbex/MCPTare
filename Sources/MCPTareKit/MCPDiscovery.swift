import CoreFoundation
import Foundation

/// Read-only discovery of configured MCP servers across Claude Code, Codex, Antigravity, Cursor, OpenCode, and Copilot CLI.
/// Discovery never executes any server or modifies any user file.
public enum MCPDiscovery {
    public static func discover(
        agents: [MCPAgent] = MCPAgent.allCases,
        projectDirectory: String? = nil,
        homeDirectory: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [MCPServerSpec] {
        let resolvedHome: URL
        if let homeDirectory {
            resolvedHome = homeDirectory
        } else if let envHome = environment["HOME"], !envHome.isEmpty {
            resolvedHome = URL(fileURLWithPath: envHome, isDirectory: true)
        } else {
            resolvedHome = FileManager.default.homeDirectoryForCurrentUser
        }
        var specs: [MCPServerSpec] = []
        var seenAgents = Set<MCPAgent>()
        let uniqueAgents = agents.filter { seenAgents.insert($0).inserted }
        let project = projectDirectory.map {
            URL(fileURLWithPath: expandTilde($0, home: resolvedHome.path)).standardizedFileURL.path
        }
        for agent in uniqueAgents {
            switch agent {
            case .claude:
                specs += discoverClaude(home: resolvedHome, project: project, env: environment)
            case .codex:
                specs += discoverCodex(home: resolvedHome, project: project, env: environment)
            case .antigravity:
                specs += discoverAntigravity(home: resolvedHome)
            case .cursor:
                specs += discoverCursor(home: resolvedHome, project: project)
            case .opencode:
                specs += discoverOpenCode(home: resolvedHome, project: project, env: environment)
            case .copilot:
                specs += discoverCopilot(home: resolvedHome, env: environment)
            }
        }
        return specs.sorted { ($0.agent?.rawValue ?? "", $0.scope.rawValue, $0.name, $0.sourceFile) < ($1.agent?.rawValue ?? "", $1.scope.rawValue, $1.name, $1.sourceFile) }
    }

    private static func expandTilde(_ path: String, home: String) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + path.dropFirst() }
        return path
    }

    // MARK: - Per-Agent Readers

    private static func discoverClaude(home: URL, project: String?, env: [String: String]) -> [MCPServerSpec] {
        var out: [MCPServerSpec] = []
        let claudeDir = (env["CLAUDE_CONFIG_DIR"]?.isEmpty == false)
            ? URL(fileURLWithPath: expandTilde(env["CLAUDE_CONFIG_DIR"]!, home: home.path))
            : home.appending(path: ".claude")
        let stateFile = (env["CLAUDE_CONFIG_DIR"]?.isEmpty == false ? claudeDir : home).appending(path: ".claude.json")
        var disabledProjectServers = Set<String>()
        if let state = MCPJSONSupport.parseJSONCObject(at: stateFile) {
            if let userServers = state["mcpServers"] as? [String: Any] {
                out += parseJSONServerMap(userServers, agent: .claude, scope: .user, projectPath: nil, sourceFile: stateFile.path)
            }
            if let project, let projects = state["projects"] as? [String: Any],
               let entry = matchingProjectEntry(projects, project: project) {
                let disabled = Set((entry["disabledMcpServers"] as? [String]) ?? [])
                disabledProjectServers = Set((entry["disabledMcpjsonServers"] as? [String]) ?? [])
                if let localServers = entry["mcpServers"] as? [String: Any] {
                    out += parseJSONServerMap(localServers, agent: .claude, scope: .local, projectPath: project,
                                              sourceFile: stateFile.path, disabledNames: disabled)
                }
            }
        }
        if let project {
            let dotMCP = URL(fileURLWithPath: project).appending(path: ".mcp.json")
            if let obj = MCPJSONSupport.parseJSONCObject(at: dotMCP),
               let map = (obj["mcpServers"] as? [String: Any]) ?? (obj["servers"] as? [String: Any]) {
                out += parseJSONServerMap(map, agent: .claude, scope: .project, projectPath: project,
                                          sourceFile: dotMCP.path, disabledNames: disabledProjectServers)
            }
        }
        return out
    }

    private static func matchingProjectEntry(_ projects: [String: Any], project: String) -> [String: Any]? {
        if let exact = projects[project] as? [String: Any] { return exact }
        let canonical = URL(fileURLWithPath: project).resolvingSymlinksInPath().standardizedFileURL.path
        if let direct = projects[canonical] as? [String: Any] { return direct }
        for (key, value) in projects.sorted(by: { $0.key < $1.key }) {
            guard !key.isEmpty, let entry = value as? [String: Any] else { continue }
            let keyCanonical = URL(fileURLWithPath: key).resolvingSymlinksInPath().standardizedFileURL.path
            if keyCanonical == canonical { return entry }
        }
        return nil
    }

    private static func discoverCodex(home: URL, project: String?, env: [String: String]) -> [MCPServerSpec] {
        var out: [MCPServerSpec] = []
        let codexHome = (env["CODEX_HOME"]?.isEmpty == false)
            ? URL(fileURLWithPath: expandTilde(env["CODEX_HOME"]!, home: home.path))
            : home.appending(path: ".codex")
        let userConfig = codexHome.appending(path: "config.toml")
        if let text = MCPJSONSupport.readBoundedUTF8(at: userConfig) {
            out += parseCodexTOML(text, scope: .user, projectPath: nil, sourceFile: userConfig.path)
        }
        if let project {
            let projectConfig = URL(fileURLWithPath: project).appending(path: ".codex/config.toml")
            if let text = MCPJSONSupport.readBoundedUTF8(at: projectConfig) {
                out += parseCodexTOML(text, scope: .project, projectPath: project, sourceFile: projectConfig.path)
            }
        }
        return out
    }

    private static func discoverAntigravity(home: URL) -> [MCPServerSpec] {
        let candidates = [
            home.appending(path: ".gemini/config/mcp_config.json"),
            home.appending(path: ".gemini/antigravity/mcp_config.json"),
        ]
        for file in candidates {
            if let obj = MCPJSONSupport.parseJSONCObject(at: file),
               let map = obj["mcpServers"] as? [String: Any] {
                return parseJSONServerMap(map, agent: .antigravity, scope: .user, projectPath: nil, sourceFile: file.path)
            }
        }
        return []
    }

    private static func discoverCursor(home: URL, project: String?) -> [MCPServerSpec] {
        var out: [MCPServerSpec] = []
        let userFile = home.appending(path: ".cursor/mcp.json")
        if let obj = MCPJSONSupport.parseJSONCObject(at: userFile),
           let map = obj["mcpServers"] as? [String: Any] {
            out += parseJSONServerMap(map, agent: .cursor, scope: .user, projectPath: nil, sourceFile: userFile.path)
        }
        if let project {
            let projFile = URL(fileURLWithPath: project).appending(path: ".cursor/mcp.json")
            if let obj = MCPJSONSupport.parseJSONCObject(at: projFile),
               let map = obj["mcpServers"] as? [String: Any] {
                out += parseJSONServerMap(map, agent: .cursor, scope: .project, projectPath: project, sourceFile: projFile.path)
            }
        }
        return out
    }

    private static func discoverOpenCode(home: URL, project: String?, env: [String: String]) -> [MCPServerSpec] {
        var out: [MCPServerSpec] = []
        let configRoot = (env["XDG_CONFIG_HOME"]?.isEmpty == false)
            ? URL(fileURLWithPath: expandTilde(env["XDG_CONFIG_HOME"]!, home: home.path))
            : home.appending(path: ".config")
        let userCandidates = [
            configRoot.appending(path: "opencode/opencode.jsonc"),
            configRoot.appending(path: "opencode/opencode.json"),
        ]
        for file in userCandidates {
            if let obj = MCPJSONSupport.parseJSONCObject(at: file),
               let map = obj["mcp"] as? [String: Any] {
                out += parseOpenCodeMap(map, scope: .user, projectPath: nil, sourceFile: file.path)
                break
            }
        }
        if let project {
            let projCandidates = [
                URL(fileURLWithPath: project).appending(path: "opencode.jsonc"),
                URL(fileURLWithPath: project).appending(path: "opencode.json"),
            ]
            for file in projCandidates {
                if let obj = MCPJSONSupport.parseJSONCObject(at: file),
                   let map = obj["mcp"] as? [String: Any] {
                    out += parseOpenCodeMap(map, scope: .project, projectPath: project, sourceFile: file.path)
                    break
                }
            }
        }
        return out
    }

    private static func discoverCopilot(home: URL, env: [String: String]) -> [MCPServerSpec] {
        let copilotHome = (env["COPILOT_HOME"]?.isEmpty == false)
            ? URL(fileURLWithPath: expandTilde(env["COPILOT_HOME"]!, home: home.path))
            : home.appending(path: ".copilot")
        let file = copilotHome.appending(path: "mcp-config.json")
        guard let obj = MCPJSONSupport.parseJSONCObject(at: file),
              let map = obj["mcpServers"] as? [String: Any] else { return [] }
        return parseJSONServerMap(map, agent: .copilot, scope: .user, projectPath: nil, sourceFile: file.path)
    }

    // MARK: - Format Parsers

    private static func inferTransport(rawType: String?, command: String?, url: String?, hasHTTPURL: Bool = false) -> MCPTransport {
        switch rawType?.lowercased() {
        case "stdio", "local": return .stdio
        case "http", "streamable-http", "streamable_http", "streamablehttp", "remote": return .http
        case "sse": return .sse
        case "ws", "websocket": return .ws
        default:
            if let command, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .stdio }
            if hasHTTPURL { return .http }
            if let url {
                let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
                let lower = trimmed.lowercased()
                if lower.hasPrefix("ws://") || lower.hasPrefix("wss://") { return .ws }
                let beforeQuery = trimmed.prefix { $0 != "?" && $0 != "#" }
                if let schemeRange = beforeQuery.range(of: "://") {
                    let afterScheme = beforeQuery[schemeRange.upperBound...]
                    if let pathStart = afterScheme.firstIndex(of: "/"),
                       afterScheme[pathStart...].split(separator: "/").last?.lowercased() == "sse" {
                        return .sse
                    }
                }
                return .http
            }
            return .unknown
        }
    }

    public static func parseJSONServerMap(
        _ map: [String: Any],
        agent: MCPAgent,
        scope: MCPConfigScope,
        projectPath: String?,
        sourceFile: String,
        disabledNames: Set<String> = []
    ) -> [MCPServerSpec] {
        var specs: [MCPServerSpec] = []
        for (name, raw) in map.sorted(by: { $0.key < $1.key }) {
            guard let def = raw as? [String: Any] else { continue }
            let command = def["command"] as? String
            let args = (def["args"] as? [Any])?.compactMap { $0 as? String } ?? []
            let httpURL = def["httpUrl"] as? String
            let url = httpURL ?? (def["url"] as? String) ?? (def["serverUrl"] as? String)
            let rawType = (def["type"] as? String) ?? (def["transport"] as? String)
            let transport = inferTransport(rawType: rawType, command: command, url: url, hasHTTPURL: httpURL != nil)
            let env = stringMap(def["env"] ?? def["environment"])
            let headers = stringMap(def["headers"] ?? def["http_headers"])
            let cwd = def["cwd"] as? String
            let disabledFlag = jsonBool(def["disabled"]) == true || jsonBool(def["enabled"]) == false || disabledNames.contains(name)
            let timeout = jsonPositiveDouble(def["startup_timeout_sec"])
                ?? jsonPositiveDouble(def["startup_timeout_ms"]).map { $0 / 1000.0 }
                ?? jsonPositiveDouble(def["timeout"]).map { $0 / 1000.0 }
            specs.append(MCPServerSpec(
                name: name, agent: agent, scope: scope, transport: transport,
                command: command, args: args, env: env, url: url, headers: headers,
                cwd: cwd, sourceFile: sourceFile, projectPath: projectPath,
                enabled: !disabledFlag, startupTimeoutSec: timeout
            ))
        }
        return specs
    }

    private static func parseOpenCodeMap(_ map: [String: Any], scope: MCPConfigScope, projectPath: String?, sourceFile: String) -> [MCPServerSpec] {
        var specs: [MCPServerSpec] = []
        for (name, raw) in map.sorted(by: { $0.key < $1.key }) {
            guard let def = raw as? [String: Any] else { continue }
            let rawType = (def["type"] as? String) ?? (def["transport"] as? String)
            let commandArray = (def["command"] as? [Any])?.compactMap { $0 as? String } ?? []
            let command = commandArray.first ?? (def["command"] as? String)
            let args = commandArray.count > 1 ? Array(commandArray.dropFirst()) : ((def["args"] as? [Any])?.compactMap { $0 as? String } ?? [])
            let url = def["url"] as? String
            let transport = inferTransport(rawType: rawType, command: command, url: url)
            let env = stringMap(def["environment"] ?? def["env"])
            let headers = stringMap(def["headers"] ?? def["http_headers"])
            let cwd = def["cwd"] as? String
            let enabled = (jsonBool(def["enabled"]) ?? true) && (jsonBool(def["disabled"]) != true)
            let timeout = jsonPositiveDouble(def["startup_timeout_sec"])
                ?? jsonPositiveDouble(def["startup_timeout_ms"]).map { $0 / 1000.0 }
                ?? jsonPositiveDouble(def["timeout"]).map { $0 / 1000.0 }
            specs.append(MCPServerSpec(
                name: name, agent: .opencode, scope: scope, transport: transport,
                command: command, args: args, env: env, url: url, headers: headers,
                cwd: cwd, sourceFile: sourceFile, projectPath: projectPath,
                enabled: enabled, startupTimeoutSec: timeout
            ))
        }
        return specs
    }

    /// Lightweight TOML section reader for Codex `[mcp_servers.<name>]` and its `env` / `http_headers` tables.
    public static func parseCodexTOML(_ text: String, scope: MCPConfigScope, projectPath: String?, sourceFile: String) -> [MCPServerSpec] {
        struct Draft {
            var type: String?
            var command: String?
            var args: [String] = []
            var url: String?
            var env: [String: String] = [:]
            var headers: [String: String] = [:]
            var envHeaders: [String: String] = [:]
            var bearerTokenEnvVar: String?
            var cwd: String?
            var enabled: Bool = true
            var startupTimeoutSec: Double?
            var startupTimeoutMs: Double?
        }
        var drafts: [String: Draft] = [:]
        var section: [String] = []
        let cleanText = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text

        for line in logicalTOMLLines(cleanText) {
            guard !line.isEmpty else { continue }
            if line.hasPrefix("[[") && line.hasSuffix("]]") {
                // Array-of-tables headers are outside `[mcp_servers.*]`; reset section so keys never bleed.
                section = []
                continue
            }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                let inner = String(line.dropFirst().dropLast())
                section = splitTOMLKeyPath(inner)
                continue
            }
            guard let eq = firstUnquotedEquals(in: line) else { continue }
            let lhs = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
            let rawVal = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            let fullPath = section + splitTOMLKeyPath(lhs)
            guard fullPath.first == "mcp_servers", fullPath.count >= 3 else { continue }
            let serverName = fullPath[1]
            var draft = drafts[serverName] ?? Draft()

            if fullPath.count == 3 {
                switch fullPath[2] {
                case "type", "transport": draft.type = parseTOMLString(rawVal)
                case "command": draft.command = parseTOMLString(rawVal)
                case "url": draft.url = parseTOMLString(rawVal)
                case "cwd": draft.cwd = parseTOMLString(rawVal)
                case "args": draft.args = parseTOMLStringArray(rawVal)
                case "enabled":
                    if rawVal == "false" { draft.enabled = false }
                    else if rawVal == "true" { draft.enabled = true }
                case "startup_timeout_sec":
                    if let v = parseTOMLPositiveDouble(rawVal) { draft.startupTimeoutSec = v }
                case "startup_timeout_ms":
                    if let v = parseTOMLPositiveDouble(rawVal) { draft.startupTimeoutMs = v }
                case "bearer_token_env_var":
                    if let v = parseTOMLString(rawVal), isValidEnvVarName(v) { draft.bearerTokenEnvVar = v }
                case "env":
                    draft.env.merge(parseTOMLInlineStringTable(rawVal)) { _, new in new }
                case "http_headers":
                    draft.headers.merge(parseTOMLInlineStringTable(rawVal)) { _, new in new }
                case "env_http_headers":
                    for (k, v) in parseTOMLInlineStringTable(rawVal) where isValidEnvVarName(v) {
                        draft.envHeaders[k] = "${\(v)}"
                    }
                default: break
                }
            } else if fullPath.count == 4 {
                let entryKey = fullPath[3]
                if fullPath[2] == "env", let v = parseTOMLString(rawVal) {
                    draft.env[entryKey] = v
                } else if fullPath[2] == "http_headers", let v = parseTOMLString(rawVal) {
                    draft.headers[entryKey] = v
                } else if fullPath[2] == "env_http_headers", let v = parseTOMLString(rawVal), isValidEnvVarName(v) {
                    draft.envHeaders[entryKey] = "${\(v)}"
                }
            }
            drafts[serverName] = draft
        }

        return drafts.sorted(by: { $0.key < $1.key }).map { name, d in
            var mergedHeaders: [String: String] = [:]
            func setHeader(_ key: String, _ value: String) {
                let lower = key.lowercased()
                for existing in mergedHeaders.keys where existing.lowercased() == lower {
                    mergedHeaders.removeValue(forKey: existing)
                }
                mergedHeaders[key] = value
            }
            for (k, v) in d.envHeaders.sorted(by: { $0.key < $1.key }) { setHeader(k, v) }
            if let bearer = d.bearerTokenEnvVar {
                setHeader("Authorization", "Bearer ${\(bearer)}")
            }
            for (k, v) in d.headers.sorted(by: { $0.key < $1.key }) { setHeader(k, v) }
            let transport = inferTransport(rawType: d.type, command: d.command, url: d.url)
            let timeout = d.startupTimeoutSec ?? d.startupTimeoutMs.map { $0 / 1000.0 }
            return MCPServerSpec(
                name: name, agent: .codex, scope: scope, transport: transport,
                command: d.command, args: d.args, env: d.env, url: d.url, headers: mergedHeaders,
                cwd: d.cwd, sourceFile: sourceFile, projectPath: projectPath,
                enabled: d.enabled, startupTimeoutSec: timeout
            )
        }
    }

    private static func isValidEnvVarName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first else { return false }
        let isStart = (first.value >= 0x41 && first.value <= 0x5A)
            || (first.value >= 0x61 && first.value <= 0x7A)
            || first.value == 0x5F
        guard isStart else { return false }
        return name.unicodeScalars.allSatisfy { s in
            (s.value >= 0x41 && s.value <= 0x5A)
                || (s.value >= 0x61 && s.value <= 0x7A)
                || (s.value >= 0x30 && s.value <= 0x39)
                || s.value == 0x5F
        }
    }

    private static func jsonBool(_ raw: Any?) -> Bool? {
        guard let num = raw as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() else { return nil }
        return num.boolValue
    }

    private static func jsonPositiveDouble(_ raw: Any?) -> Double? {
        guard let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        let value = num.doubleValue
        return value.isFinite && value > 0 ? value : nil
    }

    private static func stringMap(_ raw: Any?) -> [String: String] {
        guard let dict = raw as? [String: Any] else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in dict {
            if let s = v as? String { out[k] = s }
            else if let b = jsonBool(v) { out[k] = b ? "true" : "false" }
            else if let n = v as? NSNumber, n.doubleValue.isFinite { out[k] = n.stringValue }
        }
        return out
    }

    private static func logicalTOMLLines(_ text: String) -> [String] {
        var result: [String] = []
        var pending = ""
        var bracketDepth = 0
        var braceDepth = 0
        func looksLikeSectionHeader(_ line: String) -> Bool {
            guard line.hasPrefix("["), line.hasSuffix("]"), line.count >= 3 else { return false }
            let inner = (line.hasPrefix("[[") && line.hasSuffix("]]"))
                ? String(line.dropFirst(2).dropLast(2))
                : String(line.dropFirst().dropLast())
            let trimmed = inner.trimmingCharacters(in: .whitespaces)
            guard let first = trimmed.first else { return false }
            if first == "\"" || first == "'" { return trimmed.contains(".") }
            guard first.isASCII && (first.isLetter || first == "_") else { return false }
            let lower = trimmed.lowercased()
            return lower != "true" && lower != "false" && !trimmed.contains(",")
        }
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let stripped = stripTOMLComment(String(rawLine)).trimmingCharacters(in: .whitespaces)
            if stripped.isEmpty { continue }
            if !pending.isEmpty && (bracketDepth > 0 || braceDepth > 0) && looksLikeSectionHeader(stripped) {
                result.append(pending)
                pending = ""
                bracketDepth = 0
                braceDepth = 0
            }
            if pending.isEmpty {
                pending = stripped
            } else {
                pending += " " + stripped
            }
            var inDouble = false, inSingle = false, escaped = false
            for ch in stripped {
                if inDouble {
                    if escaped { escaped = false }
                    else if ch == "\\" { escaped = true }
                    else if ch == "\"" { inDouble = false }
                } else if inSingle {
                    if ch == "'" { inSingle = false }
                } else {
                    switch ch {
                    case "\"": inDouble = true
                    case "'": inSingle = true
                    case "[": bracketDepth += 1
                    case "]": if bracketDepth > 0 { bracketDepth -= 1 }
                    case "{": braceDepth += 1
                    case "}": if braceDepth > 0 { braceDepth -= 1 }
                    default: break
                    }
                }
            }
            if bracketDepth == 0 && braceDepth == 0 {
                result.append(pending)
                pending = ""
            }
        }
        if !pending.isEmpty { result.append(pending) }
        return result
    }

    private static func firstUnquotedEquals(in text: String) -> String.Index? {
        var inDouble = false, inSingle = false, escaped = false
        for idx in text.indices {
            let ch = text[idx]
            if inDouble {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inDouble = false }
            } else if inSingle {
                if ch == "'" { inSingle = false }
            } else if ch == "\"" {
                inDouble = true
            } else if ch == "'" {
                inSingle = true
            } else if ch == "=" {
                return idx
            }
        }
        return nil
    }

    private static func parseTOMLPositiveDouble(_ raw: String) -> Double? {
        let cleaned = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "_", with: "")
        guard let v = Double(cleaned), v.isFinite, v > 0 else { return nil }
        return v
    }

    private static func stripTOMLComment(_ line: String) -> String {
        var inDouble = false, inSingle = false, escaped = false
        for (idx, ch) in line.enumerated() {
            if inDouble {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inDouble = false }
            } else if inSingle {
                if ch == "'" { inSingle = false }
            } else {
                if ch == "\"" { inDouble = true }
                else if ch == "'" { inSingle = true }
                else if ch == "#" { return String(line.prefix(idx)) }
            }
        }
        return line
    }

    private static func splitTOMLKeyPath(_ raw: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var inDouble = false, inSingle = false, escaped = false
        for ch in raw {
            if inDouble {
                if escaped { current.append(ch); escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inDouble = false }
                else { current.append(ch) }
            } else if inSingle {
                if ch == "'" { inSingle = false }
                else { current.append(ch) }
            } else if ch == "\"" {
                inDouble = true
            } else if ch == "'" {
                inSingle = true
            } else if ch == "." {
                parts.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty {
            parts.append(current.trimmingCharacters(in: .whitespaces))
        }
        return parts
    }

    private static func unquoteTOMLKey(_ key: String) -> String {
        parseTOMLString(key) ?? key
    }

    private static func parseTOMLString(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("\""), s.hasSuffix("\""), s.count >= 2 {
            if let decoded = try? JSONSerialization.jsonObject(with: Data(s.utf8), options: [.fragmentsAllowed]) as? String {
                return decoded
            }
            return String(s.dropFirst().dropLast())
        }
        if s.hasPrefix("'"), s.hasSuffix("'"), s.count >= 2 {
            return String(s.dropFirst().dropLast())
        }
        return nil
    }

    private static func parseTOMLStringArray(_ raw: String) -> [String] {
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard s.hasPrefix("["), s.hasSuffix("]") else { return [] }
        let inner = String(s.dropFirst().dropLast())
        var items: [String] = []
        var cur = ""
        var inDouble = false, inSingle = false, escaped = false
        for ch in inner {
            if inDouble {
                cur.append(ch)
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inDouble = false }
            } else if inSingle {
                cur.append(ch)
                if ch == "'" { inSingle = false }
            } else if ch == "\"" {
                inDouble = true; cur.append(ch)
            } else if ch == "'" {
                inSingle = true; cur.append(ch)
            } else if ch == "," {
                if let parsed = parseTOMLString(cur) { items.append(parsed) }
                cur = ""
            } else {
                cur.append(ch)
            }
        }
        if let parsed = parseTOMLString(cur) { items.append(parsed) }
        return items
    }

    private static func parseTOMLInlineStringTable(_ raw: String) -> [String: String] {
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard s.hasPrefix("{"), s.hasSuffix("}") else { return [:] }
        let inner = String(s.dropFirst().dropLast())
        var out: [String: String] = [:]
        var cur = ""
        var inDouble = false, inSingle = false, escaped = false
        func flush() {
            guard let eq = firstUnquotedEquals(in: cur) else { return }
            let k = unquoteTOMLKey(String(cur[..<eq]).trimmingCharacters(in: .whitespaces))
            if let v = parseTOMLString(String(cur[cur.index(after: eq)...])) { out[k] = v }
        }
        for ch in inner {
            if inDouble {
                cur.append(ch)
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inDouble = false }
            } else if inSingle {
                cur.append(ch)
                if ch == "'" { inSingle = false }
            } else if ch == "\"" {
                inDouble = true; cur.append(ch)
            } else if ch == "'" {
                inSingle = true; cur.append(ch)
            } else if ch == "," {
                flush(); cur = ""
            } else {
                cur.append(ch)
            }
        }
        flush()
        return out
    }
}
