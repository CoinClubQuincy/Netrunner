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
tailscale serve --bg "$OTA_ROOT"
tailscale serve status || true
echo
echo "Open the printed https://<host>.ts.net URL in Safari on the Duo and tap Install."
echo "To stop serving:  tailscale serve --https=443 off   (or: tailscale serve reset)"
