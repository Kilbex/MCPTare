# MCPTare

**¿Cuánto contexto necesita un servidor MCP para describir sus herramientas?** MCPTare mide el tiempo de inicio, cuenta las herramientas y ordena sus esquemas según el tamaño estimado en tokens. Ejecútalo desde un terminal de macOS, fija un presupuesto en CI o integra la biblioteca Swift.

[![CI](https://github.com/Kilbex/MCPTare/actions/workflows/ci.yml/badge.svg)](https://github.com/Kilbex/MCPTare/actions/workflows/ci.yml)
[![Licencia MIT](https://img.shields.io/badge/license-MIT-167963)](LICENSE)
![macOS 14 o posterior](https://img.shields.io/badge/macOS-14%2B-252936)
![Swift 6](https://img.shields.io/badge/Swift-6-e6532c)

[English](README.md) · [简体中文](README.zh-CN.md) · [繁體中文](README.zh-TW.md) · [日本語](README.ja.md) · [한국어](README.ko.md) · Español · [Français](README.fr.md) · [Deutsch](README.de.md)

![MCPTare compara el tamaño de dos catálogos de herramientas MCP sobre stdio, Streamable HTTP o SSE heredado](docs/assets/mcptare-hero.jpg)

[Probar la demo](#probar-la-demo) · [Inspeccionar tu entorno](#inspeccionar-tu-entorno) · [Definir un presupuesto](#definir-un-presupuesto) · [Biblioteca Swift](#biblioteca-swift)

## Probar la demo

Necesitas macOS 14 o posterior y Swift 6. La demo inicia dos servidores Model Context Protocol (MCP) integrados mediante tuberías locales. Funciona sin conexión, sin configurar agentes, sin claves de API y sin instalación previa.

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

En esta ejecución ambos servidores se inicializaron en unos cinco milisegundos, pero el segundo catálogo requirió **casi 20 veces más tokens estimados** para describirse. Para ver qué herramientas explican la diferencia, ejecuta `.build/release/mcptare demo --json`.

La **tara** (*tare*) es el tamaño estimado de las definiciones de herramientas anunciadas. MCPTare mide los bytes serializados y los tiempos, y luego [estima los tokens](Sources/MCPTareKit/TokenEstimator.swift). Un agente puede diferir la carga de algunas herramientas; el consumo real del prompt y la facturación dependen del cliente y del modelo.

## Inspeccionar tu entorno

Instala el comando en `~/.local/bin` y lista los servidores que conocen tus agentes. La línea `export` añade el directorio al shell actual.

```sh
sh tools/install.sh
export PATH="$HOME/.local/bin:$PATH"
mcptare list
mcptare list --agent claude,codex --project . --json
```

| Comando | Qué hace |
| --- | --- |
| `list` | Lee los archivos de configuración sin iniciar servidores ni abrir conexiones. |
| `weigh` | Sondea los servidores habilitados, informa fallos y ordena las herramientas. Permite filtrar por nombre de servidor o agente, por ejemplo `mcptare weigh --agent codex`. |
| `probe` | Comprueba directamente un comando o endpoint, independientemente de la configuración de los agentes. |
| `demo` | Ejecuta los dos servidores integrados. Usa `--window 128000` para comparar frente a otro tamaño de contexto. |

> [!IMPORTANT]
> Revisa el comando, el directorio de trabajo, las variables de entorno y el destino antes de realizar una comprobación en vivo. Un sondeo inicia un proceso o contacta con un servidor, lo cual puede usar credenciales y hacer solicitudes por su cuenta. `weigh` omite las definiciones de proyecto a menos que pases `--trust-project`. Usa esa opción solo con configuraciones que hayas revisado e inspecciona los diagnósticos antes de compartirlos.

<details>
<summary>Dónde busca la detección automática para cada agente</summary>

| Agente | Configuración de usuario | Con `--project DIR` |
| --- | --- | --- |
| Claude Code | `~/.claude.json` | Entradas de proyecto en el archivo de usuario y `.mcp.json` |
| Codex | `~/.codex/config.toml` | `.codex/config.toml` |
| Cursor | `~/.cursor/mcp.json` | `.cursor/mcp.json` |
| OpenCode | `~/.config/opencode/opencode.json` o `.jsonc` | `opencode.json` o `opencode.jsonc` |
| Antigravity | `~/.gemini/config/mcp_config.json` con respaldo en `~/.gemini/antigravity/` | — |
| Copilot CLI | `~/.copilot/mcp-config.json` | — |

Consulta [MCPDiscovery](Sources/MCPTareKit/MCPDiscovery.swift) para las variables de entorno y el manejo de ámbitos.

</details>

## Definir un presupuesto

Prueba un umbral de 1.000 tokens estimados frente a los servidores de demostración. El primer comando debería completarse con éxito; el segundo debería salir con estado `1` e informar el exceso.

```sh
mcptare probe --max-tokens 1000 --stdio -- mcptare __demo-server lean
mcptare probe --max-tokens 1000 --stdio -- mcptare __demo-server heavy
```

En tu propio trabajo de CI, ejecuta un servidor de confianza en un runner de macOS con MCPTare instalado. Sustituye `./bin/my-server` por su ejecutable. Los argumentos posteriores a `--` se pasan al servidor.

```sh
mcptare probe --timeout 15 --max-tokens 4000 --json --stdio -- ./bin/my-server
```

Para Streamable HTTP usa `mcptare probe --http https://example.org/mcp`. Para HTTP heredado con eventos enviados por el servidor (SSE) usa `mcptare probe --sse https://example.org/sse`. Estas son direcciones de ejemplo.

Un sondeo fallido o un presupuesto superado devuelve `1`; los argumentos no válidos devuelven `2`. Para un presupuesto grupal, `weigh --max-tokens 15000 --json` informa `passed`, `failed`, `skipped` y `totalSchemaTokens`. Comprueba `passed` en tus automatizaciones, ya que una selección vacía puede finalizar con éxito.

## Biblioteca Swift

Añade `https://github.com/Kilbex/MCPTare.git` como dependencia de paquete Swift y enlaza el producto `MCPTareKit`. La biblioteca no tiene dependencias externas de paquetes Swift.

```swift
import MCPTareKit

for server in MCPDiscovery.discover(agents: [.claude, .codex]) where server.enabled {
    print(server.name, server.transport.label)
}
```

Ejecuta `swift test` para correr las pruebas de transporte, detección, presupuesto, ocultación de secretos y localización.

## Localización

MCPTare admite **English (`en`), 简体中文 (`zh-Hans`), 繁體中文 (`zh-Hant`), 日本語 (`ja`), 한국어 (`ko`), Español (`es`), Français (`fr`) y Deutsch (`de`)**. De forma predeterminada, la CLI respeta `MCPTARE_LANG`, las variables locales POSIX (`LC_ALL`, `LC_MESSAGES`, `LANG`) o las preferencias de idioma de macOS. Pasa `--lang CODE` para anularlo por invocación (`mcptare demo --lang ja`); la salida `--json` mantiene un esquema estable en todos los idiomas. Las traducciones viven en el Apple String Catalog estándar en [Localization/Localizable.xcstrings](Localization/Localizable.xcstrings); ejecuta `python3 tools/sync-l10n.py` tras actualizar las entradas.

Consulta [contribuciones](CONTRIBUTING.md), [seguridad](SECURITY.md), [cambios](CHANGELOG.md) y la [licencia MIT](LICENSE) junto con los [avisos](NOTICE).

**Proyectos relacionados** · [Herdway](https://github.com/Kilbex/Herdway) lleva las comprobaciones MCP a una app de Mac. [MemoPier](https://github.com/Kilbex/MemoPier) comparte decisiones de proyecto entre agentes. [QuotaPier](https://github.com/Kilbex/QuotaPier) supervisa los límites de uso y sus reinicios.
