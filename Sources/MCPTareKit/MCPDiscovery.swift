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

    /// Reads Codex MCP definitions in ordinary tables, dotted keys, and inline tables.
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
        func readAssignment(_ line: String, in section: [String]) {
            guard let eq = firstUnquotedEquals(in: line) else { return }
            let key = splitTOMLKeyPath(String(line[..<eq]))
            let fullPath = section + key
            guard !key.isEmpty, fullPath.first == "mcp_servers" else { return }
            let rawVal = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)

            // Expand only the server map, individual servers and their string maps.
            // Each descent adds a key, so arbitrary nested values cannot extend recursion.
            let isStringMap = fullPath.count == 3 && ["env", "http_headers", "env_http_headers"].contains(fullPath[2])
            if fullPath.count < 3 || isStringMap {
                guard rawVal.hasPrefix("{"), rawVal.hasSuffix("}") else { return }
                for entry in splitTOML(String(rawVal.dropFirst().dropLast()), separator: ",") {
                    readAssignment(entry, in: fullPath)
                }
                return
            }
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
                case "bearer_token_env_var": draft.bearerTokenEnvVar = parseTOMLString(rawVal)
                default: break
                }
            } else if fullPath.count == 4 {
                let entryKey = fullPath[3]
                if fullPath[2] == "env", let v = parseTOMLString(rawVal) {
                    draft.env[entryKey] = v
                } else if fullPath[2] == "http_headers", let v = parseTOMLString(rawVal) {
                    draft.headers[entryKey] = v
                } else if fullPath[2] == "env_http_headers", let v = parseTOMLString(rawVal) {
                    draft.envHeaders[entryKey] = v
                }
            }
            drafts[serverName] = draft
        }

        var section: [String]? = []
        let cleanText = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        for line in logicalTOMLLines(cleanText) {
            if line.hasPrefix("[[") && line.hasSuffix("]]") {
                // Keys below an array-of-tables belong to that element, never to the root.
                section = nil
            } else if line.hasPrefix("[") && line.hasSuffix("]") {
                let path = splitTOMLKeyPath(String(line.dropFirst().dropLast()))
                section = path.isEmpty ? nil : path
            } else if let section {
                readAssignment(line, in: section)
            }
        }

        return drafts.sorted(by: { $0.key < $1.key }).map { name, d in
            let mergedHeaders = codexHeaders(httpHeaders: d.headers, envHTTPHeaders: d.envHeaders,
                                             bearerTokenEnvVar: d.bearerTokenEnvVar)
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

    /// Merges raw Codex header settings case-insensitively without reading the environment.
    /// Explicit headers override the bearer token, which overrides environment-backed headers.
    public static func codexHeaders(
        httpHeaders: [String: String],
        envHTTPHeaders: [String: String],
        bearerTokenEnvVar: String?
    ) -> [String: String] {
        var merged: [String: (String, String)] = [:]
        for (name, variable) in envHTTPHeaders.sorted(by: { $0.key < $1.key }) where isValidEnvVarName(variable) {
            merged[name.lowercased()] = (name, "${\(variable)}")
        }
        if let bearerTokenEnvVar, isValidEnvVarName(bearerTokenEnvVar) {
            merged["authorization"] = ("Authorization", "Bearer ${\(bearerTokenEnvVar)}")
        }
        for (name, value) in httpHeaders.sorted(by: { $0.key < $1.key }) {
            merged[name.lowercased()] = (name, value)
        }
        return Dictionary(uniqueKeysWithValues: merged.values)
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

    // Split only at top level. Commas in argument arrays and inline tables, and dots
    // in quoted keys, belong to their values. Keep escapes until the string is decoded.
    private static func splitTOML(_ text: String, separator: Character) -> [String] {
        var parts: [String] = []
        var start = text.startIndex
        var quote: Character?
        var escaped = false
        var depth = 0
        for index in text.indices {
            let ch = text[index]
            if let delimiter = quote {
                if escaped { escaped = false }
                else if delimiter == "\"" && ch == "\\" { escaped = true }
                else if ch == delimiter { quote = nil }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == "[" || ch == "{" {
                depth += 1
            } else if ch == "]" || ch == "}" {
                guard depth > 0 else { return [] }
                depth -= 1
            } else if ch == separator && depth == 0 {
                parts.append(String(text[start..<index]))
                start = text.index(after: index)
            }
        }
        guard quote == nil, depth == 0 else { return [] }
        parts.append(String(text[start...]))
        return parts
    }

    private static func splitTOMLKeyPath(_ raw: String) -> [String] {
        var keys: [String] = []
        for part in splitTOML(raw, separator: ".") {
            let key = part.trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { return [] }
            keys.append(parseTOMLString(key) ?? key)
        }
        return keys
    }

    private static func parseTOMLString(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard let quote = s.first, quote == "\"" || quote == "'", s.last == quote, s.count >= 2 else { return nil }
        let body = s.dropFirst().dropLast()
        guard quote == "\"", body.contains("\\") else { return String(body) }
        // Preserve the previous best-effort reading of malformed escapes. Dropping an argument
        // here would also change the position of every argument after it.
        return decodeTOMLEscapes(body) ?? String(body)
    }

    private static func decodeTOMLEscapes(_ body: Substring) -> String? {
        // Codex accepts TOML escapes outside JSON's string syntax. Decode each escape once so a
        // literal backslash followed by a Unicode escape's spelling stays literal.
        var scalars = body.unicodeScalars.makeIterator()
        var value = ""
        while let scalar = scalars.next() {
            guard scalar == "\\" else { value.unicodeScalars.append(scalar); continue }
            guard let escape = scalars.next() else { return nil }
            switch escape {
            case "\"", "\\": value.unicodeScalars.append(escape)
            case "b": value.append("\u{8}")
            case "t": value.append("\t")
            case "n": value.append("\n")
            case "f": value.append("\u{C}")
            case "r": value.append("\r")
            case "e": value.append("\u{1B}")
            case "x", "u", "U":
                let digits = escape == "x" ? 2 : escape == "u" ? 4 : 8
                var code: UInt32 = 0
                for _ in 0..<digits {
                    guard let digit = scalars.next(), digit.isASCII, let n = Character(digit).hexDigitValue else { return nil }
                    code = (code << 4) | UInt32(n)
                }
                guard let decoded = Unicode.Scalar(code) else { return nil }
                value.unicodeScalars.append(decoded)
            default: return nil
            }
        }
        return value
    }

    private static func parseTOMLStringArray(_ raw: String) -> [String] {
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard s.hasPrefix("["), s.hasSuffix("]") else { return [] }
        return splitTOML(String(s.dropFirst().dropLast()), separator: ",").compactMap(parseTOMLString)
    }
}
