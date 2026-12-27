import unittest
from pathlib import Path
from tempfile import TemporaryDirectory

from build_version import marketing_version
from generate_source import build_source


class VersionTests(unittest.TestCase):
    def test_release_lines(self):
        branch = "refs/heads/main"
        self.assertEqual(marketing_version("0.9.0", branch, None), "0.9.0")
        self.assertEqual(marketing_version("0.9.0", branch, "87"), "0.9.87")
        self.assertEqual(marketing_version("0.9.0", "refs/tags/v1.2.3", "88"), "1.2.3")
        tags = ["v0.9.1", "v1.2.3", "nightly", "v2.0.0-beta"]
        self.assertEqual(marketing_version("0.9.0", branch, "89", tags), "1.2.92")
        with self.assertRaises(ValueError):
            marketing_version("0.9.0", "refs/tags/v1.0-rc", "90")

    def test_installers_agree_even_if_older_run_finishes_last(self):
        with TemporaryDirectory() as folder:
            feed = None
            for run in ("88", "87", "87"):
                version = marketing_version("0.9.0", "refs/heads/main", run)
                ipa = Path(folder, f"Tuba-{version}-{run}-unsigned.ipa")
                ipa.write_bytes(run.encode())
                feed, _, _ = build_source(
                    repo="pdmIV/Tuba", tag="nightly", ipa_path=ipa, sha256_hex="0" * 64,
                    metadata=dict(name="Tuba", bundle_id="io.github.pdmiv.Tuba",
                                  version=version, build_version=run, min_os="26.0"),
                    existing_source=feed, run_number=run, sha="a" * 40, commit_message="",
                    run_url="", keep=3, date_iso="2026-12-27T12:00:00Z"
                )
            app = feed["apps"][0]
            self.assertEqual([v["version"] for v in app["versions"]], ["0.9.88", "0.9.87"])
            self.assertEqual(app["version"], "0.9.88")
            self.assertEqual(app["downloadURL"], app["versions"][0]["downloadURL"])
            self.assertEqual(app["versions"][0]["buildNumber"], "88")


if __name__ == "__main__":
    unittest.main()
