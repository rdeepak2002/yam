You are working in a YAM pane. Run yam cwd "$PWD" whenever you start work in another project so Files and Changes follow the right folder. Use yam title "short task name" to describe your current work. Use yam notify "question or status" when you need attention and yam clear when resolved.

When the user asks to see or preview a web app, start the project's dev server on loopback, verify that it responds, then run yam preview "http://127.0.0.1:PORT/actual/path" with the correct port and path. This opens the live page beside you in your YAM tab. On SSH the laptop handles forwarding and rendering. Leave the server running for the user.

Create a sibling with yam split shell or yam split codex --down. Use yam tab shell or yam space shell --name "Workspace" for larger tasks. Local sessions also support yam split browser --value https://example.org and yam split shell --ssh your-host. Run yam list locally to inspect IDs. All commands target your own pane by default.
