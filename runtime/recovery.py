"""Private, per-pane shell state on the machine running tmux."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import uuid


def codex_identity(pid):
    """Only consider files held open by this pane's Codex, never the latest session in a folder."""
    if not pid:
        return None
    names = []
    try:
        if sys.platform == "darwin":
            proc = subprocess.run(["/usr/sbin/lsof", "-nP", "-p", str(int(pid)), "-Fn"],
                                  timeout=2, capture_output=True, text=True, errors="replace")
            names = [line[1:] for line in proc.stdout.splitlines() if line.startswith("n/")]
        else:
            for fd in Path(f"/proc/{int(pid)}/fd").iterdir():
                try:
                    names.append(os.readlink(fd))
                except OSError:
                    continue
    except (OSError, subprocess.TimeoutExpired):
        return None
    active = set()
    for name in names:
        if "/thread-writer-locks/" in name and name.endswith(".lock"):
            candidate = Path(name).stem
        elif "/sessions/" in name and "/rollout-" in name and name.endswith(".jsonl"):
            candidate = Path(name).stem[-36:]
        else:
            continue
        try:
            active.add(str(uuid.UUID(candidate)))
        except ValueError:
            continue
    return active.pop() if len(active) == 1 else None


def atomic(path, text):
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as stream:
        stream.write(text)
    Path(stream.name).replace(path)


# Only allow printable text and SGR (color and style). Never replay arbitrary
# terminal control sequences from a previous process on a new connection.
def display_text(text):
    return "".join(re.findall(r"\x1b\[[0-9;:]*m|[\t\n]|[^\x00-\x1f\x7f-\x9f]+", text))


def snapshot(root, tmux):
    capture = subprocess.run([*tmux, "capture-pane", "-epJ", "-S", "-1500", "-t", "main"],
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    if capture.returncode:
        return
    lines = capture.stdout[-512 * 1024:].decode("utf-8", "replace").rstrip()
    if lines:
        atomic(root / "scrollback", display_text(lines))


def restore_output(root):
    saved = root / "scrollback"
    if saved.is_file():
        print(display_text(saved.read_text()), end="\033[0m\n")
        print("\033[2m── Restored output · new process ──\033[0m", flush=True)


def interactive_shell(root, shell, setup=""):
    """Keep normal login setup. Load this pane's history after user startup files."""
    name = Path(shell).name
    if name == "zsh":
        # zsh has no --rcfile. Redirect startup through a small set of wrappers
        # and preserve changes to the user's own ZDOTDIR between startup files.
        os.environ["YAM_DOT"] = os.environ.get("ZDOTDIR", os.environ["HOME"])
        os.environ["ZDOTDIR"] = str(root)
        for filename in (".zshenv", ".zprofile", ".zshrc", ".zlogin"):
            entry = 'ZDOTDIR="$YAM_DOT"' + "\n"
            path = '"$ZDOTDIR/' + filename + '"'
            entry += f'if [[ -r {path} ]]; then source {path}; fi\n'
            if filename == ".zlogin":
                entry += """
unset YAM_DOT
export PATH="$YAM_DIR/bin:$PATH"
fc -p "$YAM_DIR/history" 50000 50000
unsetopt SHARE_HISTORY INC_APPEND_HISTORY_TIME
setopt INC_APPEND_HISTORY EXTENDED_HISTORY
""" + setup
            else:
                entry += 'YAM_DOT="${ZDOTDIR:-$HOME}"\nZDOTDIR="$YAM_DIR"\n'
            atomic(root / filename, entry)
    if name == "bash":
        rc = root / "bashrc"
        atomic(rc, """
if [[ -r /etc/profile ]]; then source /etc/profile; fi
for startup in ~/.bash_profile ~/.bash_login ~/.profile ~/.bashrc; do
    if [[ -r "$startup" ]]; then source "$startup"; break; fi
done
unset startup
export PATH="$YAM_DIR/bin:$PATH"
HISTFILE="$YAM_DIR/history"
HISTSIZE=50000
HISTFILESIZE=50000
shopt -s histappend
history -c
if [[ -r "$HISTFILE" ]]; then history -r; fi
# The system Bash on macOS loses incremental history after history -c.
# Its pane owns a private file, so it can checkpoint the full list.
if (( BASH_VERSINFO[0] < 4 )); then
    PROMPT_COMMAND="history -w${PROMPT_COMMAND:+; $PROMPT_COMMAND}"
elif [[ $(declare -p PROMPT_COMMAND 2>/dev/null) == "declare -a"* ]]; then
    PROMPT_COMMAND+=('history -a')
else
    PROMPT_COMMAND="history -a${PROMPT_COMMAND:+; $PROMPT_COMMAND}"
fi
""" + setup)
        os.execvp(shell, [shell, "--rcfile", str(rc), "-i"])
    os.execvp(shell, [shell, "-il"])


def nvim(root, args):
    # Never substitute the adapter for programmatic or piped invocations.
    search = os.pathsep.join(item for item in os.environ["PATH"].split(os.pathsep)
                             if Path(item).resolve() != root / "bin")
    editor = shutil.which("nvim", path=search)
    if not editor:
        sys.exit("Neovim is not installed on this machine.")
    if (sys.stdin.isatty() and sys.stdout.isatty() and not os.getenv("NVIM")
            and not any(arg in ("-", "--embed", "--headless", "--help", "--version", "-es",
                                "-Es", "--api-info") or arg.startswith("--remote") for arg in args)):
        # Preserve configuration choices without replaying arbitrary Ex commands.
        safe = [["-u", "NONE"], ["-u", "NORC"], ["-i", "NONE"], ["--clean"],
                ["--noplugin"], ["-n"], ["-R"]]
        if os.getenv("YAM_NVIM_RESUME"):
            items = json.loads((root / "nvim.json").read_text()).get("options", [])
            flags = [item for item in items if item in safe]
            # An empty launch can trigger user plugins that add startup windows.
            args = [arg for item in flags for arg in item] + ["--", str(root / ".recovering")]
        else:
            flags = [item for i in range(len(args)) for item in safe if args[i:i+len(item)] == item]
        os.environ["YAM_NVIM_OPTIONS"] = json.dumps(flags)
        args = ["--cmd", "lua dofile(vim.env.YAM_DIR .. '/nvim.lua')", *args]
    os.execv(editor, [editor, *args])
