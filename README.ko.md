# MCPTare

**MCP 서버는 도구를 설명하는 데 컨텍스트를 얼마나 소비할까요?** MCPTare는 시작 시간을 측정하고, 도구 개수를 집계하며, 추정 토큰 크기순으로 스키마를 정렬합니다. macOS 터미널에서 바로 실행하거나 CI에 예산 한도를 설정하고, Swift 라이브러리로 앱에 임베드할 수 있습니다.

[![CI](https://github.com/Kilbex/MCPTare/actions/workflows/ci.yml/badge.svg)](https://github.com/Kilbex/MCPTare/actions/workflows/ci.yml)
[![MIT 라이선스](https://img.shields.io/badge/license-MIT-167963)](LICENSE)
![macOS 14 이상](https://img.shields.io/badge/macOS-14%2B-252936)
![Swift 6](https://img.shields.io/badge/Swift-6-e6532c)

[English](README.md) · [简体中文](README.zh-CN.md) · [繁體中文](README.zh-TW.md) · [日本語](README.ja.md) · 한국어 · [Español](README.es.md) · [Français](README.fr.md) · [Deutsch](README.de.md)

![MCPTare가 stdio, Streamable HTTP 또는 레거시 SSE를 통해 두 MCP 도구 카탈로그의 크기를 비교하는 화면](docs/assets/mcptare-hero.jpg)

[데모 실행](#데모-실행) · [현재 설정 점검](#현재-설정-점검) · [예산 설정](#예산-설정) · [Swift 라이브러리](#swift-라이브러리)

## 데모 실행

macOS 14 이상과 Swift 6이 필요합니다. 데모는 내장된 Model Context Protocol (MCP) 서버 두 개를 로컬 파이프로 실행합니다. 에이전트 설정이나 API 키, 별도 설치 없이 오프라인으로 동작합니다.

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

이번 실행에서 두 서버 모두 약 5밀리초 만에 초기화되었습니다. 하지만 두 번째 카탈로그는 도구를 설명하는 데 **추정 토큰이 거의 20배 더 많이** 필요했습니다. 어떤 도구가 차이를 만드는지 확인하려면 `.build/release/mcptare demo --json`을 실행하세요.

**테어(Tare)**는 서버가 노출하는 도구 정의의 추정 크기입니다. MCPTare는 직렬화된 바이트 수와 소요 시간을 측정한 뒤 [토큰 수를 추정](Sources/MCPTareKit/TokenEstimator.swift)합니다. 에이전트에 따라 일부 도구의 로딩을 지연할 수 있으며, 실제 프롬프트 사용량과 과금은 클라이언트 및 모델에 따라 달라집니다.

## 현재 설정 점검

명령을 `~/.local/bin`에 설치하고 에이전트에 등록된 서버 목록을 확인합니다. `export` 줄은 현재 셸의 `PATH`에 해당 디렉터리를 추가합니다.

```sh
sh tools/install.sh
export PATH="$HOME/.local/bin:$PATH"
mcptare list
mcptare list --agent claude,codex --project . --json
```

| 명령 | 동작 |
| --- | --- |
| `list` | 서버를 실행하거나 연결을 열지 않고 설정 파일만 읽습니다. |
| `weigh` | 활성화된 서버를 프로브하고 실패를 보고하며 도구를 크기순으로 정렬합니다. `mcptare weigh --agent codex`처럼 서버 이름이나 에이전트로 필터링할 수 있습니다. |
| `probe` | 에이전트 설정과 무관하게 단일 명령 또는 엔드포인트를 직접 검사합니다. |
| `demo` | 내장된 데모 서버 두 개를 실행합니다. `--window 128000`으로 다른 컨텍스트 크기 대비 비중을 비교할 수 있습니다. |

> [!IMPORTANT]
> 실시간 검사를 실행하기 전에 명령어, 작업 디렉터리, 환경 변수 및 대상 주소를 먼저 검토하세요. 프로브는 프로세스를 시작하거나 서버에 접속하므로 자격 증명을 사용하거나 외부 요청을 보낼 수 있습니다. `--trust-project`를 전달하지 않으면 `weigh`는 프로젝트 단위 정의를 건너뜁니다. 이 플래그는 직접 검토한 설정에만 사용하고, 진단 결과를 공유하기 전에 내용을 확인하세요.

<details>
<summary>에이전트별 설정 탐색 경로</summary>

| 에이전트 | 사용자 설정 | `--project DIR` 지정 시 |
| --- | --- | --- |
| Claude Code | `~/.claude.json` | 사용자 설정 파일의 프로젝트 항목 및 `.mcp.json` |
| Codex | `~/.codex/config.toml` | `.codex/config.toml` |
| Cursor | `~/.cursor/mcp.json` | `.cursor/mcp.json` |
| OpenCode | `~/.config/opencode/opencode.json` 또는 `.jsonc` | `opencode.json` 또는 `opencode.jsonc` |
| Antigravity | `~/.gemini/config/mcp_config.json` (대체 경로: `~/.gemini/antigravity/`) | — |
| Copilot CLI | `~/.copilot/mcp-config.json` | — |

환경 변수 재정의 및 범위 처리 방식은 [MCPDiscovery](Sources/MCPTareKit/MCPDiscovery.swift)를 참고하세요.

</details>

## 예산 설정

데모 서버에 추정 토큰 1,000개 한도를 적용해 보세요. 첫 번째 명령은 통과하고, 두 번째 명령은 종료 코드 `1`로 종료되며 초과분을 보고합니다.

```sh
mcptare probe --max-tokens 1000 --stdio -- mcptare __demo-server lean
mcptare probe --max-tokens 1000 --stdio -- mcptare __demo-server heavy
```

직접 운영하는 CI 작업에서는 MCPTare가 설치된 macOS 러너에서 신뢰할 수 있는 서버를 실행하세요. `./bin/my-server`를 실제 실행 파일 경로로 바꾸면 되며, `--` 뒤의 인수는 서버로 전달됩니다.

```sh
mcptare probe --timeout 15 --max-tokens 4000 --json --stdio -- ./bin/my-server
```

Streamable HTTP에는 `mcptare probe --http https://example.org/mcp`를, 레거시 HTTP(SSE)에는 `mcptare probe --sse https://example.org/sse`를 사용합니다(위 주소는 예시입니다).

프로브가 실패하거나 예산을 초과하면 `1`을, 잘못된 인수가 전달되면 `2`를 반환합니다. 그룹 단위 예산은 `weigh --max-tokens 15000 --json`으로 점검할 수 있으며 `passed`, `failed`, `skipped`, `totalSchemaTokens`를 보고합니다. 선택된 서버가 없어도 성공할 수 있으므로 자동화 스크립트에서는 `passed` 값을 확인하세요.

## Swift 라이브러리

`https://github.com/Kilbex/MCPTare.git`을 Swift 패키지 의존성으로 추가하고 `MCPTareKit` 프로덕트를 링크하세요. 이 라이브러리에는 외부 Swift 패키지 의존성이 없습니다.

```swift
import MCPTareKit

for server in MCPDiscovery.discover(agents: [.claude, .codex]) where server.enabled {
    print(server.name, server.transport.label)
}
```

전송 계층, 설정 탐색, 예산 검사, 민감 정보 마스킹 및 현지화 픽스처를 검증하려면 `swift test`를 실행하세요.

## 현지화

MCPTare는 **English (`en`), 简体中文 (`zh-Hans`), 繁體中文 (`zh-Hant`), 日本語 (`ja`), 한국어 (`ko`), Español (`es`), Français (`fr`), Deutsch (`de`)**를 지원합니다. CLI는 기본적으로 `MCPTARE_LANG`, POSIX 로캘 변수(`LC_ALL`, `LC_MESSAGES`, `LANG`) 또는 macOS 시스템 언어 설정을 따릅니다. 실행할 때마다 언어를 지정하려면 `--lang CODE`를 전달하세요(`mcptare demo --lang ja`). `--json` 출력은 모든 로캘에서 동일한 스키마를 유지합니다. 번역은 표준 Apple String Catalog인 [Localization/Localizable.xcstrings](Localization/Localizable.xcstrings)에 보관되며, 항목을 수정한 뒤에는 `python3 tools/sync-l10n.py`를 실행하세요.

[기여 가이드](CONTRIBUTING.md), [보안 정책](SECURITY.md), [변경 내역](CHANGELOG.md), [MIT 라이선스](LICENSE) 및 [고지 사항](NOTICE)도 참고하세요.

**관련 프로젝트** · [Herdway](https://github.com/Kilbex/Herdway)는 MCP 점검 기능을 Mac 앱으로 제공합니다. [MemoPier](https://github.com/Kilbex/MemoPier)는 에이전트 간 프로젝트 의사결정을 공유합니다. [QuotaPier](https://github.com/Kilbex/QuotaPier)는 사용량 한도와 초기화 시점을 추적합니다.
