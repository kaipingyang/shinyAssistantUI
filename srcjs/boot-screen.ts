// LOCAL-010 (0.5.7.9055): the addin page's boot screen. R renders `#aui-boot` as the
// first body element (plain HTML/CSS, painted before the bundle runs; the bundle is
// deferred on the addin page). This module moves it through its phases and removes
// it once React has mounted — after the restored conversation's history when the
// page came back through the Viewer restore. Pages without `#aui-boot` (any app
// using assistantUIOutput()) are untouched.
import { useEffect } from "react";
import { onShinyEvent } from "./shiny-events";

export type BootPhase = "starting" | "restoring" | "connecting" | "history" | "stalled" | "disconnected";

export const BOOT_TEXT: Record<BootPhase, string> = {
  starting: "Starting…",
  restoring: "Restoring your conversation…",
  connecting: "Loading conversations…",
  history: "Loading your conversation…",
  stalled: "Still loading",
  disconnected: "Connection lost",
};
const HINT = "Reopen the addin from the Addins menu if this does not change.";

/** Longest the restored-conversation skeleton stays (the conversation may be gone). */
export const BOOT_RESTORE_CAP_MS = 8000;
/** An opened conversation that loads no history (draft only) is shown after this. */
export const BOOT_EMPTY_GRACE_MS = 600;

const el = (doc: Document = document) => doc.getElementById("aui-boot");

export function bootPhase(doc: Document = document): BootPhase | null {
  return (el(doc)?.getAttribute("data-phase") as BootPhase | null) ?? null;
}

export function setBootPhase(phase: BootPhase, doc: Document = document): void {
  const boot = el(doc);
  if (!boot) return;
  boot.setAttribute("data-phase", phase);
  const textNode = boot.querySelector('[data-slot="aui_boot_text"]');
  if (textNode) textNode.textContent = BOOT_TEXT[phase];
  const stuck = phase === "stalled" || phase === "disconnected";
  const hint = boot.querySelector<HTMLElement>('[data-slot="aui_boot_hint"]');
  if (hint) { hint.textContent = HINT; hint.hidden = !stuck; }
  const skeleton = boot.querySelector<HTMLElement>(".aui-boot-skeleton");
  if (skeleton) skeleton.hidden = phase !== "history";
  const spinner = boot.querySelector<HTMLElement>(".aui-boot-spinner");
  if (spinner) spinner.hidden = phase === "history" || stuck;
}

export function dismissBootScreen(doc: Document = document): void {
  const timer = (window as unknown as { __auiBootTimer?: number }).__auiBootTimer;
  if (timer !== undefined) {
    clearTimeout(timer);
    (window as unknown as { __auiBootTimer?: number }).__auiBootTimer = undefined;
  }
  el(doc)?.remove();
}

type Listen = (name: string, handler: () => void) => () => void;

/** Called once when the bundle loads (before Shiny connects). */
export function initBootScreen(doc: Document = document, listen: Listen = (n, h) => onShinyEvent(n, h, doc)): void {
  if (!el(doc)) return;
  listen("shiny:connected", () => {
    if (bootPhase(doc) === "starting") setBootPhase("connecting", doc);
  });
  listen("shiny:disconnected", () => {
    if (el(doc)) setBootPhase("disconnected", doc);
  });
}

export type BootRuntimeView = { currentThreadId: string; readingHistory: boolean; messageCount: number };

/**
 * Removes the boot screen once the app is mounted. With a restore target it first
 * shows the history skeleton until that conversation is open and its history has
 * arrived (or BOOT_RESTORE_CAP_MS passes).
 */
export function useBootScreen(restoreThreadId: string | null | undefined, view: BootRuntimeView): void {
  const restoring = !!restoreThreadId;
  useEffect(() => {
    if (!el()) return undefined;
    if (!restoring) { dismissBootScreen(); return undefined; }
    if (bootPhase() !== "disconnected") setBootPhase("history");
    const cap = setTimeout(() => dismissBootScreen(), BOOT_RESTORE_CAP_MS);
    return () => clearTimeout(cap);
  }, [restoring]);
  useEffect(() => {
    if (!restoring || !el()) return undefined;
    if (view.currentThreadId !== restoreThreadId) return undefined;
    if (view.readingHistory) return undefined;
    if (view.messageCount > 0) { dismissBootScreen(); return undefined; }
    const wait = setTimeout(() => dismissBootScreen(), BOOT_EMPTY_GRACE_MS);
    return () => clearTimeout(wait);
  }, [restoring, restoreThreadId, view.currentThreadId, view.readingHistory, view.messageCount]);
}
