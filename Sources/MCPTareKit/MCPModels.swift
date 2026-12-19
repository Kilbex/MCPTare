import Foundation

/// Transport protocol used by an MCP server.
public enum MCPTransport: String, Codable, Sendable, CaseIterable {
    case stdio, http, sse, ws, unknown
    public var label: String { rawValue.uppercased() }
}

/// First stage where a preflight check or live probe stopped.
public enum MCPCheckStage: String, Codable, Hashable, Sendable {
    case configuration, policy, environment, workingDirectory, executable, connection, initialize, tools, complete

    public var label: String {
        switch self {
        case .configuration: MCPTareLocalization.string("Configuration")
        case .policy: MCPTareLocalization.string("Tool policy / approval")
        case .environment: MCPTareLocalization.string("Environment prerequisites")
        case .workingDirectory: MCPTareLocalization.string("Working directory")
        case .executable: MCPTareLocalization.string("Executable")
        case .connection: MCPTareLocalization.string("Connection")
        case .initialize: MCPTareLocalization.string("MCP initialize")
        case .tools: MCPTareLocalization.string("Tool discovery")
        case .complete: MCPTareLocalization.string("MCP handshake")
        }
    }
}

/// One tool advertised by an MCP server via `tools/list`, with its serialized schema weight.
public struct MCPToolInfo: Codable, Hashable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var description: String
    public var schemaTokensEstimate: Int
    public var schemaBytes: Int

    public init(name: String, description: String, schemaTokensEstimate: Int, schemaBytes: Int) {
        self.name = name
        self.description = description
        self.schemaTokensEstimate = schemaTokensEstimate
        self.schemaBytes = schemaBytes
    }
}

/// Measured handshake latency, tool catalog, schema bytes, and estimated token tare for one MCP server.
public struct MCPBenchResult: Codable, Hashable, Sendable {
    public var serverId: String
    public var date: Date
    public var ok: Bool
    public var error: String?
    public var initializeMs: Double
    public var toolsListMs: Double
    public var totalMs: Double
    public var toolCount: Int
    public var resourceCount: Int
    public var promptCount: Int
    public var schemaBytes: Int
    public var schemaTokensEstimate: Int
    public var serverName: String?
    public var serverVersion: String?
    public var protocolVersion: String?
    public var tools: [MCPToolInfo]
    public var stderrTail: String
    public var resolvedCommand: String?
    public var configFingerprint: String?
    public var failedStage: MCPCheckStage?
    public var httpStatusCode: Int?

    public init(
        serverId: String,
        date: Date,
        ok: Bool,
        error: String? = nil,
        initializeMs: Double,
        toolsListMs: Double,
        totalMs: Double,
        toolCount: Int,
        resourceCount: Int,
        promptCount: Int,
        schemaBytes: Int,
        schemaTokensEstimate: Int,
        serverName: String? = nil,
        serverVersion: String? = nil,
        protocolVersion: String? = nil,
        tools: [MCPToolInfo],
        stderrTail: String,
        resolvedCommand: String? = nil,
        configFingerprint: String? = nil,
        failedStage: MCPCheckStage? = nil,
        httpStatusCode: Int? = nil
    ) {
        self.serverId = serverId
        self.date = date
        self.ok = ok
        self.error = error
        self.initializeMs = initializeMs
        self.toolsListMs = toolsListMs
        self.totalMs = totalMs
        self.toolCount = toolCount
        self.resourceCount = resourceCount
        self.promptCount = promptCount
        self.schemaBytes = schemaBytes
        self.schemaTokensEstimate = schemaTokensEstimate
        self.serverName = serverName
        self.serverVersion = serverVersion
        self.protocolVersion = protocolVersion
        self.tools = tools
        self.stderrTail = stderrTail
        self.resolvedCommand = resolvedCommand
        self.configFingerprint = configFingerprint
        self.failedStage = failedStage
        self.httpStatusCode = httpStatusCode
    }

    /// True when the result reflects a probe boundary (auth challenge, unsupported transport, policy gate,
    /// or page/tool cap) rather than proof that the server itself failed to start.
    public var isBenchLimit: Bool {
        if !ok && failedStage == .policy { return true }
        guard !ok, let error else { return false }
        return error.hasPrefix("authentication required (HTTP")
            || error.hasPrefix("HTTP request rejected (HTTP")
            || error.hasPrefix("transport ")
            || error.hasPrefix("tools/list limit reached (")
    }
}

/// Coding agents whose local MCP configurations MCPTare discovers.
public enum MCPAgent: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case claude, codex, antigravity, cursor, opencode, copilot

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .cursor: "Cursor"
        case .opencode: "OpenCode"
        case .copilot: "Copilot CLI"
        }
    }

    /// Maximum `tools/list` pages this agent reads when known.
    public var maxToolPages: Int? {
        switch self {
        case .claude: 20
        case .codex: 1
        case .cursor, .antigravity, .opencode, .copilot: nil
        }
    }

    /// Claude Code only queries `tools/list` when `initialize` advertises `capabilities.tools`.
    public var requiresDeclaredToolsCapability: Bool { self == .claude }
}

/// Scope where an MCP server definition was discovered.
public enum MCPConfigScope: String, Codable, Hashable, Sendable {
    case user, project, local, plugin, adhoc

    /// Localized display label for terminal and UI surfaces (keeps `rawValue` stable for JSON and IDs).
    public var label: String {
        MCPTareLocalization.string("scope.\(rawValue)")
    }
}

/// Standalone description of a configured or ad-hoc MCP server to inspect or probe.
public struct MCPServerSpec: Codable, Hashable, Sendable, Identifiable {
    public var id: String {
        "\(agent?.rawValue ?? "adhoc")|\(scope.rawValue)|\(projectPath ?? "")|\(sourceFile)|\(name)"
    }
    public var name: String
    public var agent: MCPAgent?
    public var scope: MCPConfigScope
    public var transport: MCPTransport
    public var command: String?
    public var args: [String]
    public var env: [String: String]
    public var url: String?
    public var headers: [String: String]
    public var cwd: String?
    public var sourceFile: String
    public var projectPath: String?
    public var enabled: Bool
    public var startupTimeoutSec: Double?

    public init(
        name: String,
        agent: MCPAgent? = nil,
        scope: MCPConfigScope = .adhoc,
        transport: MCPTransport,
        command: String? = nil,
        args: [String] = [],
        env: [String: String] = [:],
        url: String? = nil,
        headers: [String: String] = [:],
        cwd: String? = nil,
        sourceFile: String = "",
        projectPath: String? = nil,
        enabled: Bool = true,
        startupTimeoutSec: Double? = nil
    ) {
        self.name = name
        self.agent = agent
        self.scope = scope
        self.transport = transport
        self.command = command
        self.args = args
        self.env = env
        self.url = url
        self.headers = headers
        self.cwd = cwd
        self.sourceFile = sourceFile
        self.projectPath = projectPath
        self.enabled = enabled
        self.startupTimeoutSec = startupTimeoutSec
    }
}

/// One row from the local process table, used to stop launcher descendant trees cleanly.
public struct MCPProcessRow: Sendable, Equatable {
    public var pid: Int32
    public var ppid: Int32
    public var args: String

    public init(pid: Int32, ppid: Int32, args: String) {
        self.pid = pid
        self.ppid = ppid
        self.args = args
    }
}
