use crate::session;
use crate::workspace::{Request, Workspace};
use anyhow::{Context, Result, bail, ensure};
use clap::Parser;
use serde_json::{Value, json};
use std::collections::{HashMap, HashSet};
use std::fs::{self, File, OpenOptions};
use std::io::{self, BufRead, BufReader, Read, Write};
use std::os::unix::fs::{DirBuilderExt, PermissionsExt};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::sync::mpsc;
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use tempfile::NamedTempFile;

pub fn load(root: &Path) -> Result<Workspace> {
    let file = File::open(root.join("workspace.json"))?;
    let mut state: Workspace = serde_json::from_reader(file).context("Reading workspace.json")?;
    state.validate()?;
    state.assign_theme_slots();
    Ok(state)
}

pub fn inspect(root: &Path, id: &str) -> Result<Value> {
    let mut result = load(root)?.inspect(id)?;
    result["capabilities"] =
        crate::workspace::PanelSettings::load(&root.join("settings.json")).capabilities();
    Ok(result)
}

fn save(root: &Path, state: &Workspace) -> Result<()> {
    state.validate()?;
    let mut temp = NamedTempFile::new_in(root)?;
    serde_json::to_writer(&mut temp, state)?;
    temp.as_file().sync_all()?;
    temp.persist(root.join("workspace.json"))?;
    File::open(root)?.sync_all()?;
    Ok(())
}

fn initialize(root: &Path) -> Result<Workspace> {
    if root.join("workspace.json").try_exists()? {
        return load(root);
    }
    let cwd = std::env::var("YAM_CWD").unwrap_or_else(|_| {
        std::env::current_dir()
            .ok()
            .filter(|path| path.parent().is_some())
            .map(|path| path.to_string_lossy().into_owned())
            .unwrap_or_else(|| "~".into())
    });
    let mut state = Workspace::new(&cwd);
    state.set_first_panel(&root.join("settings.json"))?;
    save(root, &state)?;
    Ok(state)
}

// Only the GUI observes incremental events. Independent CLI clients
// always receive a complete, authoritative snapshot after the edit.
fn event_for(
    root: &Path,
    state: &mut Workspace,
    line: &str,
    from_gui: bool,
) -> Result<Option<Value>> {
    let args: Vec<String> = serde_json::from_str(line)?;
    if let [kind, id, mode] = args.as_slice()
        && kind == "_mouse"
    {
        ensure!(state.pane(id).is_some(), "Pane closed");
        return Ok(Some(json!({"mouse":{"id":id, "captured":mode == "1"}})));
    }
    if let [kind, id, name] = args.as_slice()
        && kind == "_agent"
    {
        ensure!(state.pane(id).is_some() && name.len() < 64, "Invalid agent");
        return Ok(Some(json!({"agent":{"id":id,"name":name}})));
    }
    if let [kind, id, phase, delay] = args.as_slice()
        && kind == "_connection"
    {
        ensure!(state.pane(id).is_some(), "Pane closed");
        return Ok(Some(
            json!({"connection":{"id":id,"phase":phase,"delay":delay.parse::<u32>()?}}),
        ));
    }
    // Tie detach to exactly one committed close. An unrelated service error
    // must never turn detach into "quit the app" or affect a later close.
    let (args, detached) = match args.as_slice() {
        [kind, id] if from_gui && kind == "_detach" => {
            let Some(pane) = state.pane(id) else {
                return Ok(None); // A repeated click raced the first response.
            };
            ensure!(
                pane.kind == crate::workspace::Kind::Window,
                "Select an application window to detach"
            );
            (vec!["close".to_owned(), id.clone()], Some(id.clone()))
        }
        _ => (args, None),
    };
    let mut request = Request::try_parse_from(std::iter::once("yam".to_string()).chain(args))?;
    use crate::workspace::Action;
    // A closing terminal can emit its final title or exit notification
    // after the pane was removed. Do not turn it into a modal or redirect
    // it to the new selection. Keep stale user or CLI requests observable.
    if from_gui
        && matches!(
            request.command,
            Action::Caption { .. }
                | Action::Title { .. }
                | Action::Notify { .. }
                | Action::Clear { .. }
                | Action::Cwd { .. }
                | Action::Navigate { .. }
        )
        && request
            .from
            .as_ref()
            .is_some_and(|id| state.pane(id).is_none())
    {
        return Ok(None);
    }
    request.set_defaults(&root.join("settings.json"))?;
    let mut next = state.clone();
    next.apply(&request)?;
    if !from_gui
        && matches!(
            request.command,
            Action::Open { .. } | Action::Navigate { .. }
        )
    {
        let id = match &request.command {
            Action::Open { pane, .. } => pane,
            _ => request.from.as_ref().unwrap_or(&state.selected().id),
        };
        if let Some(old) = state.pane(id)
            && old.kind == crate::workspace::Kind::Editor
            && next.pane(id).is_some_and(|p| p.value != old.value)
        {
            ensure!(
                !root.join(format!("draft-{id}.json")).try_exists()?,
                "The editor has unsaved changes. Save or discard them before switching files."
            );
        }
    }
    if matches!(request.command, crate::workspace::Action::Close { .. })
        && !state.spaces.iter().any(|s| s.id == next.active)
    {
        next.set_first_panel(&root.join("settings.json"))?;
    }
    if next == *state {
        return Ok(None);
    }
    for id in state.pane_ids() {
        if next.pane(&id).is_none()
            && let Some(pane) = state.pane(&id).filter(|pane| pane.kind.is_terminal())
        {
            next.closing.insert(id, pane.host.clone());
        }
    }
    save(root, &next)?;
    *state = next;
    Ok(Some(match request.command {
        Action::Close { .. } if detached.is_some() => json!({"state":state, "detached":detached}),
        Action::Resize { id, ratio } => json!({"resize":{"id":id, "ratio":ratio}}),
        _ => json!({"state":state}),
    }))
}

fn publish(event: &Value) -> Result<()> {
    let mut output = io::stdout().lock();
    serde_json::to_writer(&mut output, event)?;
    writeln!(output)?;
    output.flush()?;
    Ok(())
}

enum Message {
    Request(String, Option<UnixStream>),
    CloseResult { id: String, confirmed: bool },
    Quit,
}

// One background job per host keeps a disconnected machine from blocking
// the GUI or generating an SSH connection storm when a whole space closes.
#[derive(Default)]
struct SessionClosures {
    busy: HashSet<String>,
    attempts: HashMap<String, u32>,
}

impl SessionClosures {
    fn start(&mut self, state: &Workspace, sender: &mpsc::Sender<Message>) {
        if state.closing.is_empty() {
            return;
        }
        // Give each pane a turn even when a particular close keeps failing.
        let mut pending: Vec<_> = state.closing.iter().collect();
        pending.sort_by_key(|(id, _)| self.attempts.get(*id).copied().unwrap_or_default());
        for (id, host) in pending {
            if !self.busy.insert(host.clone()) {
                continue;
            }
            let attempt = self.attempts.entry(id.clone()).or_default();
            let delay = 5 * 3_u64.pow((*attempt).min(4));
            *attempt += 1;
            let (id, host, sender) = (id.clone(), host.clone(), sender.clone());
            thread::spawn(move || {
                let confirmed = session::cleanup(&id, &host).is_ok();
                if !confirmed {
                    thread::sleep(Duration::from_secs(delay.min(300)));
                }
                let _ = sender.send(Message::CloseResult { id, confirmed });
            });
        }
    }
}

fn accept(socket: UnixListener, sender: mpsc::Sender<Message>) {
    for mut stream in socket.incoming().flatten() {
        let sender = sender.clone();
        thread::spawn(move || {
            let _ = stream.set_read_timeout(Some(Duration::from_secs(5)));
            let _ = stream.set_write_timeout(Some(Duration::from_secs(5)));
            let mut line = String::new();
            if BufReader::new(&mut stream)
                .take(1024 * 1024)
                .read_line(&mut line)
                .is_ok()
                && line.ends_with('\n')
            {
                let _ = sender.send(Message::Request(line, Some(stream)));
            }
        });
    }
}

// A live frame belongs to one outstanding caller. Never put it in a layout
// snapshot, publish it to another client, or wait on WebKit in the edit loop.
#[derive(Default)]
struct PanelRequests(HashMap<String, (Instant, UnixStream)>);

impl PanelRequests {
    fn start(
        &mut self,
        root: &Path,
        state: &Workspace,
        line: &str,
        stream: UnixStream,
    ) -> Result<()> {
        self.0.retain(|_, (when, _)| when.elapsed().as_secs() < 10);
        let args = serde_json::from_str::<Vec<String>>(line)?;
        let result = panel_event(root, state, &args).and_then(|event| {
            ensure!(self.0.len() < 8, "Too many pending panel requests");
            Ok(event)
        });
        match result {
            Ok(mut event) => {
                let token = uuid::Uuid::new_v4().to_string();
                event["token"] = json!(token);
                event["expires"] =
                    json!(SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs_f64() + 8.);
                publish(&json!({"panelRequest":event}))?;
                self.0.insert(token, (Instant::now(), stream));
            }
            Err(error) => {
                let _ = serde_json::to_writer(stream, &json!({"error":error.to_string()}));
            }
        }
        Ok(())
    }

    fn finish(&mut self, line: &str) {
        if let Ok([_, token, reply]) = serde_json::from_str::<[String; 3]>(line)
            && let Some((when, mut stream)) = self.0.remove(&token)
            && when.elapsed().as_secs() < 10
        {
            thread::spawn(move || {
                let _ = stream.write_all(reply.as_bytes());
            });
        }
    }
}

fn panel_event(root: &Path, state: &Workspace, args: &[String]) -> Result<Value> {
    let [_, source, op, target, rest @ ..] = args else {
        bail!("Specify a panel ID from yam inspect");
    };
    ensure!(
        (op == "screenshot" && rest.is_empty())
            || (op == "control"
                && (2..=3).contains(&rest.len())
                && rest.iter().all(|s| s.len() <= 4096)),
        "Invalid panel action"
    );
    let target_tab = state
        .spaces
        .iter()
        .find(|space| {
            space
                .tabs
                .iter()
                .any(|t| t.root.pane(source).is_some_and(|p| p.kind.is_terminal()))
        })
        .and_then(|space| {
            space.tabs.iter().find_map(|tab| {
                let pane = tab.root.pane(target)?;
                let visible = state.active == space.id && space.active == tab.id;
                Some((pane.kind, visible))
            })
        })
        .context("Choose an open panel in your own space")?;
    // Deny restricted actions even while the UI is busy opening the panel.
    // The Mac still checks its live settings again before acting.
    ensure!(
        crate::workspace::PanelSettings::load(&root.join("settings.json")).allows_panel_request(op),
        "Panel access is restricted in YAM Settings → Agents."
    );
    // A just-hidden native view can still be mounted until the next UI
    // update. A WebKit document can be inspected in a background tab.
    let (kind, visible) = target_tab;
    ensure!(
        kind != crate::workspace::Kind::Window || visible,
        "Open the native window's tab on the Mac before capturing it."
    );
    Ok(json!({"source":source,"target":target,"operation":op,"args":rest}))
}

pub fn serve(root: PathBuf) -> Result<()> {
    fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(&root)?;
    ensure!(
        root.is_dir() && !root.is_symlink(),
        "Use a dedicated YAM data directory"
    );
    ensure!(
        root.metadata()?.permissions().mode() & 0o077 == 0,
        "Use a private YAM data directory accessible only to your account (mode 700)"
    );
    let lock = OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(false)
        .open(root.join("lock"))?;
    lock.try_lock()
        .context("A YAM window already owns this workspace")?;
    let state = initialize(&root)?;
    let socket_path = root.join("yam.sock");
    if socket_path.try_exists()? {
        fs::remove_file(&socket_path)?;
    }
    let socket = UnixListener::bind(&socket_path)?;
    let result = run_service(root, state, socket);
    // A GUI crash can break stdout before stdin reaches EOF. Clear the
    // readiness marker on both exits while we still hold the workspace lock.
    let cleanup = fs::remove_file(socket_path);
    result?;
    cleanup?;
    Ok(())
}

fn run_service(root: PathBuf, mut state: Workspace, socket: UnixListener) -> Result<()> {
    let (sender, receiver) = mpsc::channel();
    let cli_sender = sender.clone();
    thread::spawn(move || accept(socket, cli_sender));
    let gui_sender = sender.clone();
    thread::spawn(move || {
        for line in io::stdin().lock().lines().map_while(Result::ok) {
            if gui_sender.send(Message::Request(line, None)).is_err() {
                return;
            }
        }
        let _ = gui_sender.send(Message::Quit);
    });
    publish(&json!({"state":state}))?;
    let mut closures = SessionClosures::default();
    let mut panels = PanelRequests::default();
    closures.start(&state, &sender);
    loop {
        let (line, client) = match receiver.recv() {
            Ok(Message::Request(line, client)) => (line, client),
            Ok(Message::CloseResult { id, confirmed }) => {
                if let Some(host) = state.closing.get(&id) {
                    closures.busy.remove(host);
                }
                if confirmed {
                    state.closing.remove(&id);
                    closures.attempts.remove(&id);
                    // Cleanup succeeded. A failed save leaves the idempotent cleanup
                    // in the on-disk queue until the next successful save or restart.
                    if let Err(error) = save(&root, &state) {
                        publish(
                            &json!({"error":format!("Could not save session cleanup: {error}")}),
                        )?;
                    }
                    publish(&json!({"closed":id}))?;
                }
                closures.start(&state, &sender);
                continue;
            }
            Ok(Message::Quit) | Err(_) => break,
        };
        if client.is_none() && line.starts_with("[\"_panelReply\",") {
            panels.finish(&line);
            continue;
        }
        if line.starts_with("[\"_panel\",")
            && let Some(stream) = client
        {
            // Malformed requests close their own socket, never the workspace.
            let _ = panels.start(&root, &state, &line, stream);
            continue;
        }
        let pending = state.closing.len();
        let change = event_for(&root, &mut state, &line, client.is_none());
        if state.closing.len() > pending {
            closures.start(&state, &sender);
        }
        if let Ok(Some(event)) = &change {
            publish(event)?;
        }
        if let Some(mut stream) = client {
            let reply = match change {
                Ok(Some(event)) if event.get("state").is_some() => event,
                Ok(_) => json!({"state":state}),
                Err(error) => json!({"error":error.to_string()}),
            };
            thread::spawn(move || {
                let _ = serde_json::to_writer(&mut stream, &reply);
            });
        } else if let Err(error) = change {
            publish(&json!({"error":error.to_string()}))?;
        }
    }
    Ok(())
}

/// Use the committed target, independent of keyboard focus. For splits,
/// re-read the same snapshot as inspect to catch a closed or displaced result.
pub fn confirmed_pane(root: &Path, request: &Request, state: &Workspace) -> Result<String> {
    use crate::workspace::Action;
    let selected = &state.selected().id;
    let origin = request.from.as_ref().unwrap_or(selected);
    let (target, value) = match &request.command {
        Action::Open { pane, file } => (pane, file),
        Action::Navigate { value } => (origin, value),
        Action::Split(_) => {
            let current = load(root)?;
            let result = current
                .pane_in_space(origin, selected)
                .context("Split is no longer in the origin space. Check yam inspect")?;
            ensure!(
                state.selected().kind == result.kind
                    && (result.kind != crate::workspace::Kind::Editor
                        || state.selected().value == result.value),
                "Split changed before confirmation. Check yam inspect"
            );
            return Ok(result.id.clone());
        }
        _ => return Ok(selected.clone()),
    };
    let pane = state.pane_in_space(origin, target)?;
    ensure!(
        &pane.value == value,
        "Navigation did not reach the requested target"
    );
    Ok(pane.id.clone())
}

pub fn submit(root: &Path, args: &[String]) -> Result<Value> {
    let mut stream = UnixStream::connect(root.join("yam.sock")).context("Open YAM first")?;
    if args.first().is_some_and(|s| s == "_panel") {
        stream.set_read_timeout(Some(Duration::from_secs(10)))?;
    }
    serde_json::to_writer(&mut stream, args)?;
    writeln!(stream)?;
    let response: Value = serde_json::from_reader(stream)?;
    if let Some(message) = response["error"].as_str() {
        bail!("{message}");
    }
    Ok(response)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn apply(root: &Path, state: &mut Workspace, line: &str) -> Result<Option<Value>> {
        event_for(root, state, line, false)
    }

    #[test]
    fn targeted_files_and_split_receipts_are_scoped_and_independent_of_focus() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let root = dir.path();
        let mut state = initialize(root)?;
        apply(root, &mut state, r#"["tab","shell"]"#)?;
        let caller = state.selected().id.clone();
        let split = ["--from", &caller, "split", "editor", "--value", "first.pdf"];
        let request = Request::try_parse_from(std::iter::once("yam").chain(split))?;
        apply(root, &mut state, &json!(split).to_string())?;
        let editor = confirmed_pane(root, &request, &state)?;
        assert_ne!(editor, caller);
        let snapshot = state.clone();
        apply(root, &mut state, &json!(["focus", caller]).to_string())?;
        assert_eq!(confirmed_pane(root, &request, &snapshot)?, editor);
        let open = [
            "--from",
            &caller,
            "open",
            "--pane",
            &editor,
            "new report.pdf",
        ];
        let change = Request::try_parse_from(std::iter::once("yam").chain(open))?;
        let draft = root.join(format!("draft-{editor}.json"));
        fs::write(&draft, b"edits")?;
        assert!(apply(root, &mut state, &json!(open).to_string()).is_err());
        assert_eq!(state.pane(&editor).unwrap().value, "first.pdf");
        fs::remove_file(draft)?;
        apply(root, &mut state, &json!(open).to_string())?;
        assert_eq!(confirmed_pane(root, &change, &state)?, editor);
        assert_eq!(state.selected().id, caller);
        assert_eq!(
            inspect(root, &caller)?["tabs"][1]["panes"][1]["file"],
            "new report.pdf"
        );
        assert!(confirmed_pane(root, &request, &snapshot).is_err());
        for path in ["", "..", "../private", "/etc/hosts", ".git/config"] {
            assert!(
                apply(
                    root,
                    &mut state,
                    &json!(["open", "--pane", editor, path]).to_string()
                )
                .is_err()
            );
        }
        assert!(
            apply(
                root,
                &mut state,
                &json!(["open", "--pane", caller, "file"]).to_string()
            )
            .is_err()
        );
        apply(root, &mut state, r#"["tab","shell","--ssh","other"]"#)?;
        assert!(
            apply(
                root,
                &mut state,
                &json!(["open", "--pane", editor, "file"]).to_string()
            )
            .is_err()
        );
        apply(root, &mut state, r#"["space","shell"]"#)?;
        assert!(
            apply(
                root,
                &mut state,
                &json!(["open", "--pane", editor, "file"]).to_string()
            )
            .is_err()
        );
        apply(root, &mut state, &json!(["close", editor]).to_string())?;
        assert!(confirmed_pane(root, &request, &snapshot).is_err());
        Ok(())
    }

    #[test]
    fn detach_applies_only_to_the_requested_native_window_and_snapshot() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let root = dir.path();
        let mut state = initialize(root)?;
        apply(root, &mut state, r#"["tab","shell"]"#)?;
        let shell = state.selected().id.clone();
        let invalid = json!(["_detach", shell]).to_string();
        assert!(event_for(root, &mut state, &invalid, true).is_err());
        apply(
            root,
            &mut state,
            r#"["split","window","--value","com.example.Probe"]"#,
        )?;
        let window = state.selected().id.clone();
        let detach = json!(["_detach", window]).to_string();
        assert!(apply(root, &mut state, &detach).is_err());
        // A failed save can't release the window or alter the last snapshot.
        let unavailable = root.join("unavailable");
        assert!(event_for(&unavailable, &mut state, &detach, true).is_err());
        assert!(load(root)?.pane(&window).is_some());
        assert!(state.pane(&window).is_some());
        let event = event_for(root, &mut state, &detach, true)?.unwrap();
        assert_eq!(event["detached"], window);
        assert_eq!(event["state"], json!(state));
        assert!(state.pane(&window).is_none());
        assert!(event_for(root, &mut state, &detach, true)?.is_none());
        let close = apply(root, &mut state, &json!(["close", shell]).to_string())?.unwrap();
        assert!(close.get("detached").is_none());
        Ok(())
    }

    #[test]
    fn native_capture_requires_the_windows_tab_to_be_visible() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let root = dir.path();
        let mut state = initialize(root)?;
        apply(root, &mut state, r#"["tab","shell"]"#)?;
        let source = state.selected().id.clone();
        apply(
            root,
            &mut state,
            r#"["split","window","--value","com.example.Probe"]"#,
        )?;
        let target = state.selected().id.clone();
        let request = ["_panel".into(), source, "screenshot".into(), target];
        assert!(panel_event(root, &state, &request).is_ok());
        apply(root, &mut state, r#"["space","shell"]"#)?;
        assert!(panel_event(root, &state, &request).is_err());
        let focus = json!(["focus", request[3]]).to_string();
        apply(root, &mut state, &focus)?;
        assert!(panel_event(root, &state, &request).is_ok());
        apply(root, &mut state, r#"["tab","selector"]"#)?;
        assert!(panel_event(root, &state, &request).is_err());
        Ok(())
    }

    #[test]
    fn agent_frames_follow_the_attachment_across_tabs_and_ignore_the_foreground() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let root = dir.path();
        let mut state = initialize(root)?;
        apply(root, &mut state, r#"["tab","shell","--ssh","builder"]"#)?;
        let source = state.selected().id.clone();
        apply(root, &mut state, r#"["tab","browser"]"#)?;
        let browser = state.selected().id.clone();
        apply(root, &mut state, r#"["space","shell"]"#)?;
        let other = state.selected().id.clone();
        let capture = |id: &str, target: &str| {
            panel_event(
                root,
                &state,
                &[
                    "_panel".into(),
                    id.into(),
                    "screenshot".into(),
                    target.into(),
                ],
            )
        };
        assert_eq!(capture(&source, &browser)?["target"], browser);
        assert!(capture(&source, &other).is_err());
        assert!(capture(&browser, &source).is_err());
        assert!(capture("closed", &browser).is_err());
        for (mode, view, control) in [
            ("off", false, false),
            ("view", true, false),
            ("control", true, true),
        ] {
            fs::write(
                root.join("settings.json"),
                json!({"agentPanelAccess":mode}).to_string(),
            )?;
            let info = inspect(root, &source)?;
            assert_eq!(info["capabilities"]["panel_screenshots"], view);
            assert_eq!(info["capabilities"]["webkit_control"], control);
            assert_eq!(capture(&source, &browser).is_ok(), view);
            let action = ["_panel", &source, "control", &browser, "key", "Enter"].map(String::from);
            assert_eq!(panel_event(root, &state, &action).is_ok(), control);
        }
        fs::write(root.join("settings.json"), b"{")?;
        assert!(
            capture(&source, &browser)
                .unwrap_err()
                .to_string()
                .contains("restricted")
        );
        Ok(())
    }

    #[test]
    fn closing_last_space_preserves_pending_shutdowns_and_excludes_live_panes() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let root = dir.path();
        let mut state = initialize(root)?;
        let local = state.selected().id.clone();
        apply(root, &mut state, r#"["split","shell","--ssh","builder"]"#)?;
        let remote = state.selected().id.clone();
        apply(root, &mut state, &json!(["close", remote]).to_string())?;
        apply(root, &mut state, r#"["tab","browser"]"#)?;
        let space = state.active.clone();
        apply(root, &mut state, &json!(["close", space]).to_string())?;

        let mut restored = load(root)?;
        assert_eq!(restored.closing.len(), 2);
        assert_eq!(restored.closing[&local], "local");
        assert_eq!(restored.closing[&remote], "builder");
        let live = restored.selected().id.clone();
        assert!(restored.inspect(&live)?.get("closing").is_none());
        restored.closing.insert(live.clone(), "local".into());
        assert!(restored.validate().is_err());
        restored.closing.remove(&live);
        restored.closing.insert(remote, "-bad".into());
        assert!(restored.validate().is_err());
        Ok(())
    }

    #[test]
    fn resize_is_incremental_and_closed_terminal_events_cannot_reach_a_neighbor() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let root = temp.path();
        let mut state = initialize(root)?;
        apply(root, &mut state, r#"["split","shell"]"#)?;
        let pane = state.selected().id.clone();
        let tree = json!(&state)["spaces"][0]["tabs"][0]["root"].clone();
        let resize = json!(["resize", tree["id"], "0.37"]).to_string();
        let event = apply(root, &mut state, &resize)?.unwrap();
        assert_eq!(event, json!({"resize":{"id":tree["id"], "ratio":0.37}}));
        assert_eq!(load(root)?, state);
        apply(root, &mut state, &json!(["close", pane]).to_string())?;
        let notify = json!(["--from", pane, "notify", "Session ended"]).to_string();
        assert!(event_for(root, &mut state, &notify, true)?.is_none());
        assert!(apply(root, &mut state, &notify).is_err());
        assert!(state.selected().alert.is_empty());
        Ok(())
    }
    use crate::workspace::Kind;

    #[test]
    fn machine_selection_is_pane_scoped_durable_and_never_retargets_a_session() -> Result<()> {
        let folder = tempfile::tempdir()?;
        let root = folder.path();
        let mut state = initialize(root)?;
        apply(root, &mut state, r#"["space-cwd","/local project"]"#)?;
        apply(root, &mut state, r#"["split","selector"]"#)?;
        let panel = state.selected().id.clone();
        apply(root, &mut state, r#"["target","first","--cwd","~/one"]"#)?;
        assert_eq!(state.selected().id, panel);
        assert_eq!(state.selected().cwd, "~/one");
        apply(root, &mut state, r#"["space-cwd","/pinned"]"#)?;
        apply(root, &mut state, r#"["target","second"]"#)?;
        assert_eq!(state.selected().cwd, "~");
        apply(root, &mut state, r#"["target","second","--cwd","/other"]"#)?;
        let mut state = load(root)?;
        assert_eq!(state.selected().id, panel);
        assert_eq!(state.selected().host, "second");
        assert_eq!(state.selected().cwd, "/other");
        for invalid in [
            r#"["target","bad host"]"#,
            r#"["target","--","-option"]"#,
            r#"["target","first","--cwd","relative"]"#,
            r#"["target","first","--cwd","/bad\nfolder"]"#,
        ] {
            assert!(apply(root, &mut state, invalid).is_err());
            assert_eq!(state.selected().host, "second");
            assert_eq!(state.selected().cwd, "/other");
        }
        apply(root, &mut state, r#"["target","local"]"#)?;
        assert_eq!(state.selected().cwd, "/local project");
        apply(root, &mut state, r#"["target","first","--cwd","~/one"]"#)?;
        assert_eq!(state.selected().cwd, "/pinned");
        apply(root, &mut state, r#"["cwd","/one-off"]"#)?;
        apply(root, &mut state, r#"["target","first"]"#)?;
        apply(root, &mut state, r#"["choose","shell"]"#)?;
        let running = state.selected().clone();
        assert_eq!(running.host, "first");
        assert_eq!(running.cwd, "/one-off");
        assert!(apply(root, &mut state, r#"["target","local"]"#).is_err());
        assert_eq!(*state.selected(), running);
        apply(root, &mut state, r#"["split","selector"]"#)?;
        let pending = state.selected().id.clone();
        apply(root, &mut state, r#"["tab","shell","--local"]"#)?;
        let front = state.selected().clone();
        let change = serde_json::to_string(&["--from", &pending, "target", "third"])?;
        apply(root, &mut state, &change)?;
        assert_eq!(*state.selected(), front);
        assert_eq!(state.pane(&pending).unwrap().host, "third");
        assert_eq!(state.pane(&running.id), Some(&running));
        let choose = serde_json::to_string(&["--from", &pending, "choose", "shell", "--local"])?;
        apply(root, &mut state, &choose)?;
        assert_eq!(state.selected().cwd, "/local project");
        assert_eq!(state.selected().host, "local");
        Ok(())
    }

    #[test]
    fn selector_fills_the_same_split_and_switching_keeps_an_active_session() -> Result<()> {
        let folder = tempfile::tempdir()?;
        let root = folder.path();
        let settings = root.join("settings.json");
        fs::write(&settings, r#"{"defaultPanel":"selector"}"#)?;
        let mut state = initialize(root)?;
        assert_eq!(state.selected().kind, Kind::Selector);
        apply(
            root,
            &mut state,
            r#"["choose","shell","--ssh","builder","--cwd","/work"]"#,
        )?;
        let original = state.selected().clone();
        apply(root, &mut state, r#"["split","--default-panel","--down"]"#)?;
        let mut state = load(root)?;
        assert_eq!(state.selected().kind, Kind::Selector);
        apply(root, &mut state, r#"["choose","codex"]"#)?;
        assert_eq!(state.selected().host, "builder");
        assert_eq!(state.selected().cwd, "/work");
        let agent = state.selected().clone();
        fs::write(
            &settings,
            r#"{"defaultPanel":"browser","browserURL":"https://example.org/"}"#,
        )?;
        apply(root, &mut state, r#"["choose","browser"]"#)?;
        assert_eq!(state.selected().host, "local");
        assert_eq!(state.selected().value, "https://example.org/");
        assert_eq!(state.pane(&original.id), Some(&original));
        assert_eq!(state.pane(&agent.id), Some(&agent));
        assert_eq!(state.spaces[0].tabs[1].active, agent.id);
        assert!(apply(root, &mut state, r#"["choose","shell"]"#).is_err());
        apply(root, &mut state, r#"["space","--default-panel"]"#)?;
        assert_eq!(state.selected().kind, Kind::Browser);
        fs::write(
            &settings,
            r#"{"defaultPanel":"editor","editor":{"custom":true,"program":"nvim","arguments":"."}}"#,
        )?;
        apply(root, &mut state, r#"["tab","--default-panel"]"#)?;
        assert_eq!(state.selected().kind, Kind::Tool);
        assert_eq!(
            serde_json::from_str::<Value>(&state.selected().value)?["arguments"],
            "."
        );
        Ok(())
    }

    #[test]
    fn new_sessions_snapshot_flags_and_respect_access_choices() -> Result<()> {
        let folder = tempfile::tempdir()?;
        let root = folder.path();
        let settings = root.join("settings.json");
        fs::write(
            &settings,
            r#"{"disabledPermissions":["chrome"],"agentArguments":{"codex":"--profile 'test config'"}}"#,
        )?;
        let mut state = initialize(root)?;
        for name in ["chrome", "Google Chrome.app", "com.google.Chrome"] {
            assert!(
                apply(
                    root,
                    &mut state,
                    &serde_json::json!(["app", name]).to_string()
                )
                .is_err()
            );
        }
        apply(root, &mut state, r#"["tab","codex"]"#)?;
        let first = state.selected().id.clone();
        fs::write(&settings, r#"{"agentArguments":{"codex":"--offline"}}"#)?;
        apply(root, &mut state, r#"["tab","codex","--ssh","builder"]"#)?;
        let state = load(root)?;
        assert_eq!(state.selected().agent_arguments, "--offline");
        assert_eq!(
            state.pane(&first).unwrap().agent_arguments,
            "--profile 'test config'"
        );
        Ok(())
    }

    #[test]
    fn only_new_unaddressed_browser_panes_inherit_a_homepage() -> Result<()> {
        let root = tempfile::tempdir()?;
        let path = root.path().join("settings.json");
        fs::write(
            &path,
            r#"{"browserURL":"https://example.org/welcome?q=test#start"}"#,
        )?;
        let mut state = Workspace::new("~");
        apply(root.path(), &mut state, r#"["tab","browser"]"#)?;
        assert_eq!(
            state.selected().value,
            "https://example.org/welcome?q=test#start"
        );
        apply(
            root.path(),
            &mut state,
            r#"["split","browser","--value","https://example.com/"]"#,
        )?;
        assert_eq!(state.selected().value, "https://example.com/");
        fs::write(&path, "{}")?;
        apply(root.path(), &mut state, r#"["tab","browser"]"#)?;
        assert_eq!(state.selected().value, "https://www.google.com/");
        fs::write(&path, r#"{"browser":"chrome"}"#)?;
        apply(root.path(), &mut state, r#"["tab","browser"]"#)?;
        assert!(state.selected().value.is_empty());
        fs::write(&path, r#"{"browserURL":"file:///private/example"}"#)?;
        apply(root.path(), &mut state, r#"["space","browser"]"#)?;
        assert_eq!(state.selected().value, "");
        Ok(())
    }

    #[test]
    fn invalid_edits_and_invalid_snapshots_do_not_destroy_work() -> Result<()> {
        let root = tempfile::tempdir()?;
        let mut state = initialize(root.path())?;
        apply(
            root.path(),
            &mut state,
            r#"["split","shell","--ssh","hermes-test"]"#,
        )?;
        assert!(apply(root.path(), &mut state, r#"["close","missing"]"#).is_err());
        assert_eq!(load(root.path())?, state);
        let snapshot = root.path().join("workspace.json");
        fs::write(&snapshot, b"incomplete")?;
        assert!(initialize(root.path()).is_err());
        assert_eq!(fs::read(snapshot)?, b"incomplete");
        Ok(())
    }
}
