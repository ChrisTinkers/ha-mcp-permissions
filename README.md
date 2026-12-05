# Home Assistant MCP Suite (Claude & ChatGPT)

Self-hosted MCP integration with **separate read-only and narrowly restricted write paths**, plus an optional, separately isolated YAML configuration reader. This repository is a Home Assistant app repository, **not** a complete backup of a deployed installation.

## Verified installation (2026-11-14)

The following versions and running states were queried directly from Home Assistant. Source versions match the app manifests on GitHub.

| Component | Installed version | Observed state | Source |
| --- | --- | --- | --- |
| HA MCP Permissions | 1.0.0 | Running | [ha_mcp_permissions](ha_mcp_permissions/) |
| HA MCP Write Tunnel | 1.0.0 | Running; restricted task list read passed | [ha_mcp_write_tunnel](ha_mcp_write_tunnel/) |
| HA MCP Read Tunnel | 1.0.2 | Running; live state read passed | [ha_mcp_read_tunnel](ha_mcp_read_tunnel/) |
| HA MCP Config Reader | 1.1.3 | Running; allowed YAML read passed | [ha_mcp_config_reader](ha_mcp_config_reader/) |
| HA MCP Config Tunnel | 1.0.0 | Running; connected to Config Reader | [ha_mcp_config_tunnel](ha_mcp_config_tunnel/) |
| External Home Assistant MCP Server | 9.2.0 | Running | External integration |
| Old OpenAI MCP Tunnel (local) | 0.1.0 | Stopped; retained for rollback | Former local app |
| HA MCP Claude Gateway | 1.0.3 | Running since 2026-12-05; see [Claude access](#claude-access) | [ha_mcp_claude_gateway](ha_mcp_claude_gateway/) |

Observed live smoke tests: the general read connector returned the state of `sun.sun`; the restricted write connector listed items from `todo.ha_weiterentwicklung` without mutation; the Config Reader listed approved files and returned the content of `packages/pollenflug.yaml`. A request for `secrets.yaml` was rejected. These tests do **not** establish comprehensive write authorization, credential isolation, recovery, or deployed-image provenance.

## Architecture

```text
ChatGPT
  |-- HA MCP Read Tunnel (1.0.2) --> Home Assistant MCP Server (9.2.0)
  |                                      read-only mode
  |
  |-- HA MCP Write Tunnel (1.0.0) --> HA MCP Permissions (1.0.0)
  |                                      todo.ha_weiterentwicklung only
  |
  +-- HA MCP Config Tunnel (1.0.0) --> HA MCP Config Reader (1.1.3)
                                         packages/*.yaml
                                         configuration.yaml
```

## Claude access

The OpenAI tunnel apps only work with ChatGPT. For Claude, the [HA MCP Claude Gateway](ha_mcp_claude_gateway/) publishes the same three MCP servers through Tailscale Funnel (free, no own domain, no router port forwarding), each behind its own public secret path; everything else returns 404. The ChatGPT tunnels are unchanged and run in parallel.

```text
Claude (claude.ai custom connectors, authentication: none)
  +-- HA MCP Claude Gateway 1.0.3 (Tailscale Funnel + nginx)
        |-- /<read secret>   --> Home Assistant MCP Server (read-only mode)
        |-- /<write secret>  --> HA MCP Permissions (todo.ha_weiterentwicklung only)
        +-- /<config secret> --> HA MCP Config Reader
```

**Verified live on 2026-12-05** (gateway 1.0.3, Claude connectors "HA Read", "HA Write", "HA Read Config"):

- Read: state of `sun.sun` returned.
- Write: tasks of `todo.ha_weiterentwicklung` listed, no mutation.
- Config: list of approved YAML files returned.
- Public base address without a secret returns nginx 404.

**Not yet verified via Claude:** rejection of `secrets.yaml` (the request was blocked on the client side before reaching the Config Reader; the reader's own rejection was verified via ChatGPT on 2026-11-14), denial of other to-do lists/services, write operations.

Lesson learned: versions 1.0.0–1.0.2 used Alpine's outdated `tailscale` package; Funnel was reported as active but every public TLS handshake failed. 1.0.3 uses the official `tailscale/tailscale:stable` build. See [troubleshooting](ha_mcp_claude_gateway/DOCS.md#troubleshooting).

## ChatGPT tunnels

All three tunnels are separate and running. The user confirmed separate OpenAI API keys for each; secret values cannot be independently compared because Home Assistant masks them. The read tunnel validates its internal target as `http://81f33d0f-ha-mcp:9583/<secret-path>` (the secret path is already the complete endpoint; do not append `/mcp`). Never publish the actual secret path.

