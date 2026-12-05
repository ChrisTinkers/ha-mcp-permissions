# Changelog — HA MCP Claude Gateway

## 1.0.3

- **Verified live on 2026-12-05:** read, write (list only) and config routes work from Claude.
- Use the current official Tailscale build (`tailscale/tailscale:stable`) instead of the outdated Alpine package; log `tailscale version`.

## 1.0.2

- Show all tailscaled log lines (public secrets redacted) and log `tailscale status`, `funnel status` and `netcheck` after startup.

## 1.0.1

- Show filtered tailscaled diagnostics (certificate/Funnel/errors) with public secrets redacted.
- Fetch and check the HTTPS certificate at startup and log the result.

## 1.0.0

- Initial version: Tailscale Funnel (userspace) + local nginx publishing only the read, write and config MCP routes, each behind its own public secret path. Fixed upstream hosts, URI-free access log, no Home Assistant/Supervisor API, no ports, no host network.
