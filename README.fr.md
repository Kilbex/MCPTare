# MCPTare

**Combien de contexte un serveur MCP consomme-t-il pour décrire ses outils ?** MCPTare mesure le temps de démarrage, compte les outils et classe leurs schémas selon leur taille estimée en jetons. Exécutez-le depuis un terminal macOS, imposez un budget en CI ou intégrez la bibliothèque Swift.

[![CI](https://github.com/Kilbex/MCPTare/actions/workflows/ci.yml/badge.svg)](https://github.com/Kilbex/MCPTare/actions/workflows/ci.yml)
[![Licence MIT](https://img.shields.io/badge/license-MIT-167963)](LICENSE)
![macOS 14 ou ultérieur](https://img.shields.io/badge/macOS-14%2B-252936)
![Swift 6](https://img.shields.io/badge/Swift-6-e6532c)

[English](README.md) · [简体中文](README.zh-CN.md) · [繁體中文](README.zh-TW.md) · [日本語](README.ja.md) · [한국어](README.ko.md) · [Español](README.es.md) · Français · [Deutsch](README.de.md)

![MCPTare compare la taille de deux catalogues d'outils MCP via stdio, Streamable HTTP ou SSE hérité](docs/assets/mcptare-hero.jpg)

[Essayer la démo](#essayer-la-démo) · [Inspecter votre configuration](#inspecter-votre-configuration) · [Définir un budget](#définir-un-budget) · [Bibliothèque Swift](#bibliothèque-swift)

## Essayer la démo

Vous avez besoin de macOS 14 ou ultérieur et de Swift 6. La démo lance deux serveurs Model Context Protocol (MCP) intégrés via des tubes locaux. Elle fonctionne hors ligne, sans configuration d'agent, sans clé API et sans installation.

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

Lors de cette exécution, les deux serveurs se sont initialisés en environ cinq millisecondes. Le second catalogue a toutefois exigé **près de 20 fois plus de jetons estimés** pour décrire ses outils. Pour voir quels outils expliquent cet écart, exécutez `.build/release/mcptare demo --json`.

La **tare** correspond à la taille estimée des définitions d'outils publiées. MCPTare mesure les octets sérialisés et les temps de réponse, puis [estime les jetons](Sources/MCPTareKit/TokenEstimator.swift). Un agent peut différer le chargement de certains outils ; la consommation réelle du prompt et la facturation dépendent du client et du modèle.

## Inspecter votre configuration

Installez la commande dans `~/.local/bin` et listez les serveurs connus de vos agents. La commande `export` ajoute ce répertoire au shell courant.

```sh
sh tools/install.sh
export PATH="$HOME/.local/bin:$PATH"
mcptare list
mcptare list --agent claude,codex --project . --json
```

| Commande | Rôle |
| --- | --- |
| `list` | Lit les fichiers de configuration sans démarrer de serveur ni ouvrir de connexion. |
| `weigh` | Sonde les serveurs activés, signale les échecs et classe les outils. Filtrez par nom de serveur ou d'agent, par exemple `mcptare weigh --agent codex`. |
| `probe` | Vérifie directement une commande ou un point de terminaison, indépendamment de la configuration des agents. |
| `demo` | Lance les deux serveurs intégrés. Utilisez `--window 128000` pour comparer par rapport à une autre taille de fenêtre de contexte. |

> [!IMPORTANT]
> Vérifiez la commande, le répertoire de travail, l'environnement et la destination avant toute vérification en direct. Une sonde lance un processus ou contacte un serveur, ce qui peut utiliser des identifiants et émettre des requêtes. Les définitions de projet sont ignorées par `weigh` sauf si vous passez `--trust-project`. N'utilisez cette option que sur des configurations que vous avez vérifiées et examinez les diagnostics avant de les partager.

<details>
<summary>Emplacements inspectés par la découverte pour chaque agent</summary>

| Agent | Configuration utilisateur | Avec `--project DIR` |
| --- | --- | --- |
| Claude Code | `~/.claude.json` | Entrées de projet dans le fichier utilisateur et `.mcp.json` |
| Codex | `~/.codex/config.toml` | `.codex/config.toml` |
| Cursor | `~/.cursor/mcp.json` | `.cursor/mcp.json` |
| OpenCode | `~/.config/opencode/opencode.json` ou `.jsonc` | `opencode.json` ou `opencode.jsonc` |
| Antigravity | `~/.gemini/config/mcp_config.json` avec repli dans `~/.gemini/antigravity/` | — |
| Copilot CLI | `~/.copilot/mcp-config.json` | — |

Consultez [MCPDiscovery](Sources/MCPTareKit/MCPDiscovery.swift) pour les variables d'environnement et la gestion des portées.

</details>

## Définir un budget

Testez un seuil de 1 000 jetons estimés sur les serveurs de démo. La première commande doit réussir ; la seconde doit se terminer avec le code `1` et signaler le dépassement.

```sh
mcptare probe --max-tokens 1000 --stdio -- mcptare __demo-server lean
mcptare probe --max-tokens 1000 --stdio -- mcptare __demo-server heavy
```

Dans votre propre tâche CI, exécutez un serveur de confiance sur un runner macOS où MCPTare est installé. Remplacez `./bin/my-server` par son exécutable. Les arguments placés après `--` sont transmis au serveur.

```sh
mcptare probe --timeout 15 --max-tokens 4000 --json --stdio -- ./bin/my-server
```

Pour Streamable HTTP, utilisez `mcptare probe --http https://example.org/mcp`. Pour HTTP hérité avec événements envoyés par le serveur (SSE), utilisez `mcptare probe --sse https://example.org/sse`. Ces adresses sont données à titre d'exemple.

Une sonde en échec ou un budget dépassé retourne `1` ; des arguments invalides retournent `2`. Pour un budget groupé, `weigh --max-tokens 15000 --json` retourne `passed`, `failed`, `skipped` et `totalSchemaTokens`. Vérifiez `passed` dans vos automatisations, car une sélection vide peut réussir.

## Bibliothèque Swift

Ajoutez `https://github.com/Kilbex/MCPTare.git` comme dépendance de paquet Swift et liez le produit `MCPTareKit`. La bibliothèque n'a aucune dépendance Swift externe.

```swift
import MCPTareKit

for server in MCPDiscovery.discover(agents: [.claude, .codex]) where server.enabled {
    print(server.name, server.transport.label)
}
```

Exécutez `swift test` pour lancer les jeux de tests portant sur le transport, la découverte, les budgets, la censure de secrets et la localisation.

## Localisation

MCPTare prend en charge **English (`en`), 简体中文 (`zh-Hans`), 繁體中文 (`zh-Hant`), 日本語 (`ja`), 한국어 (`ko`), Español (`es`), Français (`fr`) et Deutsch (`de`)**. Par défaut, la CLI suit `MCPTARE_LANG`, les variables locales POSIX (`LC_ALL`, `LC_MESSAGES`, `LANG`) ou les préférences de langue macOS. Passez `--lang CODE` pour forcer une langue à l'invocation (`mcptare demo --lang ja`), tandis que la sortie `--json` conserve un schéma stable quelle que soit la langue. Les traductions résident dans le catalogue de chaînes Apple standard [Localization/Localizable.xcstrings](Localization/Localizable.xcstrings) ; exécutez `python3 tools/sync-l10n.py` après toute modification.

Consultez les [contributions](CONTRIBUTING.md), la [sécurité](SECURITY.md), les [changements](CHANGELOG.md) ainsi que la [licence MIT](LICENSE) et les [mentions](NOTICE).

**Projets associés** · [Herdway](https://github.com/Kilbex/Herdway) intègre les vérifications MCP dans une application Mac. [MemoPier](https://github.com/Kilbex/MemoPier) partage les décisions de projet entre agents. [QuotaPier](https://github.com/Kilbex/QuotaPier) suit les limites de débit et leurs réinitialisations.
