#!/bin/bash
# publish_release.sh — stage a signed NetRunner IPA into the private OTA release store.
#
# Takes an IPA the OWNER has already archived/exported/signed with their Apple identity (this script
# does NOT sign), validates it, copies it into a versioned, durable store OUTSIDE the repo, records a
# SHA-256, keeps previous builds for rollback, and regenerates the itms-services manifest + the
# private install portal. Serving is a separate, deliberate step (serve_tailscale.sh).
#
# Usage:
#   publish_release.sh <ipa> <version> <bundle_version> <https-base-url>
# Example:
#   publish_release.sh build/ipa/NetRunner.ipa 1.4.0 142 https://mac.tailXXXX.ts.net
#
# Env:
#   OTA_ROOT   release store (default ~/NetRunnerRelease/ota) — intentionally outside the git repo so
#              IPAs are never committed. Never point this inside the repository.
#   BUNDLE_ID  default com.coinclubquincy.netrunner
#   TITLE      default "NetRunner"
set -euo pipefail

IPA="${1:?usage: publish_release.sh <ipa> <version> <bundle_version> <https-base-url>}"
VERSION="${2:?missing version}"
BUILD="${3:?missing bundle_version}"
BASE_URL="${4:?missing https base url (Tailscale origin)}"
OTA_ROOT="${OTA_ROOT:-$HOME/NetRunnerRelease/ota}"
BUNDLE_ID="${BUNDLE_ID:-com.coinclubquincy.netrunner}"
TITLE="${TITLE:-NetRunner}"
HERE="$(cd "$(dirname "$0")" && pwd)"

[[ -f "$IPA" ]] || { echo "error: IPA not found: $IPA" >&2; exit 1; }
[[ "$IPA" == *.ipa ]] || { echo "error: expected a .ipa: $IPA" >&2; exit 1; }
[[ "$BASE_URL" == https://* ]] || { echo "error: base url must be https:// (OTA + Tailscale are HTTPS only)" >&2; exit 1; }
case "$BASE_URL" in
  *funnel*|*0.0.0.0*) echo "error: refusing a public-looking base url; the portal is tailnet-only" >&2; exit 1 ;;
esac

# Optional structural validation (never fatal here: it targets App Store packaging, not Ad Hoc OTA).
if [[ -x "$HERE/../validate-ipa.sh" ]]; then "$HERE/../validate-ipa.sh" "$IPA" || echo "warning: validate-ipa.sh reported issues (review above)"; fi

REL_DIR="$OTA_ROOT/releases/$VERSION"
mkdir -p "$REL_DIR"
cp "$IPA" "$REL_DIR/NetRunner.ipa"
SHA="$(shasum -a 256 "$REL_DIR/NetRunner.ipa" | awk '{print $1}')"
echo "$SHA  NetRunner.ipa" > "$REL_DIR/NetRunner.ipa.sha256"
DATE="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

IPA_URL="$BASE_URL/releases/$VERSION/NetRunner.ipa"
MANIFEST_REL="releases/$VERSION/manifest.plist"
python3 -I "$HERE/make_manifest.py" --ipa-url "$IPA_URL" --bundle-id "$BUNDLE_ID" \
  --bundle-version "$BUILD" --title "$TITLE" -o "$REL_DIR/manifest.plist" >/dev/null

# Upsert this version into releases.json (keeps previous builds for rollback).
RELEASES="$OTA_ROOT/releases.json"
python3 -I - "$RELEASES" "$VERSION" "$BUILD" "$DATE" "$SHA" "$MANIFEST_REL" "$TITLE" <<'PY'
import json, sys, os
path, version, build, date, sha, manifest_path, title = sys.argv[1:8]
data = []
if os.path.exists(path):
    with open(path) as f:
        data = json.load(f)
data = [r for r in data if r.get("version") != version]
data.append({"version": version, "bundle_version": build, "date": date, "sha256": sha,
             "manifest_path": manifest_path, "ipa_path": f"releases/{version}/NetRunner.ipa",
             "title": title})
with open(path, "w") as f:
    json.dump(data, f, indent=2, sort_keys=True)
PY

# The portal index and the release assets share one web root ($OTA_ROOT), so /releases/<v>/...
# resolves on the same Tailscale origin that serves the portal.
python3 -I "$HERE/make_portal.py" --base-url "$BASE_URL" --releases "$RELEASES" \
  -o "$OTA_ROOT/index.html" >/dev/null

echo "published $TITLE $VERSION (build $BUILD)"
echo "  store:    $REL_DIR"
echo "  sha256:   $SHA"
echo "  manifest: $BASE_URL/$MANIFEST_REL"
echo "  portal:   $OTA_ROOT/index.html"
echo "Next: Scripts/ota/serve_tailscale.sh \"$OTA_ROOT\"  then open $BASE_URL on the Duo."
