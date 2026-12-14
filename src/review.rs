//! Review feedback belongs to a space, even when its Changes tab is closed.
use crate::workspace::Pane;
use anyhow::{Result, ensure};
use clap::{Args, ValueEnum};
use serde::{Deserialize, Serialize};
use std::path::{Component, Path};
use uuid::Uuid;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, ValueEnum)]
#[serde(rename_all = "lowercase")]
pub enum Side {
    Old,
    New,
}

#[derive(Debug, Clone, Args, PartialEq, Eq, Serialize, Deserialize)]
pub struct Feedback {
    pub layer: String,
    #[arg(allow_hyphen_values = true)]
    pub path: String,
    pub hash: String,
    pub side: Side,
    pub line: u32,
    #[arg(allow_hyphen_values = true)]
    pub body: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Comment {
    pub id: String,
    pub host: String,
    pub cwd: String,
    pub resolved: bool,
    #[serde(flatten)]
    pub feedback: Feedback,
}

impl Comment {
    pub fn new(pane: &Pane, feedback: &Feedback) -> Result<Self> {
        ensure!(
            matches!(
                feedback.layer.as_str(),
                "New" | "Staged" | "Unstaged" | "Conflicts"
            ) && !feedback.path.is_empty()
                && !feedback.path.contains('\0')
                && Path::new(&feedback.path)
                    .components()
                    .all(|c| matches!(c, Component::Normal(_)))
                && feedback.line > 0
                && feedback.hash.len() == 64
                && feedback.hash.bytes().all(|c| c.is_ascii_hexdigit()),
            "Invalid review location"
        );
        ensure!(
            !feedback.body.trim().is_empty() && feedback.body.chars().count() <= 4000,
            "Write a comment of up to 4000 characters"
        );
        Ok(Self {
            id: Uuid::new_v4().to_string(),
            host: pane.host.clone(),
            cwd: pane.cwd.clone(),
            resolved: false,
            feedback: feedback.clone(),
        })
    }
}
