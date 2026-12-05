#!/bin/sh
# HA MCP Claude Gateway
#
# Publishes ONLY the three explicitly configured internal MCP endpoints through
# Tailscale Funnel, each behind its own public secret path. Every other path
# returns 404. Home Assistant itself is never proxied.
#
# Never print, log, or pass secrets on a command line (`ps` would show them).
set -eu
umask 077

CONFIG=/data/options.json
STATE_DIR=/data/tailscale
SOCKET=/var/run/tailscale/tailscaled.sock
NGINX_CONF=/run/gateway/nginx.conf
LOCAL_PORT=8080

opt() { jq -r --arg k "$1" '.[$k] // "" | if type=="string" then . else "" end' "$CONFIG"; }
fail() { echo "ERROR: $*" >&2; exit 1; }

HOSTNAME_TS="$(opt tailscale_hostname)"
printf '%s' "$HOSTNAME_TS" | grep -Eq '^[a-z0-9][a-z0-9-]{0,62}$' \
  || fail "tailscale_hostname: only lowercase letters, digits and '-'"

# Public secret: URL-safe characters only, at least 32 (prevents nginx config injection).
PUBLIC_RE='^[A-Za-z0-9_-]{32,128}$'
# Upstream secret segments: unreserved URL characters only.
SEG='[A-Za-z0-9._~-]'
READ_RE="^http://81f33d0f-ha-mcp:9583/${SEG}{16,}\$"
WRITE_RE="^http://9cf2e9bf-ha-mcp-permissions:8765/${SEG}{32,}/mcp\$"
CONFIG_RE="^http://9cf2e9bf-ha-mcp-config-reader:8766/${SEG}{32,}/mcp\$"

mkdir -p /run/gateway
LOCATIONS=""
SEEN_PUBLIC=""
ENABLED=""

add_route() {
  name="$1"; upstream_re="$2"
  public="$(opt "${name}_public_secret")"
  upstream="$(opt "${name}_upstream")"
  if [ -z "$public" ] && [ -z "$upstream" ]; then
    echo "Route '$name': disabled (not configured)"
    return 0
  fi
  [ -n "$public" ] && [ -n "$upstream" ] \
    || fail "Route '$name': set BOTH ${name}_public_secret and ${name}_upstream, or neither"
  printf '%s' "$public" | grep -Eq "$PUBLIC_RE" \
    || fail "Route '$name': public secret must be 32-128 characters of A-Z a-z 0-9 _ -"
  printf '%s' "$upstream" | grep -Eq "$upstream_re" \
    || fail "Route '$name': upstream must point to the expected internal app (value not logged)"
  for other in $SEEN_PUBLIC; do
    [ "$other" != "$public" ] || fail "Route '$name': public secret reused by another route"
  done
  # A public secret must never equal the upstream's own secret.
  case "$upstream" in *"$public"*) fail "Route '$name': public secret must differ from the upstream secret";; esac
  SEEN_PUBLIC="$SEEN_PUBLIC $public"
  ENABLED="$ENABLED $name"
  LOCATIONS="$LOCATIONS
    location = /$public {
      set \$route $name;
      proxy_pass $upstream;
    }"
  echo "Route '$name': enabled"
}

add_route read "$READ_RE"
add_route write "$WRITE_RE"
add_route config "$CONFIG_RE"
[ -n "$ENABLED" ] || fail "No route configured. Configure at least one route."

cat > "$NGINX_CONF" <<EOF
worker_processes 1;
pid /run/gateway/nginx.pid;
# Error lines would contain the secret request path, so only critical ones are written.
error_log /dev/stderr crit;
events { worker_connections 64; }
http {
  # Log route name and status only - never the URI (it contains the secret).
  log_format safe '\$route \$request_method \$status \$request_time';
  access_log /dev/stdout safe;
  server_tokens off;
  client_max_body_size 1m;
  client_body_temp_path /run/gateway/body;
  proxy_temp_path /run/gateway/proxy;
  fastcgi_temp_path /run/gateway/fastcgi;
  uwsgi_temp_path /run/gateway/uwsgi;
  scgi_temp_path /run/gateway/scgi;
  server {
    listen 127.0.0.1:$LOCAL_PORT;
    set \$route denied;
    # Streamable HTTP / SSE friendly proxying
    proxy_http_version 1.1;
    proxy_set_header Connection "";
    proxy_buffering off;
    proxy_cache off;
    proxy_read_timeout 3600s;
    proxy_send_timeout 3600s;
    $LOCATIONS
    location / { return 404; }
  }
}
EOF
for d in body proxy fastcgi uwsgi scgi; do mkdir -p "/run/gateway/$d"; chown nginx:nginx "/run/gateway/$d"; done
nginx -t -c "$NGINX_CONF" >/dev/null 2>&1 || fail "Generated nginx configuration is invalid"

# --- Tailscale (userspace networking: no /dev/net/tun, no host network) ---
mkdir -p "$STATE_DIR" /var/run/tailscale
# tailscaled diagnostics are shown in full, with every
# configured public secret replaced (Funnel request lines could contain it).
rm -f /run/gateway/tslog; mkfifo /run/gateway/tslog
awk -v secrets="$SEEN_PUBLIC" '
  BEGIN { n = split(secrets, list, " ") }
  {
    for (i = 1; i <= n; i++) gsub(list[i], "<secret>")
    print "[tailscaled] " $0; fflush()
  }' < /run/gateway/tslog &
tailscaled --tun=userspace-networking --statedir="$STATE_DIR" --socket="$SOCKET" > /run/gateway/tslog 2>&1 &
TS_PID=$!
ts_state() { tailscale --socket="$SOCKET" status --json 2>/dev/null | jq -r '.BackendState // ""' 2>/dev/null || true; }
i=0
while :; do
  STATE="$(ts_state)"
  case "$STATE" in Running|NeedsLogin|Stopped|NeedsMachineAuth) break;; esac
  i=$((i+1)); [ $i -lt 30 ] || fail "tailscaled did not start (state: ${STATE:-none})"
  sleep 1
done

if [ "$STATE" = "NeedsLogin" ]; then
  AUTH_KEY="$(opt tailscale_auth_key)"
  [ -n "$AUTH_KEY" ] || fail "Not logged in to Tailscale: set tailscale_auth_key (only needed once)"
  printf '%s' "$AUTH_KEY" > /run/gateway/authkey
  unset AUTH_KEY
  echo "Logging in to Tailscale as '$HOSTNAME_TS' ..."
  tailscale --socket="$SOCKET" up --auth-key=file:/run/gateway/authkey --hostname="$HOSTNAME_TS" \
    || { rm -f /run/gateway/authkey; fail "Tailscale login failed (key expired or already used?)"; }
  rm -f /run/gateway/authkey
  echo "Tailscale login OK. You may now remove tailscale_auth_key from the app options."
else
  # Already registered: reconnect without a key.
  tailscale --socket="$SOCKET" up --hostname="$HOSTNAME_TS" >/dev/null 2>&1 \
    || fail "Tailscale reconnect failed (device removed or key expiry reached?)"
fi

nginx -c "$NGINX_CONF" -g 'daemon off;' &
NGINX_PID=$!

# May print a link to enable Funnel for this device; it does not contain secrets.
echo "Enabling Tailscale Funnel on port 443 -> local gateway ..."
tailscale --socket="$SOCKET" funnel --bg "http://127.0.0.1:$LOCAL_PORT" &

DNS="$(tailscale --socket="$SOCKET" status --json | jq -r '.Self.DNSName // ""' | sed 's/\.$//')"
echo "Public base address: https://$DNS/<public-secret>   (routes:$ENABLED)"

# Fetch/verify the HTTPS certificate now instead of on the first request.
echo "Checking HTTPS certificate for $DNS ..."
timeout 180 tailscale --socket="$SOCKET" cert --cert-file /run/gateway/c.pem --key-file /run/gateway/k.pem "$DNS" 2>&1 \
  | sed 's/^/[cert] /' || true
if [ -s /run/gateway/c.pem ]; then echo "HTTPS certificate OK"; else echo "HTTPS certificate NOT available (see [cert]/[tailscaled] lines)"; fi
rm -f /run/gateway/c.pem /run/gateway/k.pem

# Connectivity diagnostics (contain no secrets).
echo "---- tailscale version ----"; tailscale --socket="$SOCKET" version 2>&1 | head -3 || true
echo "---- tailscale status ----";  tailscale --socket="$SOCKET" status 2>&1 | head -20 || true
echo "---- funnel status ----";     tailscale --socket="$SOCKET" funnel status 2>&1 || true
echo "---- netcheck ----";          timeout 60 tailscale --socket="$SOCKET" netcheck 2>&1 || true
echo "---- end of diagnostics ----"

# Exit (and let Home Assistant report the failure) if either process dies.
while kill -0 "$TS_PID" 2>/dev/null && kill -0 "$NGINX_PID" 2>/dev/null; do
  sleep 10
done
fail "tailscaled or nginx stopped"
