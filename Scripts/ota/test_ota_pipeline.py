#!/usr/bin/env python3
"""Host tests for the OTA generators (no signing, no device, load-tolerant).

Verifies the deterministic software of the pipeline: the itms-services manifest is well-formed and
https-only, the portal lists releases with correct install links + checksums and escapes its inputs,
and the generators fail closed on non-HTTPS URLs. Run: python3 -I Scripts/ota/test_ota_pipeline.py
"""
import json
import os
import plistlib
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import make_manifest  # noqa: E402
import make_portal  # noqa: E402


class ManifestTests(unittest.TestCase):
    def test_well_formed_itms_manifest(self):
        m = make_manifest.build_manifest(
            ipa_url="https://mac.tailnet.ts.net/releases/1.0.0/NetRunner.ipa",
            bundle_id="com.coinclubquincy.netrunner", bundle_version="100", title="NetRunner")
        item = m["items"][0]
        self.assertEqual(item["metadata"]["bundle-identifier"], "com.coinclubquincy.netrunner")
        self.assertEqual(item["metadata"]["kind"], "software")
        pkg = [a for a in item["assets"] if a["kind"] == "software-package"]
        self.assertEqual(len(pkg), 1)
        self.assertTrue(pkg[0]["url"].startswith("https://"))

    def test_rejects_non_https_ipa_url(self):
        with self.assertRaises(ValueError):
            make_manifest.build_manifest(ipa_url="http://mac/NetRunner.ipa",
                                         bundle_id="x", bundle_version="1", title="t")

    def test_roundtrips_through_plist(self):
        m = make_manifest.build_manifest(
            ipa_url="https://h.ts.net/a.ipa", bundle_id="com.x", bundle_version="1", title="T")
        self.assertEqual(plistlib.loads(plistlib.dumps(m)), m)


class PortalTests(unittest.TestCase):
    def _releases(self):
        return [
            {"version": "1.0.0", "bundle_version": "100", "date": "2026-12-16T00:00:00Z",
             "sha256": "a" * 64, "manifest_path": "releases/1.0.0/manifest.plist", "title": "NetRunner"},
            {"version": "1.1.0", "bundle_version": "110", "date": "2026-12-17T00:00:00Z",
             "sha256": "b" * 64, "manifest_path": "releases/1.1.0/manifest.plist", "title": "NetRunner"},
        ]

    def test_install_link_points_at_manifest_over_https(self):
        html = make_portal.render("https://mac.tailnet.ts.net", self._releases())
        # The href is HTML-escaped (& -> &amp;) as valid markup; Safari decodes it on tap.
        self.assertIn(
            "itms-services://?action=download-manifest&amp;url=https%3A%2F%2Fmac.tailnet.ts.net%2Freleases%2F1.1.0%2Fmanifest.plist",
            html)
        # The install_link helper itself emits the unescaped itms-services URL.
        self.assertEqual(
            make_portal.install_link("https://mac.tailnet.ts.net/releases/1.1.0/manifest.plist"),
            "itms-services://?action=download-manifest&url=https%3A%2F%2Fmac.tailnet.ts.net%2Freleases%2F1.1.0%2Fmanifest.plist")
        self.assertIn("a" * 64, html)
        self.assertIn("b" * 64, html)

    def test_newest_release_listed_first(self):
        html = make_portal.render("https://h.ts.net", self._releases())
        self.assertLess(html.index("1.1.0"), html.index("1.0.0"))

    def test_rejects_non_https_base_url(self):
        with self.assertRaises(ValueError):
            make_portal.render("http://mac.tailnet.ts.net", self._releases())

    def test_escapes_release_values(self):
        rel = [{"version": "<script>", "bundle_version": "1", "date": "2026-12-17T00:00:00Z",
                "sha256": "c" * 64, "manifest_path": "releases/x/manifest.plist", "title": "N"}]
        html = make_portal.render("https://h.ts.net", rel)
        self.assertNotIn("<script>", html)
        self.assertIn("&lt;script&gt;", html)

    def test_portal_reads_releases_json_file(self):
        with tempfile.TemporaryDirectory() as d:
            rels = os.path.join(d, "releases.json")
            out = os.path.join(d, "index.html")
            with open(rels, "w") as f:
                json.dump(self._releases(), f)
            make_portal.main(["--base-url", "https://h.ts.net", "--releases", rels, "-o", out])
            with open(out) as f:
                self.assertIn("NetRunner", f.read())


if __name__ == "__main__":
    unittest.main(verbosity=2)
