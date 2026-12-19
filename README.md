# MCPTare

**How much context does an MCP server need to describe its tools?** MCPTare measures startup time, counts tools and ranks their schemas by estimated token size. Run it from a macOS terminal, set a budget in CI or embed the Swift library.

[![CI](https://github.com/Kilbex/MCPTare/actions/workflows/ci.yml/badge.svg)](https://github.com/Kilbex/MCPTare/actions/workflows/ci.yml)
[![MIT license](https://img.shields.io/badge/license-MIT-167963)](LICENSE)
![macOS 14 or later](https://img.shields.io/badge/macOS-14%2B-252936)
![Swift 6](https://img.shields.io/badge/Swift-6-e6532c)

English · [简体中文](README.zh-CN.md) · [繁體中文](README.zh-TW.md) · [日本語](README.ja.md) · [한국어](README.ko.md) · [Español](README.es.md) · [Français](README.fr.md) · [Deutsch](README.de.md)

![MCPTare compares the size of two MCP tool catalogs over stdio, Streamable HTTP or legacy SSE](docs/assets/mcptare-hero.jpg)

[Try the demo](#try-the-demo) · [Inspect your setup](#inspect-your-setup) · [Set a budget](#set-a-budget) · [Swift library](#swift-library)

## Try the demo

You need macOS 14 or later and Swift 6. The demo starts two bundled Model Context Protocol (MCP) servers over local pipes. It works offline without agent configuration, API keys or an installation.

```sh
git clone https://github.com/Kilbex/MCPTare.git
cd MCPTare
swift run -c release mcptare demo
```

```text
SERVER                AGENT       PROTO  STATUS  INIT     TOOLS  TARE TOKENS  WINDOW %
----------------------------------------------------------------------------------------
lean-memory           demo        stdio  OK      5 ms     3      ~241         0.12%
repo-suite            demo        stdio  OK      5 ms     14     ~4.8K        2.38%

Total tare: ~5.0K tokens across 17 tools (2.50% of 200K context)
```

Both servers initialized in about five milliseconds in this run. The second catalog took **nearly 20 times as many estimated tokens** to describe. To see which tools account for the difference, run `.build/release/mcptare demo --json`.

**Tare** is the estimated size of the advertised tool definitions. MCPTare measures serialized bytes and timings, then [estimates tokens](Sources/MCPTareKit/TokenEstimator.swift). An agent may defer loading some tools. Actual prompt usage and billing depend on the client and model.

## Inspect your setup

Install the command in `~/.local/bin` and list the servers your agents know about. The export adds the directory to the current shell.

```sh
sh tools/install.sh
export PATH="$HOME/.local/bin:$PATH"
mcptare list
mcptare list --agent claude,codex --project . --json
```

| Command | What it does |
| --- | --- |
| `list` | Reads configuration files without launching servers or opening connections. |
| `weigh` | Probes enabled servers, reports failures and ranks tools. Filter by server name or agent, for example `mcptare weigh --agent codex`. |
| `probe` | Checks one command or endpoint directly, independent of agent configuration. |
| `demo` | Runs the two built-in servers. Use `--window 128000` to compare against a different context size. |

> [!IMPORTANT]
> Review the command, working directory, environment and destination before a live check. A probe starts a process or contacts a server, which can use credentials and make requests of its own. Project definitions are skipped by `weigh` unless you pass `--trust-project`. Only use that flag on configurations you have reviewed. Inspect diagnostics before sharing them.

<details>
<summary>Where discovery looks for each agent</summary>

| Agent | User configuration | With `--project DIR` |
| --- | --- | --- |
| Claude Code | `~/.claude.json` | Project entries in the user file and `.mcp.json` |
| Codex | `~/.codex/config.toml` | `.codex/config.toml` |
| Cursor | `~/.cursor/mcp.json` | `.cursor/mcp.json` |
| OpenCode | `~/.config/opencode/opencode.json` or `.jsonc` | `opencode.json` or `opencode.jsonc` |
| Antigravity | `~/.gemini/config/mcp_config.json` with a fallback under `~/.gemini/antigravity/` | — |
| Copilot CLI | `~/.copilot/mcp-config.json` | — |

See [MCPDiscovery](Sources/MCPTareKit/MCPDiscovery.swift) for environment overrides and scope handling.

</details>

## Set a budget

Try a threshold of 1,000 estimated tokens against the demo servers. The first command should succeed. The second should exit with status `1` and report the overage.

```sh
mcptare probe --max-tokens 1000 --stdio -- mcptare __demo-server lean
mcptare probe --max-tokens 1000 --stdio -- mcptare __demo-server heavy
```

For your own CI job, run a trusted server on a macOS runner with MCPTare installed. Replace `./bin/my-server` with its executable. Arguments after `--` go to the server.

```sh
mcptare probe --timeout 15 --max-tokens 4000 --json --stdio -- ./bin/my-server
```

For Streamable HTTP use `mcptare probe --http https://example.org/mcp`. For legacy HTTP with server-sent events use `mcptare probe --sse https://example.org/sse`. These are example addresses.

A failed probe or an exceeded budget returns `1`. Invalid arguments return `2`. For a group budget, `weigh --max-tokens 15000 --json` reports `passed`, `failed`, `skipped` and `totalSchemaTokens`. Check `passed` in automation because an empty selection can succeed.

## Swift library

Add `https://github.com/Kilbex/MCPTare.git` as a Swift package dependency and link the `MCPTareKit` product. The library has no external Swift package dependencies.

```swift
import MCPTareKit

for server in MCPDiscovery.discover(agents: [.claude, .codex]) where server.enabled {
    print(server.name, server.transport.label)
}
```

Run `swift test` for the transport, discovery, budget, redaction and localization fixtures.

## Localization

MCPTare supports **English (`en`), Simplified Chinese (`zh-Hans`), Traditional Chinese (`zh-Hant`), Japanese (`ja`), Korean (`ko`), Spanish (`es`), French (`fr`), and German (`de`)**. By default the CLI follows `MCPTARE_LANG`, POSIX locale variables (`LC_ALL`, `LC_MESSAGES`, `LANG`), or macOS system language preferences. Pass `--lang CODE` to override per invocation (`mcptare demo --lang ja`), while `--json` output stays schema-stable across locales. Translations live in the standard Apple String Catalog at [Localization/Localizable.xcstrings](Localization/Localizable.xcstrings); run `python3 tools/sync-l10n.py` after updating entries.

See [contributing](CONTRIBUTING.md), [security](SECURITY.md), [changes](CHANGELOG.md) and [MIT license](LICENSE) with [notices](NOTICE).

**Related projects** · [Herdway](https://github.com/Kilbex/Herdway) brings MCP checks to a Mac app. [MemoPier](https://github.com/Kilbex/MemoPier) shares project decisions across agents. [QuotaPier](https://github.com/Kilbex/QuotaPier) tracks rate limits and resets.
