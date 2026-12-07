// Keyboard / IME / voice / clipboard handling for one terminal.
//
// Text from IMEs and voice input never goes through xterm: we stop the
// textarea's input and composition events before xterm sees them and send
// the settled text ourselves (see inputMirror.ts for why). xterm still owns
// ordinary keys (arrows, Ctrl+C, Enter, plain ASCII typing), which it reads
// from keydown/keypress.
import type { Terminal } from "@xterm/xterm";
import { InputMirror } from "./inputMirror";

export interface InputHooks {
  send(data: string): void;
  paste(): void;
  copySelection(): boolean;
  /** App-level shortcut; return true when handled. */
  shortcut(ev: KeyboardEvent): boolean;
}

/** Composition text shown at the cursor while the IME is composing. */
function makePreview(host: HTMLElement): HTMLDivElement {
  const el = document.createElement("div");
  el.className = "ime-preview";
  el.hidden = true;
  host.appendChild(el);
  return el;
}

export function installInput(term: Terminal, host: HTMLElement, hooks: InputHooks): () => void {
  const ta = term.textarea;
  if (!ta) throw new Error("terminal must be opened before installing input");
  const mirror = new InputMirror();
  const preview = makePreview(host);

  const clearBox = () => {
    mirror.reset();
    ta.value = "";
  };

  const settle = () => {
    const out = mirror.settle(ta.value);
    if (out) hooks.send(out);
    // Keep the box short; long dictation is fine, it's already sent.
    if (!mirror.composing && ta.value.length > 400) clearBox();
  };

  const isOurBox = (e: Event) => e.target === ta;

  const onCompositionStart = (e: CompositionEvent) => {
    if (!isOurBox(e)) return;
    e.stopPropagation();
    settle(); // flush anything inserted just before the composition
    mirror.composing = true;
  };
  const onCompositionUpdate = (e: CompositionEvent) => {
    if (!isOurBox(e)) return;
    e.stopPropagation();
    const text = e.data ?? "";
    preview.textContent = text;
    preview.hidden = text.length === 0;
    preview.style.left = ta.style.left;
    preview.style.top = ta.style.top;
    preview.style.lineHeight = ta.style.lineHeight || ta.style.height;
  };
  const onCompositionEnd = (e: CompositionEvent) => {
    if (!isOurBox(e)) return;
    e.stopPropagation();
    mirror.composing = false;
    preview.hidden = true;
    preview.textContent = "";
    // The committed text is in the box now in Chromium; settle again on the
    // next tick in case an IME commits after the event.
    settle();
    window.setTimeout(settle, 0);
  };
  const onInput = (e: Event) => {
    if (!isOurBox(e)) return;
    e.stopPropagation();
    if ((e as InputEvent).isComposing) return;
    settle();
  };
  const swallow = (e: Event) => {
    if (!isOurBox(e)) return;
    e.stopPropagation();
    e.preventDefault();
  };
  // A paste that got past the key handler (an IME that reported Ctrl+V as
  // keyCode 229, the Edit menu of some tool): still ours to handle.
  const onPaste = (e: Event) => {
    if (!isOurBox(e)) return;
    swallow(e);
    clearBox();
    hooks.paste();
  };
  const onBlur = (e: FocusEvent) => {
    if (!isOurBox(e)) return;
    // xterm clears the textarea on blur; follow it.
    mirror.composing = false;
    preview.hidden = true;
    mirror.reset();
  };

  // Capture phase on an ancestor runs before xterm's own listeners on the
  // textarea; stopPropagation keeps them from ever seeing these events.
  const opts = { capture: true };
  host.addEventListener("compositionstart", onCompositionStart, opts);
  host.addEventListener("compositionupdate", onCompositionUpdate, opts);
  host.addEventListener("compositionend", onCompositionEnd, opts);
  host.addEventListener("input", onInput, opts);
  host.addEventListener("paste", onPaste, opts);
  host.addEventListener("drop", swallow, opts);
  host.addEventListener("blur", onBlur as EventListener, opts);

  term.attachCustomKeyEventHandler((ev) => {
    const ctrl = ev.ctrlKey || ev.metaKey;
    if (ev.type === "keydown" && !mirror.composing) {
      // Modifier shortcuts first, matched by physical key (`code`): with a
      // Chinese IME on, some report keyCode 229 / key "Process" even for
      // Ctrl combinations.
      if (hooks.shortcut(ev)) {
        ev.preventDefault();
        return false;
      }
      // Paste: Ctrl+V, Ctrl+Shift+V, Shift+Insert.
      if ((ctrl && !ev.altKey && ev.code === "KeyV") || (ev.shiftKey && !ctrl && ev.code === "Insert")) {
        ev.preventDefault();
        clearBox();
        hooks.paste();
        return false;
      }
      // Copy: Ctrl+Shift+C always; Ctrl+C only with a selection (else ^C).
      if (ctrl && !ev.altKey && ev.code === "KeyC" && (ev.shiftKey || term.hasSelection())) {
        ev.preventDefault();
        hooks.copySelection();
        return false;
      }
    }
    // Anything the IME is handling stays away from xterm — otherwise xterm's
    // own IME path would send the same text a second time.
    if (ev.isComposing || ev.keyCode === 229 || mirror.composing) return false;
    if (ev.type !== "keydown") return true;
    // A real key changes the line under us: start the mirror over.
    if (!["Shift", "Control", "Alt", "Meta", "CapsLock"].includes(ev.key)) clearBox();
    return true;
  });

  return () => {
    host.removeEventListener("compositionstart", onCompositionStart, opts);
    host.removeEventListener("compositionupdate", onCompositionUpdate, opts);
    host.removeEventListener("compositionend", onCompositionEnd, opts);
    host.removeEventListener("input", onInput, opts);
    host.removeEventListener("paste", onPaste, opts);
    host.removeEventListener("drop", swallow, opts);
    host.removeEventListener("blur", onBlur as EventListener, opts);
    preview.remove();
  };
}
