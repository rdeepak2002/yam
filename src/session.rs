use crate::server;
use crate::workspace::{Action, Pane, Workspace};
use anyhow::{Context, Result, bail, ensure};
use signal_hook::{
    consts::{SIGCHLD, SIGHUP, SIGTERM},
    iterator::Signals,
};
use std::fs;
use std::io::{BufRead, BufReader, Write};
use std::net::TcpListener;
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::process::{Child, Command, ExitStatus, Stdio};
use std::thread;
use std::time::Duration;

const DRIVER: &str = include_str!("../runtime/driver.py");
const CONTROLS: &str = include_str!("../runtime/controls.py");
const HARNESS: &str = include_str!("../runtime/harness.py");
const RECOVERY: &str = include_str!("../runtime/recovery.py");
const TOOLS: &str = include_str!("../runtime/workspace_tools.py");
const NEOVIM: &str = include_str!("../runtime/nvim.lua");
const PI_ACTIVITY: &str = include_str!("../runtime/pi.js");
const INSTRUCTIONS: &str = include_str!("../runtime/AGENTS.md");

/// Reuse the terminal's SSH identity and login environment. Keep requests
/// on stdin, including drafts and filenames that may contain shell syntax.
pub fn project(pane: &Pane, language: bool) -> Result<()> {
    let worker = if language {
        include_str!("../runtime/language.py")
    } else {
        include_str!("../runtime/project.py")
    };
    let script = format!(
        "exec \"${{YAM_PYTHON:-python3}}\" -I -B -u -c {} {}",
        quote(worker),
        quote(&pane.cwd)
    );
    Err(shell(pane, &script, false).exec().into())
}

/// Same host, login environment and private directory as attach. Binary data
/// travels over a separate non-PTY channel, never as terminal keystrokes.
pub fn paste_images(pane: &Pane) -> Result<()> {
    let script = format!(
        "exec \"${{YAM_PYTHON:-python3}}\" -I -B -c {}",
        quote(include_str!("../runtime/paste_images.py"))
    );
    Err(shell(pane, &script, false).exec().into())
}

pub fn forward(pane: &Pane) -> Result<()> {
    let host = pane.via.as_deref().context("Expected an SSH preview")?;
    let url = url::Url::parse(&pane.value)?;
    let remote_port = url
        .port_or_known_default()
        .context("Expected an HTTP(S) URL")?;
    let target = if url.host_str() == Some("[::1]") {
        "[::1]"
    } else {
        "127.0.0.1"
    };
    let port = TcpListener::bind(("127.0.0.1", 0))?.local_addr()?.port();
    let error = Command::new("/usr/bin/ssh")
        .args([
            "-T",
            "-oBatchMode=yes",
            "-oConnectTimeout=8",
            "-oServerAliveInterval=10",
            "-oServerAliveCountMax=3",
            "-oExitOnForwardFailure=yes",
            "-L",
            &format!("127.0.0.1:{port}:{target}:{remote_port}"),
            "--",
            host,
            &format!("echo YAM_PORT={port}; exec cat >/dev/null"),
        ])
        .exec();
    Err(error.into())
}

fn quote(value: &str) -> String {
    format!("'{}'", value.replace('\'', "'\\''"))
}

fn shell(pane: &Pane, script: &str, tty: bool) -> Command {
    session_shell(&pane.id, &pane.host, script, tty)
}

fn session_setup(id: &str, script: &str) -> String {
    format!(
        "export YAM_PANE={} YAM_DIR=\"$HOME/.yam-session-{id}\"; unset TMUX TMUX_PANE; {script}",
        quote(id)
    )
}

fn session_shell(id: &str, host: &str, script: &str, tty: bool) -> Command {
    let setup = session_setup(id, script);
    if host == "local" {
        let mut command = Command::new("/bin/bash");
        if let Ok(executable) = std::env::current_exe() {
            if let Some(contents) = executable.parent().and_then(Path::parent) {
                let python = contents.join("Resources/Runtime/bin/python3");
                if python.is_file() {
                    command.env("YAM_PYTHON", python);
                }
                // A CLI launched outside the GUI can inherit a different
                // tmux protocol version, or no tmux at all.
                let helpers = contents.join("Helpers");
                if executable.parent() == Some(helpers.as_path()) && helpers.join("tmux").is_file()
                {
                    let inherited =
                        std::env::var_os("PATH").unwrap_or_else(|| "/usr/bin:/bin".into());
                    let paths = std::iter::once(helpers.clone())
                        .chain(std::env::split_paths(&inherited).filter(|path| *path != helpers));
                    if let Ok(path) = std::env::join_paths(paths) {
                        command.env("PATH", path);
                    }
                }
            }
            command.env("YAM_EXECUTABLE", executable);
        }
        command.args(["-c", &setup]);
        command
    } else {
        let mut command = Command::new("/usr/bin/ssh");
        command.args([
            if tty { "-tt" } else { "-T" },
            "-oBatchMode=yes",
            "-oConnectTimeout=8",
            "-oServerAliveInterval=10",
            "-oServerAliveCountMax=3",
            "--",
            host,
            &format!("bash -lc {}", quote(&setup)),
        ]);
        command
    }
}

fn bootstrap(root: &Path, pane: &Pane, generation: uuid::Uuid) -> Result<String> {
    let instructions = match fs::read_to_string(root.join("AGENTS.md")) {
        Ok(text) => text,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => INSTRUCTIONS.to_string(),
        Err(error) => return Err(error.into()),
    };
    let options = crate::workspace::PanelSettings::load(&root.join("settings.json"));
    let instructions = format!(
        "{instructions}\nYAM permissions for this launch: {}. Check yam inspect for current capabilities before requesting apps.",
        options.capabilities()
    );
    let config = serde_json::json!({
        "agent_arguments": pane.agent_arguments,
        "resume_terminal_agents": options.resume_terminal_agents.unwrap_or(true),
        "kind": pane.kind, "cwd": pane.cwd, "command": pane.value, "resume": pane.resume,
        "instructions": instructions, "local": pane.host == "local"
    });
    let script = format!(
        r#"set -eu
previous_mask=$(umask)
umask 077
mkdir -p "$YAM_DIR/bin"
printf %s {} > "$YAM_DIR/bin/workspace_tools.py.tmp"
mv "$YAM_DIR/bin/workspace_tools.py.tmp" "$YAM_DIR/bin/workspace_tools.py"
printf %s {} > "$YAM_DIR/bin/recovery.py.tmp"
mv "$YAM_DIR/bin/recovery.py.tmp" "$YAM_DIR/bin/recovery.py"
printf %s {} > "$YAM_DIR/bin/controls.py.tmp"
mv "$YAM_DIR/bin/controls.py.tmp" "$YAM_DIR/bin/controls.py"
printf %s {} > "$YAM_DIR/bin/harness.py.tmp"
mv "$YAM_DIR/bin/harness.py.tmp" "$YAM_DIR/bin/harness.py"
printf %s {} > "$YAM_DIR/nvim.lua.tmp"
mv "$YAM_DIR/nvim.lua.tmp" "$YAM_DIR/nvim.lua"
printf %s {} > "$YAM_DIR/bin/pi.js.tmp"
mv "$YAM_DIR/bin/pi.js.tmp" "$YAM_DIR/bin/pi.js"
printf %s {} > "$YAM_DIR/bin/driver.py.tmp"
mv "$YAM_DIR/bin/driver.py.tmp" "$YAM_DIR/bin/driver.py"
cat > "$YAM_DIR/bin/yam.tmp" <<'YAM_LAUNCHER'
#!/bin/sh
exec "${{YAM_PYTHON:-python3}}" -EsB "${{0%/*}}/driver.py" "${{0##*/}}" "$@"
YAM_LAUNCHER
chmod 700 "$YAM_DIR/bin/yam.tmp"
mv "$YAM_DIR/bin/yam.tmp" "$YAM_DIR/bin/yam"
if command -v nvim >/dev/null; then ln -sfn yam "$YAM_DIR/bin/nvim"; fi
printf %s {} > "$YAM_DIR/preset.tmp"
mv "$YAM_DIR/preset.tmp" "$YAM_DIR/preset.json"
printf %s '{generation}' > "$YAM_DIR/generation"
umask "$previous_mask"
export TERM=xterm-256color
exec "$YAM_DIR/bin/yam" _attach"#,
        quote(TOOLS),
        quote(RECOVERY),
        quote(CONTROLS),
        quote(HARNESS),
        quote(NEOVIM),
        quote(PI_ACTIVITY),
        quote(DRIVER),
        quote(&config.to_string())
    );
    let setup = session_setup(&pane.id, &script);
    let size = if pane.host == "local" {
        setup.len()
    } else {
        "bash -lc ".len() + quote(&setup).len()
    };
    ensure!(
        size < 120_000,
        "YAM instructions and preset exceed the SSH command limit"
    );
    Ok(script)
}

// This guard owns only an attach client or its observer. The detached
// tmux server and the programs running inside it have separate lifetimes.
struct AttachmentProcess(Child);

impl Drop for AttachmentProcess {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

fn observe(root: &Path, pane: &Pane, generation: uuid::Uuid) -> Result<AttachmentProcess> {
    // A reconnect can race with deployment if a previous driver is still on disk.
    let script = format!(
        r#"for attempt in {{1..80}}; do
    if test "$(cat "$YAM_DIR/generation" 2>/dev/null)" = '{generation}' && tmux -L "yam-$YAM_PANE" has-session -t main 2>/dev/null; then
        export YAM_GENERATION='{generation}'
        exec "$YAM_DIR/bin/yam" _observe
    fi
    sleep 0.2
done"#
    );
    let mut child = shell(pane, &script, false)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()?;
    let output = child.stdout.take().unwrap();
    let mut input = child.stdin.take().unwrap();
    let root = root.to_owned();
    let id = pane.id.clone();
    let remote = pane.host != "local";
    thread::spawn(move || {
        for line in BufReader::new(output).lines().map_while(Result::ok) {
            let Ok(mut args) = serde_json::from_str::<Vec<String>>(&line) else {
                continue;
            };
            if args.is_empty() {
                continue;
            }
            if let [op, token] = args.as_slice()
                && op == "_inspect"
                && uuid::Uuid::try_parse(token).is_ok()
            {
                let info = server::inspect(&root, &id)
                    .unwrap_or_else(|error| serde_json::json!({"error": error.to_string()}));
                if writeln!(input, "{}", serde_json::json!([token, info])).is_err() {
                    break;
                }
                continue;
            }
            if args == ["_attached"] {
                let _ = server::submit(
                    &root,
                    &["_connection".into(), id.clone(), "ready".into(), "0".into()],
                );
                continue;
            }
            if let [kind, name] = args.as_slice()
                && matches!(kind.as_str(), "_agent" | "_mouse")
            {
                let _ = server::submit(&root, &[kind.clone(), id.clone(), name.clone()]);
                continue;
            }
            // Bind both local and SSH tools to this attachment. The caller
            // supplies only the target, never a source or a reply address.
            if let [op, token, verb, ..] = args.as_slice()
                && op == "_request"
                && uuid::Uuid::try_parse(token).is_ok()
                && matches!(verb.as_str(), "screenshot" | "control")
            {
                let mut request = vec!["_panel".into(), id.clone()];
                request.extend_from_slice(&args[2..]);
                let data = server::submit(&root, &request)
                    .unwrap_or_else(|error| serde_json::json!({"error":error.to_string()}));
                if writeln!(input, "{}", serde_json::json!([token, data])).is_err() {
                    break;
                }
                continue;
            }
            let token = if remote
                && args.len() > 2
                && args[0] == "_request"
                && uuid::Uuid::try_parse(&args[1]).is_ok()
            {
                let token = args[1].clone();
                args.drain(..2);
                Some(token)
            } else {
                None
            };
            let result = submit_event(&root, &id, remote, args);
            if let Some(token) = token {
                let data = match result {
                    Ok(pane) => serde_json::json!({"pane":pane}),
                    Err(error) => serde_json::json!({"error":error.to_string()}),
                };
                if writeln!(input, "{}", serde_json::json!([token, data])).is_err() {
                    break;
                }
            } else if let Err(error) = result {
                eprintln!("YAM event: {error}");
            }
        }
    });
    Ok(AttachmentProcess(child))
}

// A terminal and its event stream use independent SSH connections. Wait
// without polling and keep the PTY alive if just the event stream drops.
fn run_attached(
    root: &Path,
    pane: &Pane,
    generation: uuid::Uuid,
    mut client: AttachmentProcess,
    signals: &mut Signals,
    report: impl Fn(&str, u64),
) -> Result<Option<ExitStatus>> {
    let mut delay = 1;
    loop {
        let started = std::time::Instant::now();
        if let Ok(mut observer) = observe(root, pane, generation) {
            loop {
                // Signals can coalesce. Always check both children.
                if let Some(status) = client.0.try_wait()? {
                    return Ok(Some(status));
                }
                if observer.0.try_wait()?.is_some() {
                    break;
                }
                if signals.wait().any(|signal| signal != SIGCHLD) {
                    return Ok(None);
                }
            }
        }
        if started.elapsed().as_secs() > 30 {
            delay = 1;
        }
        report("controls", delay);
        for _ in 0..delay * 5 {
            if signals.pending().any(|signal| signal != SIGCHLD) {
                return Ok(None);
            }
            if let Some(status) = client.0.try_wait()? {
                return Ok(Some(status));
            }
            thread::sleep(Duration::from_millis(200));
        }
        delay = (delay * 2).min(8);
    }
}

fn submit_event(root: &Path, id: &str, remote: bool, mut args: Vec<String>) -> Result<String> {
    use clap::Parser;
    let creates = matches!(
        args[0].as_str(),
        "preview" | "browser" | "app" | "split" | "space" | "tab" | "open"
    );
    if remote {
        let allowed = match args[0].as_str() {
            "title" | "notify" | "cwd" | "clear" | "preview" => true,
            "browser" => args.len() == 2,
            "app" => crate::workspace::Request::try_parse_from(
                std::iter::once("yam").chain(args.iter().map(String::as_str)),
            )
            .is_ok_and(|r| {
                matches!(
                    r.command,
                    Action::App {
                        file: None,
                        url: None,
                        ..
                    }
                ) && r.from.is_none()
            }),
            "open" => crate::workspace::Request::try_parse_from(
                std::iter::once("yam").chain(args.iter().map(String::as_str)),
            )
            .is_ok_and(|r| matches!(r.command, Action::Open { .. }) && r.from.is_none()),
            "split" | "space" | "tab" => !args.iter().any(|arg| {
                arg.starts_with("--local")
                    || arg.starts_with("--ssh")
                    || matches!(arg.as_str(), "browser" | "window")
            }),
            _ => false,
        };
        ensure!(
            allowed && !args.iter().any(|arg| arg.starts_with("--from")),
            "This SSH pane can open panels on its own host. For the Mac use preview or app."
        );
    }
    args.splice(0..0, ["--from".to_owned(), id.to_owned()]);
    let response = server::submit(root, &args)?;
    if !creates {
        return Ok(id.to_owned());
    }
    let state: Workspace = serde_json::from_value(response["state"].clone())?;
    let request = crate::workspace::Request::try_parse_from(
        std::iter::once("yam").chain(args.iter().map(String::as_str)),
    )?;
    server::confirmed_pane(root, &request, &state)
}

pub fn attach(root: &Path, pane: &Pane) -> Result<()> {
    ensure!(pane.kind.is_terminal(), "Expected a terminal pane");
    let mut signals = Signals::new([SIGCHLD, SIGHUP, SIGTERM])?;
    let mut delay = 2;
    let report = |phase: &str, seconds: u64| {
        let _ = server::submit(
            root,
            &[
                "_connection".into(),
                pane.id.clone(),
                phase.into(),
                seconds.to_string(),
            ],
        );
    };
    let retry = root.join(format!("retry-{}", pane.id));
    loop {
        let state = server::load(root)?;
        let Some(current) = state.pane(&pane.id) else {
            return Ok(());
        };
        let generation = uuid::Uuid::new_v4();
        let script = bootstrap(root, current, generation)?;
        report("connecting", 0);
        let started = std::time::Instant::now();
        let client = AttachmentProcess(shell(current, &script, true).spawn()?);
        let Some(status) = run_attached(root, current, generation, client, &mut signals, report)?
        else {
            return Ok(());
        };
        if status.success() {
            report("ended", 0);
            return Ok(());
        }
        if pane.host == "local" || status.code() != Some(255) {
            report("failed", 0);
            bail!("{} session ended with {status}", pane.host);
        }
        if started.elapsed().as_secs() > 35 {
            delay = 2;
        }
        eprintln!(
            "\r\n{} disconnected. Reconnecting in {delay}s…\r",
            pane.host
        );
        report("waiting", delay);
        for _ in 0..delay * 5 {
            if signals.pending().any(|signal| signal != SIGCHLD) {
                return Ok(());
            }
            if fs::remove_file(&retry).is_ok() {
                break;
            }
            thread::sleep(Duration::from_millis(200));
        }
        delay = (2 * delay).min(30);
    }
}

pub fn cleanup(id: &str, host: &str) -> Result<()> {
    let status = session_shell(
        id,
        host,
        r##"export LC_ALL=C
socket="yam-$YAM_PANE"
[[ ! -L "$YAM_DIR" ]] || exit 1
[[ -d "$YAM_DIR" ]] || exit 0
pid=$(tmux -L "$socket" display-message -pt main '#{pane_pid}' 2>/dev/null) || pid=
# A dead server is fine after a reboot or an interrupted close. Keep the
# session directory on protocol errors so a compatible client can retry.
if ! reason=$(tmux -L "$socket" kill-server 2>&1); then
    case "$reason" in
        "no server running on "*/"$socket"|"error connecting to "*/"$socket (No such file or directory)") ;;
        *) printf '%s\n' "$reason" >&2; exit 1 ;;
    esac
fi
# tmux returns before the shell has finished writing history on SIGHUP.
# Bound the wait in case the foreground program ignores the hangup.
if [[ $pid =~ ^[1-9][0-9]*$ ]]; then
    for ((i=0; i<40; i++)); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.05
    done
fi
rm -rf -- "$YAM_DIR""##,
        false,
    )
    .stdin(Stdio::null())
    .stdout(Stdio::null())
    .stderr(Stdio::null())
    .status()?;
    ensure!(status.success(), "Could not confirm shutdown on {host}");
    Ok(())
}

pub fn interact(state: &Workspace, action: &Action) -> Result<()> {
    let (id, command) = match action {
        Action::Capture { id } => (id, "capture-pane -p -J -t main".to_string()),
        Action::Send { id, text, enter } => {
            let suffix = if *enter {
                // Let terminal UIs finish recognizing a paste before submission.
                r#" && sleep 0.35 && tmux -L "yam-$YAM_PANE" send-keys -t main Enter"#
            } else {
                ""
            };
            (
                id,
                format!("send-keys -t main -l -- {}{suffix}", quote(text)),
            )
        }
        _ => bail!("Expected capture or send"),
    };
    let pane = state.pane(id).context("Unknown pane")?;
    ensure!(pane.kind.is_terminal(), "Expected a terminal");
    let status = shell(
        pane,
        &format!(r#"tmux -L "yam-$YAM_PANE" {command}"#),
        false,
    )
    .stdin(Stdio::null())
    .status()?;
    ensure!(status.success(), "Session unavailable");
    Ok(())
}

#[test]
fn shell_quoting_round_trips_metacharacters() {
    let text = "don't expand $HOME, `uname` or \n$(echo secret)";
    let output = Command::new("sh")
        .args(["-c", &format!("printf %s {}", quote(text))])
        .output()
        .unwrap();
    assert_eq!(output.stdout, text.as_bytes());
}
