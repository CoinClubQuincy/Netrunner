#!/usr/bin/env python3
"""Generate the private OTA install portal (index.html) from a releases index.

The portal is a single static HTML page the owner opens in Safari on the Duo, over the private
Tailscale HTTPS origin. Each release row carries its version, date and SHA-256, and an
`itms-services://` install link that points at that release's manifest.plist on the same origin.

Security invariants enforced here:
  * The base URL must be https:// (OTA install and Tailscale serve are HTTPS only).
  * Every value from the releases index is HTML-escaped before it reaches the page.
  * This tool lists NetRunner releases only. It must never be pointed at, or made to list,
    proprietary Bureauify artifacts, and the portal is only ever served on the tailnet — never
    with `tailscale funnel` / any public origin.

Pure stdlib so it runs under `python3 -I`.
"""
import argparse
import html
import json
import urllib.parse


def install_link(manifest_url):
    return "itms-services://?action=download-manifest&url=" + urllib.parse.quote(manifest_url, safe="")


PAGE = """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>NetRunner — private updates</title>
<style>
  :root {{ color-scheme: dark; }}
  body {{ font: 16px/1.5 -apple-system, system-ui, sans-serif; margin: 0; background: #0b0f14; color: #e6edf3; }}
  header {{ padding: 24px 20px 8px; }}
  h1 {{ font-size: 20px; margin: 0 0 4px; }}
  .sub {{ color: #8b98a5; font-size: 13px; }}
  ul {{ list-style: none; margin: 0; padding: 12px; }}
  li {{ background: #151b23; border: 1px solid #222c38; border-radius: 12px; padding: 16px; margin: 10px 0; }}
  .row {{ display: flex; justify-content: space-between; align-items: center; gap: 12px; }}
  .ver {{ font-weight: 600; }}
  .meta {{ color: #8b98a5; font-size: 12px; margin-top: 6px; word-break: break-all; }}
  a.install {{ background: #2563eb; color: #fff; text-decoration: none; padding: 10px 16px; border-radius: 10px; white-space: nowrap; }}
  footer {{ color: #5b6673; font-size: 12px; padding: 16px 20px 32px; }}
</style>
</head>
<body>
<header>
  <h1>NetRunner — private updates</h1>
  <div class="sub">Tailnet-only · tap Install, then approve the install on the Duo</div>
</header>
<ul>
{rows}
</ul>
<footer>{count} release(s) · served privately over Tailscale · do not expose publicly</footer>
</body>
</html>
"""

ROW = """  <li>
    <div class="row">
      <span class="ver">{title} {version}</span>
      <a class="install" href="{link}">Install</a>
    </div>
    <div class="meta">build {bundle_version} · {date}<br>sha256 {sha256}</div>
  </li>"""


def render(base_url, releases):
    if not base_url.startswith("https://"):
        raise ValueError(f"base_url must be https:// (Tailscale serve HTTPS); got {base_url!r}")
    base = base_url.rstrip("/")
    rows = []
    # Newest first by date string (ISO dates sort lexicographically).
    for r in sorted(releases, key=lambda r: r.get("date", ""), reverse=True):
        manifest_url = base + "/" + str(r["manifest_path"]).lstrip("/")
        rows.append(ROW.format(
            title=html.escape(str(r.get("title", "NetRunner"))),
            version=html.escape(str(r["version"])),
            bundle_version=html.escape(str(r.get("bundle_version", ""))),
            date=html.escape(str(r.get("date", ""))),
            sha256=html.escape(str(r.get("sha256", ""))),
            link=html.escape(install_link(manifest_url), quote=True),
        ))
    return PAGE.format(rows="\n".join(rows), count=len(releases))


def main(argv=None):
    p = argparse.ArgumentParser(description="Generate the private OTA install portal index.html.")
    p.add_argument("--base-url", required=True, help="https Tailscale origin serving the portal, e.g. https://mac.tailXXXX.ts.net")
    p.add_argument("--releases", required=True, help="path to releases.json")
    p.add_argument("-o", "--out", required=True, help="output index.html path")
    a = p.parse_args(argv)
    with open(a.releases, "rb") as f:
        releases = json.load(f)
    if not isinstance(releases, list):
        raise ValueError("releases.json must be a JSON array")
    page = render(a.base_url, releases)
    with open(a.out, "w", encoding="utf-8") as f:
        f.write(page)
    print(a.out)


if __name__ == "__main__":
    main()
