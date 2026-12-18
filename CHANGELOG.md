# Changelog

## 0.1.0 — 2026-12-17

- Extracted `MCPTareKit` and the standalone `mcptare` CLI from Herdway.
- Added hardened stdio, Streamable HTTP, and legacy HTTP+SSE MCP clients with 16 MiB response ceilings, JSON depth guards, server-initiated JSON-RPC handling, redirect origin pinning, and secret redaction.
- Added read-only multi-agent MCP discovery for Claude Code, Codex, Antigravity, Cursor, OpenCode, and Copilot CLI.
- Added `mcptare demo`, `list`, `weigh` (with `--max-tokens` CI gate), and direct `probe` commands.
