# MCPTare

**Wie viel Kontext benötigt ein MCP-Server, um seine Tools zu beschreiben?** MCPTare misst die Startzeit, zählt die Tools und sortiert deren Schemas nach geschätzter Token-Größe. Nutzen Sie es direkt im macOS-Terminal, setzen Sie ein Budget in der CI oder binden Sie die Swift-Bibliothek ein.

[![CI](https://github.com/Kilbex/MCPTare/actions/workflows/ci.yml/badge.svg)](https://github.com/Kilbex/MCPTare/actions/workflows/ci.yml)
[![MIT-Lizenz](https://img.shields.io/badge/license-MIT-167963)](LICENSE)
![macOS 14 oder neuer](https://img.shields.io/badge/macOS-14%2B-252936)
![Swift 6](https://img.shields.io/badge/Swift-6-e6532c)

[English](README.md) · [简体中文](README.zh-CN.md) · [繁體中文](README.zh-TW.md) · [日本語](README.ja.md) · [한국어](README.ko.md) · [Español](README.es.md) · [Français](README.fr.md) · Deutsch

![MCPTare vergleicht die Größe zweier MCP-Tool-Kataloge über stdio, Streamable HTTP oder klassisches SSE](docs/assets/mcptare-hero.jpg)

[Demo ausprobieren](#demo-ausprobieren) · [Konfiguration prüfen](#konfiguration-prüfen) · [Budget festlegen](#budget-festlegen) · [Swift-Bibliothek](#swift-bibliothek)

## Demo ausprobieren

Erforderlich sind macOS 14 oder neuer sowie Swift 6. Die Demo startet zwei mitgelieferte Model-Context-Protocol-(MCP)-Server über lokale Pipes. Sie läuft komplett offline – ohne Agenten-Konfiguration, API-Schlüssel oder Installation.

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

Beide Server wurden in diesem Durchlauf in rund fünf Millisekunden initialisiert. Der zweite Katalog benötigte jedoch **fast 20-mal so viele geschätzte Tokens** für seine Beschreibung. Welche Tools diesen Unterschied verursachen, zeigt `.build/release/mcptare demo --json`.

**Tara** (*Tare*) bezeichnet die geschätzte Größe der angekündigten Tool-Definitionen. MCPTare misst serialisierte Bytes und Laufzeiten und [schätzt daraus die Tokens](Sources/MCPTareKit/TokenEstimator.swift). Ein Agent kann manche Tools verzögert laden; der tatsächliche Prompt-Verbrauch und die Abrechnung hängen vom Client und Modell ab.

## Konfiguration prüfen

Installieren Sie das Kommando in `~/.local/bin` und listen Sie die Server auf, die Ihren Agenten bekannt sind. Die `export`-Zeile ergänzt das Verzeichnis in der aktuellen Shell.

```sh
sh tools/install.sh
export PATH="$HOME/.local/bin:$PATH"
mcptare list
mcptare list --agent claude,codex --project . --json
```

| Befehl | Funktion |
| --- | --- |
| `list` | Liest Konfigurationsdateien, ohne Server zu starten oder Verbindungen zu öffnen. |
| `weigh` | Prüft aktivierte Server, meldet Fehler und sortiert Tools. Filterbar nach Servername oder Agent, z. B. `mcptare weigh --agent codex`. |
| `probe` | Prüft einen einzelnen Befehl oder Endpunkt direkt, unabhängig von Agenten-Konfigurationen. |
| `demo` | Startet die beiden integrierten Server. Mit `--window 128000` lässt sich eine andere Kontextfenstergröße zum Vergleich heranziehen. |

> [!IMPORTANT]
> Prüfen Sie Befehl, Arbeitsverzeichnis, Umgebung und Ziel vor einem Live-Check. Ein Probe-Lauf startet einen Prozess oder kontaktiert einen Server, der Zugangsdaten verwenden und eigene Anfragen senden kann. Projektdefinitionen werden von `weigh` übersprungen, sofern nicht `--trust-project` angegeben wird. Verwenden Sie dieses Flag nur für geprüfte Konfigurationen und kontrollieren Sie Diagnoseausgaben vor dem Teilen.

<details>
<summary>Wo die Erkennung für jeden Agenten sucht</summary>

| Agent | Benutzerkonfiguration | Mit `--project DIR` |
| --- | --- | --- |
| Claude Code | `~/.claude.json` | Projekteinträge in der Benutzerdatei sowie `.mcp.json` |
| Codex | `~/.codex/config.toml` | `.codex/config.toml` |
| Cursor | `~/.cursor/mcp.json` | `.cursor/mcp.json` |
| OpenCode | `~/.config/opencode/opencode.json` oder `.jsonc` | `opencode.json` oder `opencode.jsonc` |
| Antigravity | `~/.gemini/config/mcp_config.json` mit Fallback unter `~/.gemini/antigravity/` | — |
| Copilot CLI | `~/.copilot/mcp-config.json` | — |

Details zu Umgebungsvariablen und Geltungsbereichen finden Sie in [MCPDiscovery](Sources/MCPTareKit/MCPDiscovery.swift).

</details>

## Budget festlegen

Testen Sie einen Schwellenwert von 1.000 geschätzten Tokens gegen die Demo-Server. Der erste Befehl sollte erfolgreich durchlaufen, der zweite mit Status `1` abbrechen und die Überschreitung melden.

```sh
mcptare probe --max-tokens 1000 --stdio -- mcptare __demo-server lean
mcptare probe --max-tokens 1000 --stdio -- mcptare __demo-server heavy
```

Führen Sie in Ihrem eigenen CI-Job einen vertrauenswürdigen Server auf einem macOS-Runner mit installiertem MCPTare aus. Ersetzen Sie `./bin/my-server` durch die ausführbare Datei. Argumente nach `--` gehen an den Server.

```sh
mcptare probe --timeout 15 --max-tokens 4000 --json --stdio -- ./bin/my-server
```

Für Streamable HTTP verwenden Sie `mcptare probe --http https://example.org/mcp`. Für klassisches HTTP mit Server-Sent Events verwenden Sie `mcptare probe --sse https://example.org/sse`. Dies sind Beispieladressen.

Ein fehlgeschlagener Probe-Lauf oder ein überschrittenes Budget liefert `1`, ungültige Argumente liefern `2`. Für ein Gruppenbudget meldet `weigh --max-tokens 15000 --json` die Felder `passed`, `failed`, `skipped` und `totalSchemaTokens`. Prüfen Sie `passed` in Automatisierungen, da auch eine leere Auswahl erfolgreich sein kann.

## Swift-Bibliothek

Fügen Sie `https://github.com/Kilbex/MCPTare.git` als Swift-Paketabhängigkeit hinzu und linken Sie das Produkt `MCPTareKit`. Die Bibliothek hat keine externen Swift-Paketabhängigkeiten.

```swift
import MCPTareKit

for server in MCPDiscovery.discover(agents: [.claude, .codex]) where server.enabled {
    print(server.name, server.transport.label)
}
```

Führen Sie `swift test` aus, um die Test-Fixtures für Transport, Erkennung, Budget, Schwärzung und Lokalisierung zu prüfen.

## Lokalisierung

MCPTare unterstützt **English (`en`), 简体中文 (`zh-Hans`), 繁體中文 (`zh-Hant`), 日本語 (`ja`), 한국어 (`ko`), Español (`es`), Français (`fr`) und Deutsch (`de`)**. Standardmäßig richtet sich die CLI nach `MCPTARE_LANG`, POSIX-Locale-Variablen (`LC_ALL`, `LC_MESSAGES`, `LANG`) oder den macOS-Spracheinstellungen. Übergeben Sie `--lang CODE` zur Überschreibung pro Aufruf (`mcptare demo --lang ja`); die `--json`-Ausgabe bleibt dabei über alle Sprachen hinweg schemastabil. Übersetzungen liegen im standardmäßigen Apple String Catalog unter [Localization/Localizable.xcstrings](Localization/Localizable.xcstrings); führen Sie nach Aktualisierungen `python3 tools/sync-l10n.py` aus.

Siehe [Mitwirken](CONTRIBUTING.md), [Sicherheit](SECURITY.md), [Änderungen](CHANGELOG.md) sowie die [MIT-Lizenz](LICENSE) samt [Hinweisen](NOTICE).

**Verwandte Projekte** · [Herdway](https://github.com/Kilbex/Herdway) bringt MCP-Prüfungen in eine Mac-App. [MemoPier](https://github.com/Kilbex/MemoPier) teilt Projektentscheidungen zwischen Agenten. [QuotaPier](https://github.com/Kilbex/QuotaPier) verfolgt Nutzungslimits und deren Zurücksetzung.
