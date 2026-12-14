"""Per-pane event delivery between the agent CLI and the attached Mac."""
import fcntl
import json
import os
from pathlib import Path
import select
import stat
import sys
import time
import uuid

from recovery import atomic


class Controls:
    def __init__(self, root: Path):
        self.root = root
        self.wake = root / "wake"
        self.pending = bytearray()

    def _pipe(self, mode):
        # The private FIFO is only a wakeup. Event files still work on a
        # filesystem without named pipes or when no observer is running.
        flags = mode | os.O_NONBLOCK | os.O_NOFOLLOW
        fd = os.open(self.wake, flags)
        if not stat.S_ISFIFO(os.fstat(fd).st_mode):
            os.close(fd)
            raise OSError("Not a notification pipe")
        return fd

    def enqueue(self, args):
        event = self.root / ("event-%020d-%s" % (time.time_ns(), uuid.uuid4().hex))
        atomic(event, json.dumps(args))
        try:
            with os.fdopen(self._pipe(os.O_WRONLY), "wb", buffering=0) as pipe:
                pipe.write(b".")
        except OSError:
            pass
        return event

    def request(self, args):
        token = str(uuid.uuid4())
        reply = self.root / ("reply-" + token)
        inspect = args == ["inspect"]
        # The lock belongs to this process. A timeout or abrupt exit must
        # never cause an abandoned command to run on the next Mac launch.
        with reply.open("x+b") as stream:
            fcntl.flock(stream, fcntl.LOCK_EX)
            event = self.enqueue(["_inspect", token] if inspect else ["_request", token, *args])
            try:
                deadline = time.monotonic() + 15
                while time.monotonic() < deadline:
                    stream.seek(0)
                    line = stream.readline()
                    if line.endswith(b"\n"):
                        data = json.loads(line)
                        if "error" in data:
                            sys.exit(data["error"])
                        if args[0] in ("screenshot", "control"):
                            return data
                        print(json.dumps(data) if inspect else data["pane"])
                        return
                    time.sleep(0.05)
                if not event.exists():
                    sys.exit("YAM did not confirm this request. Check yam inspect before retrying.")
                sys.exit("YAM is offline. Reconnect the pane and retry.")
            finally:
                event.unlink(missing_ok=True)
                reply.unlink(missing_ok=True)

    def _waiting(self, token):
        path = self.root / ("reply-" + str(uuid.UUID(token)))
        try:
            with path.open("r+b") as stream:
                fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return True
        except FileNotFoundError:
            return False
        path.unlink(missing_ok=True)
        return False

    def _forward(self):
        for event in sorted(self.root.glob("event-*-*")):
            try:
                args = json.loads(event.read_text())
                if not isinstance(args, list) or not args or not all(isinstance(a, str) for a in args):
                    raise ValueError("Invalid event")
                if args[0] in ("_request", "_inspect") and not self._waiting(args[1]):
                    event.unlink(missing_ok=True)
                    continue
            except FileNotFoundError:
                continue  # The caller timed out after the directory listing.
            except (ValueError, IndexError):
                event.unlink(missing_ok=True)
                continue
            print(json.dumps(args), flush=True)
            event.unlink(missing_ok=True)

    def _receive(self, chunk):
        # select() watches the OS pipe, not Python's readline buffer. Drain
        # every complete record and carry a partial one to the next read.
        self.pending.extend(chunk)
        while (end := self.pending.find(b"\n")) != -1:
            token, data = json.loads(self.pending[:end])
            del self.pending[:end + 1]
            if not self._waiting(token):
                continue
            path = self.root / ("reply-" + str(uuid.UUID(token)))
            try:
                with path.open("r+b") as stream:
                    stream.write(json.dumps(data).encode() + b"\n")
            except FileNotFoundError:
                pass  # A late response must not recreate a cancelled request.

    def samples(self, generation, interval=1.2):
        """Yield on the tmux sampling schedule. Service commands between ticks."""
        try:
            if not self.wake.exists():
                os.mkfifo(self.wake, 0o600)
            wake = self._pipe(os.O_RDWR)
        except OSError:
            wake = None
        inputs = [sys.stdin] if wake is None else [sys.stdin, wake]
        parent = os.getppid()
        deadline = 0
        try:
            while parent != 1 and os.getppid() == parent:
                if (self.root / "generation").read_text() != generation:
                    return
                if time.monotonic() >= deadline:
                    yield
                    deadline = time.monotonic() + interval
                self._forward()
                ready = select.select(inputs, [], [], max(0, deadline - time.monotonic()))[0]
                if sys.stdin in ready:
                    chunk = os.read(sys.stdin.fileno(), 65536)
                    if not chunk:
                        return
                    self._receive(chunk)
                if wake in ready:
                    os.read(wake, 65536)
        finally:
            if wake is not None:
                os.close(wake)
