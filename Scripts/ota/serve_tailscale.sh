#!/bin/bash
# serve_tailscale.sh — serve the private OTA store over Tailscale HTTPS, tailnet-only.
#
# Serves <ota-root> (portal index.html + releases/<v>/{NetRunner.ipa,manifest.plist}) at the node's
# MagicDNS https origin. The owner then opens that https://<host>.ts.net URL in Safari on the Duo and
# taps Install — no USB, reachable from anywhere on the tailnet (including over cellular).
#
# FAIL-CLOSED against public exposure: this script uses `tailscale serve` (tailnet-only) and refuses
# `tailscale funnel` (which would publish to the public internet). Proprietary artifacts (e.g.
# Bureauify) must never be placed in the OTA root, and this origin must never be funnelled.
#
# Usage: serve_tailscale.sh <ota-root>   (default ~/NetRunnerRelease/ota)
set -euo pipefail

OTA_ROOT="${1:-$HOME/NetRunnerRelease/ota}"
[[ -f "$OTA_ROOT/index.html" ]] || { echo "error: no portal at $OTA_ROOT/index.html — run publish_release.sh first" >&2; exit 1; }
command -v tailscale >/dev/null || { echo "error: tailscale CLI not found" >&2; exit 1; }

# HTTPS requires HTTPS certs enabled for the tailnet (Tailscale admin: Enable HTTPS / MagicDNS).
# `tailscale serve` is tailnet-scoped; we never call `tailscale funnel`.
echo "Serving $OTA_ROOT over Tailscale HTTPS (tailnet-only; NOT funnel/public)…"
# The Mac App Store Tailscale cannot serve a folder ("Path serving is not supported on macOS"), so
# serve the store from a loopback-only static server and let `tailscale serve` proxy 443 to it.
PORT="${OTA_PORT:-18090}"
if ! tailscale serve --bg "$OTA_ROOT" 2>/dev/null; then
  if ! curl -s -o /dev/null --max-time 3 "http://127.0.0.1:$PORT/"; then
    nohup python3 -I -m http.server "$PORT" --bind 127.0.0.1 --directory "$OTA_ROOT" \
      >"$OTA_ROOT/.serve.log" 2>&1 &
    sleep 1
  fi
  curl -s -o /dev/null --max-time 3 "http://127.0.0.1:$PORT/" || { echo "error: local OTA server did not start" >&2; exit 1; }
  tailscale serve --bg --https=443 "http://127.0.0.1:$PORT"
fi
tailscale serve status || true
echo
echo "Open the printed https://<host>.ts.net URL in Safari on the Duo and tap Install."
echo "To stop serving:  tailscale serve --https=443 off   (and stop the loopback server on port ${OTA_PORT:-18090})"
