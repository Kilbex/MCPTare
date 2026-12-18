import Foundation

/// Connects to an MCP server over stdio, Streamable HTTP, or legacy SSE and measures handshake latency,
/// advertised tools, serialized schema bytes, and estimated token tare.
public enum MCPProbe {
    public static let maxToolPages = 50
    public static let maxCursorBytes = 16_384
    public static let maxTools = 2_000
    public static let handshakeCeiling: Double = 600

    /// Walks every page of `tools/list` with repeated-cursor, cursor-size, page-count, and tool-count guards.
    public static func listTools(
        maxAgentPages: Int? = nil,
        _ page: @Sendable ([String: Any]) async throws -> [String: Any]
    ) async throws -> [[String: Any]] {
        var tools: [[String: Any]] = []
        var cursor: String? = nil
        var seenCursors = Set<String>()
        var pages = 0
        while true {
            var p: [String: Any] = [:]
            if let cursor { p["cursor"] = cursor }
            let r = try await page(p)
            guard let pageTools = r["tools"] as? [[String: Any]] else {
                throw MCPError(description: "invalid tools/list response: missing tools array")
            }
            tools += pageTools
            pages += 1
            guard let next = r["nextCursor"] as? String, !next.isEmpty else { return tools }
            if let maxAgentPages, pages >= maxAgentPages { return tools }
            guard seenCursors.insert(next).inserted else { return tools }
            guard next.utf8.count <= maxCursorBytes else {
                throw MCPError(description: "tools/list limit reached (\(pages) pages); the next cursor is \(next.utf8.count.formatted()) bytes, more than the bench sends back, so the inventory is incomplete")
            }
            guard pages < maxToolPages else {
                throw MCPError(description: "tools/list limit reached (\(maxToolPages) pages); more pages remain, so the inventory is incomplete")
            }
            guard tools.count < maxTools else {
                throw MCPError(description: "tools/list limit reached (\(maxTools) tools); more pages remain, so the inventory is incomplete")
            }
            cursor = next
        }
    }

    /// Whether a client following `strictCapabilities` (Claude Code's rule) queries `tools/list`.
    public static func asksForTools(strictCapabilities: Bool, initializeResult: [String: Any]) -> Bool {
        guard strictCapabilities else { return true }
        guard let declared = (initializeResult["capabilities"] as? [String: Any])?["tools"],
              !(declared is NSNull) else { return false }
        return (declared as? Bool) != false
    }

    /// Fills server metadata from an `initialize` JSON-RPC result.
    public static func fillInitialize(_ result: inout MCPBenchResult, from initRes: [String: Any]) {
        result.protocolVersion = initRes["protocolVersion"] as? String
        if let info = initRes["serverInfo"] as? [String: Any] {
            result.serverName = info["name"] as? String
            result.serverVersion = info["version"] as? String
        }
    }

    /// Measures serialized schema bytes and estimated tokens for each tool returned by `tools/list`.
    public static func applyTools(_ result: inout MCPBenchResult, _ tools: [[String: Any]]) {
        var infos: [MCPToolInfo] = []
        var bytes = 0, tokens = 0
        for t in tools {
            let name = t["name"] as? String ?? "?"
            let desc = t["description"] as? String ?? ""
            var schema: [String: Any] = ["name": name, "description": desc, "input_schema": t["inputSchema"] ?? [:]]
            if !JSONSerialization.isValidJSONObject(schema) { schema["input_schema"] = [String: Any]() }
            let data = (try? JSONSerialization.data(withJSONObject: schema)) ?? Data()
            let tk = TokenEstimator.estimate(String(decoding: data, as: UTF8.self), kind: .json)
            infos.append(MCPToolInfo(name: name, description: String(desc.prefix(300)), schemaTokensEstimate: tk, schemaBytes: data.count))
            bytes += data.count
            tokens += tk
        }
        result.tools = infos.sorted { $0.schemaTokensEstimate > $1.schemaTokensEstimate }
        result.toolCount = tools.count
        result.schemaBytes = bytes
        result.schemaTokensEstimate = tokens
    }

    /// Formats transport errors while classifying macOS App Transport Security refusals accurately.
    public static func errorText(_ error: any Error) -> String {
        let ns = error as NSError
        let refusals = [ns] + ((ns.userInfo[NSUnderlyingErrorKey] as? NSError).map { [$0] } ?? [])
        if refusals.contains(where: { $0.domain == NSURLErrorDomain && $0.code == NSURLErrorAppTransportSecurityRequiresSecureConnection }) {
            return "transport http without TLS to a named host is not supported by the bench: macOS refuses it to an app, and the agent itself is not restricted"
        }
        return "\(error)"
    }

    /// Runs the standard MCP initialize + `tools/list` + optional `resources/list` and `prompts/list` handshake over a remote transport.
    public static func benchRemote(
        _ client: some MCPRemoteClient,
        result: inout MCPBenchResult,
        maxAgentPages: Int? = nil,
        strictCapabilities: Bool = false,
        initParams: [String: Any],
        timeout: Double,
        handshake: Double
    ) async throws {
        let t0 = Date()
        result.failedStage = .initialize
        let initRes = try await client.request("initialize", params: initParams, timeout: handshake, isNotification: false)
        result.initializeMs = Date().timeIntervalSince(t0) * 1000
        fillInitialize(&result, from: initRes)
        _ = try await client.request("notifications/initialized", params: [:], timeout: min(timeout, 10), isNotification: true)
        if asksForTools(strictCapabilities: strictCapabilities, initializeResult: initRes) {
            result.failedStage = .tools
            let t1 = Date()
            let tools = try await listTools(maxAgentPages: maxAgentPages) {
                try await client.request("tools/list", params: $0, timeout: handshake, isNotification: false)
            }
            result.toolsListMs = Date().timeIntervalSince(t1) * 1000
            applyTools(&result, tools)
        }
        if let r = try? await client.request("resources/list", params: [:], timeout: min(timeout, 10), isNotification: false) {
            result.resourceCount = ((r["resources"] as? [Any]) ?? []).count
        }
        if let r = try? await client.request("prompts/list", params: [:], timeout: min(timeout, 10), isNotification: false) {
            result.promptCount = ((r["prompts"] as? [Any]) ?? []).count
        }
        try Task.checkCancellation()
    }

    /// Probes one standalone `MCPServerSpec` and returns its latency, tool catalog, and token tare.
    public static func probe(
        _ spec: MCPServerSpec,
        timeout: Double = 20,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        clientName: String = MCPTareBuildInfo.name,
        clientVersion: String = MCPTareBuildInfo.version
    ) async -> MCPBenchResult {
        let started = Date()
        var result = MCPBenchResult(
            serverId: spec.id, date: started, ok: false, error: nil,
            initializeMs: 0, toolsListMs: 0, totalMs: 0,
            toolCount: 0, resourceCount: 0, promptCount: 0,
            schemaBytes: 0, schemaTokensEstimate: 0,
            serverName: nil, serverVersion: nil, protocolVersion: nil,
            tools: [], stderrTail: "", resolvedCommand: nil
        )
        let bracedOnly = spec.agent == .claude
        let home = (environment["HOME"]?.isEmpty == false)
            ? environment["HOME"]!
            : FileManager.default.homeDirectoryForCurrentUser.path
        var placeholders: [String: String] = ["userHome": home, "pathSeparator": "/"]
        if let project = spec.projectPath {
            placeholders["workspaceFolder"] = project
            placeholders["workspaceFolderBasename"] = URL(fileURLWithPath: project).lastPathComponent
            placeholders["CLAUDE_PROJECT_DIR"] = project
        }
        let login = environment.merging(placeholders) { _, p in p }
        var env = login
        for (k, v) in spec.env {
            env[k] = MCPEnvExpansion.expand(v, env: login, bracedOnly: bracedOnly, homePath: home)
        }
        let baseTimeout = timeout.isFinite && timeout > 0 ? min(timeout, handshakeCeiling) : 20
        let configuredTimeout = spec.startupTimeoutSec.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 0
        let handshake = max(baseTimeout, min(configuredTimeout, handshakeCeiling))
        let initParams: [String: Any] = [
            "protocolVersion": "2025-06-18",
            "capabilities": [:],
            "clientInfo": ["name": clientName, "version": clientVersion],
        ]

        var activeStdioClient: MCPStdioClient?
        var redactedFullStderr: String?

        do {
            try Task.checkCancellation()
            if let refusal = MCPCheckPolicyRules.launchRefusal(executable: spec.command ?? "", args: spec.args, cwd: spec.cwd, env: env) {
                result.failedStage = .configuration
                throw MCPError(description: refusal)
            }
            switch spec.transport {
            case .stdio:
                guard let cmd = spec.command, !cmd.isEmpty else {
                    result.failedStage = .configuration
                    throw MCPError(description: "no command configured")
                }
                let expandedCmd = MCPEnvExpansion.expand(cmd, env: env, bracedOnly: bracedOnly, homePath: home)
                let cwd: String? = spec.cwd.map { rawCwd in
                    let expanded = MCPEnvExpansion.expand(rawCwd, env: env, bracedOnly: bracedOnly, homePath: home)
                    let tildeExpanded: String
                    if expanded == "~" { tildeExpanded = home }
                    else if expanded.hasPrefix("~/") { tildeExpanded = home + expanded.dropFirst() }
                    else { tildeExpanded = expanded }
                    if tildeExpanded.hasPrefix("/") {
                        return URL(fileURLWithPath: tildeExpanded).standardizedFileURL.path
                    }
                    let relativeBase = spec.projectPath
                        ?? (spec.scope == .adhoc ? FileManager.default.currentDirectoryPath : home)
                    return URL(fileURLWithPath: tildeExpanded, relativeTo: URL(fileURLWithPath: relativeBase, isDirectory: true)).standardizedFileURL.path
                } ?? spec.projectPath
                result.failedStage = .workingDirectory
                if let cwd {
                    var isDir: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: cwd, isDirectory: &isDir), isDir.boolValue else {
                        throw MCPError(description: "working directory does not exist or cannot be read: \(cwd)")
                    }
                }
                let sourceDir = spec.projectPath == nil && !spec.sourceFile.isEmpty
                    ? URL(fileURLWithPath: spec.sourceFile).deletingLastPathComponent().path
                    : nil
                result.failedStage = .executable
                guard let exe = MCPCheckPolicyRules.executable(expandedCmd, environment: env, workingDirectory: cwd, sourceDirectory: sourceDir, serverName: spec.name, fallbackHome: home) else {
                    throw MCPError(description: "command not found: \(cmd)")
                }
                result.resolvedCommand = exe
                let args = spec.args.map { MCPEnvExpansion.expand($0, env: env, bracedOnly: bracedOnly, homePath: home) }
                if let why = MCPCheckPolicyRules.launchRefusal(executable: exe, args: args, cwd: cwd, env: env) {
                    result.failedStage = .configuration
                    throw MCPError(description: why)
                }
                let client = MCPStdioClient(executable: exe, args: args, env: env, cwd: cwd)
                activeStdioClient = client
                result.failedStage = .executable
                try client.start()
                let t0 = Date()
                result.failedStage = .initialize
                let initRes = try await client.request("initialize", params: initParams, timeout: handshake)
                result.initializeMs = Date().timeIntervalSince(t0) * 1000
                fillInitialize(&result, from: initRes)
                client.notify("notifications/initialized")
                if asksForTools(strictCapabilities: spec.agent?.requiresDeclaredToolsCapability ?? false, initializeResult: initRes) {
                    result.failedStage = .tools
                    let t1 = Date()
                    let tools = try await listTools(maxAgentPages: spec.agent?.maxToolPages) {
                        try await client.request("tools/list", params: $0, timeout: handshake)
                    }
                    result.toolsListMs = Date().timeIntervalSince(t1) * 1000
                    applyTools(&result, tools)
                }
                if let r = try? await client.request("resources/list", timeout: min(baseTimeout, 10)) {
                    result.resourceCount = ((r["resources"] as? [Any]) ?? []).count
                }
                if let r = try? await client.request("prompts/list", timeout: min(baseTimeout, 10)) {
                    result.promptCount = ((r["prompts"] as? [Any]) ?? []).count
                }
                try Task.checkCancellation()
                result.ok = true
                result.failedStage = nil
            case .http, .sse:
                guard let raw = spec.url,
                      let url = URL(string: MCPEnvExpansion.expand(raw, env: env, bracedOnly: bracedOnly, homePath: home)),
                      ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                      let host = url.host, !host.isEmpty else {
                    result.failedStage = .configuration
                    throw MCPError(description: "invalid URL")
                }
                let headers = spec.headers.mapValues { MCPEnvExpansion.expand($0, env: env, bracedOnly: bracedOnly, homePath: home) }
                for (name, value) in headers {
                    guard !name.isEmpty,
                          name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "!#$%&'*+-.^_`|~".contains($0)) }) else {
                        result.failedStage = .configuration
                        throw MCPError(description: "invalid HTTP header name in server configuration")
                    }
                    if name.lowercased() == "host" {
                        result.failedStage = .policy
                        throw MCPError(description: "Remove the custom Host header so the request goes to the configured destination.")
                    }
                    if value.rangeOfCharacter(from: .newlines) != nil || value.unicodeScalars.contains("\u{0}") {
                        result.failedStage = .configuration
                        throw MCPError(description: "HTTP header value contains line breaks or NUL characters")
                    }
                }
                let redirects = MCPRedirectPolicy()
                if spec.transport == .sse {
                    let client = MCPSSEClient(url: url, headers: headers, redirects: redirects)
                    defer { client.close() }
                    try await benchRemote(client, result: &result, maxAgentPages: spec.agent?.maxToolPages,
                                          strictCapabilities: spec.agent?.requiresDeclaredToolsCapability ?? false,
                                          initParams: initParams, timeout: baseTimeout, handshake: handshake)
                } else {
                    let client = MCPHTTPClient(url: url, headers: headers, redirects: redirects)
                    try await benchRemote(client, result: &result, maxAgentPages: spec.agent?.maxToolPages,
                                          strictCapabilities: spec.agent?.requiresDeclaredToolsCapability ?? false,
                                          initParams: initParams, timeout: baseTimeout, handshake: handshake)
                }
                result.ok = true
                result.failedStage = nil
            case .ws, .unknown:
                result.failedStage = spec.transport == .unknown ? .configuration : .connection
                throw MCPError(description: "transport \(spec.transport.rawValue) is not supported by the bench")
            }
        } catch {
            if let client = activeStdioClient {
                let fullStderr = MCPRedactor.redactUnbounded(client.stderrText, spec: spec, environment: environment)
                redactedFullStderr = fullStderr
                result.stderrTail = String(fullStderr.suffix(2000))
                if let rec = client.recordedTermination, error as? MCPError == rec.error {
                    let trimmed = fullStderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    let exitMessage = "server \(rec.why)" + (trimmed.isEmpty ? "" : ": \(trimmed.suffix(300))")
                    result.error = MCPRedactor.redact(exitMessage, spec: spec, environment: environment)
                } else {
                    result.error = MCPRedactor.redact(errorText(error), spec: spec, environment: environment)
                }
            } else {
                result.error = MCPRedactor.redact(errorText(error), spec: spec, environment: environment)
            }
            result.httpStatusCode = (error as? MCPError)?.httpStatusCode
        }
        if let client = activeStdioClient {
            if redactedFullStderr == nil {
                result.stderrTail = MCPRedactor.redactTail(client.stderrText, maxLength: 2000, spec: spec, environment: environment)
            }
            await client.stopAndWait()
        }
        result.totalMs = Date().timeIntervalSince(started) * 1000
        return result
    }
}
