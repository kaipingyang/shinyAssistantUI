// Plan 192 (OPT-032, addin Background Job only): "Quit addin".
// R declares config.addons.addinQuit {version: 1}. A confirmed click sends
// `<id>_addin_quit` {requestId}; R answers `<id>:addin-quit-result`
// {requestId, ok} and then stops the Shiny app, so the Background Job ends.
// The page then shows a "stopped" screen instead of Shiny's grey disconnect.
import { useCallback, useEffect, useMemo, useRef, useState } from "react";

declare const Shiny: {
  setInputValue: (id: string, value: unknown, opts?: { priority?: string }) => void;
  addCustomMessageHandler: (type: string, handler: (data: unknown) => void) => void;
};

export type AddinQuitPhase = "idle" | "pending" | "stopped" | "failed";

export type AddinQuitView = {
  phase: AddinQuitPhase;
  error?: string;
  quit: () => void;
};

export const ADDIN_QUIT_TIMEOUT_MS = 8000;

export function parseAddinQuitAddon(config: Record<string, unknown> | undefined): boolean {
  const addons = config?.addons;
  if (!addons || typeof addons !== "object") return false;
  const candidate = (addons as Record<string, unknown>).addinQuit as { version?: unknown } | undefined;
  return !!candidate && candidate.version === 1;
}

/** What a confirmation should warn about before quitting. */
export function addinQuitWarning(activeReplies: number, backgroundTasks: number): string {
  const parts: string[] = [];
  if (activeReplies > 0) parts.push(`${activeReplies} ${activeReplies === 1 ? "reply is" : "replies are"} in progress`);
  if (backgroundTasks > 0) {
    parts.push(`${backgroundTasks} background ${backgroundTasks === 1 ? "task is" : "tasks are"} running`);
  }
  if (!parts.length) return "Nothing is running. Closing the Viewer keeps the addin running; Quit stops it.";
  return `${parts.join(" and ")}. Quitting stops ${parts.length > 1 || activeReplies + backgroundTasks > 1 ? "them all" : "it"}.`;
}

type Reply = { requestId?: unknown; ok?: unknown };

/** Undefined unless the addin declared the addinQuit addon. */
export function useAddinQuit(
  inputId: string,
  config: Record<string, unknown> | undefined,
): AddinQuitView | undefined {
  const enabled = useMemo(() => parseAddinQuitAddon(config), [config]);
  const [state, setState] = useState<{ phase: AddinQuitPhase; error?: string }>({ phase: "idle" });
  const request = useRef<{ id: string; timer: ReturnType<typeof setTimeout> } | null>(null);
  const onReply = useRef<(reply: Reply) => void>(() => {});
  onReply.current = (reply) => {
    const current = request.current;
    if (!current || reply.requestId !== current.id) return;
    clearTimeout(current.timer);
    request.current = null;
    setState(reply.ok === true ? { phase: "stopped" } : { phase: "failed", error: "The addin did not stop." });
  };
  const registered = useRef(false);
  if (enabled && !registered.current) {
    registered.current = true;
    Shiny.addCustomMessageHandler(`${inputId}:addin-quit-result`, (data) => {
      if (data && typeof data === "object") onReply.current(data as Reply);
    });
  }
  useEffect(() => {
    if (!enabled) return undefined;
    // The app closing the connection right after the request also means it stopped.
    const onDisconnect = () => {
      const current = request.current;
      if (!current) return;
      clearTimeout(current.timer);
      request.current = null;
      setState({ phase: "stopped" });
    };
    document.addEventListener("shiny:disconnected", onDisconnect);
    return () => document.removeEventListener("shiny:disconnected", onDisconnect);
  }, [enabled]);
  useEffect(() => () => {
    if (request.current) clearTimeout(request.current.timer);
  }, []);
  const quit = useCallback(() => {
    if (request.current) return;
    const id = `quit-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 8)}`;
    const timer = setTimeout(() => {
      if (request.current?.id !== id) return;
      request.current = null;
      setState({ phase: "failed", error: "No reply from R. Stop the job in the RStudio Jobs pane." });
    }, ADDIN_QUIT_TIMEOUT_MS);
    request.current = { id, timer };
    setState({ phase: "pending" });
    Shiny.setInputValue(`${inputId}_addin_quit`, { requestId: id }, { priority: "event" });
  }, [inputId]);
  if (!enabled) return undefined;
  return { ...state, quit };
}
