import Foundation

/// Runs a fast, offline demo of MCPTare against a real local stdio MCP server without touching any user config.
public enum MCPDemo {
    public struct DemoReport: Codable, Sendable {
        public var mode: String
        public var contextWindowTokens: Int
        public var servers: [ServerEntry]
        public var totalTools: Int
        public var totalSchemaTokens: Int
        public var contextSharePercent: Double

        public struct ServerEntry: Codable, Sendable {
            public var name: String
            public var profile: String
            public var result: MCPBenchResult
        }
    }

    /// Runs the built-in stdio JSON-RPC mock server when invoked as `<executable> __demo-server <profile>`.
    public static func runMockStdioServer(profile: String) {
        let tools: [[String: Any]]
        let serverName: String
        switch profile {
        case "heavy":
            serverName = "demo-repo-suite"
            tools = (1...14).map { idx in
                [
                    "name": "repo_operation_\(idx)",
                    "description": "Perform structured repository query, diff inspection, review thread listing, and workflow dispatch step \(idx). Supports filtering by branch, author, label, milestone, check-run state, pagination cursor, and output format.",
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "owner": ["type": "string", "description": "Repository owner or organization slug."],
                            "repo": ["type": "string", "description": "Repository name within the organization."],
                            "ref": ["type": "string", "description": "Branch name, tag, or full 40-character commit SHA."],
                            "query": ["type": "string", "description": "Optional structured filter expression combining labels, states, and date bounds."],
                            "include_diff": ["type": "boolean", "description": "Include unified patch hunks alongside metadata."],
                            "page_size": ["type": "integer", "description": "Maximum records returned in one page (1-100)."],
                        ],
                        "required": ["owner", "repo"],
                    ],
                ]
            }
        default:
            serverName = "demo-lean-memory"
            tools = [
                [
                    "name": "recall",
                    "description": "Search local project decisions by keyword.",
                    "inputSchema": [
                        "type": "object",
                        "properties": ["query": ["type": "string"]],
                        "required": ["query"],
                    ],
                ],
                [
                    "name": "expand",
                    "description": "Read full evidence for one recalled item.",
                    "inputSchema": [
                        "type": "object",
                        "properties": ["id": ["type": "string"]],
                        "required": ["id"],
                    ],
                ],
                [
                    "name": "remember",
                    "description": "Save a verified project decision with file evidence.",
                    "inputSchema": [
                        "type": "object",
                        "properties": [
                            "summary": ["type": "string"],
                            "evidence": ["type": "string"],
                        ],
                        "required": ["summary"],
                    ],
                ],
            ]
        }

        MCPStdioClient.ignoreSIGPIPE()
        let input = FileHandle.standardInput
        let output = FileHandle.standardOutput
        var buffer = Data()

        func writeJSON(_ obj: [String: Any]) {
            guard var data = try? JSONSerialization.data(withJSONObject: obj) else { return }
            data.append(0x0A)
            try? output.write(contentsOf: data)
        }

        while true {
            let chunk = input.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[..<nl])
                buffer.removeSubrange(...nl)
                guard !line.isEmpty, let msg = MCPJSONSupport.parseObject(line) else { continue }
                guard let method = msg["method"] as? String else { continue }
                let id = msg["id"]
                switch method {
                case "initialize":
                    if let id {
                        writeJSON([
                            "jsonrpc": "2.0",
                            "id": id,
                            "result": [
                                "protocolVersion": "2025-06-18",
                                "capabilities": ["tools": [String: Any]()],
                                "serverInfo": ["name": serverName, "version": "1.0.0"],
                            ],
                        ])
                    }
                case "tools/list":
                    // Send a server-initiated ping with colliding id 2 before replying to prove collision handling.
                    writeJSON(["jsonrpc": "2.0", "id": 2, "method": "ping", "params": [String: Any]()])
                    if let id {
                        writeJSON(["jsonrpc": "2.0", "id": id, "result": ["tools": tools]])
                    }
                case "resources/list":
                    if let id {
                        writeJSON(["jsonrpc": "2.0", "id": id, "result": ["resources": []]])
                    }
                case "prompts/list":
                    if let id {
                        writeJSON(["jsonrpc": "2.0", "id": id, "result": ["prompts": []]])
                    }
                default:
                    break
                }
            }
        }
    }

    /// Probes two simulated local stdio servers (one lean, one heavy) using the current binary as the mock server.
    public static func runDemo(executablePath: String, contextWindowTokens: Int = 200_000) async -> DemoReport {
        let profiles: [(name: String, profile: String)] = [
            ("lean-memory", "lean"),
            ("repo-suite", "heavy"),
        ]
        var entries: [DemoReport.ServerEntry] = []
        for item in profiles {
            let spec = MCPServerSpec(
                name: item.name,
                agent: .claude,
                scope: .adhoc,
                transport: .stdio,
                command: executablePath,
                args: ["__demo-server", item.profile],
                sourceFile: "offline-demo"
            )
            let result = await MCPProbe.probe(spec, timeout: 10)
            entries.append(.init(name: item.name, profile: item.profile, result: result))
        }
        let totalTools = entries.reduce(0) { $0 + $1.result.toolCount }
        let totalTokens = entries.reduce(0) { $0 + $1.result.schemaTokensEstimate }
        let share = contextWindowTokens > 0 ? (Double(totalTokens) / Double(contextWindowTokens)) * 100.0 : 0
        return DemoReport(
            mode: "offline-stdio-demo",
            contextWindowTokens: contextWindowTokens,
            servers: entries,
            totalTools: totalTools,
            totalSchemaTokens: totalTokens,
            contextSharePercent: share
        )
    }
}
