# MCPTare

**MCP サーバーは、自身のツールを説明するのにどれだけのコンテキストを消費しているでしょうか？** MCPTare は起動時間を計測し、ツール数を数え、推定トークンサイズ順にスキーマを順位付けします。macOS のターミナルから直接実行したり、CI で予算上限を設けたり、Swift ライブラリとして組み込んだりできます。

[![CI](https://github.com/Kilbex/MCPTare/actions/workflows/ci.yml/badge.svg)](https://github.com/Kilbex/MCPTare/actions/workflows/ci.yml)
[![MIT ライセンス](https://img.shields.io/badge/license-MIT-167963)](LICENSE)
![macOS 14 以降](https://img.shields.io/badge/macOS-14%2B-252936)
![Swift 6](https://img.shields.io/badge/Swift-6-e6532c)

[English](README.md) · [简体中文](README.zh-CN.md) · [繁體中文](README.zh-TW.md) · 日本語 · [한국어](README.ko.md) · [Español](README.es.md) · [Français](README.fr.md) · [Deutsch](README.de.md)

![MCPTare が stdio、Streamable HTTP、旧 SSE 経由で 2 つの MCP ツールカタログのサイズを比較する様子](docs/assets/mcptare-hero.jpg)

[デモを試す](#デモを試す) · [環境を確認する](#環境を確認する) · [予算を設定する](#予算を設定する) · [Swift ライブラリ](#swift-ライブラリ)

## デモを試す

macOS 14 以降と Swift 6 が必要です。デモでは同梱の Model Context Protocol (MCP) サーバー 2 台をローカルパイプ経由で起動します。エージェントの設定や API キー、事前インストールなしでオフラインのまま試せます。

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

この実行では、どちらのサーバーも約 5 ミリ秒で初期化されました。しかし 2 つ目のカタログは、ツール定義だけで**推定トークン数が約 20 倍**になっています。どのツールが差を生んでいるかを確認するには、`.build/release/mcptare demo --json` を実行してください。

**タレ（Tare）**とは、公開されているツール定義の推定サイズを指します。MCPTare はシリアライズされたバイト数と所要時間を計測し、そこから[トークン数を推定](Sources/MCPTareKit/TokenEstimator.swift)します。エージェントによっては一部ツールの読み込みを遅延させる場合があり、実際のプロンプト使用量や課金額はクライアントとモデルに依存します。

## 環境を確認する

コマンドを `~/.local/bin` にインストールし、各エージェントが認識しているサーバーを一覧表示します。`export` により現在のシェルの `PATH` に追加されます。

```sh
sh tools/install.sh
export PATH="$HOME/.local/bin:$PATH"
mcptare list
mcptare list --agent claude,codex --project . --json
```

| コマンド | 動作 |
| --- | --- |
| `list` | サーバーを起動したり接続を開いたりせず、設定ファイルのみを読み取ります。 |
| `weigh` | 有効なサーバーをプローブし、失敗を報告してツールを順位付けします。サーバー名やエージェントで絞り込めます（例: `mcptare weigh --agent codex`）。 |
| `probe` | エージェント設定とは無関係に、単一のコマンドまたはエンドポイントを直接チェックします。 |
| `demo` | 同梱の 2 つのデモサーバーを実行します。`--window 128000` を指定すると別のコンテキストサイズに対する割合を比較できます。 |

> [!IMPORTANT]
> ライブチェックを実行する前に、コマンド・作業ディレクトリ・環境変数・接続先を確認してください。プローブはプロセスを起動したりサーバーへ接続したりするため、認証情報を使用して外部リクエストを行う可能性があります。`--trust-project` を指定しない限り、`weigh` はプロジェクト単位の定義をスキップします。このフラグは内容を確認済みの設定にのみ使用し、診断結果を共有する前にも内容を確認してください。

<details>
<summary>各エージェントの設定検出先</summary>

| エージェント | ユーザー設定 | `--project DIR` 指定時 |
| --- | --- | --- |
| Claude Code | `~/.claude.json` | ユーザー設定内のプロジェクト項目および `.mcp.json` |
| Codex | `~/.codex/config.toml` | `.codex/config.toml` |
| Cursor | `~/.cursor/mcp.json` | `.cursor/mcp.json` |
| OpenCode | `~/.config/opencode/opencode.json` または `.jsonc` | `opencode.json` または `opencode.jsonc` |
| Antigravity | `~/.gemini/config/mcp_config.json`（フォールバックとして `~/.gemini/antigravity/` 配下を参照） | — |
| Copilot CLI | `~/.copilot/mcp-config.json` | — |

環境変数による上書きやスコープの扱いについては [MCPDiscovery](Sources/MCPTareKit/MCPDiscovery.swift) を参照してください。

</details>

## 予算を設定する

デモサーバーに対して 1,000 推定トークンのしきい値を試してみましょう。1 つ目のコマンドは成功し、2 つ目は終了コード `1` で終了して超過を報告します。

```sh
mcptare probe --max-tokens 1000 --stdio -- mcptare __demo-server lean
mcptare probe --max-tokens 1000 --stdio -- mcptare __demo-server heavy
```

ご自身の CI ジョブでは、MCPTare をインストールした macOS ランナー上で信頼できるサーバーを実行してください。`./bin/my-server` を実際の実行ファイルに置き換えます。`--` 以降の引数はサーバーに渡されます。

```sh
mcptare probe --timeout 15 --max-tokens 4000 --json --stdio -- ./bin/my-server
```

Streamable HTTP の場合は `mcptare probe --http https://example.org/mcp`、旧来の HTTP（SSE）の場合は `mcptare probe --sse https://example.org/sse` を使用します（いずれも例示用アドレスです）。

プローブ失敗または予算超過時は `1`、無効な引数の場合は `2` を返します。複数サーバーまとめての予算チェックには `weigh --max-tokens 15000 --json` を使います。結果には `passed`、`failed`、`skipped`、`totalSchemaTokens` が含まれます。対象が 0 件でもコマンド自体は成功し得るため、自動化では `passed` も確認してください。

## Swift ライブラリ

`https://github.com/Kilbex/MCPTare.git` を Swift Package の依存関係として追加し、`MCPTareKit` プロダクトをリンクします。外部 Swift パッケージへの依存はありません。

```swift
import MCPTareKit

for server in MCPDiscovery.discover(agents: [.claude, .codex]) where server.enabled {
    print(server.name, server.transport.label)
}
```

トランスポート、設定検出、予算チェック、機密マスキング、ローカライズのテストフィクスチャを実行するには `swift test` を実行します。

## ローカライズ

MCPTare は **English (`en`)、简体中文 (`zh-Hans`)、繁體中文 (`zh-Hant`)、日本語 (`ja`)、한국어 (`ko`)、Español (`es`)、Français (`fr`)、Deutsch (`de`)** に対応しています。CLI はデフォルトで `MCPTARE_LANG`、POSIX ロケール環境変数（`LC_ALL`、`LC_MESSAGES`、`LANG`）、または macOS のシステム言語設定に従います。実行ごとに上書きするには `--lang CODE` を指定してください（例: `mcptare demo --lang ja`）。なお、`--json` 出力のスキーマはすべてのロケールで安定して維持されます。翻訳は標準の Apple String Catalog（[Localization/Localizable.xcstrings](Localization/Localizable.xcstrings)）で管理されており、エントリを更新したら `python3 tools/sync-l10n.py` を実行してください。

[コントリビューションガイド](CONTRIBUTING.md)、[セキュリティ](SECURITY.md)、[変更履歴](CHANGELOG.md)、[MIT ライセンス](LICENSE)および[サードパーティ通知](NOTICE)もあわせて参照してください。

**関連プロジェクト** · [Herdway](https://github.com/Kilbex/Herdway) は MCP チェックを Mac アプリに統合します。[MemoPier](https://github.com/Kilbex/MemoPier) はエージェント間でプロジェクトの意思決定を共有します。[QuotaPier](https://github.com/Kilbex/QuotaPier) はレート制限とリセット時刻を追跡します。
