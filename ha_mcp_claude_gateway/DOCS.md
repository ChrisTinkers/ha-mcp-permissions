# HA MCP Claude Gateway

Installed version **1.0.3**, running and verified with all three routes on 2026-12-05.

Gives **Claude** (claude.ai custom connectors) access to the three existing MCP servers through **Tailscale Funnel** — free, no own domain, no router port forwarding. It replaces, for Claude, the three OpenAI tunnel apps, which only work with ChatGPT and can keep running in parallel.

```text
Claude (Anthropic cloud)
  └─HTTPS─> https://<hostname>.<tailnet>.ts.net/<public-secret>
              └─ Tailscale Funnel (userspace) ─> local nginx (127.0.0.1:8080)
                   ├─ /<read_public_secret>   -> ha-mcp (read-only)          81f33d0f-ha-mcp:9583
                   ├─ /<write_public_secret>  -> HA MCP Permissions (to-do)  9cf2e9bf-ha-mcp-permissions:8765
                   ├─ /<config_public_secret> -> HA MCP Config Reader (YAML) 9cf2e9bf-ha-mcp-config-reader:8766
                   └─ anything else           -> 404
```

## Security model

- Only the three internal hosts/ports above are accepted as upstreams; any other value stops the app. Home Assistant (port 8123) is never proxied.
- Each route has its **own public secret** (32–128 chars, `A-Z a-z 0-9 _ -`), distinct from the upstream's own secret. Leaking a Claude URL therefore does not reveal the internal access key, and each route can be rotated independently.
- The app requests **no** Home Assistant, Supervisor, auth or Docker API, maps no folders, publishes no port and does not use host networking (Tailscale runs in userspace mode).
- Request URIs are **never logged** (they contain secrets). The access log shows only `route method status duration`.
- A route is disabled by leaving both of its fields empty — start with `read` only.

**Residual risk:** the public secret in the URL is the only lock (same model as the ChatGPT tunnels). Anyone who obtains a URL can use that route. Keep URLs out of chats, screenshots, issues and Git; rotate on suspicion. The Funnel hostname itself is public (certificate transparency).

## Setup

1. **Tailscale account** (free) → *Settings → Keys* → generate an auth key: reusable **off**, ephemeral **off**, shortest expiry. Enable *MagicDNS* and *HTTPS certificates* under *DNS*.
2. Install this app from the repository; do not start it yet.
3. Generate a new random public secret per route (password manager, letters/digits only, ≥ 32 chars).
4. App options (start with read only):
   - `tailscale_auth_key`: the key from step 1 (only needed for the first start; remove afterwards).
   - `read_public_secret`: new secret from step 3.
   - `read_upstream`: the **same** value as `mcp_url` in *HA MCP Read Tunnel* (`http://81f33d0f-ha-mcp:9583/<secret-path>`).
5. Start the app and read the log. If Tailscale prints a link to enable Funnel, open it and approve.
6. In the Tailscale admin console → *Machines* → this device → **Disable key expiry** (otherwise it drops off after 180 days).
7. In Claude: *Customize → Connectors → Add → Custom → Web*. URL: `https://<base address from log>/<read_public_secret>`. Authentication: **none**.
8. Test, then repeat steps 3–7 for `write` (upstream = `mcp_url` of *HA MCP Write Tunnel*) and `config` (upstream = `mcp_url` of *HA MCP Config Tunnel*).

Upstream secrets may only contain `A-Z a-z 0-9 . _ ~ -`. If an existing secret uses other characters, rotate it in the upstream app first.

## Validation

- Read: Claude returns the state of `sun.sun`.
- Write: listing `todo.ha_weiterentwicklung` works; any other list or service is refused.
- Config: `packages/*.yaml` readable; `secrets.yaml` refused.
- `https://<base address>/` and a wrong secret return 404.

## Troubleshooting

The log prints diagnostics after every start (`tailscale version`, `tailscale status`, `funnel status`, `netcheck`, certificate check; public secrets shown as `<secret>`). Test from any PC:

```powershell
Resolve-DnsName <hostname>.<tailnet>.ts.net -Server 1.1.1.1
curl.exe -sv --max-time 30 https://<hostname>.<tailnet>.ts.net/ 2>&1 | Select-Object -Last 8
```

| Symptom | Cause / fix |
| --- | --- |
| Log shows a `login.tailscale.com/f/funnel?...` link | Funnel not yet allowed for the tailnet: open the link and approve. |
| DNS name does not resolve | Funnel not active yet, or MagicDNS/HTTPS certificates disabled in the Tailscale admin console. |
| DNS OK, but `schannel: failed to receive handshake` / TLS error | Outdated Tailscale client (seen with Alpine's package in 1.0.0–1.0.2). Fixed in 1.0.3. Also check `HTTPS certificate OK` in the log. |
| curl returns nginx `404` | Funnel works. If Claude still fails, check the connector URL (exact secret, no trailing `/`, no `/mcp`) and look for `denied … 404` vs. `read … 200` in the log. |
| App stops with `Route '…'` error | Option format; the message names the field (secret values are never logged). |

## Rotation / revocation

- One route: change its public secret, restart, update the connector URL in Claude.
- Everything at once: stop the app, or remove the device in the Tailscale admin console.
