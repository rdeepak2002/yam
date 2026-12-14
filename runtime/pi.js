// Pi's extension API runs inside its JavaScript process. Keep all workspace
// access in the same pane-local Python adapter used by the other harnesses.
export default function yamActivity(pi) {
    const notify = (event) => pi.exec(process.env.YAM_DIR + "/bin/yam", ["_activity", event], { timeout: 3000 });
    pi.on("agent_start", async () => { await notify("started"); });
    pi.on("agent_settled", async (_, context) => {
        if (context.isIdle()) await notify("pi-finished");
    });
}
