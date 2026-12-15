"""Receive one batch of attachments in an existing terminal session."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile


def receive(root, stream):
    # Never create a session. A panel close can race an upload.
    if root.is_symlink() or not root.is_dir() or not (root / "generation").is_file():
        raise ValueError("Session unavailable")
    images = json.loads(stream.readline(4096))
    if not isinstance(images, list) or not 1 <= len(images) <= 16:
        raise ValueError("Invalid image count")
    folder = Path(tempfile.mkdtemp(prefix="paste-", dir=str(root)))
    paths = []
    try:
        remaining = 32 * 1024 * 1024
        for index, item in enumerate(images, 1):
            size, ext = item["size"], item["ext"]
            if type(size) is not int or not 0 < size <= remaining or not isinstance(ext, str) or not re.fullmatch(r"[a-z0-9]{1,12}", ext):
                raise ValueError("Invalid image")
            remaining -= size
            path = folder / f"{index}.{ext}"
            digest = hashlib.sha256()
            with path.open("xb") as output:
                while size:
                    block = stream.read(min(size, 128 * 1024))
                    if not block:
                        raise ValueError("Incomplete image")
                    digest.update(block)
                    output.write(block)
                    size -= len(block)
            if digest.hexdigest() != item["sha256"]:
                raise ValueError("Image checksum mismatch")
            paths.append(str(path))
        if stream.read(1):
            raise ValueError("Unexpected extra data")
        return paths
    except BaseException:
        shutil.rmtree(folder, ignore_errors=True)
        raise


if __name__ == "__main__":
    os.umask(0o077)
    print(json.dumps(receive(Path(os.environ["YAM_DIR"]), sys.stdin.buffer)))
