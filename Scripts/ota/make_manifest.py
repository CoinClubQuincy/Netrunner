#!/usr/bin/env python3
"""Generate an itms-services OTA manifest.plist for a signed NetRunner IPA.

The manifest is what iOS fetches when the owner taps an
`itms-services://?action=download-manifest&url=<https manifest url>` link in Safari. Every URL must
be https:// — iOS refuses an OTA install over plain http. In this pipeline the https host is the
owner's private Tailscale node (MagicDNS `*.ts.net`), never a public address.

Pure stdlib so it runs under `python3 -I`. This does no signing; it only describes an IPA the owner
has already archived, exported and signed with their own Apple identity.
"""
import argparse
import plistlib


def build_manifest(*, ipa_url, bundle_id, bundle_version, title,
                   display_image_url=None, full_size_image_url=None):
    for name, url in (("ipa_url", ipa_url),
                      ("display_image_url", display_image_url),
                      ("full_size_image_url", full_size_image_url)):
        if url is not None and not url.startswith("https://"):
            raise ValueError(f"{name} must be https:// for an OTA install (got {url!r})")
    assets = [{"kind": "software-package", "url": ipa_url}]
    if display_image_url:
        assets.append({"kind": "display-image", "url": display_image_url})
    if full_size_image_url:
        assets.append({"kind": "full-size-image", "url": full_size_image_url})
    return {"items": [{
        "assets": assets,
        "metadata": {
            "bundle-identifier": bundle_id,
            "bundle-version": bundle_version,
            "kind": "software",
            "title": title,
        },
    }]}


def main(argv=None):
    p = argparse.ArgumentParser(description="Generate an itms-services OTA manifest.plist.")
    p.add_argument("--ipa-url", required=True, help="https URL where the .ipa will be served (Tailscale)")
    p.add_argument("--bundle-id", required=True, help="e.g. com.coinclubquincy.netrunner")
    p.add_argument("--bundle-version", required=True, help="CFBundleVersion / short version string")
    p.add_argument("--title", required=True, help="Display name shown during install")
    p.add_argument("--display-image-url", help="optional 57x57 PNG https URL")
    p.add_argument("--full-size-image-url", help="optional 512x512 PNG https URL")
    p.add_argument("-o", "--out", required=True, help="output manifest.plist path")
    a = p.parse_args(argv)
    manifest = build_manifest(ipa_url=a.ipa_url, bundle_id=a.bundle_id,
                              bundle_version=a.bundle_version, title=a.title,
                              display_image_url=a.display_image_url,
                              full_size_image_url=a.full_size_image_url)
    with open(a.out, "wb") as f:
        plistlib.dump(manifest, f)
    print(a.out)


if __name__ == "__main__":
    main()
