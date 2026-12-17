"""YAM's project service. Runs on the machine that owns the files."""
import base64
import hashlib
import json
import os
from pathlib import Path
import selectors
import stat
import shutil
import subprocess
import sys
import tempfile
import time

MAX_FILE = 2 * 1024 * 1024
MAX_PATCH = 4 * 1024 * 1024
SKIP = {".git", ".build", ".venv", "__pycache__", "node_modules", "target", "dist", "build"}


def digest(data):
    return hashlib.sha256(data).hexdigest()


def member(root, path):
    relative = Path(path)
    if relative.is_absolute() or ".." in relative.parts or ".git" in relative.parts:
        raise ValueError("Choose a path inside this project.")
    result = root.joinpath(relative)
    if result.resolve(strict=True) != result or result.is_symlink():
        raise ValueError("Open the original file instead of a symbolic link.")
    return result


def read(path):
    if not path.is_file():
        raise ValueError("Select a regular file.")
    with path.open("rb") as stream:
        data = stream.read(MAX_FILE + 1)
    if len(data) > MAX_FILE:
        raise ValueError("This file exceeds the 2 MiB editor limit. Open it in a terminal.")
    if b"\0" in data:
        raise ValueError("Binary file. Use an application that supports this format.")
    return data


def revision(path):
    info = path.stat()
    return f"{info.st_dev}:{info.st_ino}:{info.st_size}:{info.st_mtime_ns}:{info.st_ctime_ns}"


def media(path, request):
    if not path.is_file():
        raise ValueError("Choose a regular file to preview.")
    stamp = revision(path)
    size = path.stat().st_size
    if "offset" not in request:
        return dict(mediaPath=str(path), size=size, revision=stamp)
    offset = int(request["offset"])
    if not 0 <= offset < size or stamp != request.get("revision"):
        raise ValueError("The file changed. Reload the preview.")
    with path.open("rb") as stream:
        stream.seek(offset)
        data = stream.read(768 * 1024)
    if not data or revision(path) != stamp:
        raise ValueError("The file changed. Reload the preview.")
    return dict(chunk=base64.b64encode(data).decode("ascii"))


def document(path, request):
    stamp = revision(path)
    if request["op"] == "read" and request.get("revision") == stamp:
        return dict(revision=stamp)
    current = read(path)
    if request["op"] == "read":
        return dict(text=current.decode("utf-8"), hash=digest(current), revision=stamp)
    data = request["text"].encode("utf-8")
    if len(data) > MAX_FILE or b"\0" in data:
        raise ValueError("Save requires UTF-8 text up to 2 MiB.")
    original = path.stat()
    if original.st_nlink != 1 or not os.access(path, os.W_OK):
        raise ValueError("This file is read-only or has hard links. Save a copy in your terminal.")
    if digest(current) != request["hash"]:
        raise ValueError("This file changed on disk. Copy your edits or compare them before reloading.")
    temp = tempfile.NamedTemporaryFile(dir=path.parent, prefix=".yam-", delete=False)
    try:
        with temp:
            temp.write(data)
            os.fchmod(temp.fileno(), stat.S_IMODE(original.st_mode) & 0o777)
            temp.flush()
            os.fsync(temp.fileno())
        if path.is_symlink() or path.stat() != original or read(path) != current:
            raise ValueError("The file changed during save. Your edits are still open.")
        os.replace(temp.name, path)
    finally:
        if os.path.exists(temp.name):
            os.unlink(temp.name)
    return dict(hash=digest(data))


def entries(root, directory):
    items = []
    with os.scandir(directory) as listing:
        for entry in listing:
            if entry.name == ".git" or entry.is_symlink():
                continue
            folder = entry.is_dir(follow_symlinks=False)
            if folder or entry.is_file(follow_symlinks=False):
                items.append(dict(path=str(Path(entry.path).relative_to(root)), folder=folder))
    items.sort(key=lambda item: (not item["folder"], item["path"].casefold()))
    return items


def search(root, query, contents):
    needle = query.casefold()
    if not needle:
        return dict(items=[])
    deadline = time.monotonic() + 4
    items, pending = [], [root]
    while pending:
        try:
            listing = entries(root, pending.pop())
        except OSError:
            continue
        for item in listing:
            path = item["path"]
            if len(items) >= 200 or time.monotonic() > deadline:
                return dict(items=items[:200], partial=True)
            if item["folder"]:
                if Path(path).name not in SKIP:
                    pending.append(root / path)
            elif not contents:
                if needle in path.casefold():
                    items.append(item)
            else:
                try:
                    file = root / path
                    if file.stat().st_size > MAX_FILE:
                        continue
                    for number, line in enumerate(read(file).decode("utf-8").splitlines(), 1):
                        if needle in line.casefold():
                            items.append(dict(path=path, line=number, snippet=line.strip()[:150]))
                            if len(items) == 200:
                                return dict(items=items, partial=True)
                except (OSError, ValueError):
                    continue
    return dict(items=items)


class OutsideRepository(ValueError):
    pass


def git(root, *args, no_index=False):
    cmd = ["git", "--no-pager", "--literal-pathspecs", "-c", "core.fsmonitor=false", *args]
    with subprocess.Popen(cmd, cwd=root, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, env=dict(os.environ, GIT_OPTIONAL_LOCKS="0", LC_MESSAGES="C")) as child:
        deadline = time.monotonic() + 12
        output, error = bytearray(), bytearray()
        try:
            with selectors.DefaultSelector() as pipes:
                pipes.register(child.stdout, selectors.EVENT_READ, output)
                pipes.register(child.stderr, selectors.EVENT_READ, error)
                while pipes.get_map():
                    if time.monotonic() >= deadline:
                        raise ValueError("Git timed out. Refresh Changes to try again.")
                    for key, _ in pipes.select(deadline - time.monotonic()):
                        chunk = os.read(key.fd, 65536)
                        if not chunk:
                            pipes.unregister(key.fd)
                        key.data.extend(chunk)
                        if len(key.data) > MAX_PATCH:
                            raise ValueError("Git output exceeds 4 MiB. Inspect this change in your terminal.")
            child.wait(timeout=max(0, deadline - time.monotonic()))
            if child.returncode and not (no_index and child.returncode == 1 and output):
                if b"not a git repository" in error:
                    raise OutsideRepository("Choose a Git repository to view changes.")
                message = error.decode(errors="replace").strip()
                if message.startswith("fatal: "):
                    message = message[7:]
                raise ValueError(message[:500] or "Git command failed.")
            return bytes(output)
        finally:
            if child.poll() is None:
                child.kill()


def changes(root):
    status = git(root, "status", "--porcelain=v1", "-z", "--untracked-files=all", "--renames")
    items = []
    records = iter(status.decode("utf-8").split("\0"))
    for record in records:
        if not record:
            continue
        xy, path = record[:2], record[3:]
        if xy == "??":
            items.append(dict(path=path, layer="New", code="A"))
            continue
        if xy in {"DD", "AU", "UD", "UA", "DU", "AA", "UU"}:
            items.append(dict(path=path, layer="Conflicts", code="U"))
            continue
        for code, layer in zip(xy, ("Staged", "Unstaged")):
            if code != " ":
                old = next(records) if code in "RC" else None
                items.append(dict(path=path, layer=layer, code=code, old=old))
    return items


def review(root, request):
    repo = Path(git(root, "rev-parse", "--show-toplevel").decode().rstrip("\n"))
    if request["op"] == "root":
        return dict(repo=str(repo))
    items = changes(repo)
    if request["op"] == "changes":
        return dict(items=items, repo=str(repo))
    item = next((i for i in items if (i["path"], i["layer"]) == (request["path"], request["layer"])), None)
    if not item:
        raise ValueError("This change moved or was removed. Refresh Changes.")
    # The viewed key always represents the original patch. Recheck it if
    # Git produced an alternate rendering while an editor could be saving.
    patch = diff(repo, item)
    if request.get("digest") == "only":
        return dict(hash=digest(patch))
    rendered = patch
    extended = request.get("context") == "30"
    ignore = request.get("whitespace") == "hide"
    if extended or ignore:
        rendered = diff(repo, item, extended, ignore)
        if patch != diff(repo, item):
            raise ValueError("The file changed during review. Refresh Changes.")
    return dict(text=rendered.decode("utf-8", errors="replace"), hash=digest(patch))


def diff(repo, item, extended=False, ignore=False):
    flags = ["diff", "--no-ext-diff", "--no-textconv", "--no-color", "--no-relative",
             "--src-prefix=a/", "--dst-prefix=b/", "--full-index", "--unified=30" if extended else "--unified=3"]
    if ignore:
        flags.append("--ignore-all-space")
    if item["layer"] == "New":
        source = repo / item["path"]
        if source.is_symlink():
            # --no-index treats a link to a directory as a request to compare
            # files within it. Only the link target itself belongs in Git.
            patch = b"New symbolic link (120000)\n" + os.fsencode(os.readlink(source))
        elif source.is_file():
            patch = git(repo, *flags, "--no-index", "--", "/dev/null", item["path"], no_index=True)
        else:
            raise ValueError("Open this embedded repository in its own project.")
    else:
        if item["layer"] == "Staged":
            flags.append("--cached")
        paths = [item["old"], item["path"]] if item.get("old") else [item["path"]]
        patch = git(repo, *flags, "--find-renames", "--", *paths)
    return patch


def handle(root, request):
    op = request["op"]
    if op == "scrollback":
        # -J rejoins soft wraps. -e retains terminal colors and attributes.
        # Capture from the session owned by this worker, never a client ID.
        tmux = ["tmux", "-L", "yam-" + os.environ["YAM_PANE"]]
        result = subprocess.run([*tmux, "capture-pane", "-pJe", "-S", "-500", "-t", "main"],
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=2, check=True)
        lines = result.stdout.rstrip(b" \n").split(b"\n")
        out = []
        left = 32 * 1024
        for line in reversed(lines):
            line = line.rstrip(b" ")
            if len(line) + 1 > left:
                if not out:
                    out.append(line[-left:])
                break
            out.append(line)
            left -= len(line) + 1
        return dict(text=b"\n".join(reversed(out)).decode("utf-8", "replace"))
    if op == "agents":
        return dict(agents=[key for key in ("codex", "claude", "pi") if shutil.which(key)])
    if op in ("root", "changes", "patch"):
        return review(root, request)
    if op in ("search", "find"):
        return search(root, request["query"], op == "find")
    path = member(root, request.get("path", ""))
    if op == "folders":
        # Batch directory stat calls into one SSH round trip. A removal
        # invalidates the parent listing, including atomic file replacements.
        stamps = json.loads(request["revisions"])
        if not isinstance(stamps, dict) or len(stamps) > 256:
            raise ValueError("Too many folders to monitor.")
        changed = {}
        for name, old in stamps.items():
            if not isinstance(name, str):
                raise ValueError("Invalid folder.")
            try:
                folder = member(root, name)
                stamp = revision(folder)
                if stamp != old:
                    changed[name] = dict(revision=stamp, items=entries(root, folder))
            except (OSError, ValueError):
                changed[name] = {}
        return dict(folders=changed)
    if op == "media":
        return media(path, request)
    if op == "files":
        return dict(revision=revision(path), items=entries(root, path))
    if op in ("read", "save"):
        return document(path, request)
    raise ValueError("Unknown project action.")


if __name__ == "__main__":
    for line in sys.stdin:
        try:
            directory = Path(sys.argv[1]).expanduser().resolve(strict=True)
            reply = handle(directory, json.loads(line))
        except OutsideRepository as error:
            reply = dict(outsideRepository=True, error=str(error))
        except (ValueError, KeyError, OSError, subprocess.SubprocessError, RuntimeError) as error:
            reply = dict(error=str(error))
        print(json.dumps(reply), flush=True)
