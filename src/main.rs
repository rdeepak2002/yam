mod review;
mod server;
mod session;
mod workspace;

use anyhow::{Context, Result};
use clap::Parser;
use std::{env, path::PathBuf};
use workspace::{Action, Request};

fn main() -> Result<()> {
    let root = env::var_os("YAM_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            PathBuf::from(env::var_os("HOME").expect("Set HOME or YAM_HOME")).join(".yam")
        });
    let mut args = env::args().skip(1).collect::<Vec<_>>();
    match args.first().map(String::as_str) {
        Some("serve") => server::serve(root),
        Some("project" | "language") => {
            let state = server::load(&root)?;
            let pane = state
                .pane(args.get(1).context("Specify a project pane")?)
                .context("Project pane closed")?;
            anyhow::ensure!(
                args.get(2) == Some(&pane.cwd) && args.get(3) == Some(&pane.host),
                "The active project changed. Refresh to continue."
            );
            session::project(pane, args[0] == "language")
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
            let request = Request::parse();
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
                println!(
                    "{}",
                    serde_json::to_string_pretty(&server::inspect(&root, &id)?)?
                );
                return Ok(());
            }
            if let Action::Send { .. } | Action::Capture { .. } = request.command {
                return session::interact(&server::load(&root)?, &request.command);
            }
            if request.from.is_none()
                && let Ok(id) = env::var("YAM_PANE")
            {
                args.splice(0..0, ["--from".into(), id]);
            }
            server::client(&root, &args)
        }
    }
}
