"""Exercise YAM through a PTY, using only a disposable pane and work directory."""
import argparse
import json
import os
from pathlib import Path
import shlex
import shutil
import signal
import tempfile
import time

from sessions import attached, cli, run, server, wait_for


def exercise(temp, host, user_init):
    os.environ.update(YAM_HOME=temp, YAM_CWD=temp, TERM="xterm-256color")
    os.environ.pop("YAM_PANE", None)
    with server():
        pane = cli("tab", "shell", *(["--ssh", host] if host else []))
    folder = ".yam-session-" + pane
    root = Path(folder) if host else Path.home() / folder
    tmux = ["tmux", "-L", "yam-" + pane]

    def machine(*args):
        if host:
            return run("ssh", "-oBatchMode=yes", "--", host, shlex.join(map(str, args)), check=False)
        return run(*args, check=False)

    def read(name):
        return machine("cat", root / name).stdout

    def send(text):
        cli("send", pane, text, "--enter")

    def end():
        assert machine(*tmux, "kill-server").returncode == 0
        wait_for(lambda: machine(*tmux, "has-session").returncode != 0, "termination")

    def checkpoint():
        return json.loads(read("nvim.json") or "{}")

    try:
        with server(), attached(pane, None):
            wait_for(lambda: machine(*tmux, "display-message", "-pt", "main", "#{pane_current_command}")
                     .stdout.strip() in ("bash", "zsh"), "interactive shell")
            send('printf "\\033[32moutput-%s\\033[0m\\n" restored; echo once >> "$YAM_DIR/count"')
            wait_for(lambda: "output-restored" in read("scrollback"), "scrollback checkpoint")
            wait_for(lambda: "YAM_DIR/count" in read("history"), "command history")
            assert "\033[32m" in read("scrollback")
            print("Saved color output and history", flush=True)
        end()
        with server(), attached(pane, b"Restored output"):
            send("history | grep -F 'YAM_DIR/count' > \"$YAM_DIR/recall\"")
            wait_for(lambda: "printf" in read("recall"), "shell history recall")
            assert read("count") == "once\n"
            assert "output-restored" in cli("capture", pane)
            print("Restored history and output without replaying commands", flush=True)
            if not host and shutil.which("nvim"):
                original = Path(temp, "a file.txt")
                original.write_text("one\ntwo\nthree\n")
                Path(temp, "second").write_text("second\n")
                send("nvim " + ("" if user_init else "-u NONE ") + "-i NONE 'a file.txt'")
                wait_for(lambda: checkpoint().get("pid"), "Neovim checkpoint")
                send(":call setline(2, 'unsaved changes') | vsplit second | tabnew | call setline(1, 'scratch')")
                send(":tabfirst | wincmd l | call cursor(2, 5)")
                wait_for(lambda: "unsaved changes" in read("nvim.json") and len(checkpoint()["tabs"]) == 2,
                         "unsaved buffers and tabs")
                time.sleep(0.7)
                prior = checkpoint()
                assert prior["tabs"][0]["kind"] == "row"
                assert prior["tabs"][0]["children"][1]["active"]
                print("Saved Neovim tabs and unsaved edits", flush=True)
            else:
                # A shell may still flush history after tmux acknowledges kill-server.
                send("trap 'sleep 0.15; mkdir -p \"$YAM_DIR\"; echo saved >> \"$YAM_DIR/history\"; exit' HUP")
                send("echo ready > \"$YAM_DIR/closing\"")
                wait_for(lambda: read("closing").strip() == "ready", "exit hook")
                cli("close", pane)
                wait_for(lambda: machine("test", "!", "-e", root).returncode == 0, "pane cleanup")
                time.sleep(0.3)
                assert machine("test", "!", "-e", root).returncode == 0, "late history write"
                return
        with server(), attached(pane, None):
            send(":call writefile([string(getpid())], $YAM_DIR .. '/live')")
            wait_for(lambda: read("live").strip() == str(prior["pid"]), "same live editor")
            print("Reattached to exact live Neovim PID", flush=True)
        # Simulate total process loss without rebooting the workstation.
        pid = prior["pid"]
        assert "nvim" in run("ps", "-p", str(pid), "-o", "comm=").stdout
        os.kill(pid, signal.SIGKILL)
        end()
        with server(), attached(pane, None):
            try:
                wait_for(lambda: checkpoint().get("pid") not in (None, pid), "recreated editor", 6)
            except AssertionError:
                print(cli("capture", pane)[-360:])
                raise
            send(":call writefile([string(tabpagenr('$')), string(len(winlayout()[1])), getline(2), string(&modified),"
                 " string(line('.')), string(col('.'))], $YAM_DIR .. '/check')")
            wait_for(lambda: read("check"), "restored editor response")
            actual = read("check").splitlines()
            assert actual == ["2", "2", "unsaved changes", "1", "2", "5"], actual
            assert original.read_text() == "one\ntwo\nthree\n"
            send(":tabnext | call writefile([getline(1)], $YAM_DIR .. '/scratch')")
            wait_for(lambda: read("scratch").strip() == "scratch", "scratch buffer")
            print("Cold restored files, split, tabs, unsaved text, active cursor and scratch", flush=True)
            send(":tabfirst")
            wait_for(lambda: checkpoint()["active"] == 1, "first tab checkpoint")
            time.sleep(0.5)
            pid = checkpoint()["pid"]
        assert "nvim" in run("ps", "-p", str(pid), "-o", "comm=").stdout
        os.kill(pid, signal.SIGKILL)
        end()
        original.write_text("external change\n")
        with server(), attached(pane, None):
            try:
                wait_for(lambda: checkpoint().get("pid") not in (None, pid), "second restore", 6)
            except AssertionError:
                print(cli("capture", pane)[-520:])
                raise
            send(":call writefile([getline(2), bufname(), string(&modified)], $YAM_DIR .. '/conflict')")
            wait_for(lambda: read("conflict"), "conflict recovery")
            assert read("conflict").splitlines() == ["unsaved changes", "", "1"]
            assert original.read_text() == "external change\n"
            print("External file change preserved with unsaved edits in a separate buffer", flush=True)
            send(":qa!")
            wait_for(lambda: not (root / "nvim.json").exists(), "clean editor exit")
            cli("close", pane)
    finally:
        machine(*tmux, "kill-server")
        if not host:
            swaps = Path.home() / ".local/state/nvim/swap"
            for swap in swaps.glob("*%" + Path(temp).name + "*.sw?"):
                swap.unlink(missing_ok=True)
        machine("rm", "-rf", "--", root)
        assert machine("test", "!", "-e", root).returncode == 0
        print("Cleaned", host or "local", pane, flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--ssh")
    parser.add_argument("--user-init", action="store_true")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="yam-recovery-") as temp:
        exercise(temp, args.ssh, args.user_init)
