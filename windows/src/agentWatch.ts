// Keeps each pane's "agent to restore" in step with what actually runs in
// it: hooks give the session id, this scan gives the launch flags and
// notices when the agent has quit (/exit), so it isn't brought back.
import { ipc } from "./lib/ipc";
import { saveNow, useStore } from "./store";
import { freshPanes } from "./terminal/session";

const SCAN_EVERY_MS = 15_000;
/** A restored pane types its resume command after the prompt shows; the agent needs a moment to appear. */
const LAUNCH_GRACE_MS = 30_000;

export async function scanAgents() {
  try {
    const scan = await ipc.agentScan();
    useStore.getState().applyAgentScan(scan, freshPanes(LAUNCH_GRACE_MS));
  } catch {
    /* keep what we know */
  }
}

export function startAgentWatch(): () => void {
  const timer = window.setInterval(() => void scanAgents(), SCAN_EVERY_MS);
  return () => window.clearInterval(timer);
}

/** Last scan + save before the app goes away. Never blocks for more than ~2 s. */
export async function prepareForExit() {
  const work = (async () => {
    await scanAgents();
    await saveNow();
  })();
  await Promise.race([work, new Promise((r) => window.setTimeout(r, 2000))]);
}
