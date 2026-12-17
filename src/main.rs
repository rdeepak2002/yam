mod review;
mod server;
mod session;
mod workspace;

use anyhow::{Context, Result};
use clap::Parser;
use std::io::{self, Write};
use std::{env, path::PathBuf};
use workspace::{Action, Request, Workspace};

// An agent may read a prefix of a large workspace with `head`. A reader
// leaving early does not change the result of an already completed request.
fn reply(text: &str) -> Result<()> {
    match writeln!(io::stdout().lock(), "{text}") {
        Err(error) if error.kind() != io::ErrorKind::BrokenPipe => Err(error.into()),
        _ => Ok(()),
    }
}

fn main() -> Result<()> {
    let root = env::var_os("YAM_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            PathBuf::from(env::var_os("HOME").expect("Set HOME or YAM_HOME")).join(".yam")
        });
    let mut args = env::args().skip(1).collect::<Vec<_>>();
    match args.first().map(String::as_str) {
        Some("serve") => server::serve(root),
        Some("paste-images") => {
            let state = server::load(&root)?;
            let pane = state
                .pane(args.get(1).context("Specify the receiving terminal")?)
                .context("Terminal closed")?;
            anyhow::ensure!(
                pane.kind.is_terminal() && args.get(2) == Some(&pane.host),
                "The receiving terminal changed"
            );
            session::paste_images(pane)
        }
        Some("project" | "language") => {
            let state = server::load(&root)?;
            let mut pane = state
                .pane(args.get(1).context("Specify a project pane")?)
                .context("Project pane closed")?
                .clone();
            // The folder menu can request Changes for this machine's pinned
            // project without changing the running shell's working directory.
            if args[0] == "project"
                && let Some(folder) = state
                    .spaces
                    .iter()
                    .find(|s| s.tabs.iter().any(|t| t.root.pane(&pane.id).is_some()))
                    .and_then(|s| s.directories.get(&pane.host))
                && args.get(2) == Some(folder)
            {
                pane.cwd.clone_from(folder);
            }
            anyhow::ensure!(
                args.get(2) == Some(&pane.cwd) && args.get(3) == Some(&pane.host),
                "The active project changed. Refresh to continue."
            );
            session::project(&pane, args[0] == "language")
        }
        Some("forward") => {
            let state = server::load(&root)?;
            let pane = state
                .pane(args.get(1).context("Specify a preview")?)
                .context("Preview closed")?;
            session::forward(pane)
        }
        Some("attach") => {
            let state = server::load(&root)?;
            let pane = state
                .pane(args.get(1).context("Specify a pane")?)
                .context("Pane closed")?;
            session::attach(&root, pane)
        }
        _ => {
            let mut request = Request::parse();
            if let Action::App {
                file: Some(file), ..
            } = &request.command
                && let Some(i) = args.iter().position(|s| s == "--file")
            {
                args[i + 1] = std::fs::canonicalize(file)?.to_string_lossy().into_owned();
            }
            if let Action::Inspect = request.command {
                let state = server::load(&root)?;
                let id = request
                    .from
                    .or_else(|| env::var("YAM_PANE").ok())
                    .unwrap_or_else(|| state.selected().id.clone());
                let space = server::inspect(&root, &id)?;
                return reply(&serde_json::to_string_pretty(&space)?);
            }
            if let Action::Send { .. } | Action::Capture { .. } = request.command {
                let state = server::load(&root)?;
                if let Action::Capture { id } = &request.command
                    && !state.pane(id).context("Pane closed")?.kind.is_terminal()
                {
                    use base64::{Engine, engine::general_purpose::STANDARD};
                    let source = request
                        .from
                        .or_else(|| env::var("YAM_PANE").ok())
                        .or_else(|| state.capture_source())
                        .context("Open a terminal in this space or pass --from <terminal-id>")?;
                    let shot = server::submit(
                        &root,
                        &["_panel".into(), source, "screenshot".into(), id.clone()],
                    )?;
                    let data = STANDARD
                        .decode(shot["image"].as_str().context("No screenshot received")?)?;
                    let mut file = tempfile::Builder::new()
                        .prefix("yam-")
                        .suffix(".jpg")
                        .tempfile()?;
                    file.write_all(&data)?;
                    return reply(&file.into_temp_path().keep()?.to_string_lossy());
                }
                return session::interact(&state, &request.command);
            }
            if request.from.is_none()
                && let Ok(id) = env::var("YAM_PANE")
            {
                request.from = Some(id.clone());
                args.splice(0..0, ["--from".into(), id]);
            }
            let mut response = server::submit(&root, &args)?;
            if matches!(request.command, Action::List) {
                reply(&serde_json::to_string_pretty(&response["state"])?)
            } else {
                let state: Workspace = serde_json::from_value(response["state"].take())?;
                reply(&server::confirmed_pane(&root, &request, &state)?)
            }
        }
    }
}
