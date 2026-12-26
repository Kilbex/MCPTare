import Foundation
import Testing
@testable import MCPTareKit

@Suite("MCPTareKit")
struct MCPTareTests {
    @Test("TokenEstimator ranks heavier JSON schemas accurately and handles images")
    func tokenEstimatorBasics() {
        #expect(TokenEstimator.estimate("") == 0)
        let small = TokenEstimator.estimate(#"{"name":"ping","description":"Ping","input_schema":{}}"#, kind: .json)
        let large = TokenEstimator.estimate(#"{"name":"search_issues","description":"Search across repositories with rich filters, labels, milestones, assignees, date ranges, and pagination cursors","input_schema":{"type":"object","properties":{"query":{"type":"string"},"limit":{"type":"integer"}}}}"#, kind: .json)
        #expect(small > 0)
        #expect(large > small * 2)
        #expect(TokenEstimator.imageTokens(width: 28, height: 28) == 1)
        #expect(TokenEstimator.imageTokens(width: 56, height: 84) == 6)
        #expect(TokenEstimator.imageTokens(width: 0, height: 100) == TokenEstimator.imageTokensWhenUnknown)
    }

    @Test("JSONRPC distinguishes server requests from responses and answers ping")
    func jsonRPCRules() {
        #expect(JSONRPC.isResponse(["jsonrpc": "2.0", "id": 2, "result": [:]]))
        #expect(!JSONRPC.isResponse(["jsonrpc": "2.0", "id": 2, "method": "ping"]))
        #expect(JSONRPC.responseID(["jsonrpc": "2.0", "id": 2, "result": [:]]) == 2)
        #expect(JSONRPC.responseID(["jsonrpc": "2.0", "id": true, "result": [:]]) == nil)
        #expect(JSONRPC.responseID(["jsonrpc": "2.0", "id": 2, "method": "ping"]) == nil)

        let pingReply = JSONRPC.serverReply(["jsonrpc": "2.0", "id": "srv-1", "method": "ping"])
        #expect(pingReply?["id"] as? String == "srv-1")
        #expect(pingReply?["result"] != nil)

        let unsupported = JSONRPC.serverReply(["jsonrpc": "2.0", "id": 9, "method": "roots/list"])
        let err = unsupported?["error"] as? [String: Any]
        #expect(err?["code"] as? Int == -32601)
    }

    @Test("ServerSentEventDecoder handles split chunks, CRLF, multiline data, and limits")
    func sseDecoder() {
        let stream = "\u{FEFF}: keepalive\r\nevent: endpoint\r\ndata: /messages?sid=1\r\n\r\ndata: {\"jsonrpc\":\"2.0\",\ndata: \"id\":1}\n\n"
        let events = ServerSentEventDecoder.events(in: stream)
        #expect(events.count == 2)
        #expect(events[0] == ServerSentEvent(event: "endpoint", data: "/messages?sid=1"))
        #expect(events[1] == ServerSentEvent(event: "message", data: "{\"jsonrpc\":\"2.0\",\n\"id\":1}"))

        var bounded = ServerSentEventDecoder(maximumBytes: 8)
        for byte in "data: 0123456789\n\n".utf8 { _ = bounded.consume(byte) }
        #expect(bounded.exceededLimit)
    }

    @Test("MCPRedirectPolicy and MCPCheckPolicyRules keep credentials on origin")
    func redirectAndPolicyRules() {
        let http = URL(string: "http://example.com/mcp")!
        let https = URL(string: "https://example.com/mcp")!
        let other = URL(string: "https://evil.example/mcp")!
        #expect(MCPRedirectPolicy.allows(from: http, to: https))
        #expect(!MCPRedirectPolicy.allows(from: https, to: http))
        #expect(!MCPRedirectPolicy.allows(from: https, to: other))

        #expect(MCPCheckPolicyRules.fixedOrigin("https://api.example.com/mcp?token=${TOK}") == "https://api.example.com:443")
        #expect(MCPCheckPolicyRules.fixedOrigin("https://${HOST}/mcp") == nil)
        #expect(MCPCheckPolicyRules.remoteRefusal(url: "https://api.example.com/mcp", headers: ["Host": "evil.com"]) != nil)
        #expect(MCPCheckPolicyRules.remoteRefusal(url: "https://api.example.com/mcp", headers: ["Authorization": "Bearer ${TOKEN}"]) == nil)
        #expect(MCPCheckPolicyRules.launchRefusal(executable: "/bin/echo", args: ["a\u{0}b"], cwd: nil, env: [:]) != nil)
    }

    @Test("MCPRedactor masks credentials, query tokens, and bearer values without erasing ordinary booleans")
    func redactor() {
        #expect(MCPRedactor.namesCredential("GITHUB_TOKEN"))
        #expect(!MCPRedactor.mayBeCredential("false"))
        #expect(!MCPRedactor.mayBeCredential("32000"))
        #expect(MCPRedactor.mayBeCredential("ghp_secret123456"))

        let redacted = MCPRedactor.redact(
            "failed connecting to https://user:pass@api.example.com/mcp?api_key=sekret99 with Bearer abc.def.ghi and token=my_secret_tok",
            url: "https://api.example.com/mcp?api_key=sekret99",
            args: ["--api-key", "supersecretvalue"],
            serverEnv: ["API_TOKEN": "sample_" + String(repeating: "7", count: 9), "TOKENIZERS_PARALLELISM": "false"],
            headers: ["Authorization": "Bearer abc.def.ghi"],
            environment: [:]
        )
        #expect(!redacted.contains("pass"))
        #expect(!redacted.contains("sekret99"))
        #expect(!redacted.contains("abc.def.ghi"))
        #expect(!redacted.contains("my_secret_tok"))
        #expect(redacted.contains("[redacted]"))
    }

    @Test("MCPProbe listTools enforces agent page limits, repeated-cursor stops, and applyTools handles non-finite values")
    func probePaginationAndApplyTools() async throws {
        let all = try await MCPProbe.listTools { params in
            let pages: [[String: Any]] = [
                ["tools": [["name": "t1"]], "nextCursor": "c1"],
                ["tools": [["name": "t2"]], "nextCursor": "c2"],
                ["tools": [["name": "t3"]]],
            ]
            let idx = (params["cursor"] as? String).flatMap { $0 == "c1" ? 1 : ($0 == "c2" ? 2 : 0) } ?? 0
            return pages[idx]
        }
        #expect(all.count == 3)

        let codexLimited = try await MCPProbe.listTools(maxAgentPages: MCPAgent.codex.maxToolPages) { _ in
            ["tools": [["name": "t1"]], "nextCursor": "c1"]
        }
        #expect(codexLimited.count == 1)

        let loopSafe = try await MCPProbe.listTools { _ in ["tools": [["name": "loop"]], "nextCursor": "same"] }
        #expect(loopSafe.count == 2)

        var res = MCPBenchResult(
            serverId: "s", date: Date(), ok: true, error: nil,
            initializeMs: 1, toolsListMs: 1, totalMs: 2, toolCount: 0, resourceCount: 0, promptCount: 0,
            schemaBytes: 0, schemaTokensEstimate: 0, serverName: nil, serverVersion: nil, protocolVersion: nil,
            tools: [], stderrTail: "", resolvedCommand: nil
        )
        MCPProbe.applyTools(&res, [
            ["name": "valid", "description": "Valid tool", "inputSchema": ["type": "object"]],
            ["name": "nan_tool", "description": "Bad schema", "inputSchema": ["limit": Double.infinity]],
        ])
        #expect(res.toolCount == 2)
        #expect(res.schemaTokensEstimate > 0)
        #expect(res.tools.count == 2)
    }

    @Test("MCPDiscovery reads Claude, Codex TOML, Antigravity, Cursor, OpenCode JSONC, and Copilot configs")
    func discoveryAcrossSixAgents() throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "mcptare-discovery-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        // Claude ~/.claude.json
        try Data(#"{"mcpServers":{"mem":{"command":"memopier","args":["serve"]}}}"#.utf8)
            .write(to: tmp.appending(path: ".claude.json"))

        // Codex ~/.codex/config.toml
        try FileManager.default.createDirectory(at: tmp.appending(path: ".codex"), withIntermediateDirectories: true)
        try """
        [mcp_servers.docs]
        command = "npx"
        args = ["-y", "@example/docs-mcp"]
        startup_timeout_sec = 45
        """.write(to: tmp.appending(path: ".codex/config.toml"), atomically: true, encoding: .utf8)

        // Antigravity ~/.gemini/config/mcp_config.json
        try FileManager.default.createDirectory(at: tmp.appending(path: ".gemini/config"), withIntermediateDirectories: true)
        try Data(#"{"mcpServers":{"remote":{"url":"https://mcp.example.com/sse","type":"sse"}}}"#.utf8)
            .write(to: tmp.appending(path: ".gemini/config/mcp_config.json"))

        // Cursor ~/.cursor/mcp.json
        try FileManager.default.createDirectory(at: tmp.appending(path: ".cursor"), withIntermediateDirectories: true)
        try Data(#"{"mcpServers":{"local":{"command":"/usr/bin/true"}}}"#.utf8)
            .write(to: tmp.appending(path: ".cursor/mcp.json"))

        // OpenCode ~/.config/opencode/opencode.jsonc
        try FileManager.default.createDirectory(at: tmp.appending(path: ".config/opencode"), withIntermediateDirectories: true)
        try """
        {
          // comment
          "mcp": {
            "oc": { "type": "local", "command": ["node", "server.js"], },
          },
        }
        """.write(to: tmp.appending(path: ".config/opencode/opencode.jsonc"), atomically: true, encoding: .utf8)

        // Copilot ~/.copilot/mcp-config.json
        try FileManager.default.createDirectory(at: tmp.appending(path: ".copilot"), withIntermediateDirectories: true)
        try Data(#"{"mcpServers":{"gh":{"url":"https://api.githubcopilot.com/mcp"}}}"#.utf8)
            .write(to: tmp.appending(path: ".copilot/mcp-config.json"))

        let specs = MCPDiscovery.discover(homeDirectory: tmp, environment: ["HOME": tmp.path])
        #expect(specs.count == 6)
        #expect(Set(specs.compactMap(\.agent)) == Set(MCPAgent.allCases))
        #expect(specs.first(where: { $0.agent == .codex })?.startupTimeoutSec == 45)
        #expect(specs.first(where: { $0.agent == .antigravity })?.transport == .sse)
        #expect(specs.first(where: { $0.agent == .opencode })?.args == ["server.js"])
    }

    @Test("Live stdio MCP probe succeeds and handles server-initiated ping with colliding ID")
    func liveStdioProbeRoundTrip() async throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "mcptare-stdio-\(UUID().uuidString).py")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let script = """
        import json, sys
        for line in sys.stdin:
            msg = json.loads(line)
            m = msg.get("method")
            i = msg.get("id")
            if m == "initialize":
                print(json.dumps({"jsonrpc":"2.0","id":i,"result":{"protocolVersion":"2025-06-18","capabilities":{"tools":{}},"serverInfo":{"name":"py-fixture","version":"0.2"}}}), flush=True)
            elif m == "tools/list":
                print(json.dumps({"jsonrpc":"2.0","id":2,"method":"ping","params":{}}), flush=True)
                print(json.dumps({"jsonrpc":"2.0","id":i,"result":{"tools":[{"name":"echo","description":"Echo text","inputSchema":{"type":"object","properties":{"text":{"type":"string"}}}}]}}), flush=True)
            elif m == "resources/list":
                print(json.dumps({"jsonrpc":"2.0","id":i,"result":{"resources":[]}}), flush=True)
            elif m == "prompts/list":
                print(json.dumps({"jsonrpc":"2.0","id":i,"result":{"prompts":[]}}), flush=True)
        """
        try script.write(to: tmp, atomically: true, encoding: .utf8)
        let spec = MCPServerSpec(name: "py-fixture", agent: .claude, scope: .adhoc, transport: .stdio, command: "/usr/bin/python3", args: [tmp.path])
        let res = await MCPProbe.probe(spec, timeout: 10)
        #expect(res.ok)
        #expect(res.serverName == "py-fixture")
        #expect(res.toolCount == 1)
        #expect(res.schemaTokensEstimate > 0)
        #expect(res.tools.first?.name == "echo")
    }

    @Test("MCPJSONSupport follows symlinks safely, rejects oversized targets/FIFOs, and strips JSONC/BOM")
    func jsonSupportSymlinkAndBoundedRead() throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "mcptare-json-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        // Symlink to oversized target must be rejected by maxBytes (not fooled by short symlink size)
        let bigFile = tmp.appending(path: "big.json")
        let bigBody = #"{"mcpServers":{"x":{"command":"echo","args":[""# + String(repeating: "a", count: 2048) + #""]}}}"#
        try Data(bigBody.utf8).write(to: bigFile)
        let bigLink = tmp.appending(path: "big-link.json")
        try FileManager.default.createSymbolicLink(at: bigLink, withDestinationURL: bigFile)
        #expect(MCPJSONSupport.parseJSONCObject(at: bigLink, maxBytes: 512) == nil)
        #expect(MCPJSONSupport.parseJSONCObject(at: bigLink, maxBytes: 8192) != nil)

        // UTF-8 BOM + JSONC comments + URLs containing // inside strings
        let bomFile = tmp.appending(path: "bom.jsonc")
        var bomBytes = Data([0xEF, 0xBB, 0xBF])
        bomBytes.append(Data(#"{"url":"https://example.com/mcp",/* block */"ok":true,}"#.utf8))
        try bomBytes.write(to: bomFile)
        let parsed = MCPJSONSupport.parseJSONCObject(at: bomFile)
        #expect(parsed?["url"] as? String == "https://example.com/mcp")
        #expect(parsed?["ok"] as? Bool == true)

        // FIFO must fail immediately without blocking
        let fifo = tmp.appending(path: "pipe.json")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        #expect(MCPJSONSupport.readBoundedUTF8(at: fifo) == nil)

        // Unterminated block comment fails parse
        let unterminated = MCPJSONSupport.stripJSONC(#"{"a":1 /* oops"#)
        #expect(MCPJSONSupport.parseObject(Data(unterminated.utf8)) == nil)
    }

    @Test("MCPEnvExpansion applies :- fallback on empty strings as well as unset variables")
    func envExpansionEmptyFallback() {
        let env = ["EMPTY": "", "SET": "live"]
        #expect(MCPEnvExpansion.expand("${EMPTY:-fallback}", env: env) == "fallback")
        #expect(MCPEnvExpansion.expand("${UNSET:-fallback}", env: env) == "fallback")
        #expect(MCPEnvExpansion.expand("${SET:-fallback}", env: env) == "live")
        #expect(MCPEnvExpansion.expand("${EMPTY}", env: env) == "")
        #expect(MCPEnvExpansion.expand("${UNSET}", env: env) == "${UNSET}")
        #expect(MCPEnvExpansion.expand("$SET ${SET}", env: env, bracedOnly: true) == "$SET live")
    }

    @Test("TokenEstimator handles MIME-wrapped base64 truncation and JPEG 0xFF fill bytes")
    func tokenEstimatorImageEdgeCases() {
        // Minimal 24-byte PNG header (width 640, height 480) padded into a large MIME-wrapped base64 string
        var png = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x02, 0x80, 0x00, 0x00, 0x01, 0xE0,
        ])
        png.append(Data(repeating: 0x00, count: 256))
        let wrapped = png.base64EncodedString(options: [.lineLength76Characters, .endLineWithLineFeed])
        let size = TokenEstimator.imageDimensions(base64: wrapped, maxBytes: 48)
        #expect(size?.width == 640 && size?.height == 480)

        // JPEG with consecutive 0xFF fill bytes before SOF0 (height 300 = 0x012C, width 400 = 0x0190)
        let jpeg = Data([
            0xFF, 0xD8,
            0xFF, 0xFF, 0xFF, 0xC0,
            0x00, 0x0B, 0x08,
            0x01, 0x2C,
            0x01, 0x90,
            0x01, 0x01, 0x11, 0x00,
        ])
        let jpegSize = TokenEstimator.imageDimensions(header: jpeg)
        #expect(jpegSize?.width == 400 && jpegSize?.height == 300)

        // Malformed JPEG with trailing 0xFF fill bytes and no SOF must return nil safely
        let badJpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x04, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
        #expect(TokenEstimator.imageDimensions(header: badJpeg) == nil)
    }

    @Test("MCPRedactor redacts specs safely while preserving pure placeholders and WebSocket URLs")
    func redactorSpecAndWebSocket() {
        let spec = MCPServerSpec(
            name: "srv",
            agent: .claude,
            scope: .user,
            transport: .http,
            command: nil,
            args: ["--api-key", "super_secret_123", "--token=${KEEP_ENV}", "--secret=inline_secret_99"],
            env: [
                "GITHUB_TOKEN": "ghp_live_secret_token",
                "REF_TOKEN": "${MY_GH_TOKEN}",
                "FALLBACK_TOKEN": "${MY_GH_TOKEN:-hardcoded_fallback_secret}",
                "SAFE_FALLBACK": "${MODE:-none}",
                "LOG_LEVEL": "debug",
            ],
            url: "https://user:pass@mcp.example.com/mcp?api_key=sekret99#frag",
            headers: [
                "Authorization": "Bearer sk_live_abc123",
                "Proxy-Authorization": "Bearer ${PROXY_TOKEN}",
                "X-API-Key": "plain_key_xyz",
                "X-Custom": "ok",
            ],
            projectPath: "/tmp/proj"
        )
        let safe = MCPRedactor.redactSpec(spec)
        #expect(safe.url?.contains("pass") == false)
        #expect(safe.url?.contains("sekret99") == false)
        #expect(safe.env["GITHUB_TOKEN"] == "[redacted]")
        #expect(safe.env["REF_TOKEN"] == "${MY_GH_TOKEN}")
        #expect(safe.env["FALLBACK_TOKEN"] == "[redacted]")
        #expect(safe.env["SAFE_FALLBACK"] == "${MODE:-none}")
        #expect(safe.env["LOG_LEVEL"] == "debug")
        #expect(safe.headers["Authorization"] == "Bearer [redacted]")
        #expect(safe.headers["Proxy-Authorization"] == "Bearer ${PROXY_TOKEN}")
        #expect(safe.headers["X-API-Key"] == "[redacted]")
        #expect(safe.headers["X-Custom"] == "ok")
        #expect(safe.args == ["--api-key", "[redacted]", "--token=${KEEP_ENV}", "--secret=[redacted]"])

        // WebSocket credentials redacted too
        let wsOut = MCPRedactor.redact("failed wss://u:pw@ws.example.com/mcp?token=abc", spec: spec, environment: [:])
        #expect(!wsOut.contains("pw"))
        #expect(!wsOut.contains("abc"))
    }

    @Test("ServerSentEventDecoder allows unlimited keepalive comments while bounding unterminated comments")
    func sseKeepaliveComments() {
        var decoder = ServerSentEventDecoder(maximumBytes: 32)
        let stream = String(repeating: ": keepalive\n", count: 20) + "data: {\"ok\":true}\n\n"
        var events: [ServerSentEvent] = []
        for byte in stream.utf8 {
            if let ev = decoder.consume(byte) { events.append(ev) }
        }
        #expect(!decoder.exceededLimit)
        #expect(events == [ServerSentEvent(event: "message", data: "{\"ok\":true}")])

        var unterminated = ServerSentEventDecoder(maximumBytes: 16)
        for byte in (":" + String(repeating: "x", count: 20)).utf8 { _ = unterminated.consume(byte) }
        #expect(unterminated.exceededLimit)
    }

    @Test("MCPDiscovery handles Codex multiline/array-of-tables/bearer TOML, symlinks, Antigravity fallback, and ms timeouts")
    func discoveryEdgeCases() throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "mcptare-disc-edge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let realProj = tmp.appending(path: "real-project")
        let linkProj = tmp.appending(path: "link-project")
        try FileManager.default.createDirectory(at: realProj, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkProj, withDestinationURL: realProj)

        // Claude ~/.claude.json keyed by real path, queried via symlink path + disabledMcpjsonServers
        let claudeState = """
        {
          "projects": {
            "\(realProj.resolvingSymlinksInPath().path)": {
              "mcpServers": { "localSrv": { "command": "/usr/bin/true" } },
              "disabledMcpServers": [],
              "disabledMcpjsonServers": ["projOff"]
            }
          }
        }
        """
        try Data(claudeState.utf8).write(to: tmp.appending(path: ".claude.json"))
        try Data(#"{"mcpServers":{"projOn":{"command":"/usr/bin/true","timeout":60000,"env":{"PORT":3000}},"projOff":{"command":"/usr/bin/true","timeout":true}}}"#.utf8)
            .write(to: realProj.appending(path: ".mcp.json"))

        // Codex TOML with UTF-8 BOM, multiline args, [[projects]] array-of-tables after server, bearer_token_env_var,
        // env_http_headers, startup_timeout_ms, dotted keys, and malformed unclosed bracket recovery
        try FileManager.default.createDirectory(at: tmp.appending(path: ".codex"), withIntermediateDirectories: true)
        let codexToml = "\u{FEFF}" + """
        [unrelated]
        broken = [

        [mcp_servers.docs]
        command = "npx"
        args = [
          "-y",
          "@example/docs-mcp",
        ]
        startup_timeout_ms = 45_000
        env.LOG_LEVEL = "info"

        [[projects]]
        command = "SHOULD_NOT_BLEED"
        mcp_servers.example.command = "ONLY_IN_THIS_ARRAY"
        enabled = false

        [mcp_servers.remote_api]
        url = "https://mcp.example.com/sse?version=1"
        bearer_token_env_var = "API_TOKEN"
        env_http_headers = { "X-Org" = "ORG_ID" }
        """
        try Data(codexToml.utf8).write(to: tmp.appending(path: ".codex/config.toml"))

        // Legacy Antigravity fallback when ~/.gemini/config/mcp_config.json does not exist
        try FileManager.default.createDirectory(at: tmp.appending(path: ".gemini/antigravity"), withIntermediateDirectories: true)
        try Data(#"{"mcpServers":{"ag":{"url":"wss://mcp.example.com/ws"}}}"#.utf8)
            .write(to: tmp.appending(path: ".gemini/antigravity/mcp_config.json"))

        // OpenCode via XDG_CONFIG_HOME with ms timeout and disabled server
        let xdg = tmp.appending(path: "xdg")
        try FileManager.default.createDirectory(at: xdg.appending(path: "opencode"), withIntermediateDirectories: true)
        try Data(#"{"mcp":{"oc":{"type":"local","command":["node","srv.js"],"timeout":12000,"disabled":true}}}"#.utf8)
            .write(to: xdg.appending(path: "opencode/opencode.json"))

        let specs = MCPDiscovery.discover(
            agents: [.claude, .claude, .codex, .antigravity, .opencode],
            projectDirectory: linkProj.path,
            homeDirectory: tmp,
            environment: ["HOME": tmp.path, "XDG_CONFIG_HOME": xdg.path]
        )

        // Duplicate .claude agent must not produce duplicates
        let claudeSpecs = specs.filter { $0.agent == .claude }
        #expect(claudeSpecs.count == 3)
        #expect(claudeSpecs.first(where: { $0.name == "localSrv" })?.scope == .local)
        let projOn = claudeSpecs.first(where: { $0.name == "projOn" })
        #expect(projOn?.enabled == true)
        #expect(projOn?.startupTimeoutSec == 60.0)
        #expect(projOn?.env["PORT"] == "3000")
        let projOff = claudeSpecs.first(where: { $0.name == "projOff" })
        #expect(projOff?.enabled == false)
        #expect(projOff?.startupTimeoutSec == nil)

        // Codex assertions
        let docs = specs.first(where: { $0.agent == .codex && $0.name == "docs" })
        #expect(docs?.command == "npx")
        #expect(docs?.args == ["-y", "@example/docs-mcp"])
        #expect(docs?.enabled == true) // [[projects]] did not bleed!
        #expect(docs?.startupTimeoutSec == 45.0)
        #expect(docs?.env["LOG_LEVEL"] == "info")

        let remoteApi = specs.first(where: { $0.agent == .codex && $0.name == "remote_api" })
        #expect(remoteApi?.transport == .sse)
        #expect(remoteApi?.headers["Authorization"] == "Bearer ${API_TOKEN}")
        #expect(remoteApi?.headers["X-Org"] == "${ORG_ID}")

        // Antigravity legacy fallback & wss transport
        let ag = specs.first(where: { $0.agent == .antigravity })
        #expect(ag?.transport == .ws)

        // OpenCode XDG_CONFIG_HOME & ms timeout & disabled
        let oc = specs.first(where: { $0.agent == .opencode })
        #expect(oc?.enabled == false)
        #expect(oc?.startupTimeoutSec == 12.0)

        // Default homeDirectory: nil honors HOME from environment (e.g. CI / sandboxed HOME override)
        let viaEnvHome = MCPDiscovery.discover(agents: [.antigravity], environment: ["HOME": tmp.path])
        #expect(viaEnvHome.count == 1)
        #expect(viaEnvHome.first?.name == "ag")
    }

    @Test("MCPStdioClient handles pre-start send safely, fast-crash stderr capture, and response size ceilings")
    func stdioErrorAndLifecycleEdgeCases() async throws {
        // Calling send/request before start() must throw cleanly (never raise ObjC exception)
        let unstarted = MCPStdioClient(executable: "/usr/bin/true", args: [], env: [:], cwd: nil)
        do {
            try unstarted.send(["jsonrpc": "2.0", "method": "ping"])
            Issue.record("expected error when sending before start")
        } catch {
            #expect("\(error)".contains("not started"))
        }

        // Fast-crashing server must capture stderr deterministically
        let spec = MCPServerSpec(
            name: "fast-crash",
            transport: .stdio,
            command: "/usr/bin/python3",
            args: ["-c", "import sys; sys.stderr.write('boom: missing token\\n'); sys.stderr.flush(); sys.exit(2)"]
        )
        let crashRes = await MCPProbe.probe(spec, timeout: 5)
        #expect(!crashRes.ok)
        #expect(crashRes.stderrTail.contains("boom: missing token"))
        #expect(crashRes.error?.contains("exited with status 2") == true)

        // Sub-second timeout must format cleanly (not "0 s")
        let stallSpec = MCPServerSpec(
            name: "stall",
            transport: .stdio,
            command: "/usr/bin/python3",
            args: ["-c", "import time; time.sleep(5)"]
        )
        let stallRes = await MCPProbe.probe(stallSpec, timeout: 0.3)
        #expect(!stallRes.ok)
        #expect(stallRes.error?.contains("0.3 s") == true)

        // Oversized response line must trip maximumResponseBytes
        let client = MCPStdioClient(
            executable: "/usr/bin/python3",
            args: ["-c", "import sys; sys.stdin.readline(); print('{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"big\":\"' + 'x'*500 + '\"}}', flush=True)"],
            env: [:],
            cwd: nil,
            maximumResponseBytes: 128
        )
        try client.start()
        defer { client.stop(); client.stop() } // verify stop() is idempotent
        do {
            _ = try await client.request("initialize", timeout: 5)
            Issue.record("expected response size limit error")
        } catch {
            #expect("\(error)".contains("exceeds"))
        }
    }

    @Test("MCPProbe expands tilde cwd, validates workingDirectory/headers, and classifies unsupported transports")
    func probeValidationEdgeCases() async throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "mcptare-probe-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let sub = tmp.appending(path: "sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)

        // Missing cwd fails at .workingDirectory
        let missingCwd = MCPServerSpec(name: "badcwd", transport: .stdio, command: "/usr/bin/true", cwd: tmp.appending(path: "does-not-exist").path)
        let cwdRes = await MCPProbe.probe(missingCwd, timeout: 5)
        #expect(!cwdRes.ok)
        #expect(cwdRes.failedStage == .workingDirectory)

        // Tilde cwd expands against HOME
        let script = """
        import json, os, sys
        for line in sys.stdin:
            msg = json.loads(line)
            m, i = msg.get("method"), msg.get("id")
            if m == "initialize":
                print(json.dumps({"jsonrpc":"2.0","id":i,"result":{"protocolVersion":"2025-06-18","capabilities":{"tools":{}},"serverInfo":{"name":os.path.basename(os.getcwd()),"version":"1"}}}), flush=True)
            elif m == "tools/list":
                print(json.dumps({"jsonrpc":"2.0","id":i,"result":{"tools":[]}}), flush=True)
            elif m in ("resources/list", "prompts/list"):
                key = "resources" if m == "resources/list" else "prompts"
                print(json.dumps({"jsonrpc":"2.0","id":i,"result":{key:[]}}), flush=True)
        """
        let tildeSpec = MCPServerSpec(name: "tilde-cwd", transport: .stdio, command: "/usr/bin/python3", args: ["-c", script], cwd: "~/sub")
        let tildeRes = await MCPProbe.probe(tildeSpec, timeout: 10, environment: ["HOME": tmp.path])
        #expect(tildeRes.ok)
        #expect(tildeRes.serverName == "sub")

        // Header injection & custom Host header refused before contacting network
        let crlfSpec = MCPServerSpec(name: "badhdr", transport: .http, url: "https://example.invalid/mcp", headers: ["X-Test": "ok\r\nEvil: 1"])
        let crlfRes = await MCPProbe.probe(crlfSpec, timeout: 5)
        #expect(!crlfRes.ok)
        #expect(crlfRes.failedStage == .configuration)

        let hostSpec = MCPServerSpec(name: "hosthdr", transport: .http, url: "https://example.invalid/mcp", headers: ["Host": "evil.invalid"])
        let hostRes = await MCPProbe.probe(hostSpec, timeout: 5)
        #expect(!hostRes.ok)
        #expect(hostRes.failedStage == .policy)

        // Unsupported transport sets failedStage and isBenchLimit
        let wsSpec = MCPServerSpec(name: "ws", transport: .ws, url: "wss://example.invalid/ws")
        let wsRes = await MCPProbe.probe(wsSpec, timeout: 5)
        #expect(!wsRes.ok)
        #expect(wsRes.failedStage == .connection)
        #expect(wsRes.isBenchLimit)
    }

    @Test("MCPHTTPClient and MCPSSEClient handle Streamable HTTP, legacy SSE, id:null errors, and HTTP status codes")
    func remoteHTTPAndSSEClients() async throws {
        _ = MockMCPURLProtocol.registerOnce

        // 1. Streamable HTTP JSON round-trip + Mcp-Session-Id propagation
        let httpSpec = MCPServerSpec(
            name: "http-json",
            transport: .http,
            url: "https://\(MockMCPURLProtocol.host)/http-json",
            headers: ["Authorization": "Bearer test-tok"]
        )
        let httpRes = await MCPProbe.probe(httpSpec, timeout: 5)
        #expect(httpRes.ok)
        #expect(httpRes.serverName == "mock-http")
        #expect(httpRes.toolCount == 1)
        #expect(httpRes.tools.first?.name == "http_tool")

        // 2. Streamable HTTP with text/event-stream response + server-initiated ping
        let httpSSESpec = MCPServerSpec(
            name: "http-sse",
            transport: .http,
            url: "https://\(MockMCPURLProtocol.host)/http-sse"
        )
        let httpSSERes = await MCPProbe.probe(httpSSESpec, timeout: 5)
        #expect(httpSSERes.ok)
        #expect(httpSSERes.serverName == "mock-http-sse")
        #expect(httpSSERes.toolCount == 1)

        // 3. Streamable HTTP 404 populates httpStatusCode
        let notFoundSpec = MCPServerSpec(
            name: "http-404",
            transport: .http,
            url: "https://\(MockMCPURLProtocol.host)/status-404"
        )
        let notFoundRes = await MCPProbe.probe(notFoundSpec, timeout: 5)
        #expect(!notFoundRes.ok)
        #expect(notFoundRes.httpStatusCode == 404)

        // 4. Streamable HTTP JSON-RPC error with id:null surfaces server message
        let nullIdSpec = MCPServerSpec(
            name: "http-null-id",
            transport: .http,
            url: "https://\(MockMCPURLProtocol.host)/null-id-error"
        )
        let nullIdRes = await MCPProbe.probe(nullIdSpec, timeout: 5)
        #expect(!nullIdRes.ok)
        #expect(nullIdRes.error?.contains("Invalid Request") == true)

        // 5. Legacy HTTP+SSE round-trip with keepalive comments and endpoint event
        let legacySpec = MCPServerSpec(
            name: "legacy-sse",
            transport: .sse,
            url: "https://\(MockMCPURLProtocol.host)/legacy-sse"
        )
        let legacyRes = await MCPProbe.probe(legacySpec, timeout: 5)
        #expect(legacyRes.ok)
        #expect(legacyRes.serverName == "mock-legacy-sse")
        #expect(legacyRes.toolCount == 1)
        #expect(legacyRes.resourceCount == 1)

        // 6. Legacy SSE cross-origin endpoint rejected
        #expect(throws: MCPError.self) {
            _ = try MCPSSEClient.endpointURL("https://evil.invalid/messages", stream: URL(string: "https://good.invalid/sse")!)
        }

        // 7. Streamable HTTP SSE branch surfaces id:null JSON-RPC error
        let sseNullIdSpec = MCPServerSpec(
            name: "http-sse-null-id",
            transport: .http,
            url: "https://\(MockMCPURLProtocol.host)/sse-null-id-error"
        )
        let sseNullIdRes = await MCPProbe.probe(sseNullIdSpec, timeout: 5)
        #expect(!sseNullIdRes.ok)
        #expect(sseNullIdRes.error?.contains("Invalid SSE Request") == true)

        // 8. Direct transport request() sanitizes NaN / Infinity / non-positive timeouts without trapping
        let directHTTP = MCPHTTPClient(url: URL(string: "https://\(MockMCPURLProtocol.host)/http-json")!, headers: [:])
        let nanRes = try await directHTTP.request("initialize", timeout: .nan)
        #expect((nanRes["serverInfo"] as? [String: Any])?["name"] as? String == "mock-http")
        let infRes = try await directHTTP.request("initialize", timeout: .infinity)
        #expect((infRes["serverInfo"] as? [String: Any])?["name"] as? String == "mock-http")
        let zeroRes = try await directHTTP.request("initialize", timeout: -5)
        #expect((zeroRes["serverInfo"] as? [String: Any])?["name"] as? String == "mock-http")

        let directSSE = MCPSSEClient(url: URL(string: "https://\(MockMCPURLProtocol.host)/legacy-sse")!, headers: [:])
        defer { directSSE.close() }
        let sseNanRes = try await directSSE.request("initialize", timeout: .nan)
        #expect((sseNanRes["serverInfo"] as? [String: Any])?["name"] as? String == "mock-legacy-sse")

        let directStdio = MCPStdioClient(
            executable: "/usr/bin/python3",
            args: ["-c", "import json,sys; m=json.loads(sys.stdin.readline()); print(json.dumps({'jsonrpc':'2.0','id':m['id'],'result':{'ok':True}}), flush=True)"],
            env: [:],
            cwd: nil
        )
        try directStdio.start()
        defer { directStdio.stop() }
        let stdioNanRes = try await directStdio.request("initialize", timeout: .nan)
        #expect(stdioNanRes["ok"] as? Bool == true)
    }

    @Test("Codex inline server tables preserve nested arguments, environment, headers and disabled state")
    func codexInlineServerTables() throws {
        let local = #"{ command = "node", args = ["run", "a, \"b\"", '[]},#'], env = { "A.B" = "x,y", LOG = "debug" }, enabled = false }"#
        let remote = #"{ url = "https://example.invalid/mcp", env_http_headers = { "X-Org" = "ORG_ID" }, startup_timeout_ms = 1_500 }"#
        for text in [
            "mcp_servers = { 'a.b' = \(local), api = \(remote) }",
            "mcp_servers.'a.b' = \(local)\nmcp_servers.api = \(remote)",
            "[mcp_servers]\n'a.b' = \(local)\napi = \(remote)",
        ] {
            let specs = MCPDiscovery.parseCodexTOML(text, scope: .project, projectPath: "/tmp/project", sourceFile: "config.toml")
            #expect(specs.map(\.name) == ["a.b", "api"])
            let node = try #require(specs.first { $0.name == "a.b" })
            #expect(node.scope == .project && node.transport == .stdio && !node.enabled)
            #expect(node.command == "node")
            #expect(node.args == ["run", "a, \"b\"", "[]},#"])
            #expect(node.env == ["A.B": "x,y", "LOG": "debug"])
            let api = try #require(specs.first { $0.name == "api" })
            #expect(api.transport == .http && api.enabled)
            #expect(api.headers["X-Org"] == "${ORG_ID}")
            #expect(api.startupTimeoutSec == 1.5)
        }
    }

    @Test("Codex quoted TOML keys decode escapes and preserve whitespace inside quotes")
    func codexQuotedKeys() throws {
        let toml = #"""
        [mcp_servers."heavy\u002dserver"]
        command = "mcptare"
        [mcp_servers."heavy\U0000002Dserver".env]
        "KEY\u005fNAME" = "value"
        [mcp_servers.heavy-server.http_headers]
        "X\x2DMode" = "demo"
        [mcp_servers." heavy-server "]
        command = "other"
        args = ["\U0001F600", "\x41\e", "\\U00000041", '\U00000041']
        """#
        let specs = MCPDiscovery.parseCodexTOML(toml, scope: .user, projectPath: nil, sourceFile: "config.toml")
        #expect(specs.map(\.name) == [" heavy-server ", "heavy-server"])
        #expect(specs.first?.args == ["😀", "A\u{1B}", #"\U00000041"#, #"\U00000041"#])
        let heavy = try #require(specs.first { $0.name == "heavy-server" })
        #expect(heavy.command == "mcptare")
        #expect(heavy.env == ["KEY_NAME": "value"])
        #expect(heavy.headers == ["X-Mode": "demo"])
    }

    @Test("Codex TOML merges bearer_token_env_var, env_http_headers, and http_headers case-insensitively")
    func codexTOMLCaseInsensitiveHeaders() {
        let toml = """
        [mcp_servers.api]
        url = "https://mcp.example.com/mcp"
        bearer_token_env_var = "TOKEN"
        env_http_headers = { "x-api-key" = "ENV_KEY", "X-Org" = "ORG_ENV" }
        http_headers = { "authorization" = "Bearer explicit", "X-API-Key" = "literal" }
        """
        let specs = MCPDiscovery.parseCodexTOML(toml, scope: .user, projectPath: nil, sourceFile: "/tmp/config.toml")
        #expect(specs.count == 1)
        let headers = specs[0].headers
        #expect(headers.count == 3)
        #expect(headers["authorization"] == "Bearer explicit")
        #expect(headers["Authorization"] == nil)
        #expect(headers["X-API-Key"] == "literal")
        #expect(headers["x-api-key"] == nil)
        #expect(headers["X-Org"] == "${ORG_ENV}")

        let placeholders = MCPDiscovery.codexHeaders(
            httpHeaders: [:],
            envHTTPHeaders: ["authorization": "LOWER_PRIORITY", "X-Org": "ORG", "X-Invalid": "INVALID:-fallback"],
            bearerTokenEnvVar: "TOKEN"
        )
        #expect(placeholders == ["Authorization": "Bearer ${TOKEN}", "X-Org": "${ORG}"])
    }

    @Test("MCPRedactor redacts templated URLs, bare query secrets, Bearer after key headers, and DB URIs")
    func redactorFallbackURLsInlineOrderAndDBURIs() {
        // MT-1: URLs containing ${HOST} / :${PORT} return nil from URLComponents and must still be redacted
        let templated1 = MCPRedactor.endpoint("https://user:realpass@${HOST}/mcp?api_key=sk_live_12345&bare_secret#frag")
        #expect(!templated1.contains("realpass"))
        #expect(!templated1.contains("sk_live_12345"))
        #expect(!templated1.contains("bare_secret"))
        #expect(!templated1.contains("frag"))
        #expect(templated1.contains("${HOST}"))

        let templated2 = MCPRedactor.endpoint("https://user:realpass@example.com:${PORT}/mcp?token=tok_xyz")
        #expect(!templated2.contains("realpass"))
        #expect(!templated2.contains("tok_xyz"))
        #expect(templated2.contains("${PORT}"))

        // MT-1: Bare query parameter without '=' must not leak as the query key name
        let bareQuery = MCPRedactor.endpoint("https://api.example.com/mcp?secret_bare_token_xyz")
        #expect(!bareQuery.contains("secret_bare_token_xyz"))

        // MT-1: Token-as-username (distinctive) is redacted when echoed alone, while short "user" is not over-redacted
        let tokenUserRedacted = MCPRedactor.redact(
            "auth failed for ghp_1234567890abcdef on remote",
            url: "https://ghp_1234567890abcdef@api.example.com/mcp",
            args: [], serverEnv: [:], headers: [:], environment: [:]
        )
        #expect(!tokenUserRedacted.contains("ghp_1234567890abcdef"))
        let shortUserPreserved = MCPRedactor.redact(
            "user failed auth with real_pass_99",
            url: "https://user:real_pass_99@api.example.com/mcp",
            args: [], serverEnv: [:], headers: [:], environment: [:]
        )
        #expect(shortUserPreserved.contains("user failed"))
        #expect(!shortUserPreserved.contains("real_pass_99"))

        // MT-2: Inline Bearer after non-Authorization token header must not leak the bearer value
        let bearerAfterHeader = MCPRedactor.redact(
            "X-Auth-Token: Bearer sk_live_secret_999 and X-Auth-Token: Basic dXNlcjpwYXNz",
            url: nil, args: [], serverEnv: [:], headers: [:], environment: [:]
        )
        #expect(!bearerAfterHeader.contains("sk_live_secret_999"))
        #expect(!bearerAfterHeader.contains("dXNlcjpwYXNz"))

        // MT-2: Database and broker URIs in env/args must have credentials redacted in redactSpec, while plain file:// stays intact
        let dbSpec = MCPServerSpec(
            name: "pg",
            transport: .stdio,
            command: "npx",
            args: ["-y", "pg-mcp", "postgresql://admin:argSecret88@db.internal:5432/app", "file:///tmp/plain.json"],
            env: [
                "DATABASE_URL": "postgresql://admin:s3cr3tPass@db.internal:5432/prod?sslmode=require",
                "REDIS_URL": "redis://:redisSecret99@cache.internal:6379/0",
            ],
            url: "https://user:urlPass77@${HOST}/mcp?api_key=sk_live_77"
        )
        let safe = MCPRedactor.redactSpec(dbSpec)
        #expect(safe.url?.contains("urlPass77") == false)
        #expect(safe.url?.contains("sk_live_77") == false)
        #expect(safe.env["DATABASE_URL"]?.contains("s3cr3tPass") == false)
        #expect(safe.env["REDIS_URL"]?.contains("redisSecret99") == false)
        #expect(safe.args[2].contains("argSecret88") == false)
        #expect(safe.args[3] == "file:///tmp/plain.json")
    }

    @Test("TokenEstimator parses large base64 quickly without overflow and decodes GIF, WebP, and JSON")
    func tokenEstimatorLargeBase64GifWebPAndJSON() {
        // MT-3: Large base64 PNG (>100 KB) must complete quickly in O(N) time and not overflow on maxBytes: .max
        var png = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x02, 0x80, 0x00, 0x00, 0x01, 0xE0,
        ])
        png.append(Data(repeating: 0xAB, count: 90_000))
        let bigB64 = png.base64EncodedString(options: [.lineLength76Characters, .endLineWithLineFeed])
        let t0 = Date()
        let parsed = TokenEstimator.imageDimensions(base64: bigB64)
        let elapsed = Date().timeIntervalSince(t0)
        #expect(parsed?.width == 640 && parsed?.height == 480)
        #expect(elapsed < 1.0)
        let hugeMax = TokenEstimator.imageDimensions(base64: bigB64, maxBytes: .max)
        #expect(hugeMax?.width == 640 && hugeMax?.height == 480)

        // GIF89a 320x240 (0x0140, 0x00F0 LE)
        var gif = Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x40, 0x01, 0xF0, 0x00])
        gif.append(Data(repeating: 0, count: 8))
        let gifSize = TokenEstimator.imageDimensions(header: gif)
        #expect(gifSize?.width == 320 && gifSize?.height == 240)

        // WebP VP8X 1024x768 (width-1 = 1023 = 0x0003FF, height-1 = 767 = 0x0002FF)
        var vp8x = Data([
            0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0,
            0x57, 0x45, 0x42, 0x50, 0x56, 0x50, 0x38, 0x58,
            10, 0, 0, 0, 0, 0, 0, 0,
            0xFF, 0x03, 0x00, 0xFF, 0x02, 0x00,
        ])
        #expect(TokenEstimator.imageDimensions(header: vp8x)?.width == 1024)
        #expect(TokenEstimator.imageDimensions(header: vp8x)?.height == 768)

        // WebP VP8 (lossy) 640x480
        vp8x[15] = 0x20
        vp8x[26] = 0x80; vp8x[27] = 0x02
        vp8x[28] = 0xE0; vp8x[29] = 0x01
        #expect(TokenEstimator.imageDimensions(header: vp8x)?.width == 640)
        #expect(TokenEstimator.imageDimensions(header: vp8x)?.height == 480)

        // WebP VP8L (lossless) 100x50 (99 | (49 << 14))
        var vp8l = Data(repeating: 0, count: 30)
        vp8l.replaceSubrange(0..<4, with: [0x52, 0x49, 0x46, 0x46])
        vp8l.replaceSubrange(8..<16, with: [0x57, 0x45, 0x42, 0x50, 0x56, 0x50, 0x38, 0x4C])
        vp8l[20] = 0x2F
        let bits = UInt32(99) | (UInt32(49) << 14)
        vp8l[21] = UInt8(bits & 0xFF)
        vp8l[22] = UInt8((bits >> 8) & 0xFF)
        vp8l[23] = UInt8((bits >> 16) & 0xFF)
        vp8l[24] = UInt8((bits >> 24) & 0xFF)
        #expect(TokenEstimator.imageDimensions(header: vp8l)?.width == 100)
        #expect(TokenEstimator.imageDimensions(header: vp8l)?.height == 50)

        // estimateJSON
        #expect(TokenEstimator.estimateJSON(["name": "ping", "args": [1, 2, 3]]) > 0)
        #expect(TokenEstimator.estimateJSON("not-a-top-level-json-container") == 0)
    }

    @Test("MCPJSONSupport rejects UTF-16 deep-nesting bypass payloads")
    func jsonSupportRejectsUTF16Bypass() {
        let deep = #"{"a":"\"","b":"# + String(repeating: "[", count: 200) + "1" + String(repeating: "]", count: 200) + "}"
        let utf16 = deep.data(using: .utf16LittleEndian)!
        #expect(MCPJSONSupport.parseObject(utf16) == nil)
        #expect(MCPJSONSupport.parseObject(Data(deep.utf8)) == nil)
        let shallowUTF16 = #"{"ok":true}"#.data(using: .utf16LittleEndian)!
        #expect(MCPJSONSupport.parseObject(shallowUTF16) == nil)
        #expect(MCPJSONSupport.parseObject(Data(#"{"ok":true}"#.utf8))?["ok"] as? Bool == true)
    }

    @Test("MCPStdioClient guards double-start, handles early ping, id:null errors, SIGTERM-ignoring children, and boundary stderr redaction")
    func stdioLifecycleNullIDErrorSigkillAndBoundaryRedaction() async throws {
        // MT-4: Double start throws cleanly (never raises NSInvalidArgumentException); start after stop throws cleanly
        let dbl = MCPStdioClient(executable: "/usr/bin/python3", args: ["-c", "import time; time.sleep(5)"], env: [:], cwd: nil)
        try dbl.start()
        #expect(dbl.launchedAt != nil)
        #expect(throws: MCPError.self) { try dbl.start() }
        await dbl.stopAndWait(gracePeriod: 0.5)

        let postStop = MCPStdioClient(executable: "/usr/bin/true", args: [], env: [:], cwd: nil)
        postStop.stop()
        #expect(throws: MCPError.self) { try postStop.start() }

        // MT-4: Server emitting an immediate server-initiated ping on startup before initialize succeeds
        let earlyPingScript = """
        import json, sys
        print(json.dumps({"jsonrpc":"2.0","id":"early-1","method":"ping","params":{}}), flush=True)
        for line in sys.stdin:
            msg = json.loads(line)
            m, i = msg.get("method"), msg.get("id")
            if m == "initialize":
                print(json.dumps({"jsonrpc":"2.0","id":i,"result":{"protocolVersion":"2025-06-18","capabilities":{"tools":{}},"serverInfo":{"name":"early-ping","version":"1"}}}), flush=True)
            elif m == "tools/list":
                print(json.dumps({"jsonrpc":"2.0","id":i,"result":{"tools":[]}}), flush=True)
            elif m in ("resources/list", "prompts/list"):
                key = "resources" if m == "resources/list" else "prompts"
                print(json.dumps({"jsonrpc":"2.0","id":i,"result":{key:[]}}), flush=True)
        """
        let earlySpec = MCPServerSpec(name: "early-ping", transport: .stdio, command: "/usr/bin/python3", args: ["-c", earlyPingScript])
        let earlyRes = await MCPProbe.probe(earlySpec, timeout: 5)
        #expect(earlyRes.ok)
        #expect(earlyRes.serverName == "early-ping")

        // MT-10: Stdio JSON-RPC error with id:null fails fast instead of waiting for full timeout
        let nullIDClient = MCPStdioClient(
            executable: "/usr/bin/python3",
            args: ["-c", "import json,sys; sys.stdin.readline(); print(json.dumps({'jsonrpc':'2.0','id':None,'error':{'code':-32600,'message':'Bad Stdio Request'}}), flush=True); sys.stdin.read()"],
            env: [:],
            cwd: nil
        )
        try nullIDClient.start()
        let t0 = Date()
        do {
            _ = try await nullIDClient.request("initialize", timeout: 10)
            Issue.record("expected id:null JSON-RPC error")
        } catch {
            #expect("\(error)".contains("Bad Stdio Request"))
            #expect(Date().timeIntervalSince(t0) < 3.0)
        }
        await nullIDClient.stopAndWait(gracePeriod: 0.5)

        // MT-9: SIGTERM-ignoring process is forcibly killed by stopAndWait within gracePeriod
        let stubborn = MCPStdioClient(
            executable: "/usr/bin/python3",
            args: ["-c", "import signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); print('ready', flush=True); time.sleep(30)"],
            env: [:],
            cwd: nil
        )
        try stubborn.start()
        try await Task.sleep(for: .milliseconds(150))
        #expect(stubborn.isRunning)
        await stubborn.stopAndWait(gracePeriod: 0.25)
        #expect(!stubborn.isRunning)

        // MT-11: Secrets spanning the 300-char exit-error boundary and 2000-char stderrTail boundary are fully redacted
        let secret = "sk_test_" + String(repeating: "a", count: 16) + "9876543210"
        let boundaryScript = """
        import sys
        pad_head = "A" * 200
        boundary_2000 = "Bearer \(secret) " + ("B" * 1680)
        boundary_300 = "Authorization: Bearer \(secret) " + ("C" * 280)
        sys.stderr.write(pad_head + boundary_2000 + boundary_300 + "\\n")
        sys.stderr.flush()
        sys.exit(2)
        """
        let boundarySpec = MCPServerSpec(
            name: "boundary-stderr",
            transport: .stdio,
            command: "/usr/bin/python3",
            args: ["-c", boundaryScript],
            env: ["API_TOKEN": secret]
        )
        let boundaryRes = await MCPProbe.probe(boundarySpec, timeout: 5)
        #expect(!boundaryRes.ok)
        #expect(!boundaryRes.stderrTail.contains(secret))
        #expect(!boundaryRes.stderrTail.contains("9876543210"))
        #expect(boundaryRes.error?.contains(secret) == false)
        #expect(boundaryRes.error?.contains("9876543210") == false)
        #expect(boundaryRes.error?.contains("[redacted]") == true)
    }

    @Test("MCPProcessTable parses ps output and MCPStdioClient.descendants walks trees safely")
    func processTableAndDescendants() {
        let ps = """
          1     0 /sbin/launchd
         10     1 /usr/bin/npx -y demo-server
         20    10 /usr/local/bin/node server.js --flag
         30    20 /usr/local/bin/worker child
         40    40 /bin/self-cycle
         50    60 /bin/cycle-a
         60    50 /bin/cycle-b
        """
        let rows = MCPProcessTable.parsePSOutput(ps)
        #expect(rows.count == 7)
        #expect(rows[1].pid == 10 && rows[1].ppid == 1 && rows[1].args == "/usr/bin/npx -y demo-server")
        let tree = MCPStdioClient.descendants(of: 10, in: rows)
        #expect(tree.map(\.pid) == [30, 20])
        #expect(!tree.contains(where: { $0.pid <= 1 || $0.pid == 10 }))
    }

    @Test("MCPRedirectPolicy disables ambient cookies, brackets IPv6 origins, and blocks live cross-origin redirects")
    func redirectPolicyCookiesIPv6AndLiveBlock() async throws {
        _ = MockMCPURLProtocol.registerOnce

        // MT-8: Ambient cookies disabled even when requiredOrigin is nil
        let defaultPolicy = MCPRedirectPolicy()
        let req = defaultPolicy.request(to: URL(string: "https://example.com/mcp")!, timeout: 5)
        #expect(req.httpShouldHandleCookies == false)

        // MT-16: IPv6 origins include brackets
        #expect(MCPRedirectPolicy.origin(URL(string: "https://[::1]:8443/mcp")!) == "https://[::1]:8443")
        #expect(MCPRedirectPolicy.origin(URL(string: "https://[::1]/mcp")!) == "https://[::1]:443")

        // Live cross-origin redirect over real URLSession HTTP stack refused by MCPRedirectPolicy
        let serverScript = """
        import http.server, socketserver, sys
        class Handler(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                self.send_response(302)
                self.send_header("Location", "https://evil.invalid/mcp")
                self.send_header("Content-Length", "0")
                self.end_headers()
            def log_message(self, *args): pass
        srv = socketserver.TCPServer(("127.0.0.1", 0), Handler)
        print(srv.server_address[1], flush=True)
        srv.handle_request()
        srv.server_close()
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-c", serverScript]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        defer { if proc.isRunning { proc.terminate() } }
        var portLine = Data()
        while true {
            let chunk = outPipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            portLine.append(chunk)
            if portLine.contains(0x0A) { break }
        }
        let port = Int(String(decoding: portLine, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(port != nil)
        if let port {
            let redirectSpec = MCPServerSpec(
                name: "redirect-cross",
                transport: .http,
                url: "http://127.0.0.1:\(port)/mcp",
                headers: ["Authorization": "Bearer secret-tok"]
            )
            let res = await MCPProbe.probe(redirectSpec, timeout: 5)
            #expect(!res.ok)
            #expect(res.httpStatusCode == 302)
            #expect(res.error?.contains("redirect refused") == true)
            #expect(res.error?.contains("secret-tok") == false)
        }
    }

    @Test("MCPSSEClient handles server-initiated pings, id:null errors, long post-init timeouts, and HTTP status hints")
    func ssePingsNullIDErrorTimeoutAndStatusHints() async throws {
        _ = MockMCPURLProtocol.registerOnce

        // MT-5: Legacy SSE with burst of server-initiated pings completes cleanly
        let pingSpec = MCPServerSpec(
            name: "legacy-sse-ping",
            transport: .sse,
            url: "https://\(MockMCPURLProtocol.host)/legacy-sse-ping"
        )
        let pingRes = await MCPProbe.probe(pingSpec, timeout: 5)
        #expect(pingRes.ok)
        #expect(pingRes.serverName == "mock-legacy-ping")
        #expect(pingRes.toolCount == 1)

        // MT-10: Legacy SSE id:null error over event stream fails fast
        let nullIDSpec = MCPServerSpec(
            name: "legacy-sse-null-id",
            transport: .sse,
            url: "https://\(MockMCPURLProtocol.host)/legacy-sse-null-id"
        )
        let t0 = Date()
        let nullIDRes = await MCPProbe.probe(nullIDSpec, timeout: 8)
        #expect(!nullIDRes.ok)
        #expect(nullIDRes.error?.contains("SSE Null ID Error") == true)
        #expect(Date().timeIntervalSince(t0) < 3.0)

        // MT-12: Short initial initialize timeout does not prematurely terminate subsequent longer tools/list on shared SSE stream
        let slowClient = MCPSSEClient(url: URL(string: "https://\(MockMCPURLProtocol.host)/legacy-sse-slow")!, headers: [:])
        defer { slowClient.close() }
        let initOut = try await slowClient.request("initialize", timeout: 0.4)
        #expect((initOut["serverInfo"] as? [String: Any])?["name"] as? String == "mock-legacy-slow")
        let toolsOut = try await slowClient.request("tools/list", timeout: 3.0)
        #expect((toolsOut["tools"] as? [[String: Any]])?.count == 1)

        // HTTP 401 and 405 classification & hint on legacy SSE
        let authRes = await MCPProbe.probe(MCPServerSpec(name: "sse-401", transport: .sse, url: "https://\(MockMCPURLProtocol.host)/status-401"), timeout: 5)
        #expect(!authRes.ok)
        #expect(authRes.httpStatusCode == 401)
        #expect(authRes.isBenchLimit)

        let methodRes = await MCPProbe.probe(MCPServerSpec(name: "sse-405", transport: .sse, url: "https://\(MockMCPURLProtocol.host)/status-405"), timeout: 5)
        #expect(!methodRes.ok)
        #expect(methodRes.httpStatusCode == 405)
        #expect(methodRes.error?.contains("Streamable HTTP") == true)
    }

    @Test("MCPProbe enforces strict capabilities gate and listTools caps; MCPCheckPolicyRules blocks traversal and NULs")
    func probeCapabilitiesLimitsAndPolicyGuards() async throws {
        // Claude strict capabilities.tools gate
        #expect(!MCPProbe.asksForTools(strictCapabilities: true, initializeResult: ["capabilities": [:]]))
        #expect(!MCPProbe.asksForTools(strictCapabilities: true, initializeResult: ["capabilities": ["tools": false]]))
        #expect(!MCPProbe.asksForTools(strictCapabilities: true, initializeResult: ["capabilities": ["tools": NSNull()]]))
        #expect(MCPProbe.asksForTools(strictCapabilities: true, initializeResult: ["capabilities": ["tools": [:]]]))
        #expect(MCPProbe.asksForTools(strictCapabilities: false, initializeResult: ["capabilities": [:]]))

        // listTools cursor-size, maxToolPages, and maxTools caps
        do {
            _ = try await MCPProbe.listTools { _ in
                ["tools": [["name": "t"]], "nextCursor": String(repeating: "c", count: MCPProbe.maxCursorBytes + 1)]
            }
            Issue.record("expected cursor-size limit error")
        } catch {
            #expect("\(error)".hasPrefix("tools/list limit reached ("))
        }

        do {
            _ = try await MCPProbe.listTools { params in
                let next = (params["cursor"] as? String).flatMap(Int.init).map { $0 + 1 } ?? 1
                return ["tools": [["name": "t\(next)"]], "nextCursor": "\(next)"]
            }
            Issue.record("expected maxToolPages limit error")
        } catch {
            let res = MCPBenchResult(
                serverId: "s", date: Date(), ok: false, error: "\(error)",
                initializeMs: 1, toolsListMs: 1, totalMs: 2, toolCount: 0, resourceCount: 0, promptCount: 0,
                schemaBytes: 0, schemaTokensEstimate: 0, tools: [], stderrTail: ""
            )
            #expect(res.isBenchLimit)
        }

        do {
            _ = try await MCPProbe.listTools { _ in
                let bigPage: [[String: Any]] = (0..<MCPProbe.maxTools).map { ["name": "t\($0)"] }
                return ["tools": bigPage, "nextCursor": "more"]
            }
            Issue.record("expected maxTools limit error")
        } catch {
            #expect("\(error)".contains("\(MCPProbe.maxTools) tools"))
        }

        // MT-13: executable() rejects serverName traversal and NUL bytes
        let tmp = FileManager.default.temporaryDirectory.appending(path: "mcptare-policy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let escapedDir = tmp.appending(path: "escape")
        let sourceDir = tmp.appending(path: "config/sub")
        try FileManager.default.createDirectory(at: escapedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        let bin = escapedDir.appending(path: "tool.sh")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: bin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)

        #expect(MCPCheckPolicyRules.executable("./tool.sh", environment: [:], sourceDirectory: sourceDir.path, serverName: "../../escape") == nil)
        #expect(MCPCheckPolicyRules.executable("/bin/echo\u{0}bad", environment: [:]) == nil)
    }

    @Test("MCPDiscovery validates Codex env vars, empty command fallback, Antigravity dir fallback, and empty Claude keys")
    func discoveryEdgeCaseFixes() throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "mcptare-disc-fixes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        // Codex rejects invalid env-var syntax like FOO:-injected while accepting valid identifiers
        let toml = """
        [mcp_servers.api]
        url = "https://mcp.example.com/mcp"
        bearer_token_env_var = "FOO:-injected"
        env_http_headers = { "X-Bad" = "BAD:-val", "X-Good" = "GOOD_VAR" }
        """
        let codexSpecs = MCPDiscovery.parseCodexTOML(toml, scope: .user, projectPath: nil, sourceFile: "/tmp/config.toml")
        #expect(codexSpecs.count == 1)
        #expect(codexSpecs[0].headers["Authorization"] == nil)
        #expect(codexSpecs[0].headers["X-Bad"] == nil)
        #expect(codexSpecs[0].headers["X-Good"] == "${GOOD_VAR}")

        // Empty command falls through to URL transport inference
        let emptyCmdSpecs = MCPDiscovery.parseJSONServerMap(
            ["srv": ["command": "", "url": "https://mcp.example.com/mcp"]],
            agent: .cursor, scope: .user, projectPath: nil, sourceFile: "/tmp/mcp.json"
        )
        #expect(emptyCmdSpecs.first?.transport == .http)

        // Antigravity falls back to legacy file if current path is a directory
        try FileManager.default.createDirectory(at: tmp.appending(path: ".gemini/config/mcp_config.json"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tmp.appending(path: ".gemini/antigravity"), withIntermediateDirectories: true)
        try Data(#"{"mcpServers":{"ag":{"url":"https://mcp.example.com/mcp"}}}"#.utf8)
            .write(to: tmp.appending(path: ".gemini/antigravity/mcp_config.json"))
        let agSpecs = MCPDiscovery.discover(agents: [.antigravity], homeDirectory: tmp, environment: ["HOME": tmp.path])
        #expect(agSpecs.count == 1 && agSpecs[0].name == "ag")

        // Claude .claude.json with empty "" project key does not falsely match CWD
        try Data(#"{"projects":{"":{"mcpServers":{"ghost":{"command":"/usr/bin/true"}}}}}"#.utf8)
            .write(to: tmp.appending(path: ".claude.json"))
        let claudeSpecs = MCPDiscovery.discover(
            agents: [.claude],
            projectDirectory: FileManager.default.currentDirectoryPath,
            homeDirectory: tmp,
            environment: ["HOME": tmp.path]
        )
        #expect(claudeSpecs.isEmpty)
    }

    @Test("MCPDemo and mcptare CLI subcommands enforce redaction, trust gates, budgets, and probe flags")
    func demoAndCLIEndToEnd() async throws {
        let productsDir = Bundle(for: MockMCPURLProtocol.self).bundleURL.deletingLastPathComponent()
        let cliURL = productsDir.appending(path: "mcptare")
        #expect(FileManager.default.isExecutableFile(atPath: cliURL.path))

        // MCPDemo.runDemo direct library verification
        let demoReport = await MCPDemo.runDemo(executablePath: cliURL.path)
        #expect(demoReport.servers.count == 2)
        #expect(demoReport.servers.allSatisfy { $0.result.ok })
        #expect(demoReport.totalTools == 17)
        #expect(demoReport.totalSchemaTokens > 0)

        func runCLI(_ args: [String], env: [String: String] = [:]) throws -> (status: Int32, stdout: String, stderr: String) {
            let proc = Process()
            proc.executableURL = cliURL
            proc.arguments = args
            proc.environment = ProcessInfo.processInfo.environment.merging(env) { _, new in new }
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe
            try proc.run()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return (proc.terminationStatus, String(decoding: outData, as: UTF8.self), String(decoding: errData, as: UTF8.self))
        }

        let ver = try runCLI(["--version"])
        #expect(ver.status == 0 && ver.stdout.contains(MCPTareBuildInfo.version))

        let help = try runCLI(["--help"])
        #expect(help.status == 0 && help.stdout.contains("USAGE:"))

        let demoJSON = try runCLI(["demo", "--json"])
        #expect(demoJSON.status == 0)
        let decodedDemo = try JSONSerialization.jsonObject(with: Data(demoJSON.stdout.utf8)) as? [String: Any]
        #expect(decodedDemo?["totalTools"] as? Int == 17)

        // Isolated HOME with secrets and project-scoped server
        let tmp = FileManager.default.temporaryDirectory.appending(path: "mcptare-cli-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let proj = tmp.appending(path: "proj")
        try FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)
        try Data(#"{"mcpServers":{"pg":{"command":"/usr/bin/true","env":{"DATABASE_URL":"postgresql://u:pgSecret42@db:5432/app"}}}}"#.utf8)
            .write(to: tmp.appending(path: ".claude.json"))
        try Data(#"{"mcpServers":{"projSrv":{"command":"/usr/bin/true"}}}"#.utf8)
            .write(to: proj.appending(path: ".mcp.json"))

        let listOut = try runCLI(["list", "--project", proj.path, "--json"], env: ["HOME": tmp.path])
        #expect(listOut.status == 0)
        #expect(!listOut.stdout.contains("pgSecret42"))

        let weighOut = try runCLI(["weigh", "projSrv", "--project", proj.path, "--json"], env: ["HOME": tmp.path])
        #expect(weighOut.status == 0)
        let weighObj = try JSONSerialization.jsonObject(with: Data(weighOut.stdout.utf8)) as? [String: Any]
        #expect(weighObj?["skipped"] as? Int == 1)

        // Inline definitions must count toward a CI budget just like section-based definitions.
        let inline = "mcp_servers.lean = { command = '\(cliURL.path)', args = ['__demo-server', 'lean'] }"
        try Data(inline.utf8).write(to: tmp.appending(path: "config.toml"))
        let inlineBudget = try runCLI(
            ["weigh", "--agent", "codex", "--max-tokens", "10", "--json", "lean"],
            env: ["HOME": tmp.path, "CODEX_HOME": tmp.path]
        )
        #expect(inlineBudget.status == 1)
        #expect(inlineBudget.stderr.contains("Token budget exceeded"))
        let inlineReport = try JSONSerialization.jsonObject(with: Data(inlineBudget.stdout.utf8)) as? [String: Any]
        #expect(inlineReport?["totalTools"] as? Int == 3)

        // probe --max-tokens budget enforcement
        let overBudget = try runCLI(["probe", "--stdio", cliURL.path, "__demo-server", "lean", "--max-tokens", "10"])
        #expect(overBudget.status == 1)
        #expect(overBudget.stderr.contains("Token budget exceeded"))

        // MT-6: probe --stdio forwards a subsequent --stdio flag to the child server instead of failing
        let stdioArgScript = """
        import json, sys
        assert "--stdio" in sys.argv[1:], f"missing --stdio in {sys.argv}"
        for line in sys.stdin:
            msg = json.loads(line)
            m, i = msg.get("method"), msg.get("id")
            if m == "initialize":
                print(json.dumps({"jsonrpc":"2.0","id":i,"result":{"protocolVersion":"2025-06-18","capabilities":{"tools":{}},"serverInfo":{"name":"has-stdio-flag","version":"1"}}}), flush=True)
            elif m == "tools/list":
                print(json.dumps({"jsonrpc":"2.0","id":i,"result":{"tools":[]}}), flush=True)
            elif m in ("resources/list", "prompts/list"):
                key = "resources" if m == "resources/list" else "prompts"
                print(json.dumps({"jsonrpc":"2.0","id":i,"result":{key:[]}}), flush=True)
        """
        let forwardStdio = try runCLI(["probe", "--stdio", "/usr/bin/python3", "-c", stdioArgScript, "--stdio", "--json"])
        #expect(forwardStdio.status == 0)
        let fwdObj = try JSONSerialization.jsonObject(with: Data(forwardStdio.stdout.utf8)) as? [String: Any]
        #expect(fwdObj?["serverName"] as? String == "has-stdio-flag")

        // MT-6: duplicate --http is rejected with exit 2
        let dupHTTP = try runCLI(["probe", "--http", "https://a.invalid", "--http", "https://b.invalid"])
        #expect(dupHTTP.status == 2)
        #expect(dupHTTP.stderr.contains("Specify only one transport"))
    }
}

private final class MockMCPURLProtocol: URLProtocol, @unchecked Sendable {
    static let host = "mcptare-test.invalid"
    static let registerOnce: Void = { URLProtocol.registerClass(MockMCPURLProtocol.self) }()

    private static let lock = NSLock()
    nonisolated(unsafe) private static var activeSSEClients: [String: (protocol: MockMCPURLProtocol, client: any URLProtocolClient)] = [:]
    private var sseKey: String?

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == host
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func stopLoading() {
        Self.lock.withLock {
            if let key = sseKey, Self.activeSSEClients[key]?.protocol === self {
                Self.activeSSEClients.removeValue(forKey: key)
            }
        }
    }

    private func readBody() -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buf, maxLength: buf.count)
            if n > 0 { out.append(contentsOf: buf[..<n]) } else { break }
        }
        return out
    }

    override func startLoading() {
        guard let url = request.url, let client else { return }
        let path = url.path

        if path == "/status-404" {
            let resp = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/plain"])!
            client.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: Data("not found".utf8))
            client.urlProtocolDidFinishLoading(self)
            return
        }

        if path == "/status-401" || path == "/status-405" {
            let code = path == "/status-401" ? 401 : 405
            let resp = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/plain"])!
            client.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: Data("status \(code)".utf8))
            client.urlProtocolDidFinishLoading(self)
            return
        }

        if path == "/null-id-error" {
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            let body = #"{"jsonrpc":"2.0","id":null,"error":{"code":-32600,"message":"Invalid Request"}}"#
            client.urlProtocol(self, didLoad: Data(body.utf8))
            client.urlProtocolDidFinishLoading(self)
            return
        }

        if path == "/sse-null-id-error" {
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream"])!
            client.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            let body = "data: {\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"Invalid SSE Request\"}}\n\n"
            client.urlProtocol(self, didLoad: Data(body.utf8))
            client.urlProtocolDidFinishLoading(self)
            return
        }

        if path == "/legacy-sse" || path == "/legacy-sse-ping" || path == "/legacy-sse-null-id" || path == "/legacy-sse-slow" {
            let endpointPath: String
            switch path {
            case "/legacy-sse-ping": endpointPath = "/legacy-ping-messages"
            case "/legacy-sse-null-id": endpointPath = "/legacy-null-id-messages"
            case "/legacy-sse-slow": endpointPath = "/legacy-slow-messages"
            default: endpointPath = "/legacy-messages"
            }
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream"])!
            client.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            Self.lock.withLock {
                self.sseKey = endpointPath
                Self.activeSSEClients[endpointPath] = (self, client)
            }
            client.urlProtocol(self, didLoad: Data(": keepalive\nevent: endpoint\ndata: \(endpointPath)\n\n".utf8))
            return
        }

        let body = readBody()
        let msg = MCPJSONSupport.parseObject(body) ?? [:]
        let method = msg["method"] as? String
        let id = msg["id"]

        if path == "/legacy-messages" || path == "/legacy-ping-messages" || path == "/legacy-null-id-messages" || path == "/legacy-slow-messages" {
            let resp = HTTPURLResponse(url: url, statusCode: 202, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/plain"])!
            client.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client.urlProtocolDidFinishLoading(self)
            guard let method, let id else { return }
            let sse = Self.lock.withLock { Self.activeSSEClients[path] }
            guard let sse else { return }
            if path == "/legacy-null-id-messages" {
                let frame = Data("event: message\ndata: {\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"SSE Null ID Error\"}}\n\n".utf8)
                sse.client.urlProtocol(sse.protocol, didLoad: frame)
                return
            }
            if path == "/legacy-ping-messages", method == "tools/list" {
                var burst = Data()
                for n in 1...5 {
                    burst.append(Data("event: message\ndata: {\"jsonrpc\":\"2.0\",\"id\":\"srv-ping-\(n)\",\"method\":\"ping\",\"params\":{}}\n\n".utf8))
                }
                sse.client.urlProtocol(sse.protocol, didLoad: burst)
            }
            let serverName = path == "/legacy-ping-messages" ? "mock-legacy-ping"
                : (path == "/legacy-slow-messages" ? "mock-legacy-slow" : "mock-legacy-sse")
            guard let reply = Self.mockRPCResponse(method: method, id: id, serverName: serverName, toolName: "sse_tool", includeResource: path == "/legacy-messages"),
                  let json = try? JSONSerialization.data(withJSONObject: reply) else { return }
            var frame = Data("event: message\ndata: ".utf8)
            frame.append(json)
            frame.append(Data("\n\n".utf8))
            let payloadFrame = frame
            if path == "/legacy-slow-messages" && method == "tools/list" {
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.65) {
                    if let active = Self.lock.withLock({ Self.activeSSEClients[path] }), active.protocol === sse.protocol {
                        active.client.urlProtocol(active.protocol, didLoad: payloadFrame)
                    }
                }
            } else {
                sse.client.urlProtocol(sse.protocol, didLoad: payloadFrame)
            }
            return
        }

        // Server reply POST for /http-sse ping answer (no method field)
        if method == nil {
            let resp = HTTPURLResponse(url: url, statusCode: 202, httpVersion: "HTTP/1.1", headerFields: [:])!
            client.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client.urlProtocolDidFinishLoading(self)
            return
        }

        if method == "notifications/initialized" {
            let resp = HTTPURLResponse(url: url, statusCode: 202, httpVersion: "HTTP/1.1", headerFields: [:])!
            client.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client.urlProtocolDidFinishLoading(self)
            return
        }

        if path == "/http-sse" {
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "text/event-stream", "Mcp-Session-Id": "sid-sse"])!
            client.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            var stream = Data()
            if method == "tools/list" {
                stream.append(Data("data: {\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\",\"params\":{}}\n\n".utf8))
            }
            if let id, let reply = Self.mockRPCResponse(method: method!, id: id, serverName: "mock-http-sse", toolName: "sse_http_tool", includeResource: false),
               let json = try? JSONSerialization.data(withJSONObject: reply) {
                stream.append(Data("data: ".utf8))
                stream.append(json)
                stream.append(Data("\n\n".utf8))
            }
            client.urlProtocol(self, didLoad: stream)
            client.urlProtocolDidFinishLoading(self)
            return
        }

        // Default: /http-json
        let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                   headerFields: ["Content-Type": "application/json", "Mcp-Session-Id": "sid-json"])!
        client.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        if let id, let reply = Self.mockRPCResponse(method: method!, id: id, serverName: "mock-http", toolName: "http_tool", includeResource: false),
           let json = try? JSONSerialization.data(withJSONObject: reply) {
            client.urlProtocol(self, didLoad: json)
        }
        client.urlProtocolDidFinishLoading(self)
    }

    private static func mockRPCResponse(method: String, id: Any, serverName: String, toolName: String, includeResource: Bool) -> [String: Any]? {
        switch method {
        case "initialize":
            return [
                "jsonrpc": "2.0",
                "id": id,
                "result": [
                    "protocolVersion": "2025-06-18",
                    "capabilities": ["tools": [String: Any]()],
                    "serverInfo": ["name": serverName, "version": "1.0"],
                ],
            ]
        case "tools/list":
            return [
                "jsonrpc": "2.0",
                "id": id,
                "result": [
                    "tools": [[
                        "name": toolName,
                        "description": "Mock tool",
                        "inputSchema": ["type": "object", "properties": ["q": ["type": "string"]]],
                    ]],
                ],
            ]
        case "resources/list":
            let res: [[String: Any]] = includeResource ? [["uri": "file:///a", "name": "a"]] : []
            return ["jsonrpc": "2.0", "id": id, "result": ["resources": res]]
        case "prompts/list":
            return ["jsonrpc": "2.0", "id": id, "result": ["prompts": []]]
        default:
            return nil
        }
    }
}

@Suite("MCPTareLocalization", .serialized)
struct MCPTareLocalizationTests {
    @Test("Language parsing and resolution respect explicit flag, env vars, POSIX C, and preferred languages")
    func languageResolution() {
        #expect(MCPTareLanguage.parse("en") == .en)
        #expect(MCPTareLanguage.parse("zh_CN.UTF-8") == .zhHans)
        #expect(MCPTareLanguage.parse("zh-Hans") == .zhHans)
        #expect(MCPTareLanguage.parse("zh-TW") == .zhHant)
        #expect(MCPTareLanguage.parse("zh-Hant") == .zhHant)
        #expect(MCPTareLanguage.parse("ja_JP.UTF-8") == .ja)
        #expect(MCPTareLanguage.parse("ko_KR") == .ko)
        #expect(MCPTareLanguage.parse("es-ES") == .es)
        #expect(MCPTareLanguage.parse("fr_FR") == .fr)
        #expect(MCPTareLanguage.parse("de-DE") == .de)
        #expect(MCPTareLanguage.parse("C.UTF-8") == .en)
        #expect(MCPTareLanguage.parse("unknown-xx") == nil)

        #expect(MCPTareLanguage.resolve(explicit: "ja", environment: ["MCPTARE_LANG": "ko", "LANG": "fr_FR.UTF-8"], preferredLanguages: ["de"]) == .ja)
        #expect(MCPTareLanguage.resolve(environment: ["MCPTARE_LANG": "zh-TW", "LC_ALL": "ja_JP.UTF-8"], preferredLanguages: ["es"]) == .zhHant)
        #expect(MCPTareLanguage.resolve(environment: ["LC_ALL": "C.UTF-8"], preferredLanguages: ["ja-JP"]) == .en)
        #expect(MCPTareLanguage.resolve(environment: ["LANG": "ko_KR.UTF-8"], preferredLanguages: ["en-US"]) == .ko)
        #expect(MCPTareLanguage.resolve(environment: [:], preferredLanguages: ["zh-Hans-CN"]) == .zhHans)
    }

    @Test("Catalog covers all keys across all 8 languages and localizes stage labels and policy refusals")
    func catalogCoverageAndRuntimeLabels() {
        let englishKeys = Set(MCPTareL10nCatalog.tables[.en]?.keys.map { $0 } ?? [])
        #expect(!englishKeys.isEmpty)
        for lang in MCPTareLanguage.allCases {
            let table = MCPTareL10nCatalog.tables[lang] ?? [:]
            #expect(Set(table.keys) == englishKeys, "Language \(lang.rawValue) key mismatch")
            for (k, v) in table {
                #expect(!v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty value for \(lang.rawValue): \(k)")
            }
        }
        MCPTareLocalization.withLanguage(.zhHans) {
            #expect(MCPCheckStage.configuration.label == "配置")
            #expect(MCPConfigScope.project.label == "项目")
            #expect(MCPCheckPolicyRules.remoteRefusal(url: "https://api.example.com/mcp", headers: ["Host": "x"])?.contains("Host") == true)
        }
        MCPTareLocalization.withLanguage(.ja) {
            #expect(MCPCheckStage.tools.label == "ツール検出")
            #expect(MCPConfigScope.user.label == "ユーザー")
        }
        MCPTareLocalization.withLanguage(.ko) {
            #expect(MCPCheckStage.connection.label == "연결")
            #expect(MCPConfigScope.local.label == "로컬")
        }
    }

    @Test("CJK display width and padding align East Asian columns properly")
    func displayWidthAndPadding() {
        #expect(MCPTareLocalization.displayWidth("SERVER") == 6)
        #expect(MCPTareLocalization.displayWidth("服务器") == 6)
        #expect(MCPTareLocalization.displayWidth("サーバー") == 8)
        #expect(MCPTareLocalization.displayWidth("서버") == 4)
        let padded = MCPTareLocalization.pad("服务器", 10)
        #expect(MCPTareLocalization.displayWidth(padded) == 10)
        #expect(padded == "服务器    ")
    }
}
