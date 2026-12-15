//! Review feedback belongs to a space, even when its Changes tab is closed.
use crate::workspace::Pane;
use anyhow::{Context, Result, ensure};
use clap::{Args, Subcommand, ValueEnum};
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
pub struct Reply {
    pub id: String,
    pub body: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Comment {
    pub id: String,
    pub host: String,
    pub cwd: String,
    pub resolved: bool,
    #[serde(default)]
    pub replies: Vec<Reply>,
    #[serde(flatten)]
    pub feedback: Feedback,
}

impl Comment {
    fn new(pane: &Pane, feedback: &Feedback) -> Result<Self> {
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
        validate_body(&feedback.body)?;
        Ok(Self {
            id: Uuid::new_v4().to_string(),
            host: pane.host.clone(),
            cwd: pane.cwd.clone(),
            resolved: false,
            replies: Vec::new(),
            feedback: feedback.clone(),
        })
    }
}

fn validate_body(body: &str) -> Result<()> {
    ensure!(
        !body.trim().is_empty() && !body.contains('\0') && body.chars().count() <= 4000,
        "Write a comment of up to 4000 characters"
    );
    Ok(())
}

#[derive(Debug, Subcommand)]
pub enum ReviewAction {
    /// Store a line comment for the current Changes pane.
    Comment(Feedback),
    /// Resolve or reopen a review thread.
    Resolve {
        id: String,
        #[arg(long)]
        reopen: bool,
    },
    /// Reply to a review thread, reopening it if resolved.
    Reply {
        id: String,
        #[arg(allow_hyphen_values = true)]
        body: String,
    },
    /// Edit the text of a review comment or reply.
    EditComment {
        id: String,
        #[arg(allow_hyphen_values = true)]
        body: String,
    },
    /// Delete a single reply or an entire review thread by ID.
    DeleteComment { id: String },
}

impl ReviewAction {
    pub fn apply(&self, comments: &mut Vec<Comment>, pane: &Pane) -> Result<()> {
        let id = match self {
            Self::Comment(feedback) => {
                comments.push(Comment::new(pane, feedback)?);
                return Ok(());
            }
            Self::Reply { id, .. }
            | Self::Resolve { id, .. }
            | Self::EditComment { id, .. }
            | Self::DeleteComment { id } => id,
        };
        // A reply ID is meaningful only within its own project and space.
        let (index, thread) = comments
            .iter_mut()
            .enumerate()
            .find(|(_, thread)| {
                thread.host == pane.host
                    && thread.cwd == pane.cwd
                    && (thread.id == *id || thread.replies.iter().any(|reply| reply.id == *id))
            })
            .context("Unknown comment in this project")?;
        match self {
            Self::Comment(_) => unreachable!(),
            Self::Resolve { reopen, .. } => thread.resolved = !reopen,
            Self::Reply { body, .. } => {
                validate_body(body)?;
                thread.replies.push(Reply {
                    id: Uuid::new_v4().to_string(),
                    body: body.clone(),
                });
                thread.resolved = false;
            }
            Self::EditComment { body, .. } => {
                validate_body(body)?;
                if thread.id == *id {
                    thread.feedback.body.clone_from(body);
                } else if let Some(reply) = thread.replies.iter_mut().find(|r| r.id == *id) {
                    reply.body.clone_from(body);
                }
            }
            Self::DeleteComment { .. } if thread.id == *id => {
                comments.remove(index);
            }
            Self::DeleteComment { .. } => thread.replies.retain(|reply| reply.id != *id),
        }
        Ok(())
    }
}
