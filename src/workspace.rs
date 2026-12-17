use crate::review::{Comment, ReviewAction};
use anyhow::{Context, Result, bail, ensure};
use clap::{Args, Parser, Subcommand, ValueEnum};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashSet};
use std::path::Path;
use uuid::Uuid;

fn id() -> String {
    Uuid::new_v4().to_string()
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, ValueEnum, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    Selector,
    Shell,
    Codex,
    Claude,
    Pi,
    Command,
    Tool,
    Browser,
    Window,
    Editor,
    Review,
}

impl Kind {
    pub fn is_terminal(self) -> bool {
        matches!(
            self,
            Self::Shell | Self::Codex | Self::Claude | Self::Pi | Self::Command | Self::Tool
        )
    }
}

#[derive(Debug, Clone, Args, Default)]
pub struct Preset {
    #[arg(value_enum)]
    kind: Option<Kind>,
    /// Use the desktop's current new-panel preference.
    #[arg(long, conflicts_with = "kind")]
    default_panel: bool,
    #[arg(skip)]
    agent_arguments: String,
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
    /// Origin pane (defaults to YAM_PANE, then the focused pane). For navigate this is the pane to change.
    #[arg(long, global = true)]
    pub from: Option<String>,
    #[command(subcommand)]
    pub command: Action,
}

#[derive(Default, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct PanelSettings {
    #[serde(default)]
    disabled_permissions: HashSet<String>,
    #[serde(default)]
    agent_arguments: std::collections::HashMap<String, String>,
    pub resume_terminal_agents: Option<bool>,
    agent_panel_access: Option<String>,
    default_panel: Option<String>,
    #[serde(rename = "browserURL")]
    browser_url: Option<String>,
    browser: Option<String>,
    editor: Option<serde_json::Value>,
}

impl PanelSettings {
    pub fn load(path: &Path) -> Self {
        match std::fs::read(path) {
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Self::default(),
            bytes => bytes
                .ok()
                .and_then(|data| serde_json::from_slice(&data).ok())
                .unwrap_or_else(|| Self {
                    disabled_permissions: HashSet::from(["screen".into()]),
                    agent_panel_access: Some("off".into()),
                    ..Self::default()
                }),
        }
    }

    fn windows(&self) -> bool {
        !self.disabled_permissions.contains("screen")
            && !self.disabled_permissions.contains("accessibility")
    }

    fn chrome(&self) -> bool {
        self.windows() && !self.disabled_permissions.contains("chrome")
    }

    pub fn allows_panel_request(&self, operation: &str) -> bool {
        let access = self.agent_panel_access.as_deref().unwrap_or("control");
        matches!(
            (access, operation),
            ("control" | "view", "screenshot") | ("control", "control")
        )
    }

    pub fn capabilities(&self) -> serde_json::Value {
        serde_json::json!({
            "native_windows": self.windows(), "chrome_automation": self.chrome(), "webkit": true,
            "panel_screenshots": self.allows_panel_request("screenshot"),
            "webkit_control": self.allows_panel_request("control")
        })
    }

    fn arguments(&self, kind: Kind) -> &str {
        let key = match kind {
            Kind::Codex => "codex",
            Kind::Claude => "claude",
            Kind::Pi => "pi",
            _ => return "",
        };
        self.agent_arguments.get(key).map_or("", String::as_str)
    }

    fn configure(self, preset: &mut Preset, choosing: bool) {
        if preset.default_panel {
            preset.kind = Some(
                match self
                    .default_panel
                    .as_deref()
                    .and_then(|s| Kind::from_str(s, false).ok())
                {
                    Some(
                        kind @ (Kind::Shell
                        | Kind::Browser
                        | Kind::Editor
                        | Kind::Codex
                        | Kind::Claude
                        | Kind::Pi),
                    ) => kind,
                    _ => Kind::Selector,
                },
            );
        }
        preset.agent_arguments = self
            .arguments(preset.kind.unwrap_or(Kind::Shell))
            .to_owned();
        if preset.value.is_some() {
            return;
        }
        if preset.kind == Some(Kind::Editor)
            && (choosing || preset.default_panel)
            && let Some(ref editor) = self.editor
            && editor["custom"] == true
            && let Some(program) = editor["program"].as_str().filter(|s| !s.trim().is_empty())
        {
            preset.kind = Some(Kind::Tool);
            preset.name = Some(program.to_string());
            preset.value = Some(
                serde_json::json!({
                    "program": program, "arguments": editor["arguments"].as_str().unwrap_or("")
                })
                .to_string(),
            );
        }
        let default_google = self.browser.as_deref() != Some("chrome") || !self.chrome();
        if preset.kind == Some(Kind::Browser)
            && let Some(address) = self
                .browser_url
                .or_else(|| default_google.then(|| "https://www.google.com/".into()))
                .and_then(|v| url::Url::parse(&v).ok())
            && matches!(address.scheme(), "http" | "https")
            && address.has_host()
            && address.username().is_empty()
            && address.password().is_none()
        {
            preset.value = Some(address.into());
        }
    }
}

impl Request {
    pub fn set_defaults(&mut self, path: &Path) -> Result<()> {
        if let Action::App { name, .. } = &self.command {
            let options = PanelSettings::load(path);
            ensure!(
                options.windows(),
                "Live app panels are disabled in YAM permissions. Use a WebKit preview instead."
            );
            let lower = name.trim().to_ascii_lowercase();
            let chrome = matches!(
                lower.trim_end_matches(".app"),
                "chrome" | "google chrome" | "com.google.chrome"
            );
            ensure!(
                !chrome || options.chrome(),
                "Chrome automation is disabled in YAM permissions."
            );
        }
        let choosing = matches!(self.command, Action::Choose(_));
        let (Action::Split(preset)
        | Action::Tab(preset)
        | Action::Space(preset)
        | Action::Choose(preset)) = &mut self.command
        else {
            return Ok(());
        };
        if preset.default_panel
            || matches!(
                preset.kind,
                Some(Kind::Window | Kind::Browser | Kind::Codex | Kind::Claude | Kind::Pi)
            )
            || choosing
        {
            let options = PanelSettings::load(path);
            ensure!(
                preset.kind != Some(Kind::Window) || options.windows(),
                "Live app panels are disabled in YAM permissions."
            );
            options.configure(preset, choosing);
        }
        Ok(())
    }
}

#[derive(Debug, Subcommand)]
pub enum Action {
    List,
    /// Describe the caller's space, its tabs and what each pane is displaying.
    Inspect,
    #[command(flatten)]
    Review(ReviewAction),
    /// Open or reuse a live local application pane next to the caller.
    App {
        name: String,
        #[command(flatten)]
        target: WindowTarget,
        /// Local project document to reopen after the source process exits.
        #[arg(long, conflicts_with = "url")]
        file: Option<String>,
        /// HTTP(S) page to open in the user's installed browser.
        #[arg(long)]
        url: Option<String>,
    },
    Space(Preset),
    Tab(Preset),
    /// Split the origin pane or reuse a matching editor/review. Prints its ID in the origin space.
    Split(Preset),
    /// Open a project-relative file in an existing editor or PDF pane without moving focus. Prints the target ID.
    Open {
        /// Editor ID from yam inspect, in the origin pane's space.
        #[arg(long)]
        pane: String,
        /// Path relative to that editor's folder, on that editor's machine.
        file: String,
    },
    /// Fill a selector or switch panels while preserving the terminal in an adjacent tab.
    Choose(Preset),
    /// Select a machine for an empty panel. Running sessions cannot be retargeted.
    Target {
        host: String,
        /// Default folder when this space has no folder pinned for the machine.
        #[arg(long)]
        cwd: Option<String>,
    },
    Focus {
        id: String,
    },
    /// Move a space or tab before (or after) another item in its list.
    Reorder {
        id: String,
        target: String,
        #[arg(long)]
        after: bool,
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
    /// Pin a folder for new panels on the selected machine. Omit it to follow the active panel.
    SpaceCwd {
        path: Option<String>,
    },
    Title {
        title: String,
    },
    #[command(hide = true)]
    Caption {
        title: String,
    },
    Notify {
        message: String,
        /// Preserve a specific pending request when reporting turn completion.
        #[arg(long)]
        if_idle: bool,
    },
    Clear {
        /// Clear only a matching alert so a delayed callback cannot dismiss a newer request.
        #[arg(long)]
        if_message: Option<String>,
    },
    /// Show a running web app next to the invoking terminal.
    Preview {
        url: String,
    },
    /// Open an HTTPS page on the Mac without routing through the SSH host.
    Browser {
        url: String,
    },
    /// Change the --from pane's value and print that pane's ID. For files prefer open --pane ID FILE.
    Navigate {
        value: String,
    },
    #[command(hide = true)]
    Reattach {
        value: String,
    },
    /// Print a terminal transcript or save a native panel screenshot as a private JPEG.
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
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub agent_arguments: String,
    pub alert: String,
    #[serde(default)]
    pub via: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub launch: Option<Box<AppLaunch>>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct AppLaunch {
    pub application: String,
    pub file: Option<String>,
    pub url: Option<String>,
    #[serde(flatten)]
    pub target: WindowTarget,
}

#[derive(Debug, Clone, Default, PartialEq, clap::Args, Serialize, Deserialize)]
pub struct WindowTarget {
    /// Only attach to an existing Mac process. Never launch a replacement.
    #[arg(long, conflicts_with_all = ["file", "url", "new"], value_parser = clap::value_parser!(i32).range(1..))]
    pub pid: Option<i32>,
    /// Match the exact window title, optionally within --pid.
    #[arg(long, conflicts_with_all = ["file", "url", "new"], allow_hyphen_values = true)]
    pub window_title: Option<String>,
    /// Select this macOS window number.
    #[arg(long, conflicts_with_all = ["file", "url", "new"], value_parser = clap::value_parser!(u32).range(1..))]
    pub window_id: Option<u32>,
    /// Start a separate instance instead of reusing a running app.
    #[arg(long, conflicts_with_all = ["file", "url"])]
    #[serde(default)]
    pub new: bool,
}

// Only expose the window identity. A saved WindowSource may contain private
// document paths and browser addresses that are not part of inspect.
#[derive(Deserialize)]
struct SourceIdentity {
    application: String,
    bundle: String,
    pid: i32,
    title: String,
    window: u32,
}

impl Pane {
    fn window_source(&self) -> Option<SourceIdentity> {
        use base64::{Engine, engine::general_purpose::STANDARD};
        if self.kind != Kind::Window {
            return None;
        }
        serde_json::from_slice(&STANDARD.decode(&self.value).ok()?).ok()
    }
}

fn validate_directory(path: &str) -> Result<()> {
    ensure!(
        (path == "~" || path.starts_with("~/") || path.starts_with('/'))
            && !path.contains(['\0', '\n', '\r']),
        "Enter a full path or a path beginning with ~/"
    );
    Ok(())
}

fn validate_host(host: &str) -> Result<()> {
    ensure!(
        !host.is_empty()
            && !host.starts_with('-')
            && host
                .chars()
                .all(|ch| ch.is_ascii_alphanumeric() || ".-_@".contains(ch)),
        "Use an SSH config alias or user@host"
    );
    Ok(())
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
        validate_host(host)?;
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
        if kind == Kind::Tool {
            let tool: serde_json::Value = serde_json::from_str(&value)?;
            ensure!(
                tool["program"]
                    .as_str()
                    .is_some_and(|s| !s.trim().is_empty()),
                "Choose an executable"
            );
        }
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
            agent_arguments: preset.agent_arguments.clone(),
            alert: String::new(),
            via: None,
            launch: None,
        })
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(untagged)]
pub enum Layout {
    Leaf(Box<Pane>),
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

    fn find_pane(&self, matches: &impl Fn(&Pane) -> bool) -> Option<&Pane> {
        match self {
            Self::Leaf(pane) => matches(pane).then_some(pane),
            Self::Split { children, .. } => {
                children.iter().find_map(|child| child.find_pane(matches))
            }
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
            root: Layout::Leaf(Box::new(pane)),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Space {
    pub id: String,
    pub name: String,
    // Decouple scenery from the sidebar order. Older snapshots start at
    // zero and receive distinct slots in their original order on load.
    #[serde(default)]
    pub theme_slot: usize,
    // Treat names from older snapshots as user-owned.
    #[serde(default)]
    pub automatic: bool,
    // A shell caption can replace a pane title while a space has a manual name.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    work_title: String,
    pub active: String,
    pub tabs: Vec<Tab>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub directories: BTreeMap<String, String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub comments: Vec<Comment>,
}

impl Space {
    fn new(tab: Tab, name: String, automatic: bool) -> Self {
        Self {
            id: id(),
            name,
            theme_slot: 0,
            automatic,
            work_title: String::new(),
            active: tab.id.clone(),
            tabs: vec![tab],
            directories: BTreeMap::new(),
            comments: vec![],
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Workspace {
    pub version: u32,
    pub active: String,
    pub spaces: Vec<Space>,
    /// Explicitly closed terminal IDs and their hosts. Kept in the same
    /// atomic snapshot as the layout until the host confirms shutdown.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub closing: BTreeMap<String, String>,
}

impl Workspace {
    /// Agent-visible metadata only. Commands, environment, alerts, capture
    /// handles and URL credentials do not belong in the remote control plane.
    pub fn inspect(&self, source: &str) -> Result<serde_json::Value> {
        use serde_json::json;
        let space = self
            .spaces
            .iter()
            .find(|s| s.tabs.iter().any(|t| t.root.pane(source).is_some()))
            .context("Unknown pane")?;
        let tabs: Vec<_> = space.tabs.iter().map(|tab| {
            let mut keys = Vec::new();
            tab.root.visit(&mut keys);
            let panes: Vec<_> = keys.iter().filter_map(|id| tab.root.pane(id)).map(|pane| {
                let url = (pane.kind == Kind::Browser).then(|| url::Url::parse(&pane.value).ok()).flatten()
                    .filter(|url| matches!(url.scheme(), "http" | "https"))
                    .map(|url| format!("{}{}", url.origin().ascii_serialization(), url.path()));
                let window = pane.window_source();
                let mut info = json!({
                    "id":pane.id, "kind":pane.kind, "host":pane.host, "via":pane.via, "url":url,
                    "file": (pane.kind == Kind::Editor).then_some(&pane.value),
                    "name":pane.name, "title":pane.title, "cwd":pane.cwd, "needs_attention":!pane.alert.is_empty()
                });
                if pane.kind == Kind::Window {
                    info["window"] = window.map_or(serde_json::Value::Null, |w| json!({
                        "pid":w.pid, "window_id":w.window, "title":w.title, "application":w.application, "bundle":w.bundle
                    }));
                    info["capture"] = json!("screenshot");
                }
                info
            }).collect();
            json!({"id":tab.id, "name":tab.name, "active_pane":tab.active, "panes":panes})
        }).collect();
        let comments: Vec<_> = space.comments.iter().filter(|c| !c.resolved).collect();
        Ok(
            json!({"id":space.id, "name":space.name, "in_foreground":self.active==space.id,
            "review_comments": comments,
            "your_pane":source, "active_tab":space.active, "tabs":tabs}),
        )
    }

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
        let space = Space::new(Tab::new(pane), folder.to_owned(), true);
        Self {
            version: 1,
            active: space.id.clone(),
            spaces: vec![space],
            closing: BTreeMap::new(),
        }
    }

    pub fn assign_theme_slots(&mut self) {
        let mut used = HashSet::new();
        let mut next = 0;
        for space in &mut self.spaces {
            if !used.insert(space.theme_slot) {
                while !used.insert(next) {
                    next += 1;
                }
                space.theme_slot = next;
            }
        }
    }

    // Only a brand-new workspace uses this preference. Restoring a snapshot
    // must never start another agent, even if the user changed the default.
    pub fn set_first_panel(&mut self, settings: &Path) -> Result<()> {
        let options = PanelSettings::load(settings);
        if options.default_panel.is_none() {
            return Ok(());
        }
        let mut preset = Preset {
            default_panel: true,
            ..Default::default()
        };
        options.configure(&mut preset, true);
        let pane = Pane::from_preset(&preset, Some(self.selected()))?;
        self.spaces[0].tabs[0] = Tab::new(pane);
        self.spaces[0].active = self.spaces[0].tabs[0].id.clone();
        Ok(())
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
        for (key, host) in &self.closing {
            ensure!(
                Uuid::try_parse(key)?.to_string() == *key,
                "Invalid closed terminal ID"
            );
            validate_host(host)?;
            ids.insert(key.clone());
        }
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

    pub fn pane_in_space(&self, origin: &str, target: &str) -> Result<&Pane> {
        self.spaces
            .iter()
            .find(|space| space.tabs.iter().any(|t| t.root.pane(origin).is_some()))
            .context("Origin pane closed or unknown")?
            .tabs
            .iter()
            .find_map(|t| t.root.pane(target))
            .context("Choose a pane in the origin space with yam inspect")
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

    /// A standalone CLI has no YAM_PANE. A focused window cannot act as
    /// an agent, so prefer a terminal in its tab, then in its own space.
    pub fn capture_source(&self) -> Option<String> {
        let selected = self.selected();
        if selected.kind.is_terminal() {
            return Some(selected.id.clone());
        }
        let space = self.spaces.iter().find(|s| s.id == self.active)?;
        let mut tabs: Vec<_> = space.tabs.iter().collect();
        tabs.sort_by_key(|tab| tab.id != space.active);
        tabs.into_iter().find_map(|tab| {
            let mut ids = vec![];
            tab.root.visit(&mut ids);
            ids.into_iter()
                .find(|id| tab.root.pane(id).is_some_and(|p| p.kind.is_terminal()))
        })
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

    fn matching_sibling(&self, source: &str, matches: impl Fn(&Pane) -> bool) -> Option<String> {
        let tab = self
            .spaces
            .iter()
            .flat_map(|s| &s.tabs)
            .find(|tab| tab.root.pane(source).is_some())?;
        tab.root.find_pane(&matches).map(|pane| pane.id.clone())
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

    fn reorder(&mut self, id: &str, target: &str, after: bool) -> Result<()> {
        // Resolve both IDs when the drop arrives. Another client may have
        // opened or closed a tab since the drag began.
        fn move_item<T>(
            items: &mut Vec<T>,
            id: &str,
            target: &str,
            after: bool,
            key: impl Fn(&T) -> &str,
        ) -> Result<()> {
            let index = |wanted: &str| items.iter().position(|item| key(item) == wanted);
            let from = index(id).context("The dragged item is no longer available")?;
            let anchor = index(target).context("Choose a destination in the same list")?;
            if from != anchor {
                let to = anchor + usize::from(after) - usize::from(from < anchor);
                let item = items.remove(from);
                items.insert(to, item);
            }
            Ok(())
        }

        if let Some(space) = self
            .spaces
            .iter_mut()
            .find(|s| s.tabs.iter().any(|t| t.id == id))
        {
            move_item(&mut space.tabs, id, target, after, |tab| &tab.id)
        } else {
            move_item(&mut self.spaces, id, target, after, |space| &space.id)
        }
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
            *self = Self {
                closing: std::mem::take(&mut self.closing),
                ..Self::new("~")
            };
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
            Action::List | Action::Inspect => {}
            Action::Review(action) => {
                let (comments, review) = self
                    .spaces
                    .iter_mut()
                    .find_map(|space| {
                        let review = space.tabs.iter().find_map(|tab| tab.root.pane(&key))?;
                        (review.kind == Kind::Review).then_some((&mut space.comments, review))
                    })
                    .context("Select a Changes pane")?;
                action.apply(comments, review)?;
            }
            Action::App {
                name,
                file,
                url,
                target,
            } => {
                if let Some(title) = &target.window_title {
                    ensure!(
                        !title.trim().is_empty() && title.len() <= 1024 && !title.contains('\0'),
                        "Enter a window title of 1 to 1024 bytes"
                    );
                }
                let name = name.trim();
                let name = if name.eq_ignore_ascii_case("chrome") {
                    "Google Chrome"
                } else {
                    name
                };
                ensure!(
                    !name.is_empty()
                        && name.len() < 160
                        && name.chars().any(char::is_alphanumeric)
                        && name
                            .chars()
                            .all(|c| c.is_alphanumeric() || ".-_ ()+".contains(c)),
                    "Use an installed application name or bundle ID"
                );
                self.focus(&key)?;
                let file = file
                    .as_deref()
                    .map(|path| {
                        ensure!(
                            self.selected().host == "local",
                            "Documents must already be on the Mac"
                        );
                        let path = Path::new(path);
                        ensure!(
                            path.is_absolute() && path.is_file(),
                            "Supply the full path of a local document"
                        );
                        Ok::<_, anyhow::Error>(path.canonicalize()?.to_string_lossy().into_owned())
                    })
                    .transpose()?;
                if let Some(target) = url {
                    let parsed = url::Url::parse(target)?;
                    ensure!(
                        matches!(parsed.scheme(), "http" | "https")
                            && parsed.has_host()
                            && parsed.username().is_empty()
                            && parsed.password().is_none(),
                        "Expected an HTTP or HTTPS address without credentials"
                    );
                }
                let launch = AppLaunch {
                    application: name.to_owned(),
                    file,
                    url: url.clone(),
                    target: target.clone(),
                };
                let value = format!("app:{name}");
                if !target.new
                    && let Some(id) = self.matching_sibling(&key, |pane| {
                        if pane.kind != Kind::Window {
                            return false;
                        }
                        if launch.file.is_some() || launch.url.is_some() {
                            return pane.launch.as_deref() == Some(&launch);
                        }
                        if let Some(w) = pane.window_source() {
                            return (w.application.eq_ignore_ascii_case(name)
                                || w.bundle.eq_ignore_ascii_case(name))
                                && target.pid.is_none_or(|pid| pid == w.pid)
                                && target.window_id.is_none_or(|id| id == w.window)
                                && target
                                    .window_title
                                    .as_ref()
                                    .is_none_or(|title| *title == w.title);
                        }
                        pane.launch.as_deref() == Some(&launch)
                            || (*target == WindowTarget::default()
                                && pane.value.eq_ignore_ascii_case(&value))
                    })
                {
                    return self.focus(&id);
                }
                self.apply(&Request {
                    from: Some(key),
                    command: Action::Split(Preset {
                        kind: Some(Kind::Window),
                        value: Some(value),
                        ..Preset::default()
                    }),
                })?;
                let id = self.selected().id.clone();
                let pane = self.pane_mut(&id)?;
                pane.title = name.to_owned();
                pane.launch = Some(Box::new(launch));
            }
            Action::Preview { url } | Action::Browser { url } => {
                let origin = self
                    .pane(&key)
                    .context("Unknown preview source")?
                    .host
                    .clone();
                let parsed = url::Url::parse(url)?;
                ensure!(
                    matches!(parsed.scheme(), "http" | "https")
                        && parsed.has_host()
                        && parsed.username().is_empty()
                        && parsed.password().is_none(),
                    "Preview an HTTP or HTTPS URL without credentials"
                );
                let local_service = matches!(
                    parsed.host_str(),
                    Some("localhost" | "127.0.0.1" | "0.0.0.0" | "[::1]")
                );
                let via = if matches!(request.command, Action::Browser { .. }) {
                    ensure!(
                        parsed.scheme() == "https"
                            && parsed.domain().is_some_and(|domain| {
                                let name = domain.trim_end_matches('.');
                                name.contains('.')
                                    && !name.ends_with(".localhost")
                                    && !name.ends_with(".local")
                            }),
                        "Use a named HTTPS website. For loopback use preview."
                    );
                    None
                } else {
                    ensure!(
                        origin == "local" || local_service,
                        "Use the remote server's loopback URL"
                    );
                    (origin != "local").then_some(origin)
                };
                if let Some(id) = self.matching_sibling(&key, |pane| {
                    pane.kind == Kind::Browser && pane.via == via && pane.value == *url
                }) {
                    return self.focus(&id);
                }
                self.apply(&Request {
                    from: Some(key),
                    command: Action::Split(Preset {
                        kind: Some(Kind::Browser),
                        value: Some(url.clone()),
                        ..Preset::default()
                    }),
                })?;
                let id = self.selected().id.clone();
                self.pane_mut(&id)?.via = via;
            }
            Action::Choose(preset)
            | Action::Space(preset)
            | Action::Tab(preset)
            | Action::Split(preset) => {
                self.focus(&key)?;
                let mut pane = Pane::from_preset(preset, Some(self.selected()))?;
                let choosing = matches!(request.command, Action::Choose(_));
                let changing_host = self.selected().host != pane.host;
                let empty_editor =
                    self.selected().kind == Kind::Editor && self.selected().value.is_empty();
                let keep = self.selected().kind.is_terminal()
                    && matches!(
                        pane.kind,
                        Kind::Browser | Kind::Editor | Kind::Tool | Kind::Review
                    );
                if choosing {
                    ensure!(
                        self.selected().kind == Kind::Selector
                            || keep
                            || (empty_editor
                                && pane.kind == Kind::Editor
                                && (!pane.value.is_empty() || preset.cwd.is_some())),
                        "Choose a new panel or switch a terminal to Browser, Editor or Changes"
                    );
                    ensure!(pane.kind != Kind::Selector, "Select a panel type");
                }
                let space = self
                    .spaces
                    .iter_mut()
                    .find(|space| space.id == self.active)
                    .unwrap();

                // Keep an empty panel's one-off folder only on its own host.
                // A new space starts without the previous pins.
                if (matches!(request.command, Action::Tab(_) | Action::Split(_))
                    || (choosing && changing_host))
                    && preset.cwd.is_none()
                    && let Some(path) = space.directories.get(&pane.host)
                {
                    pane.cwd.clone_from(path);
                }
                // Resolve duplicates here, while processing the request. Two rapid
                // clicks and simultaneous agent requests may see the same UI snapshot.
                // Opening a folder replaces this empty editor in the split,
                // even if another tab is browsing the same directory.
                let replacing_folder =
                    choosing && empty_editor && pane.kind == Kind::Editor && pane.value.is_empty();
                if !matches!(request.command, Action::Space(_))
                    && !replacing_folder
                    && matches!(pane.kind, Kind::Editor | Kind::Review)
                    && let Some(existing) = space.tabs.iter().find_map(|tab| {
                        tab.root.find_pane(&|open| {
                            open.kind == pane.kind
                                && open.host == pane.host
                                && Path::new(&open.cwd) == Path::new(&pane.cwd)
                                && (pane.kind == Kind::Review || open.value == pane.value)
                        })
                    })
                {
                    let target = existing.id.clone();
                    if pane.kind == Kind::Review && !pane.value.is_empty() {
                        self.pane_mut(&target)?.value = pane.value;
                    }
                    if choosing && !keep {
                        self.close(&key)?;
                    }
                    return self.focus(&target);
                }
                match request.command {
                    Action::Choose(_) => {
                        let index = space
                            .tabs
                            .iter()
                            .position(|t| t.id == space.active)
                            .unwrap();
                        let tab = &mut space.tabs[index];
                        let Some(Layout::Leaf(target)) = tab.root.find_mut(&key) else {
                            bail!("Panel closed")
                        };
                        tab.active.clone_from(&pane.id);
                        let previous = std::mem::replace(target.as_mut(), pane);
                        if keep {
                            space.tabs.insert(index + 1, Tab::new(previous));
                        }
                    }

                    Action::Space(_) => {
                        let automatic = pane.name.is_empty();
                        let name = if automatic {
                            format!("Space {}", self.spaces.len() + 1)
                        } else {
                            std::mem::take(&mut pane.name)
                        };
                        let space = Space::new(Tab::new(pane), name, automatic);
                        self.active.clone_from(&space.id);
                        self.spaces.push(space);
                        self.assign_theme_slots();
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
                            children: Box::new([target.clone(), Layout::Leaf(Box::new(pane))]),
                        };
                    }
                }
            }
            Action::Focus { id } => {
                self.focus(id)?;
                let active = self.selected().id.clone();
                self.pane_mut(&active)?.alert.clear();
            }
            Action::Reorder { id, target, after } => self.reorder(id, target, *after)?,
            Action::Rename { id, name } => {
                for space in &mut self.spaces {
                    if space.id == *id {
                        space.automatic = name.trim().is_empty();
                        space.name = match (space.automatic, space.work_title.is_empty()) {
                            (false, _) => name.trim().to_owned(),
                            (true, false) => space.work_title.clone(),
                            (true, true) => "Workspace".into(),
                        };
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
            Action::Target { host, cwd } => {
                validate_host(host)?;
                if let Some(path) = cwd {
                    validate_directory(path)?;
                }
                let space = self
                    .spaces
                    .iter()
                    .find(|space| space.tabs.iter().any(|tab| tab.root.pane(&key).is_some()))
                    .context("Panel closed")?;
                let directory = space.directories.get(host).or(cwd.as_ref()).cloned();
                let pane = self.pane_mut(&key)?;
                ensure!(
                    pane.kind == Kind::Selector,
                    "Only an empty panel can change machines"
                );
                // Re-selecting the current machine must preserve a one-off folder.
                if pane.host != *host || cwd.is_some() {
                    pane.host.clone_from(host);
                    pane.cwd = directory.unwrap_or_else(|| "~".into());
                }
            }
            Action::Cwd { path } => {
                ensure!(!path.is_empty(), "Provide a folder");
                self.pane_mut(&key)?.cwd.clone_from(path);
            }
            Action::SpaceCwd { path } => {
                let pane = self.pane_mut(&key)?;
                let host = pane.host.clone();
                if let Some(path) = path {
                    validate_directory(path)?;
                    if pane.kind == Kind::Selector {
                        pane.cwd.clone_from(path);
                    }
                }
                let space = self
                    .spaces
                    .iter_mut()
                    .find(|s| s.tabs.iter().any(|t| t.root.pane(&key).is_some()))
                    .context("Unknown space")?;
                match path {
                    Some(path) => {
                        space.directories.insert(host, path.clone());
                    }
                    None => {
                        space.directories.remove(&host);
                    }
                }
            }
            Action::Title { title } | Action::Caption { title } => {
                let pane = self.pane_mut(&key)?;
                pane.title.clone_from(title);
                if matches!(request.command, Action::Title { .. })
                    && pane.kind.is_terminal()
                    && !title.trim().is_empty()
                    && let Some(space) = self
                        .spaces
                        .iter_mut()
                        .find(|s| s.tabs.iter().any(|tab| tab.root.pane(&key).is_some()))
                {
                    space.work_title = title.trim().chars().take(100).collect();
                    if space.automatic {
                        space.name.clone_from(&space.work_title);
                    }
                }
            }
            Action::Notify { message, if_idle } => {
                let alert = &mut self.pane_mut(&key)?.alert;
                if !if_idle || alert.is_empty() {
                    alert.clone_from(message);
                }
            }
            Action::Clear { if_message } => {
                let alert = &mut self.pane_mut(&key)?.alert;
                if if_message.as_ref().is_none_or(|expected| expected == alert) {
                    alert.clear();
                }
            }
            Action::Open { pane, file } => {
                let target = self.pane_in_space(&key, pane)?;
                ensure!(
                    target.kind == Kind::Editor,
                    "Choose an editor or PDF pane from yam inspect"
                );
                let origin = self.pane(&key).context("Unknown origin pane")?;
                ensure!(
                    origin.host == "local" || origin.host == target.host,
                    "An SSH agent can only open files on its own machine"
                );
                let path = Path::new(file);
                ensure!(
                    file.len() <= 4096
                        && !file.contains('\0')
                        && path.file_name().is_some()
                        && !path.is_absolute()
                        && !path.components().any(
                            |c| c == std::path::Component::ParentDir || c.as_os_str() == ".git"
                        ),
                    "Use a file path relative to the target editor's project"
                );
                self.pane_mut(pane)?.value.clone_from(file);
            }
            Action::Navigate { value } => self.pane_mut(&key)?.value.clone_from(value),
            Action::Reattach { value } => {
                let pane = self.pane_mut(&key)?;
                ensure!(
                    pane.kind == Kind::Window && !value.is_empty(),
                    "Select an application pane"
                );
                let replacement = Pane::from_preset(
                    &Preset {
                        kind: Some(Kind::Window),
                        value: Some(value.clone()),
                        name: Some(pane.name.clone()),
                        ..Preset::default()
                    },
                    Some(pane),
                )?;
                let target = replacement.id.clone();
                *pane = replacement;
                self.focus(&target)?;
            }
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
    fn terminal_messages_and_titles_are_literal_values() -> Result<()> {
        let mut state = Workspace::new("/tmp");
        let pane = state.selected().id.clone();
        for message in [
            "- UI review\n- Three findings",
            "--if-idle",
            "--help",
            "--from",
        ] {
            for kind in ["notify", "caption", "title"] {
                run(&mut state, &["--from", &pane, kind, "--", message])?;
                let value = if kind == "notify" {
                    &state.selected().alert
                } else {
                    &state.selected().title
                };
                assert_eq!(value, message);
            }
        }
        Ok(())
    }

    #[test]
    fn app_selectors_match_real_sources_without_exposing_documents() -> Result<()> {
        use base64::{Engine, engine::general_purpose::STANDARD};
        let mut state = Workspace::new("/tmp");
        let agent = state.selected().id.clone();
        let source = STANDARD.encode(br#"{"pid":35,"window":84,"title":"Rocket","bundle":"test.blender","application":"Blender","document":"/private/never-print"}"#);
        run(
            &mut state,
            &["app", "Blender", "--pid", "35", "--window-title", "Rocket"],
        )?;
        let original = state.selected().id.clone();
        run(&mut state, &["navigate", &source])?;
        let info = state.inspect(&agent)?;
        let window = &info["tabs"][0]["panes"][1]["window"];
        assert_eq!(window["pid"], 35);
        assert_eq!(window["window_id"], 84);
        assert_eq!(window["title"], "Rocket");
        assert!(!info.to_string().contains("never-print"));
        for args in [
            vec!["Blender"],
            vec!["Blender", "--pid", "35"],
            vec!["test.blender", "--window-id", "84"],
        ] {
            run(
                &mut state,
                &[&["--from", &agent, "app"][..], &args].concat(),
            )?;
            assert_eq!(state.selected().id, original);
        }
        run(
            &mut state,
            &["--from", &agent, "app", "Blender", "--pid", "36"],
        )?;
        assert_ne!(state.selected().id, original);
        for _ in 0..2 {
            let prev = state.selected().id.clone();
            run(&mut state, &["--from", &agent, "app", "Blender", "--new"])?;
            assert_ne!(state.selected().id, prev);
        }
        for bad in [
            vec!["--pid", "0"],
            vec!["--window-id", "-1"],
            vec!["--window-title", "  "],
            vec!["--new", "--pid", "11"],
            vec!["--file", "/tmp", "--pid", "35"],
        ] {
            assert!(run(&mut state, &[&["app", "Blender"][..], &bad].concat()).is_err());
        }
        Ok(())
    }

    #[test]
    fn comments_survive_the_review_and_only_open_feedback_is_shared_in_its_space() -> Result<()> {
        let mut state = Workspace::new("/project");
        let agent = state.selected().id.clone();
        let hash = "b".repeat(64);
        let add = |line| {
            [
                "comment",
                "Unstaged",
                "-old.rs",
                hash.as_str(),
                "old",
                line,
                "- keep this branch",
            ]
        };
        assert!(run(&mut state, &add("8")).is_err());
        run(&mut state, &["tab", "review"])?;
        assert!(run(&mut state, &add("0")).is_err());
        run(&mut state, &add("8"))?;
        let id = state.spaces[0].comments[0].id.clone();
        let review = state.selected().id.clone();
        run(&mut state, &["close", &review])?;
        let mut state: Workspace = serde_json::from_slice(&serde_json::to_vec(&state)?)?;
        let note = &state.inspect(&agent)?["review_comments"][0];
        assert_eq!(note["hash"], hash);
        assert_eq!(note["side"], "old");
        assert_eq!(note["line"], 8);
        run(&mut state, &["space", "review"])?;
        assert_eq!(
            state.inspect(&state.selected().id)?["review_comments"],
            serde_json::json!([])
        );
        assert!(run(&mut state, &["resolve", &id]).is_err());
        run(&mut state, &["--from", &agent, "tab", "review"])?;
        run(&mut state, &["resolve", &id])?;
        assert_eq!(
            state.inspect(&agent)?["review_comments"],
            serde_json::json!([])
        );
        run(&mut state, &["resolve", &id, "--reopen"])?;
        assert_eq!(state.inspect(&agent)?["review_comments"][0]["id"], id);
        Ok(())
    }

    #[test]
    fn review_threads_survive_restarts_and_stay_scoped_to_their_project() -> Result<()> {
        let mut state = Workspace::new("/project");
        let agent = state.selected().id.clone();
        run(&mut state, &["tab", "review"])?;
        let review = state.selected().id.clone();
        run(
            &mut state,
            &[
                "comment",
                "Staged",
                "main.rs",
                &"1".repeat(64),
                "new",
                "2",
                "Why?",
            ],
        )?;
        // Simulate a saved workspace from before threaded comments.
        let mut legacy = serde_json::to_value(&state)?;
        legacy["spaces"][0]["comments"][0]
            .as_object_mut()
            .unwrap()
            .remove("replies");
        let mut state: Workspace = serde_json::from_value(legacy)?;
        let id = state.spaces[0].comments[0].id.clone();
        run(&mut state, &["edit-comment", &id, "- explain this"])?;
        run(&mut state, &["resolve", &id])?;
        run(&mut state, &["reply", &id, "First reply"])?;
        let reply = state.spaces[0].comments[0].replies[0].id.clone();
        run(&mut state, &["edit-comment", &reply, "Updated reply"])?;
        run(&mut state, &["reply", &reply, "Second reply"])?;
        let mut state: Workspace = serde_json::from_slice(&serde_json::to_vec(&state)?)?;
        let note = &state.inspect(&agent)?["review_comments"][0];
        assert_eq!(note["body"], "- explain this");
        assert_eq!(note["replies"][0]["body"], "Updated reply");
        assert_eq!(note["replies"][1]["body"], "Second reply");
        assert_eq!(note["line"], 2);
        for invalid in ["  ", &"x".repeat(4001)] {
            assert!(run(&mut state, &["reply", &id, invalid]).is_err());
            assert!(run(&mut state, &["edit-comment", &reply, invalid]).is_err());
        }
        run(&mut state, &["tab", "review", "--cwd", "/other"])?;
        assert!(run(&mut state, &["delete-comment", &reply]).is_err());
        assert!(run(&mut state, &["reply", &id, "No"]).is_err());
        assert!(run(&mut state, &["edit-comment", &id, "No"]).is_err());
        run(&mut state, &["focus", &review])?;
        run(&mut state, &["delete-comment", &reply])?;
        assert!(run(&mut state, &["delete-comment", &reply]).is_err());
        assert_eq!(state.spaces[0].comments[0].replies.len(), 1);
        run(&mut state, &["delete-comment", &id])?;
        assert!(state.spaces[0].comments.is_empty());
        Ok(())
    }

    #[test]
    fn opening_a_folder_stays_in_the_originating_split() -> Result<()> {
        let mut state = Workspace::new("/project");
        run(&mut state, &["tab", "editor", "--cwd", "/other"])?;
        run(&mut state, &["tab", "shell"])?;
        let shell = state.selected().id.clone();
        run(&mut state, &["split", "editor", "--value", "main.rs"])?;
        let panel = state.selected().id.clone();
        let tab = state.spaces[0].active.clone();
        let choose = [
            "--from", &panel, "choose", "editor", "--value", "", "--cwd", "/other",
        ];
        assert!(run(&mut state, &choose).is_err());
        assert_eq!(state.selected().value, "main.rs");
        run(&mut state, &["--from", &panel, "navigate", ""])?;
        run(&mut state, &choose)?;
        assert_eq!(state.selected().kind, Kind::Editor);
        assert_eq!(state.selected().cwd, "/other");
        assert!(state.selected().value.is_empty());
        assert_eq!(state.spaces[0].active, tab);
        assert_eq!(state.spaces[0].tabs.len(), 3);
        run(&mut state, &["focus", &shell])?;
        assert_eq!(state.spaces[0].active, tab);
        Ok(())
    }

    #[test]
    fn clearing_a_document_keeps_the_editor_in_its_split() -> Result<()> {
        let mut state = Workspace::new("/project");
        run(&mut state, &["split", "editor", "--value", "main.rs"])?;
        let panel = state.selected().id.clone();
        let tab = state.spaces[0].active.clone();
        run(&mut state, &["--from", &panel, "navigate", ""])?;
        assert_eq!(state.selected().id, panel);
        assert_eq!(state.selected().kind, Kind::Editor);
        assert_eq!(state.selected().cwd, "/project");
        assert!(state.selected().value.is_empty());
        assert_eq!(state.spaces[0].active, tab);
        run(&mut state, &["choose", "editor", "--value", "other.rs"])?;
        assert_eq!(state.selected().value, "other.rs");
        assert_eq!(state.spaces[0].tabs.len(), 1);
        Ok(())
    }

    #[test]
    fn switching_and_reusing_project_views_never_closes_the_terminal() -> Result<()> {
        for kind in ["review", "editor"] {
            let mut state = Workspace::new("/work");
            run(&mut state, &["split", "shell", "--ssh", "builder"])?;
            let shell = state.selected().clone();
            run(&mut state, &["choose", kind])?;
            let view = state.selected().clone();
            assert_eq!(view.host, "builder");
            assert_eq!(state.spaces[0].tabs[1].active, shell.id);
            run(&mut state, &["--from", &shell.id, "choose", kind])?;
            assert_eq!(state.selected(), &view);
            assert_eq!(state.pane(&shell.id), Some(&shell));
            assert_eq!(state.spaces[0].tabs.len(), 2);
        }
        Ok(())
    }

    #[test]
    fn reattach_replaces_only_the_window_in_its_split() -> Result<()> {
        let mut state = Workspace::new("/work");
        let shell = state.selected().id.clone();
        assert!(run(&mut state, &["reattach", "other"]).is_err());
        run(
            &mut state,
            &["split", "window", "--value", "gone", "--name", "Source"],
        )?;
        let old = state.selected().id.clone();
        run(&mut state, &["reattach", "new"])?;
        assert!(state.pane(&old).is_none());
        assert_eq!(state.pane_ids(), [shell, state.selected().id.clone()]);
        assert_eq!(state.selected().value, "new");
        assert_eq!(state.selected().name, "Source");
        Ok(())
    }

    #[test]
    fn moving_tabs_and_spaces_preserves_focus_splits_and_pending_alerts() -> Result<()> {
        let mut state = Workspace::new("/work");
        let first = state.active.clone();
        run(&mut state, &["split", "shell", "--ssh", "demo"])?;
        run(&mut state, &["notify", "Ready"])?;
        let split = state.spaces[0].tabs[0].clone();
        run(&mut state, &["tab"])?;
        run(&mut state, &["tab"])?;
        let last = state.spaces[0].active.clone();
        run(&mut state, &["space"])?;
        let other = state.spaces[1].clone();
        assert_ne!(other.theme_slot, state.spaces[0].theme_slot);
        run(&mut state, &["reorder", &split.id, &last, "--after"])?;
        run(&mut state, &["reorder", &other.id, &first])?;
        let mut state: Workspace = serde_json::from_slice(&serde_json::to_vec(&state)?)?;
        assert_eq!(state.spaces[0], other);
        assert_eq!(state.active, other.id);
        assert_eq!(state.spaces[1].active, last);
        assert_eq!(state.spaces[1].tabs[2], split);
        assert!(run(&mut state, &["reorder", &last, &other.active]).is_err());
        assert!(run(&mut state, &["reorder", &first, &last]).is_err());
        assert!(run(&mut state, &["reorder", &last, "closed"]).is_err());
        run(&mut state, &["reorder", &split.id, &last])?;
        assert_eq!(state.spaces[1].tabs[1], split);
        Ok(())
    }

    #[test]
    fn one_review_per_project_host_and_space_survives_reload() -> Result<()> {
        let mut state = Workspace::new("/work");
        let shell = state.selected().id.clone();
        run(&mut state, &["tab", "review", "--value", "a"])?;
        let original = state.selected().id.clone();
        let mut state: Workspace = serde_json::from_slice(&serde_json::to_vec(&state)?)?;
        run(
            &mut state,
            &[
                "--from", &shell, "tab", "review", "--cwd", "/work/", "--value", "b",
            ],
        )?;
        run(&mut state, &["--from", &shell, "split", "review"])?;
        assert_eq!(state.selected().id, original);
        assert_eq!(state.selected().value, "b");
        assert_eq!(state.pane_ids().len(), 2);
        run(
            &mut state,
            &["tab", "review", "--ssh", "demo", "--cwd", "/work"],
        )?;
        run(&mut state, &["tab", "review", "--local", "--cwd", "/other"])?;
        run(&mut state, &["space", "review", "--cwd", "/work"])?;
        assert_eq!(state.pane_ids().len(), 5);
        assert_eq!(state.spaces.len(), 2);
        Ok(())
    }

    #[test]
    fn titles_follow_work_unless_the_space_has_an_explicit_name() -> Result<()> {
        let mut state = Workspace::new("/work");
        let id = state.active.clone();
        run(&mut state, &["caption", "shell prompt"])?;
        run(&mut state, &["tab", "codex"])?;
        run(&mut state, &["title", "Refine Blender lighting"])?;
        assert_eq!(state.spaces[0].name, "Refine Blender lighting");
        run(&mut state, &["rename", &id, "Design"])?;
        let mut state: Workspace = serde_json::from_slice(&serde_json::to_vec(&state)?)?;
        run(&mut state, &["title", "Edit materials"])?;
        assert_eq!(state.spaces[0].name, "Design");
        let agent = state.selected().id.clone();
        run(&mut state, &["tab", "claude"])?;
        run(&mut state, &["title", "Check materials"])?;
        run(&mut state, &["--from", &agent, "title", "Edit materials"])?;
        run(&mut state, &["--from", &agent, "caption", "zsh"])?;
        let mut state: Workspace = serde_json::from_slice(&serde_json::to_vec(&state)?)?;
        run(&mut state, &["rename", &id, ""])?;
        assert_eq!(state.spaces[0].name, "Edit materials");
        run(&mut state, &["caption", "zsh"])?;
        assert_eq!(state.spaces[0].name, "Edit materials");
        Ok(())
    }

    #[test]
    fn window_capture_uses_a_terminal_in_the_active_space_only() -> Result<()> {
        let mut state = Workspace::new("/work");
        run(&mut state, &["tab", "codex"])?;
        let terminal = state.selected().id.clone();
        assert_eq!(state.capture_source().as_ref(), Some(&terminal));
        run(&mut state, &["app", "Blender", "--pid", "2300"])?;
        assert_eq!(state.capture_source().as_ref(), Some(&terminal));
        run(&mut state, &["space", "selector"])?;
        assert_eq!(state.capture_source(), None);
        Ok(())
    }

    #[test]
    fn inspect_and_launch_are_scoped_to_the_calling_space() -> Result<()> {
        let mut state = Workspace::new("/work");
        run(
            &mut state,
            &[
                "tab",
                "command",
                "--value",
                "secret_payload",
                "--ssh",
                "demo",
            ],
        )?;
        let source = state.selected().id.clone();
        run(
            &mut state,
            &["preview", "http://127.0.0.1:4000/path?token=secret_url"],
        )?;
        run(&mut state, &["space", "--name", "secret_space"])?;
        let info = state.inspect(&source)?;
        assert!(!info.to_string().contains("secret_"));
        assert_eq!(info["in_foreground"], false);
        assert_eq!(
            info["tabs"][1]["panes"][1]["url"],
            "http://127.0.0.1:4000/path"
        );
        run(&mut state, &["--from", &source, "app", "Blender"])?;
        let launched = state.selected().clone();
        assert_eq!(launched.host, "local");
        assert_eq!(launched.title, "Blender");
        assert!(launched.name.is_empty());
        run(&mut state, &["--from", &source, "app", "blender"])?;
        assert_eq!(state.selected().id, launched.id);
        assert!(run(&mut state, &["app", "/tmp/Unknown.app"]).is_err());
        Ok(())
    }

    #[test]
    fn app_captions_are_live_until_manually_named() -> Result<()> {
        let mut state = Workspace::new("/work");
        run(
            &mut state,
            &["app", "Chrome", "--url", "https://example.org/"],
        )?;
        let id = state.selected().id.clone();
        run(&mut state, &["caption", "Service monitor"])?;
        assert!(state.selected().name.is_empty());
        assert_eq!(state.selected().title, "Service monitor");
        run(&mut state, &["rename", &id, "My preview"])?;
        run(&mut state, &["caption", "Dashboard"])?;
        assert_eq!(state.selected().name, "My preview");
        run(&mut state, &["rename", &id, ""])?;
        assert!(state.selected().name.is_empty());
        assert_eq!(state.selected().title, "Dashboard");
        Ok(())
    }

    #[test]
    fn preview_reuses_only_the_same_route_and_host_in_the_callers_tab() -> Result<()> {
        let mut state = Workspace::new("/work");
        let local = state.selected().id.clone();
        run(&mut state, &["split", "codex", "--ssh", "build"])?;
        let remote = state.selected().id.clone();
        let route = "http://127.0.0.1:3000/a?q=1#top";
        run(&mut state, &["--from", &remote, "preview", route])?;
        let preview = state.selected().id.clone();
        run(&mut state, &["--from", &local, "preview", route])?;
        assert_ne!(state.selected().id, preview);
        run(&mut state, &["--from", &remote, "preview", route])?;
        assert_eq!(state.selected().id, preview);
        assert!(run(&mut state, &["preview", "http://user:pass@host/"]).is_err());
        Ok(())
    }

    #[test]
    fn space_folders_survive_restore_and_respect_machine_and_panel_overrides() -> Result<()> {
        let mut state = Workspace::new("/running");
        let first = state.selected().id.clone();
        run(&mut state, &["space-cwd", "/new folder"])?;
        assert_eq!(state.selected().cwd, "/running");
        run(&mut state, &["split", "shell", "--ssh", "build"])?;
        assert_eq!(state.selected().cwd, "~");
        run(&mut state, &["space-cwd", "~/work"])?;
        state = serde_json::from_slice(&serde_json::to_vec(&state)?)?;
        run(&mut state, &["tab", "selector"])?;
        assert_eq!(state.selected().cwd, "~/work");
        run(&mut state, &["cwd", "~/other"])?;
        run(&mut state, &["choose", "shell"])?;
        assert_eq!(state.selected().cwd, "~/other");
        run(&mut state, &["tab", "shell", "--local"])?;
        assert_eq!(state.selected().cwd, "/new folder");
        run(&mut state, &["split", "shell", "--cwd", "/specific"])?;
        assert_eq!(state.selected().cwd, "/specific");
        run(&mut state, &["space-cwd"])?;
        run(&mut state, &["--from", &first, "tab", "shell"])?;
        assert_eq!(state.selected().cwd, "/running");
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
        run(
            &mut state,
            &["--from", &first, "notify", "Choose an output"],
        )?;
        run(
            &mut state,
            &["--from", &first, "notify", "--if-idle", "Finished"],
        )?;
        run(
            &mut state,
            &["--from", &first, "clear", "--if-message", "Session ended"],
        )?;
        assert_eq!(state.pane(&first).unwrap().alert, "Choose an output");
        run(
            &mut state,
            &[
                "--from",
                &first,
                "clear",
                "--if-message",
                "Choose an output",
            ],
        )?;
        run(
            &mut state,
            &["--from", &first, "notify", "--if-idle", "Finished"],
        )?;
        assert_eq!(state.pane(&first).unwrap().alert, "Finished");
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
