"""Resolve and verify the public Mac preview before changing site HTML."""
from dataclasses import dataclass
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

REPO = "rdeepak2002/yam-site"
BASE = f"https://github.com/{REPO}/releases/download"
VERSION = r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}"


@dataclass(frozen=True)
class Preview:
    version: str
    size: int
    sha256: str

    @property
    def filename(self):
        return f"YAM-{self.version}-arm64.dmg"

    @property
    def url(self):
        return f"{BASE}/v{self.version}/{self.filename}"


def latest(releases):
    tags = {r["tag_name"][1:]: r for r in releases if not r["draft"]
            and re.fullmatch("v" + VERSION, r["tag_name"])}
    if not tags:
        raise ValueError("No published Mac release")
    version = max(tags, key=lambda v: tuple(map(int, v.split("."))))
    name = f"YAM-{version}-arm64.dmg"
    files = {a["name"]: a for a in tags[version]["assets"] if a["state"] == "uploaded"}
    dmg = files.get(name)
    if not dmg or name + ".sha256" not in files or dmg["size"] <= 0:
        raise ValueError(f"Incomplete release v{version}")
    digest = dmg.get("digest") or ""
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
        raise ValueError("Missing GitHub SHA-256")
    return Preview(version, dmg["size"], digest.split(":")[1])


def fetch(url):
    return subprocess.check_output(["curl", "--fail", "--silent", "--show-error", "--location",
                                    "--proto", "=https", "--retry", "4", "--retry-all-errors",
                                    "--max-time", "120", url])


def verify(preview, download=fetch):
    expected = f"{preview.sha256}  {preview.filename}\n".encode()
    if download(preview.url + ".sha256") != expected:
        raise ValueError("Checksum file differs from release metadata")
    data = download(preview.url)
    if len(data) != preview.size or hashlib.sha256(data).hexdigest() != preview.sha256:
        raise ValueError("Downloaded disk image differs from release metadata")


def render(page, preview):
    def replace(pattern, value):
        nonlocal page
        page, count = re.subn(pattern, lambda _: value, page)
        if count != 1:
            raise ValueError(f"Expected one match for {pattern}, found {count}")

    replace(f"Version {VERSION} for Apple silicon", f"Version {preview.version} for Apple silicon")
    replace(r"Download for Mac · [0-9]+ MB ↓", f"Download for Mac · {max(1, round(preview.size / 1e6))} MB ↓")
    asset = re.escape(BASE) + rf"/v{VERSION}/YAM-{VERSION}-arm64\.dmg"
    for suffix in ("", ".sha256"):
        replace(asset + re.escape(suffix) + '(?=")', preview.url + suffix)
    return page


def version_assets(page, root):
    """Expire both appearances together when either screenshot changes."""
    def screenshot(match):
        name = match["name"]
        key = hashlib.sha256()
        for mode in ("light", "dark"):
            key.update((root / "gallery" / f"{name}-{mode}.png").read_bytes())
        return f'src="gallery/{name}-light.png?v={key.hexdigest()[:12]}"'

    page = re.sub(r'src="gallery/(?P<name>[a-z-]+)-light\.png(?:\?v=[\w-]+)?"', screenshot, page)
    script = hashlib.sha256((root / "site.js").read_bytes()).hexdigest()[:12]
    return re.sub(r'src="site\.js(?:\?v=[\w-]+)?"', f'src="site.js?v={script}"', page)


def main(index):
    data = subprocess.check_output(["gh", "api", "--paginate", "--slurp",
                                    f"repos/{REPO}/releases?per_page=100"])
    preview = latest(r for page in json.loads(data) for r in page)
    verify(preview)
    page = render(index.read_text(), preview)
    index.write_text(version_assets(page, index.parent))
    print(f"Verified {preview.filename}  {preview.size} bytes  {preview.sha256}")


if __name__ == "__main__":
    main(Path(sys.argv[1]))
