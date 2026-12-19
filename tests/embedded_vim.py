"""Exercise the real in-memory editor backend with the GUI's JSON protocol."""
import json
from pathlib import Path
import select
import subprocess


ticket = 0


def drive(*keys, **initial):
    global ticket
    for key in keys:
        ticket += 1
        line = dict(key=key, rows=20, columns=80, **initial)
        initial.clear()
        print(json.dumps(line), file=process.stdin, flush=True)
        assert select.select([process.stdout], [], [], 3)[0], key
        reply = json.loads(process.stdout.readline())
        assert reply["ticket"] == ticket, reply
        assert "failure" not in reply, reply
    return reply


with subprocess.Popen(["nvim", "-u", "NONE", "-i", "NONE", "-n", "--headless",
                       "-c", "luafile editor.lua"], cwd=Path(__file__).resolve().parents[1] / "runtime",
                      stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as process:
    try:
        assert drive("x", text="a\r\nb\n", row=1, column=0)["text"] == "\r\nb\n"
        body = "one two three\n" * 60
        assert drive("<C-d>", text=body, row=1, column=0)["cursor"] == 140
        assert drive("<C-u>")["cursor"] == 0
        assert drive("w", "d", "i", "w")["text"] == body.replace("two", "", 1)
        assert drive("u")["text"] == body
        assert drive("v", "e")["anchor"] == 4
        visual = drive("j")
        assert visual["cursor"] > visual["anchor"]
        swapped = drive("o")
        assert (swapped["anchor"], swapped["cursor"]) == (visual["cursor"], visual["anchor"])
        assert drive("<Esc>", ":", "w", "q")["prompt"] == ":wq"
        assert drive("<CR>")["action"] == "writeQuit"
        assert drive(":", "!", "x", "<CR>")["action"] == "unsupported"
        assert drive("l", text="🎧mix\r\nstereo\r\n", row=1, column=0)["cursor"] == 4
        assert drive("x")["text"] == "🎧ix\r\nstereo\r\n"
        assert drive("0", "j")["cursor"] == 8
        assert drive(":", "w", "<CR>")["action"] == "save"
        assert drive(*":NERDTreeFocus", "<CR>")["action"] == "focusFiles"
        assert drive(*":NERDTreeToggle", "<CR>")["action"] == "files"

        assert drive("f", "r")["cursor"] == 11
        assert drive("Z", "Z")["action"] == "writeQuit"
        for keys in (":q", ":q!", ":quit"):
            assert drive(*keys, "<CR>")["action"] == "quit"
        assert drive("Z", "Q")["action"] == "quit"
    finally:
        process.stdin.close()
        try:
            process.wait(timeout=2)
        except subprocess.TimeoutExpired:
            process.kill()
            raise
    assert process.returncode == 0
print("Neovim paging, text objects, visual selection, Unicode, CRLF and host commands passed")
