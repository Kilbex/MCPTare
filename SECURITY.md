# Security

Please report vulnerabilities privately using GitHub's **Security -> Report a vulnerability** form, or by contacting Maya Bennett <iarmy0102@gmail.com>. Do not post live tokens, headers, or private MCP endpoints in public issues.

## Security boundaries

- `mcptare list` is read-only and never executes commands or opens network sockets.
- `mcptare weigh` skips project-scoped definitions unless `--trust-project` is explicitly passed.
- `MCPRedirectPolicy` refuses cross-origin redirects so configured `Authorization` headers remain pinned to the configured server.
- `MCPRedactor` masks configured credentials, URL passwords/query secrets, and bearer tokens from error messages, `stderr` tails, and CLI `--json` specification output (`list --json` and `weigh --json`). Always review diagnostic output before sharing it publicly.
