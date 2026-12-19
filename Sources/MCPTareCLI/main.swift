import Foundation
import MCPTareKit

@main
struct MCPTareMain {
    private static func tr(_ key: String) -> String { MCPTareLocalization.string(key) }

    static func main() async {
        MCPStdioClient.ignoreSIGPIPE()
        let rawArgs = Array(CommandLine.arguments.dropFirst())
        let args = extractLeadingLanguage(rawArgs)
        guard let first = args.first else {
            printUsage()
            exit(0)
        }
        switch first {
        case "__demo-server":
            MCPDemo.runMockStdioServer(profile: args.dropFirst().first ?? "lean")
            exit(0)
        case "-h", "--help", "help":
            _ = extractLanguageFlag(Array(args.dropFirst()))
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
            fputs(MCPTareLocalization.format("Unknown command: %@", first) + "\n\n", stderr)
            printUsage()
            exit(2)
        }
    }

    /// Consumes leading `--lang CODE` or `--lang=CODE` before the subcommand.
    private static func extractLeadingLanguage(_ args: [String]) -> [String] {
        var i = 0
        while i < args.count {
            let a = args[i]
            if a == "--lang" {
                guard i + 1 < args.count else { failUsage(tr("--lang requires a language code")) }
                applyLanguage(args[i + 1])
                i += 2
            } else if a.hasPrefix("--lang=") {
                applyLanguage(String(a.dropFirst("--lang=".count)))
                i += 1
            } else {
                break
            }
        }
        return Array(args[i...])
    }

    private static func extractLanguageFlag(_ args: [String]) -> [String] {
        var out: [String] = []
        var i = 0
        while i < args.count {
            let a = args[i]
            if a == "--" {
                out.append(contentsOf: args[i...])
                break
            } else if a == "--lang" {
                guard i + 1 < args.count else { failUsage(tr("--lang requires a language code")) }
                applyLanguage(args[i + 1])
                i += 2
            } else if a.hasPrefix("--lang=") {
                applyLanguage(String(a.dropFirst("--lang=".count)))
                i += 1
            } else {
                out.append(a)
                i += 1
            }
        }
        return out
    }

    private static func applyLanguage(_ raw: String) {
        guard let parsed = MCPTareLanguage.parse(raw) else {
            let supported = MCPTareLanguage.allCases.map(\.rawValue).joined(separator: ", ")
            failUsage(MCPTareLocalization.format("Unknown language '%@'. Supported languages: %@", raw, supported))
        }
        MCPTareLocalization.overrideLanguage = parsed
    }

    // MARK: - Commands

    private static func failUsage(_ message: String) -> Never {
        fputs(MCPTareLocalization.format("Error: %@", message) + "\n", stderr)
        exit(2)
    }

    private static func runDemo(_ rawArgs: [String]) async {
        let args = extractLanguageFlag(rawArgs)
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
                    failUsage(tr("--window requires a positive integer"))
                }
                windowTokens = v
                i += 2
            default:
                failUsage(MCPTareLocalization.format("Unknown option for demo: %@", args[i]))
            }
        }
        let exe = resolveExecutablePath()
        let report = await MCPDemo.runDemo(executablePath: exe, contextWindowTokens: windowTokens)
        if json {
            emitJSON(report)
        } else {
            print(MCPTareLocalization.format("MCPTare %@ — offline stdio demo (touches no user settings)", MCPTareBuildInfo.version))
            print("")
            printTableHeader()
            for entry in report.servers {
                printResultRow(name: entry.name, agent: "demo", transport: "stdio", result: entry.result, windowTokens: report.contextWindowTokens)
            }
            print("")
            let pct = String(format: "%.2f%%", report.contextSharePercent)
            print(MCPTareLocalization.format(
                "Total tare: ~%@ tokens across %lld tools (%@ of %@ context)",
                formatTokens(report.totalSchemaTokens),
                report.totalTools,
                pct,
                formatTokens(report.contextWindowTokens)
            ))
            if let heaviest = report.servers.flatMap({ s in s.result.tools.map { (s.name, $0) } }).max(by: { $0.1.schemaTokensEstimate < $1.1.schemaTokensEstimate }) {
                print(MCPTareLocalization.format(
                    "Heaviest tool: %@::%@ (~%@ tokens, %lld B)",
                    heaviest.0,
                    heaviest.1.name,
                    formatTokens(heaviest.1.schemaTokensEstimate),
                    heaviest.1.schemaBytes
                ))
            }
        }
        if report.servers.contains(where: { !$0.result.ok }) {
            exit(1)
        }
    }

    private static func runList(_ rawArgs: [String]) {
        let args = extractLanguageFlag(rawArgs)
        let opts = parseOptions(args, command: .list)
        let agents = parseAgents(opts.agents)
        let specs = MCPDiscovery.discover(agents: agents, projectDirectory: opts.project)
        if opts.json {
            emitJSON(specs.map(MCPRedactor.redactSpec))
            return
        }
        if specs.isEmpty {
            print(tr("No configured MCP servers found."))
            return
        }
        let agentWidth = max(13, MCPTareLocalization.displayWidth(tr("AGENT")) + 2)
        let scopeWidth = max(9, MCPTareLocalization.displayWidth(tr("SCOPE")) + 2)
        let stateWidth = max(9, MCPTareLocalization.displayWidth(tr("STATE")) + 2)
        let protoWidth = max(7, MCPTareLocalization.displayWidth(tr("PROTO")) + 2)
        let serverWidth = max(24, MCPTareLocalization.displayWidth(tr("SERVER")) + 2)
        print(pad(tr("AGENT"), agentWidth) + pad(tr("SCOPE"), scopeWidth) + pad(tr("STATE"), stateWidth) + pad(tr("PROTO"), protoWidth) + pad(tr("SERVER"), serverWidth) + tr("SOURCE"))
        print(String(repeating: "-", count: agentWidth + scopeWidth + stateWidth + protoWidth + serverWidth + 26))
        for s in specs {
            let agent = s.agent?.rawValue ?? MCPConfigScope.adhoc.label
            let state = s.enabled ? tr("enabled") : tr("disabled")
            print(pad(agent, agentWidth) + pad(s.scope.label, scopeWidth) + pad(state, stateWidth) + pad(s.transport.rawValue, protoWidth) + pad(s.name, serverWidth) + abbreviate(s.sourceFile))
        }
        print("\n" + MCPTareLocalization.format("Found %lld configured MCP definition(s). Discovery is read-only and launched nothing.", specs.count))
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

    private static func runWeigh(_ rawArgs: [String]) async {
        let args = extractLanguageFlag(rawArgs)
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
                print(tr("No matching enabled MCP servers found. Run `mcptare list` to inspect discovered configurations."))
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
                    printResultRow(name: item.spec.name, agent: item.spec.agent?.rawValue ?? MCPConfigScope.adhoc.label, transport: item.spec.transport.rawValue, result: res, windowTokens: opts.windowTokens)
                } else {
                    let reason = item.skippedReason.map(tr) ?? ""
                    let cols = resultColumnWidths()
                    print(pad(item.spec.name, cols.server) + pad(item.spec.agent?.rawValue ?? MCPConfigScope.adhoc.label, cols.agent) + pad(item.spec.transport.rawValue, cols.proto) + pad(tr("SKIP"), cols.status) + reason)
                }
            }
            print("")
            let pct = String(format: "%.2f%%", share)
            print(MCPTareLocalization.format(
                "Total tare: ~%@ tokens across %lld tools (%@ of %@ context)",
                formatTokens(totalTokens),
                totalTools,
                pct,
                formatTokens(opts.windowTokens)
            ))
            print(MCPTareLocalization.format("Summary: %lld passed, %lld failed, %lld skipped", passed, failed, skipped))
            if opts.topTools > 0 {
                let ranked = items.compactMap { item -> [(String, MCPToolInfo)]? in
                    guard let res = item.result, res.ok else { return nil }
                    return res.tools.map { (item.spec.name, $0) }
                }.flatMap { $0 }.sorted { $0.1.schemaTokensEstimate > $1.1.schemaTokensEstimate }
                if !ranked.isEmpty {
                    print("\n" + tr("Heaviest tools:"))
                    for (srv, tool) in ranked.prefix(opts.topTools) {
                        print("  ~\(pad(formatTokens(tool.schemaTokensEstimate), 8)) \(srv)::\(tool.name) (\(tool.schemaBytes) B)")
                    }
                }
            }
        }

        if let maxTokens = opts.maxTokens, totalTokens > maxTokens {
            fputs(MCPTareLocalization.format("Token budget exceeded: ~%lld tokens > limit %lld", totalTokens, maxTokens) + "\n", stderr)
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
            "--timeout", "--max-tokens", "--window", "--lang", "--json", "-h", "--help",
        ]

        func setTransport(_ next: MCPTransport) {
            if transport != nil {
                failUsage(tr("Specify only one transport (--stdio, --http, or --sse)"))
            }
            transport = next
        }

        var i = 0
        while i < args.count {
            let a = args[i]
            if a.hasPrefix("--lang=") && !(transport == .stdio && command != nil) {
                applyLanguage(String(a.dropFirst("--lang=".count)))
                i += 1
                continue
            }
            switch a {
            case "-h", "--help":
                if transport == .stdio && command != nil {
                    cmdArgs.append(a)
                    i += 1
                } else {
                    printUsage()
                    exit(0)
                }
            case "--lang":
                if transport == .stdio && command != nil {
                    cmdArgs.append(a)
                    i += 1
                } else {
                    guard i + 1 < args.count else { failUsage(tr("--lang requires a language code")) }
                    applyLanguage(args[i + 1])
                    i += 2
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
                    guard i < args.count else { failUsage(tr("--stdio requires a command")) }
                    command = args[i]
                    name = URL(fileURLWithPath: args[i]).lastPathComponent
                    cmdArgs.append(contentsOf: args[(i + 1)...])
                    i = args.count
                    continue
                }
                guard i < args.count, !knownProbeFlags.contains(args[i]) else {
                    failUsage(tr("--stdio requires a command"))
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
                    failUsage(tr("Unexpected '--' without --stdio"))
                }
            case "--http":
                setTransport(.http)
                guard i + 1 < args.count else { failUsage(tr("--http requires a URL")) }
                url = args[i + 1]
                name = URL(string: args[i + 1])?.host ?? "http"
                i += 2
            case "--sse":
                setTransport(.sse)
                guard i + 1 < args.count else { failUsage(tr("--sse requires a URL")) }
                url = args[i + 1]
                name = URL(string: args[i + 1])?.host ?? "sse"
                i += 2
            case "--header":
                guard i + 1 < args.count else { failUsage(tr("--header requires 'Name: Value'")) }
                let parts = args[i + 1].split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                let key = parts.first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
                guard parts.count == 2, !key.isEmpty else {
                    failUsage(tr("Invalid --header value; expected 'Name: Value'"))
                }
                headers[key] = String(parts[1]).trimmingCharacters(in: .whitespaces)
                i += 2
            case "--env":
                guard i + 1 < args.count else { failUsage(tr("--env requires 'KEY=VALUE'")) }
                let parts = args[i + 1].split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let key = parts.first.map(String.init) ?? ""
                guard parts.count == 2, !key.isEmpty else {
                    failUsage(tr("Invalid --env value; expected 'KEY=VALUE'"))
                }
                env[key] = String(parts[1])
                i += 2
            case "--cwd":
                guard i + 1 < args.count else { failUsage(tr("--cwd requires a directory path")) }
                cwd = args[i + 1]
                i += 2
            case "--timeout":
                guard i + 1 < args.count, let v = Double(args[i + 1]), v.isFinite, v > 0 else {
                    failUsage(tr("--timeout requires a positive number of seconds"))
                }
                timeout = v
                i += 2
            case "--max-tokens":
                guard i + 1 < args.count, let v = Int(args[i + 1]), v >= 0 else {
                    failUsage(tr("--max-tokens requires a non-negative integer"))
                }
                maxTokens = v
                i += 2
            case "--window":
                guard i + 1 < args.count, let v = Int(args[i + 1]), v > 0 else {
                    failUsage(tr("--window requires a positive integer"))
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
                    failUsage(MCPTareLocalization.format("Unknown option for probe: %@", a))
                }
            }
        }

        guard let transport else {
            fputs(tr("Usage: mcptare probe (--stdio <cmd> [args...] | --http <url> | --sse <url>) [--header K:V] [--env K=V] [--cwd DIR] [--timeout SEC] [--max-tokens N] [--window N] [--lang CODE] [--json]") + "\n", stderr)
            exit(2)
        }
        let spec = MCPServerSpec(name: name, agent: nil, scope: .adhoc, transport: transport, command: command, args: cmdArgs, env: env, url: url, headers: headers, cwd: cwd)
        let result = await MCPProbe.probe(spec, timeout: timeout)
        if json {
            emitJSON(result)
        } else {
            printTableHeader()
            printResultRow(name: spec.name, agent: MCPConfigScope.adhoc.label, transport: spec.transport.rawValue, result: result, windowTokens: windowTokens)
            if !result.ok, let err = result.error {
                print("\n" + MCPTareLocalization.format("Error (%@): %@", result.failedStage?.label ?? tr("failed"), err))
                if !result.stderrTail.isEmpty {
                    print("stderr:\n\(result.stderrTail)")
                }
            } else if !result.tools.isEmpty {
                print("\n" + tr("Tools (sorted by schema token tare):"))
                for tool in result.tools.prefix(20) {
                    print("  ~\(pad(formatTokens(tool.schemaTokensEstimate), 8)) \(tool.name) (\(tool.schemaBytes) B)")
                }
                if result.tools.count > 20 {
                    print("  " + MCPTareLocalization.format("… and %lld more", result.tools.count - 20))
                }
            }
        }
        if !result.ok { exit(1) }
        if let maxTokens, result.schemaTokensEstimate > maxTokens {
            fputs(MCPTareLocalization.format("Token budget exceeded: ~%lld tokens > limit %lld", result.schemaTokensEstimate, maxTokens) + "\n", stderr)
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
                guard command == .weigh else { failUsage(tr("list does not accept positional arguments")) }
                positionalOnly = true
                i += 1
            case "--agent":
                guard i + 1 < args.count else { failUsage(tr("--agent requires a value")) }
                o.agents.append(args[i + 1])
                i += 2
            case "--project":
                guard i + 1 < args.count else { failUsage(tr("--project requires a directory path")) }
                o.project = args[i + 1]
                i += 2
            case "--json":
                o.json = true
                i += 1
            case "--timeout":
                guard command == .weigh else { failUsage(tr("--timeout is only valid for weigh")) }
                guard i + 1 < args.count, let v = Double(args[i + 1]), v.isFinite, v > 0 else {
                    failUsage(tr("--timeout requires a positive number of seconds"))
                }
                o.timeout = v
                i += 2
            case "--max-tokens":
                guard command == .weigh else { failUsage(tr("--max-tokens is only valid for weigh")) }
                guard i + 1 < args.count, let v = Int(args[i + 1]), v >= 0 else {
                    failUsage(tr("--max-tokens requires a non-negative integer"))
                }
                o.maxTokens = v
                i += 2
            case "--window":
                guard command == .weigh else { failUsage(tr("--window is only valid for weigh")) }
                guard i + 1 < args.count, let v = Int(args[i + 1]), v > 0 else {
                    failUsage(tr("--window requires a positive integer"))
                }
                o.windowTokens = v
                i += 2
            case "--top":
                guard command == .weigh else { failUsage(tr("--top is only valid for weigh")) }
                guard i + 1 < args.count, let v = Int(args[i + 1]), v >= 0 else {
                    failUsage(tr("--top requires a non-negative integer"))
                }
                o.topTools = v
                i += 2
            case "--trust-project":
                guard command == .weigh else { failUsage(tr("--trust-project is only valid for weigh")) }
                o.trustProject = true
                i += 1
            case "--include-disabled":
                guard command == .weigh else { failUsage(tr("--include-disabled is only valid for weigh")) }
                o.includeDisabled = true
                i += 1
            default:
                if a.hasPrefix("-") {
                    failUsage(MCPTareLocalization.format("Unknown option: %@", a))
                }
                guard command == .weigh else {
                    failUsage(MCPTareLocalization.format("Unexpected argument for list: %@", a))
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
                    failUsage(MCPTareLocalization.format("Unknown agent '%@'. Valid agents: %@", token, valid))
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

    private static func resultColumnWidths() -> (server: Int, agent: Int, proto: Int, status: Int, initCol: Int, tools: Int, tokens: Int) {
        (
            server: max(22, MCPTareLocalization.displayWidth(tr("SERVER")) + 2),
            agent: max(12, MCPTareLocalization.displayWidth(tr("AGENT")) + 2),
            proto: max(7, MCPTareLocalization.displayWidth(tr("PROTO")) + 2),
            status: max(8, MCPTareLocalization.displayWidth(tr("STATUS")) + 2),
            initCol: max(9, MCPTareLocalization.displayWidth(tr("INIT")) + 2),
            tools: max(7, MCPTareLocalization.displayWidth(tr("TOOLS")) + 2),
            tokens: max(13, MCPTareLocalization.displayWidth(tr("TARE TOKENS")) + 2)
        )
    }

    private static func printTableHeader() {
        let c = resultColumnWidths()
        let line = pad(tr("SERVER"), c.server) + pad(tr("AGENT"), c.agent) + pad(tr("PROTO"), c.proto) + pad(tr("STATUS"), c.status) + pad(tr("INIT"), c.initCol) + pad(tr("TOOLS"), c.tools) + pad(tr("TARE TOKENS"), c.tokens) + tr("WINDOW %")
        print(line)
        print(String(repeating: "-", count: max(88, MCPTareLocalization.displayWidth(line) + 2)))
    }

    private static func printResultRow(name: String, agent: String, transport: String, result: MCPBenchResult, windowTokens: Int) {
        let c = resultColumnWidths()
        let status = result.ok ? tr("OK") : (result.isBenchLimit ? tr("LIMIT") : tr("FAIL"))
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
        print(pad(name, c.server) + pad(agent, c.agent) + pad(transport, c.proto) + pad(status, c.status) + pad(initText, c.initCol) + pad(tools, c.tools) + pad(tokens, c.tokens) + share)
    }

    private static func formatTokens(_ n: Int) -> String {
        if n < 1000 { return "\(n)" }
        if n < 99_950 { return String(format: "%.1fK", Double(n) / 1000) }
        return String(format: "%.0fK", Double(n) / 1000)
    }

    private static func pad(_ s: String, _ width: Int) -> String {
        MCPTareLocalization.pad(s, width)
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
        print(MCPTareLocalization.format("cli.usage", MCPTareBuildInfo.version))
    }
}
