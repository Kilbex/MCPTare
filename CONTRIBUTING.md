# Contributing to MCPTare

Use macOS 14 or later with a Swift 6 toolchain. MCPTare has zero external Swift package dependencies and requires no running coding agent or network access for tests.

```sh
swift test
sh tools/build.sh
.build/release/mcptare demo
.build/release/mcptare demo --json
```

## Guidelines

- Keep `mcptare list` strictly read-only — discovery must never spawn commands or contact remote URLs.
- Preserve bounded memory and time ceilings on stdio, HTTP, and SSE transports (response size limits, depth guards, and launcher process-tree cleanup).
- Never include live credentials, personal paths, or real private endpoints in tests or fixtures.
- Report security issues privately via [SECURITY.md](SECURITY.md).
