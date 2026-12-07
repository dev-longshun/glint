import { statusLabel, statusTone, urgency, type AgentState, type AgentStatus } from "../lib/agentStatus";

export function StatusDot({ status, title }: { status: AgentStatus; title?: string }) {
  const tone = statusTone(status);
  if (tone === "idle") return null;
  return <span className={`dot dot-${tone}`} title={title ?? statusLabel[status]} />;
}

/** The most urgent status among some panes (for a workspace card). */
export function topStatus(states: (AgentState | undefined)[]): AgentStatus | null {
  let best: AgentStatus | null = null;
  for (const s of states) {
    if (!s || s.status === "idle") continue;
    if (best === null || urgency(s.status) < urgency(best)) best = s.status;
  }
  return best;
}

export function elapsed(since: number, now: number): string {
  const s = Math.max(0, Math.floor((now - since) / 1000));
  if (s < 60) return `${s}秒`;
  const m = Math.floor(s / 60);
  if (m < 60) return `${m}分`;
  return `${Math.floor(m / 60)}时${m % 60}分`;
}
