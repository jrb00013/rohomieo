#!/usr/bin/env bash
# When router UPnP cannot open ports, expose Rohomieo web UI + signaling via
# a Cloudflare quick tunnel (*.trycloudflare.com). TURN stays on the real
# public IP (never tunneled over TCP).
#
# Writes: var/run/tunnels.env  (ROHOMIEO_PUBLIC_URL, CLOUDFLARED_PID)
# Prints the same on stdout as KEY=value lines for eval.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$ROOT/var/run" "$ROOT/var/log" "$ROOT/var/tools"

ORIGIN="${1:-}"
if [[ -z "$ORIGIN" ]]; then
  echo "usage: $0 <https://lan-or-local:8443>" >&2
  exit 1
fi

CF="$("$ROOT/scripts/ensure-cloudflared.sh")"

# Stop prior tunnel helpers from earlier --global runs.
if [[ -f "$ROOT/var/run/tunnels.env" ]]; then
  # shellcheck disable=SC1090
  source "$ROOT/var/run/tunnels.env" || true
  [[ -n "${CLOUDFLARED_PID:-}" ]] && kill "$CLOUDFLARED_PID" 2>/dev/null || true
  [[ -n "${BORE_PID:-}" ]] && kill "$BORE_PID" 2>/dev/null || true
  rm -f "$ROOT/var/run/tunnels.env"
fi

CF_LOG="$ROOT/var/log/cloudflared.log"
rm -f "$CF_LOG"

echo "==> UPnP unavailable — starting Cloudflare tunnel (no router ports needed)" >&2

# cloudflared quick tunnel → origin (self-signed OK)
nohup "$CF" tunnel --no-autoupdate --url "$ORIGIN" --no-tls-verify \
  >"$CF_LOG" 2>&1 &
CF_PID=$!

# Wait for trycloudflare.com URL
PUBLIC_URL=""
for _ in $(seq 1 60); do
  if ! kill -0 "$CF_PID" 2>/dev/null; then
    echo "cloudflared exited early — see var/log/cloudflared.log" >&2
    tail -n 30 "$CF_LOG" >&2 || true
    exit 1
  fi
  PUBLIC_URL="$(grep -oE 'https://[a-zA-Z0-9-]+\.trycloudflare\.com' "$CF_LOG" 2>/dev/null | head -1 || true)"
  if [[ -n "$PUBLIC_URL" ]]; then
    break
  fi
  sleep 0.5
done
if [[ -z "$PUBLIC_URL" ]]; then
  echo "cloudflared did not print a trycloudflare.com URL — see var/log/cloudflared.log" >&2
  tail -n 40 "$CF_LOG" >&2 || true
  kill "$CF_PID" 2>/dev/null || true
  exit 1
fi
echo "==> web/signaling tunnel: $PUBLIC_URL" >&2

cat >"$ROOT/var/run/tunnels.env" <<EOF
ROHOMIEO_PUBLIC_URL=$PUBLIC_URL
ROHOMIEO_REACHABILITY=tunnel
CLOUDFLARED_PID=$CF_PID
EOF

# Also emit for callers that `eval` / source
echo "ROHOMIEO_PUBLIC_URL=$PUBLIC_URL"
echo "ROHOMIEO_REACHABILITY=tunnel"
echo "CLOUDFLARED_PID=$CF_PID"
