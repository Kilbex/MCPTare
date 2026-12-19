# MCPTare

**一個 MCP 伺服器需要耗費多少上下文來描述其工具？** MCPTare 會量測啟動時間、統計工具數量，並依估算的 Token 大小排列工具 Schema。你可以直接在 macOS 終端機執行、在 CI 中設定預算上限，或將其作為 Swift 函式庫嵌入專案。

[![CI](https://github.com/Kilbex/MCPTare/actions/workflows/ci.yml/badge.svg)](https://github.com/Kilbex/MCPTare/actions/workflows/ci.yml)
[![MIT 授權條款](https://img.shields.io/badge/license-MIT-167963)](LICENSE)
![macOS 14 或更新版本](https://img.shields.io/badge/macOS-14%2B-252936)
![Swift 6](https://img.shields.io/badge/Swift-6-e6532c)

[English](README.md) · [简体中文](README.zh-CN.md) · 繁體中文 · [日本語](README.ja.md) · [한국어](README.ko.md) · [Español](README.es.md) · [Français](README.fr.md) · [Deutsch](README.de.md)

![MCPTare 透過 stdio、Streamable HTTP 或舊版 SSE 比較兩個 MCP 工具目錄的大小](docs/assets/mcptare-hero.jpg)

[執行示範](#執行示範) · [檢查目前設定](#檢查目前設定) · [設定預算](#設定預算) · [Swift 函式庫](#swift-函式庫)

## 執行示範

需要 macOS 14 或更新版本與 Swift 6。此示範會透過本機管線啟動兩個內建的 Model Context Protocol (MCP) 伺服器，全程離線運作，不需要代理程式設定、API 金鑰或預先安裝。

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

在這次執行中，兩個伺服器皆在約 5 毫秒內完成初始化，但第二個目錄用來描述工具的**估算 Token 數量將近是第一個的 20 倍**。若想查看是哪些工具造成差距，請執行 `.build/release/mcptare demo --json`。

**皮重（Tare）**是指伺服器對外宣告的工具定義所佔用的估算大小。MCPTare 會實測序列化位元組數與耗時，再進一步[估算 Token](Sources/MCPTareKit/TokenEstimator.swift)。代理程式可能會延後載入部分工具，實際的提示詞用量與計費方式仍取決於用戶端與模型。

## 檢查目前設定

將指令安裝到 `~/.local/bin`，並列出本機代理程式已知的伺服器。`export` 指令會將該目錄加入目前 Shell 的 `PATH`。

```sh
sh tools/install.sh
export PATH="$HOME/.local/bin:$PATH"
mcptare list
mcptare list --agent claude,codex --project . --json
```

| 指令 | 說明 |
| --- | --- |
| `list` | 僅讀取設定檔，不會啟動伺服器，也不會開啟網路連線。 |
| `weigh` | 探測已啟用的伺服器、回報錯誤並排序工具。可依伺服器名稱或代理程式篩選，例如 `mcptare weigh --agent codex`。 |
| `probe` | 直接檢查單一指令或端點，與代理程式設定無關。 |
| `demo` | 執行兩個內建伺服器。搭配 `--window 128000` 可改以其他上下文視窗大小進行比較。 |

> [!IMPORTANT]
> 進行即時探測前，請先檢視指令、工作目錄、環境變數與目標位址。探測會啟動行程或連線至伺服器，過程中可能會使用憑證並自行發出請求。除非明確傳入 `--trust-project`，否則 `weigh` 會略過專案層級的定義。請僅對已審查過的設定使用此旗標，並在分享診斷輸出前先確認內容。

<details>
<summary>各代理程式的設定探索路徑</summary>

| 代理程式 | 使用者設定 | 搭配 `--project DIR` |
| --- | --- | --- |
| Claude Code | `~/.claude.json` | 使用者設定檔中的專案項目與 `.mcp.json` |
| Codex | `~/.codex/config.toml` | `.codex/config.toml` |
| Cursor | `~/.cursor/mcp.json` | `.cursor/mcp.json` |
| OpenCode | `~/.config/opencode/opencode.json` 或 `.jsonc` | `opencode.json` 或 `opencode.jsonc` |
| Antigravity | `~/.gemini/config/mcp_config.json`（並備援尋找 `~/.gemini/antigravity/`） | — |
| Copilot CLI | `~/.copilot/mcp-config.json` | — |

環境變數覆寫與作用域處理方式請見 [MCPDiscovery](Sources/MCPTareKit/MCPDiscovery.swift)。

</details>

## 設定預算

你可以先對示範伺服器測試 1,000 個估算 Token 的門檻：第一個指令應會通過，第二個則會以狀態碼 `1` 結束並回報超額。

```sh
mcptare probe --max-tokens 1000 --stdio -- mcptare __demo-server lean
mcptare probe --max-tokens 1000 --stdio -- mcptare __demo-server heavy
```

在你自己的 CI 工作中，請於已安裝 MCPTare 的 macOS Runner 上執行受信任的伺服器，並將 `./bin/my-server` 換成實際的執行檔路徑。`--` 之後的參數會直接傳給該伺服器。

```sh
mcptare probe --timeout 15 --max-tokens 4000 --json --stdio -- ./bin/my-server
```

若使用 Streamable HTTP，請執行 `mcptare probe --http https://example.org/mcp`；若使用舊版 HTTP（SSE），請執行 `mcptare probe --sse https://example.org/sse`（以上均為範例位址）。

探測失敗或超出預算時會回傳 `1`，參數無效時則回傳 `2`。若要針對整組伺服器設定總預算，`weigh --max-tokens 15000 --json` 會回報 `passed`、`failed`、`skipped` 與 `totalSchemaTokens`。自動化流程中請務必檢查 `passed`，因為空集合也可能回傳成功。

## Swift 函式庫

將 `https://github.com/Kilbex/MCPTare.git` 加入 Swift Package 相依項目並連結 `MCPTareKit` 產品。此函式庫沒有任何外部 Swift 套件相依性。

```swift
import MCPTareKit

for server in MCPDiscovery.discover(agents: [.claude, .codex]) where server.enabled {
    print(server.name, server.transport.label)
}
```

執行 `swift test` 以驗證傳輸層、探索、預算、遮罩與在地化測試資料。

## 在地化

MCPTare 支援 **English (`en`)、简体中文 (`zh-Hans`)、繁體中文 (`zh-Hant`)、日本語 (`ja`)、한국어 (`ko`)、Español (`es`)、Français (`fr`) 與 Deutsch (`de`)**。CLI 預設會依序遵循 `MCPTARE_LANG`、POSIX 語系變數（`LC_ALL`、`LC_MESSAGES`、`LANG`）或 macOS 系統語言偏好設定。你也可以透過 `--lang CODE` 針對單次執行覆寫語言（例如 `mcptare demo --lang ja`），同時 `--json` 的輸出結構在不同語系下均維持一致。譯文存放在標準的 Apple String Catalog [Localization/Localizable.xcstrings](Localization/Localizable.xcstrings)；更新項目後請執行 `python3 tools/sync-l10n.py`。

請參閱[貢獻指南](CONTRIBUTING.md)、[安全性說明](SECURITY.md)、[變更紀錄](CHANGELOG.md)，以及 [MIT 授權條款](LICENSE)與[第三方聲明](NOTICE)。

**相關專案** · [Herdway](https://github.com/Kilbex/Herdway) 將 MCP 檢測整合進 Mac 應用程式。[MemoPier](https://github.com/Kilbex/MemoPier) 在各代理程式之間共享專案決策。[QuotaPier](https://github.com/Kilbex/QuotaPier) 追蹤速率限制與重設時間。
