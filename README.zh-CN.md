# MCPTare

**一个 MCP 服务器需要消耗多少上下文来描述它的工具？** MCPTare 用于测量启动耗时、统计工具数量，并按估算 Token 大小对工具 Schema 排序。你可以直接在 macOS 终端运行、在 CI 中设置预算上限，或将其作为 Swift 库嵌入项目。

[![CI](https://github.com/Kilbex/MCPTare/actions/workflows/ci.yml/badge.svg)](https://github.com/Kilbex/MCPTare/actions/workflows/ci.yml)
[![MIT 许可证](https://img.shields.io/badge/license-MIT-167963)](LICENSE)
![macOS 14 或更高版本](https://img.shields.io/badge/macOS-14%2B-252936)
![Swift 6](https://img.shields.io/badge/Swift-6-e6532c)

[English](README.md) · 简体中文 · [繁體中文](README.zh-TW.md) · [日本語](README.ja.md) · [한국어](README.ko.md) · [Español](README.es.md) · [Français](README.fr.md) · [Deutsch](README.de.md)

![MCPTare 通过 stdio、Streamable HTTP 或旧版 SSE 对比两个 MCP 工具目录的上下文开销](docs/assets/mcptare-hero.jpg)

[运行演示](#运行演示) · [检查当前配置](#检查当前配置) · [设置预算](#设置预算) · [Swift 库](#swift-库)

## 运行演示

需要 macOS 14 或更高版本以及 Swift 6。演示会通过本地管道启动两个内置的 Model Context Protocol (MCP) 服务器，可完全离线运行，无需智能体配置、API 密钥或预先安装。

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

在此次运行中，两个服务器都在约 5 毫秒内完成了初始化，但第二个工具目录描述自身所占的**估算 Token 几乎是第一个的 20 倍**。若要查看具体是哪些工具造成了差异，可运行 `.build/release/mcptare demo --json`。

**皮重（Tare）**指服务器对外暴露的工具定义所占用的估算上下文开销。MCPTare 会实测序列化字节数与耗时，随后[估算 Token 数量](Sources/MCPTareKit/TokenEstimator.swift)。部分智能体可能会延迟加载某些工具，实际的提示词消耗和计费取决于客户端与模型。

## 检查当前配置

将命令安装到 `~/.local/bin`，并列出本机智能体已配置的 MCP 服务器。`export` 语句会将该目录加入当前 Shell 的 `PATH`。

```sh
sh tools/install.sh
export PATH="$HOME/.local/bin:$PATH"
mcptare list
mcptare list --agent claude,codex --project . --json
```

| 命令 | 说明 |
| --- | --- |
| `list` | 仅读取配置文件，不启动服务器也不建立网络连接。 |
| `weigh` | 探测已启用的服务器、报告错误并对工具排序。可按服务器名或智能体筛选，例如 `mcptare weigh --agent codex`。 |
| `probe` | 直接检查单个命令或端点，不依赖任何智能体配置文件。 |
| `demo` | 运行两个内置演示服务器。使用 `--window 128000` 可按不同的上下文窗口大小进行换算对比。 |

> [!IMPORTANT]
> 执行实测探测前，请先核对命令、工作目录、环境变量与目标地址。探测会启动进程或连接远程服务，过程可能使用本地凭证并向外发起请求。除非显式传入 `--trust-project`，否则 `weigh` 会跳过项目级配置。请仅对已审查的配置使用该参数，并在对外分享诊断结果前先检查内容。

<details>
<summary>各智能体的配置发现路径</summary>

| 智能体 | 用户级配置 | 指定 `--project DIR` 时 |
| --- | --- | --- |
| Claude Code | `~/.claude.json` | 用户配置文件中的项目条目以及 `.mcp.json` |
| Codex | `~/.codex/config.toml` | `.codex/config.toml` |
| Cursor | `~/.cursor/mcp.json` | `.cursor/mcp.json` |
| OpenCode | `~/.config/opencode/opencode.json` 或 `.jsonc` | `opencode.json` 或 `opencode.jsonc` |
| Antigravity | `~/.gemini/config/mcp_config.json`（并回退查找 `~/.gemini/antigravity/`） | — |
| Copilot CLI | `~/.copilot/mcp-config.json` | — |

环境变量覆盖与作用域解析规则详见 [MCPDiscovery](Sources/MCPTareKit/MCPDiscovery.swift)。

</details>

## 设置预算

可以先用 1,000 个估算 Token 的阈值测试两个演示服务器：第一条命令会通过检查，第二条则会以退出码 `1` 结束并报告超支情况。

```sh
mcptare probe --max-tokens 1000 --stdio -- mcptare __demo-server lean
mcptare probe --max-tokens 1000 --stdio -- mcptare __demo-server heavy
```

在你自己的 CI 任务中，可以在已安装 MCPTare 的 macOS Runner 上探测受信任的服务器，将 `./bin/my-server` 替换为实际可执行文件路径。`--` 之后的参数会原样传递给该服务器。

```sh
mcptare probe --timeout 15 --max-tokens 4000 --json --stdio -- ./bin/my-server
```

对于 Streamable HTTP，使用 `mcptare probe --http https://example.org/mcp`；对于旧版 HTTP（SSE），使用 `mcptare probe --sse https://example.org/sse`（以上地址均为示例）。

探测失败或超出预算时返回 `1`，参数无效时返回 `2`。若要针对整组服务器设置总预算，`weigh --max-tokens 15000 --json` 会输出 `passed`、`failed`、`skipped` 和 `totalSchemaTokens`。自动化流程中应同时检查 `passed`，因为空筛选结果也会返回成功。

## Swift 库

将 `https://github.com/Kilbex/MCPTare.git` 添加为 Swift Package 依赖并链接 `MCPTareKit` 产品。该库不依赖任何外部 Swift 包。

```swift
import MCPTareKit

for server in MCPDiscovery.discover(agents: [.claude, .codex]) where server.enabled {
    print(server.name, server.transport.label)
}
```

运行 `swift test` 可执行传输层、配置发现、预算校验、敏感信息脱敏与本地化测试套件。

## 本地化

MCPTare 支持 **English (`en`)、简体中文 (`zh-Hans`)、繁體中文 (`zh-Hant`)、日本語 (`ja`)、한국어 (`ko`)、Español (`es`)、Français (`fr`) 和 Deutsch (`de`)**。CLI 默认依次读取 `MCPTARE_LANG`、POSIX 区域环境变量（`LC_ALL`、`LC_MESSAGES`、`LANG`）或 macOS 系统语言偏好。你也可以通过 `--lang CODE` 为单次调用指定语言（如 `mcptare demo --lang ja`），而 `--json` 输出的字段结构在所有语言下保持完全一致。译文维护在标准的 Apple String Catalog 文件 [Localization/Localizable.xcstrings](Localization/Localizable.xcstrings) 中；更新词条后请运行 `python3 tools/sync-l10n.py`。

另请参阅[贡献指南](CONTRIBUTING.md)、[安全说明](SECURITY.md)、[变更日志](CHANGELOG.md)以及 [MIT 许可证](LICENSE)与[第三方声明](NOTICE)。

**相关项目** · [Herdway](https://github.com/Kilbex/Herdway) 将 MCP 体检带入原生 Mac 应用。[MemoPier](https://github.com/Kilbex/MemoPier) 在不同智能体之间共享项目决策。[QuotaPier](https://github.com/Kilbex/QuotaPier) 跟踪额度上限与重置时间。
