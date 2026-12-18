import Foundation
import MCPTareKit

@main
struct MCPTareMain {
    static func main() async {
        MCPStdioClient.ignoreSIGPIPE()
        let args = Array(CommandLine.arguments.dropFirst())
        guard let first = args.first else {
            printUsage()
            exit(0)
        }
        switch first {
        case "__demo-server":
            MCPDemo.runMockStdioServer(profile: args.dropFirst().first ?? "lean")
            exit(0)
        case "-h", "--help", "help":
            printUsage()
            exit(0)
        case "-V", "--version", "version":
            print("\(MCPTareBuildInfo.cliName) \(MCPTareBuildInfo.version)")
            exit(0)
        case "demo":
            await runDemo(Array(args.dropFirst()))
        case "list":
            runList(Array(args.dropFirst()))
        case "weigh", "check", "budget":
            await runWeigh(Array(args.dropFirst()))
        case "probe":
            await runProbe(Array(args.dropFirst()))
        default:
            fputs("Unknown command: \(first)\n\n", stderr)
            printUsage()
            exit(2)
        }
    }

    // MARK: - Commands

    private static func failUsage(_ message: String) -> Never {
        fputs("Error: \(message)\n", stderr)
        exit(2)
    }

    private static func runDemo(_ args: [String]) async {
        var json = false
        var windowTokens = 200_000
        var i = 0
        while i < args.count {
            switch args[i] {
            case "-h", "--help":
                printUsage()
                exit(0)
            case "--json":
                json = true
                i += 1
            case "--window":
                guard i + 1 < args.count, let v = Int(args[i + 1]), v > 0 else {
                    failUsage("--window requires a positive integer")
                }
                windowTokens = v
                i += 2
            default:
                failUsage("Unknown option for demo: \(args[i])")
            }
        }
        let exe = resolveExecutablePath()
        let report = await MCPDemo.runDemo(executablePath: exe, contextWindowTokens: windowTokens)
        if json {
            emitJSON(report)
        } else {
            print("MCPTare \(MCPTareBuildInfo.version) — offline stdio demo (touches no user settings)")
            print("")
            printTableHeader()
            for entry in report.servers {
                printResultRow(name: entry.name, agent: "demo", transport: "stdio", result: entry.result, windowTokens: report.contextWindowTokens)
            }
            print("")
            print("Total tare: ~\(formatTokens(report.totalSchemaTokens)) tokens across \(report.totalTools) tools (\(String(format: "%.2f%%", report.contextSharePercent)) of \(formatTokens(report.contextWindowTokens)) context)")
            if let heaviest = report.servers.flatMap({ s in s.result.tools.map { (s.name, $0) } }).max(by: { $0.1.schemaTokensEstimate < $1.1.schemaTokensEstimate }) {
                print("Heaviest tool: \(heaviest.0)::\(heaviest.1.name) (~\(formatTokens(heaviest.1.schemaTokensEstimate)) tokens, \(heaviest.1.schemaBytes) B)")
            }
        }
        if report.servers.contains(where: { !$0.result.ok }) {
            exit(1)
        }
    }

    private static func runList(_ args: [String]) {
        let opts = parseOptions(args, command: .list)
        let agents = parseAgents(opts.agents)
        let specs = MCPDiscovery.discover(agents: agents, projectDirectory: opts.project)
        if opts.json {
            emitJSON(specs.map(MCPRedactor.redactSpec))
            return
        }
        if specs.isEmpty {
            print("No configured MCP servers found.")
            return
        }
        print(pad("AGENT", 13) + pad("SCOPE", 9) + pad("STATE", 9) + pad("PROTO", 7) + pad("SERVER", 24) + "SOURCE")
        print(String(repeating: "-", count: 88))
        for s in specs {
            let agent = s.agent?.rawValue ?? "adhoc"
            let state = s.enabled ? "enabled" : "disabled"
            print(pad(agent, 13) + pad(s.scope.rawValue, 9) + pad(state, 9) + pad(s.transport.rawValue, 7) + pad(s.name, 24) + abbreviate(s.sourceFile))
        }
        print("\nFound \(specs.count) configured MCP definition(s). Discovery is read-only and launched nothing.")
    }

    private struct WeighReport: Codable {
        var contextWindowTokens: Int
        var totalServers: Int
        var passed: Int
        var failed: Int
        var skipped: Int
        var totalTools: Int
        var totalSchemaTokens: Int
        var contextSharePercent: Double
        var items: [Item]

        struct Item: Codable {
            var spec: MCPServerSpec
            var result: MCPBenchResult?
            var skippedReason: String?
        }
    }

    private static func runWeigh(_ args: [String]) async {
        let opts = parseOptions(args, command: .weigh)
        let agents = parseAgents(opts.agents)
        var specs = MCPDiscovery.discover(agents: agents, projectDirectory: opts.project)
        if !opts.positional.isEmpty {
            let filters = Set(opts.positional)
            specs = specs.filter { filters.contains($0.name) || ($0.agent.map { filters.contains($0.rawValue) } ?? false) }
        }
        if !opts.includeDisabled {
            specs = specs.filter(\.enabled)
        }
        if specs.isEmpty {
            if opts.json {
                emitJSON(WeighReport(contextWindowTokens: opts.windowTokens, totalServers: 0, passed: 0, failed: 0, skipped: 0, totalTools: 0, totalSchemaTokens: 0, contextSharePercent: 0, items: []))
            } else {
                print("No matching enabled MCP servers found. Run `mcptare list` to inspect discovered configurations.")
            }
            return
        }

        var items: [WeighReport.Item] = []
        var passed = 0, failed = 0, skipped = 0, totalTools = 0, totalTokens = 0

        for spec in specs {
            let safeSpec = MCPRedactor.redactSpec(spec)
            if spec.scope == .project && !opts.trustProject {
                skipped += 1
                items.append(.init(spec: safeSpec, result: nil, skippedReason: "project-scoped server skipped without --trust-project"))
                continue
            }
            let result = await MCPProbe.probe(spec, timeout: opts.timeout)
            items.append(.init(spec: safeSpec, result: result, skippedReason: nil))
            if result.ok {
                passed += 1
                totalTools += result.toolCount
                totalTokens += result.schemaTokensEstimate
            } else {
                failed += 1
            }
        }

        let share = opts.windowTokens > 0 ? (Double(totalTokens) / Double(opts.windowTokens)) * 100.0 : 0
        let report = WeighReport(
            contextWindowTokens: opts.windowTokens,
            totalServers: specs.count,
            passed: passed,
            failed: failed,
            skipped: skipped,
            totalTools: totalTools,
            totalSchemaTokens: totalTokens,
            contextSharePercent: share,
            items: items
        )

        if opts.json {
            emitJSON(report)
        } else {
            printTableHeader()
            for item in items {
                if let res = item.result {
                    printResultRow(name: item.spec.name, agent: item.spec.agent?.rawValue ?? "adhoc", transport: item.spec.transport.rawValue, result: res, windowTokens: opts.windowTokens)
                } else {
                    print(pad(item.spec.name, 22) + pad(item.spec.agent?.rawValue ?? "adhoc", 12) + pad(item.spec.transport.rawValue, 7) + pad("SKIP", 8) + (item.skippedReason ?? ""))
                }
            }
            print("")
            print("Total tare: ~\(formatTokens(totalTokens)) tokens across \(totalTools) tools (\(String(format: "%.2f%%", share)) of \(formatTokens(opts.windowTokens)) context)")
            print("Summary: \(passed) passed, \(failed) failed, \(skipped) skipped")
            if opts.topTools > 0 {
                let ranked = items.compactMap { item -> [(String, MCPToolInfo)]? in
                    guard let res = item.result, res.ok else { return nil }
                    return res.tools.map { (item.spec.name, $0) }
                }.flatMap { $0 }.sorted { $0.1.schemaTokensEstimate > $1.1.schemaTokensEstimate }
                if !ranked.isEmpty {
                    print("\nHeaviest tools:")
                    for (srv, tool) in ranked.prefix(opts.topTools) {
                        print("  ~\(pad(formatTokens(tool.schemaTokensEstimate), 8)) \(srv)::\(tool.name) (\(tool.schemaBytes) B)")
                    }
                }
            }
        }

        if let maxTokens = opts.maxTokens, totalTokens > maxTokens {
            fputs("Token budget exceeded: ~\(totalTokens) tokens > limit \(maxTokens)\n", stderr)
            exit(1)
        }
        if failed > 0 {
            exit(1)
        }
    }

    private static func runProbe(_ args: [String]) async {
        var transport: MCPTransport?
        var command: String?
        var cmdArgs: [String] = []
        var url: String?
        var headers: [String: String] = [:]
        var env: [String: String] = [:]
        var cwd: String?
        var timeout: Double = 20
        var maxTokens: Int?
        var windowTokens = 200_000
        var json = false
        var name = "adhoc"

        let knownProbeFlags: Set<String> = [
            "--stdio", "--http", "--sse", "--header", "--env", "--cwd",
            "--timeout", "--max-tokens", "--window", "--json", "-h", "--help",
        ]

        func setTransport(_ next: MCPTransport) {
            if transport != nil {
                failUsage("Specify only one transport (--stdio, --http, or --sse)")
            }
            transport = next
        }

        var i = 0
        while i < args.count {
            let a = args[i]
            switch a {
            case "-h", "--help":
                if transport == .stdio && command != nil {
                    cmdArgs.append(a)
                    i += 1
                } else {
                    printUsage()
                    exit(0)
                }
            case "--stdio":
                if transport == .stdio && command != nil {
                    cmdArgs.append(a)
                    i += 1
                    continue
                }
                setTransport(.stdio)
                i += 1
                if i < args.count && args[i] == "--" {
                    i += 1
                    guard i < args.count else { failUsage("--stdio requires a command") }
                    command = args[i]
                    name = URL(fileURLWithPath: args[i]).lastPathComponent
                    cmdArgs.append(contentsOf: args[(i + 1)...])
                    i = args.count
                    continue
                }
                guard i < args.count, !knownProbeFlags.contains(args[i]) else {
                    failUsage("--stdio requires a command")
                }
                command = args[i]
                name = URL(fileURLWithPath: args[i]).lastPathComponent
                i += 1
                while i < args.count && !args[i].hasPrefix("--") {
                    cmdArgs.append(args[i]); i += 1
                }
            case "--":
                i += 1
                if transport == .stdio {
                    if i < args.count {
                        cmdArgs.append(contentsOf: args[i...])
                    }
                    i = args.count
                } else {
                    failUsage("Unexpected '--' without --stdio")
                }
            case "--http":
                setTransport(.http)
                guard i + 1 < args.count else { failUsage("--http requires a URL") }
                url = args[i + 1]
                name = URL(string: args[i + 1])?.host ?? "http"
                i += 2
            case "--sse":
                setTransport(.sse)
                guard i + 1 < args.count else { failUsage("--sse requires a URL") }
                url = args[i + 1]
                name = URL(string: args[i + 1])?.host ?? "sse"
                i += 2
            case "--header":
                guard i + 1 < args.count else { failUsage("--header requires 'Name: Value'") }
                let parts = args[i + 1].split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                let key = parts.first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
                guard parts.count == 2, !key.isEmpty else {
                    failUsage("Invalid --header value; expected 'Name: Value'")
                }
                headers[key] = String(parts[1]).trimmingCharacters(in: .whitespaces)
                i += 2
            case "--env":
                guard i + 1 < args.count else { failUsage("--env requires 'KEY=VALUE'") }
                let parts = args[i + 1].split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let key = parts.first.map(String.init) ?? ""
                guard parts.count == 2, !key.isEmpty else {
                    failUsage("Invalid --env value; expected 'KEY=VALUE'")
                }
                env[key] = String(parts[1])
                i += 2
            case "--cwd":
                guard i + 1 < args.count else { failUsage("--cwd requires a directory path") }
                cwd = args[i + 1]
                i += 2
            case "--timeout":
                guard i + 1 < args.count, let v = Double(args[i + 1]), v.isFinite, v > 0 else {
                    failUsage("--timeout requires a positive number of seconds")
                }
                timeout = v
                i += 2
            case "--max-tokens":
                guard i + 1 < args.count, let v = Int(args[i + 1]), v >= 0 else {
                    failUsage("--max-tokens requires a non-negative integer")
                }
                maxTokens = v
                i += 2
            case "--window":
                guard i + 1 < args.count, let v = Int(args[i + 1]), v > 0 else {
                    failUsage("--window requires a positive integer")
                }
                windowTokens = v
                i += 2
            case "--json":
                json = true
                i += 1
            default:
                if transport == .stdio && command != nil {
                    cmdArgs.append(a)
                    i += 1
                } else {
                    failUsage("Unknown option for probe: \(a)")
                }
            }
        }

        guard let transport else {
            fputs("Usage: mcptare probe (--stdio <cmd> [args...] | --http <url> | --sse <url>) [--header K:V] [--env K=V] [--cwd DIR] [--timeout SEC] [--max-tokens N] [--window N] [--json]\n", stderr)
            exit(2)
        }
        let spec = MCPServerSpec(name: name, agent: nil, scope: .adhoc, transport: transport, command: command, args: cmdArgs, env: env, url: url, headers: headers, cwd: cwd)
        let result = await MCPProbe.probe(spec, timeout: timeout)
        if json {
            emitJSON(result)
        } else {
            printTableHeader()
            printResultRow(name: spec.name, agent: "adhoc", transport: spec.transport.rawValue, result: result, windowTokens: windowTokens)
            if !result.ok, let err = result.error {
                print("\nError (\(result.failedStage?.label ?? "failed")): \(err)")
                if !result.stderrTail.isEmpty {
                    print("stderr:\n\(result.stderrTail)")
                }
            } else if !result.tools.isEmpty {
                print("\nTools (sorted by schema token tare):")
                for tool in result.tools.prefix(20) {
                    print("  ~\(pad(formatTokens(tool.schemaTokensEstimate), 8)) \(tool.name) (\(tool.schemaBytes) B)")
                }
                if result.tools.count > 20 {
                    print("  … and \(result.tools.count - 20) more")
                }
            }
        }
        if !result.ok { exit(1) }
        if let maxTokens, result.schemaTokensEstimate > maxTokens {
            fputs("Token budget exceeded: ~\(result.schemaTokensEstimate) tokens > limit \(maxTokens)\n", stderr)
            exit(1)
        }
    }

    // MARK: - Options & Formatting

    private enum OptionCommand { case list, weigh }

    private struct CLIOptions {
        var agents: [String] = []
        var project: String?
        var timeout: Double = 20
        var maxTokens: Int?
        var windowTokens = 200_000
        var topTools = 8
        var trustProject = false
        var includeDisabled = false
        var json = false
        var positional: [String] = []
    }

    private static func parseOptions(_ args: [String], command: OptionCommand) -> CLIOptions {
        var o = CLIOptions()
        var i = 0
        var positionalOnly = false
        while i < args.count {
            let a = args[i]
            if positionalOnly {
                o.positional.append(a)
                i += 1
                continue
            }
            switch a {
            case "-h", "--help":
                printUsage()
                exit(0)
            case "--":
                guard command == .weigh else { failUsage("list does not accept positional arguments") }
                positionalOnly = true
                i += 1
            case "--agent":
                guard i + 1 < args.count else { failUsage("--agent requires a value") }
                o.agents.append(args[i + 1])
                i += 2
            case "--project":
                guard i + 1 < args.count else { failUsage("--project requires a directory path") }
                o.project = args[i + 1]
                i += 2
            case "--json":
                o.json = true
                i += 1
            case "--timeout":
                guard command == .weigh else { failUsage("--timeout is only valid for weigh") }
                guard i + 1 < args.count, let v = Double(args[i + 1]), v.isFinite, v > 0 else {
                    failUsage("--timeout requires a positive number of seconds")
                }
                o.timeout = v
                i += 2
            case "--max-tokens":
                guard command == .weigh else { failUsage("--max-tokens is only valid for weigh") }
                guard i + 1 < args.count, let v = Int(args[i + 1]), v >= 0 else {
                    failUsage("--max-tokens requires a non-negative integer")
                }
                o.maxTokens = v
                i += 2
            case "--window":
                guard command == .weigh else { failUsage("--window is only valid for weigh") }
                guard i + 1 < args.count, let v = Int(args[i + 1]), v > 0 else {
                    failUsage("--window requires a positive integer")
                }
                o.windowTokens = v
                i += 2
            case "--top":
                guard command == .weigh else { failUsage("--top is only valid for weigh") }
                guard i + 1 < args.count, let v = Int(args[i + 1]), v >= 0 else {
                    failUsage("--top requires a non-negative integer")
                }
                o.topTools = v
                i += 2
            case "--trust-project":
                guard command == .weigh else { failUsage("--trust-project is only valid for weigh") }
                o.trustProject = true
                i += 1
            case "--include-disabled":
                guard command == .weigh else { failUsage("--include-disabled is only valid for weigh") }
                o.includeDisabled = true
                i += 1
            default:
                if a.hasPrefix("-") {
                    failUsage("Unknown option: \(a)")
                }
                guard command == .weigh else {
                    failUsage("Unexpected argument for list: \(a)")
                }
                o.positional.append(a)
                i += 1
            }
        }
        return o
    }

    private static func parseAgents(_ rawList: [String]) -> [MCPAgent] {
        guard !rawList.isEmpty else { return MCPAgent.allCases }
        var matched: [MCPAgent] = []
        var seen = Set<MCPAgent>()
        let valid = MCPAgent.allCases.map(\.rawValue).joined(separator: ", ")
        for raw in rawList {
            let tokens = raw.split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            for token in tokens {
                guard !token.isEmpty, let agent = MCPAgent(rawValue: token) else {
                    failUsage("Unknown agent '\(token)'. Valid agents: \(valid)")
                }
                if seen.insert(agent).inserted {
                    matched.append(agent)
                }
            }
        }
        return matched.isEmpty ? MCPAgent.allCases : matched
    }

    private static func resolveExecutablePath() -> String {
        if let url = Bundle.main.executableURL {
            return url.resolvingSymlinksInPath().path
        }
        let arg0 = CommandLine.arguments[0]
        if let resolved = MCPCheckPolicyRules.executable(arg0, environment: ProcessInfo.processInfo.environment) {
            return URL(fileURLWithPath: resolved).resolvingSymlinksInPath().path
        }
        return URL(fileURLWithPath: arg0).standardizedFileURL.path
    }

    private static func printTableHeader() {
        print(pad("SERVER", 22) + pad("AGENT", 12) + pad("PROTO", 7) + pad("STATUS", 8) + pad("INIT", 9) + pad("TOOLS", 7) + pad("TARE TOKENS", 13) + "WINDOW %")
        print(String(repeating: "-", count: 88))
    }

    private static func printResultRow(name: String, agent: String, transport: String, result: MCPBenchResult, windowTokens: Int) {
        let status = result.ok ? "OK" : (result.isBenchLimit ? "LIMIT" : "FAIL")
        let initText = result.initializeMs > 0 ? String(format: "%.0f ms", result.initializeMs) : "—"
        let tools = result.ok ? "\(result.toolCount)" : "—"
        let tokens = result.ok ? "~\(formatTokens(result.schemaTokensEstimate))" : "—"
        let share: String
        if result.ok && windowTokens > 0 {
            share = String(format: "%.2f%%", (Double(result.schemaTokensEstimate) / Double(windowTokens)) * 100.0)
        } else if let error = result.error {
            let singleLine = error
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\t", with: " ")
            share = String(singleLine.prefix(34))
        } else {
            share = "—"
        }
        print(pad(name, 22) + pad(agent, 12) + pad(transport, 7) + pad(status, 8) + pad(initText, 9) + pad(tools, 7) + pad(tokens, 13) + share)
    }

    private static func formatTokens(_ n: Int) -> String {
        if n < 1000 { return "\(n)" }
        if n < 99_950 { return String(format: "%.1fK", Double(n) / 1000) }
        return String(format: "%.0fK", Double(n) / 1000)
    }

    private static func pad(_ s: String, _ width: Int) -> String {
        guard width > 1 else { return String(s.prefix(max(0, width))) }
        if s.count >= width { return String(s.prefix(width - 1)) + " " }
        return s + String(repeating: " ", count: width - s.count)
    }

    private static func abbreviate(_ path: String) -> String {
        let envHome = ProcessInfo.processInfo.environment["HOME"]
        let home = (envHome?.isEmpty == false ? envHome! : FileManager.default.homeDirectoryForCurrentUser.path)
        if path == home { return "~" }
        let prefix = home.hasSuffix("/") ? home : home + "/"
        if path.hasPrefix(prefix) { return "~/" + path.dropFirst(prefix.count) }
        return path
    }

    private static func emitJSON<T: Encodable>(_ value: T) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(value) {
            try? FileHandle.standardOutput.write(contentsOf: data)
            try? FileHandle.standardOutput.write(contentsOf: Data("\n".utf8))
        }
    }

    private static func printUsage() {
        print("""
        mcptare \(MCPTareBuildInfo.version) — weigh the token tare and health of MCP servers

        USAGE:
          mcptare demo [--window N] [--json]
              Run a 1-second offline demo over real stdio pipes (touches no settings).

          mcptare list [--agent claude,codex,antigravity,cursor,opencode,copilot] [--project DIR] [--json]
              Discover configured MCP servers read-only without launching anything.

          mcptare weigh [NAME|AGENT...] [--agent LIST] [--project DIR] [--trust-project]
                        [--include-disabled] [--timeout SEC] [--max-tokens N] [--window N]
                        [--top N] [--json]
              Probe configured servers, measure handshake latency and tool-schema token tare.
              Aliases: check, budget.

          mcptare probe (--stdio [--] CMD [ARGS...] | --http URL | --sse URL)
                        [--header K:V] [--env K=V] [--cwd DIR] [--timeout SEC]
                        [--max-tokens N] [--window N] [--json]
              Probe any MCP server directly without reading agent configuration files.

          mcptare --version | --help
        """)
    }
}
