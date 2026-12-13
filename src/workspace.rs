use anyhow::{Context, Result, bail, ensure};
use clap::{Args, Parser, Subcommand, ValueEnum};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::path::Path;
use uuid::Uuid;

fn id() -> String {
    Uuid::new_v4().to_string()
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, ValueEnum, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    Shell,
    Codex,
    Claude,
    Pi,
    Command,
    Browser,
    Window,
    Editor,
    Review,
}

impl Kind {
    pub fn is_terminal(self) -> bool {
        matches!(
            self,
            Self::Shell | Self::Codex | Self::Claude | Self::Pi | Self::Command
        )
    }
}

#[derive(Debug, Clone, Args, Default)]
pub struct Preset {
    #[arg(value_enum)]
    kind: Option<Kind>,
    #[arg(long)]
    ssh: Option<String>,
    #[arg(long, conflicts_with = "ssh")]
    local: bool,
    #[arg(long)]
    cwd: Option<String>,
    #[arg(long)]
    name: Option<String>,
    #[arg(long, allow_hyphen_values = true)]
    value: Option<String>,
    #[arg(long)]
    resume: Option<String>,
    #[arg(long)]
    down: bool,
}

#[derive(Debug, Parser)]
#[command(name = "yam", about = "Control a running YAM workspace")]
pub struct Request {
    #[arg(long, global = true)]
    pub from: Option<String>,
    #[command(subcommand)]
    pub command: Action,
}

#[derive(Debug, Subcommand)]
pub enum Action {
    List,
    Space(Preset),
    Tab(Preset),
    Split(Preset),
    Focus {
        id: String,
    },
    Rename {
        id: String,
        name: String,
    },
    Resize {
        id: String,
        ratio: f64,
    },
    Close {
        id: String,
    },
    Cwd {
        path: String,
    },
    Title {
        title: String,
    },
    Notify {
        message: String,
    },
    Clear,
    /// Show a running web app next to the invoking terminal.
    Preview {
        url: String,
    },
    Navigate {
        value: String,
    },
    Capture {
        id: String,
    },
    Send {
        id: String,
        #[arg(allow_hyphen_values = true)]
        text: String,
        #[arg(long)]
        enter: bool,
    },
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Pane {
    pub id: String,
    pub kind: Kind,
    pub host: String,
    pub cwd: String,
    pub name: String,
    pub title: String,
    pub value: String,
    pub resume: String,
    pub alert: String,
    #[serde(default)]
    pub via: Option<String>,
}

impl Pane {
    fn from_preset(preset: &Preset, previous: Option<&Pane>) -> Result<Self> {
        let kind = preset.kind.unwrap_or(Kind::Shell);
        let host = if preset.local || matches!(kind, Kind::Browser | Kind::Window) {
            "local"
        } else {
            preset
                .ssh
                .as_deref()
                .or(previous.map(|pane| pane.host.as_str()))
                .unwrap_or("local")
        };
        ensure!(
            !host.is_empty()
                && !host.starts_with('-')
                && host
                    .chars()
                    .all(|ch| ch.is_ascii_alphanumeric() || ".-_@".contains(ch)),
            "Use an SSH config alias or user@host"
        );
        ensure!(
            !(matches!(kind, Kind::Browser | Kind::Window) && preset.ssh.is_some()),
            "Window and web views run on the Mac"
        );
        let cwd = preset
            .cwd
            .as_deref()
            .or(previous
                .filter(|pane| pane.host == host)
                .map(|pane| pane.cwd.as_str()))
            .unwrap_or("~");
        let value = preset.value.clone().unwrap_or_default();
        ensure!(
            kind != Kind::Command || !value.trim().is_empty(),
            "Supply a command with --value"
        );
        Ok(Self {
            id: id(),
            kind,
            host: host.to_owned(),
            cwd: cwd.to_owned(),
            name: preset.name.clone().unwrap_or_default(),
            title: String::new(),
            value,
            resume: preset.resume.clone().unwrap_or_default(),
            alert: String::new(),
            via: None,
        })
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(untagged)]
pub enum Layout {
    Leaf(Pane),
    Split {
        id: String,
        down: bool,
        ratio: f64,
        children: Box<[Layout; 2]>,
    },
}

impl Layout {
    fn visit(&self, panes: &mut Vec<String>) {
        match self {
            Self::Leaf(pane) => panes.push(pane.id.clone()),
            Self::Split { children, .. } => {
                for child in children.iter() {
                    child.visit(panes);
                }
            }
        }
    }

    pub fn pane(&self, key: &str) -> Option<&Pane> {
        match self {
            Self::Leaf(pane) => (pane.id == key).then_some(pane),
            Self::Split { children, .. } => children.iter().find_map(|child| child.pane(key)),
        }
    }

    fn find_mut(&mut self, key: &str) -> Option<&mut Self> {
        if self.key() == key {
            return Some(self);
        }
        match self {
            Self::Leaf(_) => None,
            Self::Split { children, .. } => {
                children.iter_mut().find_map(|child| child.find_mut(key))
            }
        }
    }

    fn key(&self) -> &str {
        match self {
            Self::Leaf(pane) => &pane.id,
            Self::Split { id, .. } => id,
        }
    }

    fn remove(&mut self, key: &str) -> bool {
        let Self::Split { children, .. } = self else {
            return false;
        };
        if let Some(index) = children.iter().position(|child| child.key() == key) {
            *self = children[1 - index].clone();
            return true;
        }
        children.iter_mut().any(|child| child.remove(key))
    }

    fn first(&self) -> &Pane {
        match self {
            Self::Leaf(pane) => pane,
            Self::Split { children, .. } => children[0].first(),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Tab {
    pub id: String,
    pub name: String,
    pub active: String,
    pub root: Layout,
}

impl Tab {
    fn new(pane: Pane) -> Self {
        Self {
            id: id(),
            name: String::new(),
            active: pane.id.clone(),
            root: Layout::Leaf(pane),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Space {
    pub id: String,
    pub name: String,
    pub active: String,
    pub tabs: Vec<Tab>,
}

impl Space {
    fn new(tab: Tab, name: String) -> Self {
        Self {
            id: id(),
            name,
            active: tab.id.clone(),
            tabs: vec![tab],
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Workspace {
    pub version: u32,
    pub active: String,
    pub spaces: Vec<Space>,
}

impl Workspace {
    pub fn new(cwd: &str) -> Self {
        let folder = Path::new(cwd)
            .file_name()
            .and_then(|name| name.to_str())
            .unwrap_or("Workspace");
        let pane = Pane::from_preset(
            &Preset {
                cwd: Some(cwd.to_owned()),
                ..Preset::default()
            },
            None,
        )
        .expect("local shell is valid");
        let space = Space::new(Tab::new(pane), folder.to_owned());
        Self {
            version: 1,
            active: space.id.clone(),
            spaces: vec![space],
        }
    }

    pub fn validate(&self) -> Result<()> {
        ensure!(
            self.version == 1,
            "Unrecognized workspace version {}",
            self.version
        );
        ensure!(
            self.spaces.iter().any(|space| space.id == self.active),
            "Missing selected space"
        );
        let mut ids = HashSet::new();
        for space in &self.spaces {
            ensure!(ids.insert(space.id.clone()), "Repeated space");
            ensure!(
                space.tabs.iter().any(|tab| tab.id == space.active),
                "Missing selected tab"
            );
            for tab in &space.tabs {
                ensure!(ids.insert(tab.id.clone()), "Repeated tab");
                ensure!(
                    tab.root.pane(&tab.active).is_some(),
                    "Missing selected pane"
                );
                let mut panes = Vec::new();
                tab.root.visit(&mut panes);
                for key in panes {
                    ensure!(
                        Uuid::try_parse(&key).is_ok() && ids.insert(key),
                        "Invalid pane identity"
                    );
                }
            }
        }
        Ok(())
    }

    pub fn pane_ids(&self) -> Vec<String> {
        let mut ids = vec![];
        for tab in self.spaces.iter().flat_map(|space| &space.tabs) {
            tab.root.visit(&mut ids);
        }
        ids
    }

    pub fn pane(&self, key: &str) -> Option<&Pane> {
        self.spaces
            .iter()
            .flat_map(|space| &space.tabs)
            .find_map(|tab| tab.root.pane(key))
    }

    fn pane_mut(&mut self, key: &str) -> Result<&mut Pane> {
        match self.node_mut(key)? {
            Layout::Leaf(pane) => Ok(pane),
            _ => bail!("Select a pane"),
        }
    }

    fn node_mut(&mut self, key: &str) -> Result<&mut Layout> {
        self.spaces
            .iter_mut()
            .flat_map(|space| &mut space.tabs)
            .find_map(|tab| tab.root.find_mut(key))
            .context("Unknown pane or split")
    }

    pub fn selected(&self) -> &Pane {
        let space = self
            .spaces
            .iter()
            .find(|space| space.id == self.active)
            .unwrap();
        let tab = space
            .tabs
            .iter()
            .find(|tab| tab.id == space.active)
            .unwrap();
        tab.root.pane(&tab.active).unwrap()
    }

    fn focus(&mut self, key: &str) -> Result<()> {
        for space in &mut self.spaces {
            for tab in &mut space.tabs {
                if space.id == key || tab.id == key || tab.root.pane(key).is_some() {
                    self.active.clone_from(&space.id);
                    if space.id != key {
                        space.active.clone_from(&tab.id);
                    }
                    if tab.root.pane(key).is_some() {
                        tab.active = key.to_owned();
                    }
                    return Ok(());
                }
            }
        }
        bail!("Unknown space, tab or pane")
    }

    fn close(&mut self, key: &str) -> Result<()> {
        let mut found = false;
        for space in &mut self.spaces {
            for tab in &mut space.tabs {
                if tab.root.remove(key) {
                    if tab.root.pane(&tab.active).is_none() {
                        tab.active.clone_from(&tab.root.first().id);
                    }
                    return Ok(());
                }
            }
            space.tabs.retain(|tab| {
                let remove = tab.id == key || tab.root.key() == key;
                found |= remove;
                !remove
            });
            if !space.tabs.is_empty() && !space.tabs.iter().any(|tab| tab.id == space.active) {
                space.active.clone_from(&space.tabs[0].id);
            }
        }
        self.spaces.retain(|space| {
            let remove = space.id == key || space.tabs.is_empty();
            found |= remove;
            !remove
        });
        ensure!(found, "Unknown space, tab or pane");
        if self.spaces.is_empty() {
            *self = Self::new("~");
        } else if !self.spaces.iter().any(|space| space.id == self.active) {
            self.active.clone_from(&self.spaces[0].id);
        }
        Ok(())
    }

    pub fn apply(&mut self, request: &Request) -> Result<()> {
        let key = request
            .from
            .clone()
            .unwrap_or_else(|| self.selected().id.clone());
        match &request.command {
            Action::List => {}
            Action::Preview { url } => {
                let origin = self
                    .pane(&key)
                    .context("Unknown preview source")?
                    .host
                    .clone();
                let parsed = url::Url::parse(url)?;
                ensure!(
                    matches!(parsed.scheme(), "http" | "https") && parsed.has_host(),
                    "Preview an HTTP or HTTPS URL"
                );
                let local_service = matches!(
                    parsed.host_str(),
                    Some("localhost" | "127.0.0.1" | "0.0.0.0" | "[::1]")
                );
                ensure!(
                    origin == "local" || local_service,
                    "Use the remote server's loopback URL"
                );
                self.apply(&Request {
                    from: Some(key),
                    command: Action::Split(Preset {
                        kind: Some(Kind::Browser),
                        value: Some(url.clone()),
                        ..Preset::default()
                    }),
                })?;
                if origin != "local" {
                    let id = self.selected().id.clone();
                    self.pane_mut(&id)?.via = Some(origin);
                }
            }
            Action::Space(preset) | Action::Tab(preset) | Action::Split(preset) => {
                self.focus(&key)?;
                let mut pane = Pane::from_preset(preset, Some(self.selected()))?;
                let space = self
                    .spaces
                    .iter_mut()
                    .find(|space| space.id == self.active)
                    .unwrap();
                match request.command {
                    Action::Space(_) => {
                        let name = if pane.name.is_empty() {
                            format!("Space {}", self.spaces.len() + 1)
                        } else {
                            std::mem::take(&mut pane.name)
                        };
                        let space = Space::new(Tab::new(pane), name);
                        self.active.clone_from(&space.id);
                        self.spaces.push(space);
                    }
                    Action::Tab(_) => {
                        let tab = Tab::new(pane);
                        space.active.clone_from(&tab.id);
                        space.tabs.push(tab);
                    }
                    _ => {
                        let tab = space
                            .tabs
                            .iter_mut()
                            .find(|tab| tab.id == space.active)
                            .unwrap();
                        let target = tab.root.find_mut(&tab.active).context("Unknown target")?;
                        tab.active.clone_from(&pane.id);
                        *target = Layout::Split {
                            id: id(),
                            down: preset.down,
                            ratio: 0.5,
                            children: Box::new([target.clone(), Layout::Leaf(pane)]),
                        };
                    }
                }
            }
            Action::Focus { id } => {
                self.focus(id)?;
                let active = self.selected().id.clone();
                self.pane_mut(&active)?.alert.clear();
            }
            Action::Rename { id, name } => {
                for space in &mut self.spaces {
                    if space.id == *id {
                        ensure!(!name.is_empty(), "Provide a name for this space");
                        space.name.clone_from(name);
                        return Ok(());
                    }
                    for tab in &mut space.tabs {
                        if tab.id == *id {
                            tab.name.clone_from(name);
                            return Ok(());
                        }
                    }
                }
                self.pane_mut(id)?.name.clone_from(name);
            }
            Action::Resize { id, ratio } => {
                ensure!((0.02..=0.98).contains(ratio), "Invalid split ratio");
                let Layout::Split { ratio: current, .. } = self.node_mut(id)? else {
                    bail!("Select a divider")
                };
                *current = *ratio;
            }
            Action::Close { id } => self.close(id)?,
            Action::Cwd { path } => {
                ensure!(!path.is_empty(), "Provide a folder");
                self.pane_mut(&key)?.cwd.clone_from(path);
            }
            Action::Title { title } => self.pane_mut(&key)?.title.clone_from(title),
            Action::Notify { message } => self.pane_mut(&key)?.alert.clone_from(message),
            Action::Clear => self.pane_mut(&key)?.alert.clear(),
            Action::Navigate { value } => self.pane_mut(&key)?.value.clone_from(value),
            Action::Capture { .. } | Action::Send { .. } => bail!("Expected a workspace command"),
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn run(state: &mut Workspace, args: &[&str]) -> Result<()> {
        let mut next = state.clone();
        next.apply(&Request::try_parse_from(
            std::iter::once("yam").chain(args.iter().copied()),
        )?)?;
        next.validate()?;
        *state = next;
        Ok(())
    }

    #[test]
    fn mixed_tree_survives_restore_and_collapse() -> Result<()> {
        let mut state = Workspace::new("/tmp/example");
        let first = state.selected().id.clone();
        run(&mut state, &["split", "codex", "--ssh", "hermes-test"])?;
        let second = state.selected().id.clone();
        assert_eq!(state.selected().cwd, "~");
        run(&mut state, &["split", "browser", "--down"])?;
        assert_eq!(state.selected().host, "local");
        let encoded = serde_json::to_vec(&state)?;
        let mut restored: Workspace = serde_json::from_slice(&encoded)?;
        assert_eq!(restored, state);
        run(&mut restored, &["close", &second])?;
        run(&mut restored, &["focus", &first])?;
        assert_eq!(restored.selected().cwd, "/tmp/example");
        assert_eq!(restored.pane_ids().len(), 2);
        Ok(())
    }

    #[test]
    fn background_updates_preserve_focus_and_explicit_name() -> Result<()> {
        let mut state = Workspace::new("/tmp");
        let first = state.selected().id.clone();
        run(&mut state, &["rename", &first, "My Agent"])?;
        run(&mut state, &["tab", "pi"])?;
        let second = state.selected().id.clone();
        run(&mut state, &["--from", &first, "title", "Auto"])?;
        run(&mut state, &["--from", &first, "notify", "Ready"])?;
        assert_eq!(state.selected().id, second);
        assert_eq!(state.pane(&first).unwrap().name, "My Agent");
        run(&mut state, &["close", &second])?;
        run(&mut state, &["close", &first])?;
        assert_ne!(state.selected().id, first);
        Ok(())
    }

    #[test]
    fn remote_preview_is_local_and_opens_in_the_invoking_tab() -> Result<()> {
        let mut state = Workspace::new("/tmp");
        run(&mut state, &["tab", "codex", "--ssh", "hermes-test"])?;
        let source = state.selected().id.clone();
        run(&mut state, &["space", "shell", "--local"])?;
        let url = "http://localhost:4321/project?q=welcome#section";
        run(&mut state, &["--from", &source, "preview", url])?;
        let browser = state.selected();
        assert_eq!(browser.host, "local");
        assert_eq!(browser.via.as_deref(), Some("hermes-test"));
        assert_eq!(browser.value, url);
        let tab = &state.spaces[0].tabs[1];
        assert_eq!(tab.active, browser.id);
        assert!(tab.root.pane(&source).is_some());
        assert!(
            run(
                &mut state,
                &["--from", &source, "preview", "file:///etc/passwd"]
            )
            .is_err()
        );
        Ok(())
    }

    #[test]
    fn invalid_preset_cannot_become_an_ssh_option() {
        let mut state = Workspace::new("/tmp");
        assert!(run(&mut state, &["space", "--ssh=-oProxyCommand=bad"]).is_err());
        assert!(run(&mut state, &["split", "command"]).is_err());
        assert_eq!(state.pane_ids().len(), 1);
    }
}
