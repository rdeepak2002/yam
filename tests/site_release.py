"""Offline release selection, integrity and page rendering regression tests."""
import hashlib
from pathlib import Path
import sys
import unittest
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts/pages"))
from release import latest, verify, render, version_assets


DATA = b"Sample disk image"


def sample(version, draft=False):
    name = f"YAM-{version}-arm64.dmg"
    return dict(tag_name="v" + version, draft=draft, prerelease=True,
                assets=[dict(name=name, state="uploaded", size=len(DATA),
                             digest="sha256:" + hashlib.sha256(DATA).hexdigest()),
                        dict(name=name + ".sha256", state="uploaded")])


class Website(unittest.TestCase):
    def test_newest_published_preview(self):
        releases = [sample("1.1.8"), sample("1.1.12"), sample("2.1.0", draft=True),
                    sample("1.1.13-test"), sample("1.1.11"), sample("../malformed")]
        p = latest(releases)
        self.assertEqual(p.version, "1.1.12")
        self.assertEqual(p.url, "https://github.com/rdeepak2002/yam-site/releases/download/"
                                 "v1.1.12/YAM-1.1.12-arm64.dmg")
        page = (ROOT / "docs/index.html").read_text()
        result = render(page, p)
        self.assertIn(f'href="{p.url}"', result)
        self.assertIn(f'href="{p.url}.sha256"', result)
        self.assertIn("Version 1.1.12 for Apple silicon", result)
        self.assertIn("Download for Mac · 1 MB", result)
        self.assertEqual(render(result, p), result)
        for invalid in (page.replace(".dmg.sha256", ".txt"), page + page):
            with self.assertRaises(ValueError):
                render(invalid, p)

    def test_screenshot_cache_follows_both_appearances(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "gallery").mkdir()
            (root / "site.js").write_bytes(b"app")
            (root / "gallery/review-light.png").write_bytes(b"light")
            dark = root / "gallery/review-dark.png"
            dark.write_bytes(b"dark")
            page = '<img src="gallery/review-light.png"><script src="site.js"></script>'
            first = version_assets(page, root)
            self.assertIn("site.js?v=", first)
            self.assertEqual(version_assets(first, root), first)
            dark.write_bytes(b"new dark")
            self.assertNotEqual(version_assets(first, root), first)

    def test_missing_or_partial_release_stops_publication(self):
        with self.assertRaises(ValueError):
            latest([])
        for key, value in (("digest", None), ("size", 0), ("state", "new")):
            release = sample("1.0.1")
            release["assets"][0][key] = value
            with self.assertRaises(ValueError):
                latest([sample("1.0.0"), release])
        release = sample("1.0.2")
        release["assets"].pop()
        with self.assertRaises(ValueError):
            latest([release])

    def test_checksum_and_image_must_agree_with_github(self):
        p = latest([sample("0.2.0")])
        checksum = f"{p.sha256}  {p.filename}\n".encode()
        responses = {p.url: DATA, p.url + ".sha256": checksum}
        verify(p, responses.__getitem__)
        for url, data in ((p.url, DATA[:-1]), (p.url, DATA.upper()),
                          (p.url + ".sha256", checksum.replace(b"YAM", b"BAD"))):
            with self.assertRaises(ValueError):
                verify(p, {**responses, url: data}.__getitem__)


if __name__ == "__main__":
    unittest.main()
