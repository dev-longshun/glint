// Text input from IMEs and voice input, turned into terminal keystrokes.
//
// xterm's hidden <textarea> is where every IME (搜狗 / 微信 / 讯飞 / 微软拼音)
// and Windows voice typing (Win+H) put their text. They do it in different
// ways: a normal composition, a direct insert without composition, a partial
// result later replaced by the final one, a delete-and-retype. xterm only
// handles the first one reliably.
//
// So instead of following events, we mirror the textarea: whenever it is
// settled (not mid-composition) we compare it with what we already sent and
// send the difference — DEL for every character that disappeared, then the
// new characters. Any way of getting text into the box ends up in the
// terminal exactly once, and the comparison is idempotent, so calling it
// twice for the same change sends nothing the second time.

export const DEL = "\x7f";

/** Keystrokes that turn `sent` into `now`, assuming the cursor sits at the end. */
export function mirrorDiff(sent: string, now: string): string {
  if (sent === now) return "";
  const a = Array.from(sent); // code points, so emoji / surrogate pairs stay whole
  const b = Array.from(now);
  let p = 0;
  while (p < a.length && p < b.length && a[p] === b[p]) p++;
  return DEL.repeat(a.length - p) + b.slice(p).join("");
}

/**
 * Tracks one textarea. `settle()` returns what to send (maybe "").
 * `reset()` forgets everything — call it whenever the terminal's own line
 * may have changed under us (a real keypress, focus loss), and the textarea
 * is cleared at the same moment.
 */
export class InputMirror {
  private sent = "";
  composing = false;

  settle(value: string): string {
    if (this.composing) return "";
    const out = mirrorDiff(this.sent, value);
    this.sent = value;
    return out;
  }

  reset(): void {
    this.sent = "";
  }

  get length(): number {
    return this.sent.length;
  }
}
