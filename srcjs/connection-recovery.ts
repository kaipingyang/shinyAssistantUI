// Plan 194 (OPT-036, addin only): recover from a lost Shiny connection.
//
// Leaving the IDE for a long time (laptop sleep, network change, an idle proxy
// closing the WebSocket) disconnects the page while the Background Job keeps
// running. Shiny then only greys the page out. Here the page says so, and when
// the user comes back (page visible again, network back) it checks that the app
// still answers and reloads; the server restores history, tasks and approvals.
// The gap is stored in sessionStorage and reported after the reload (diagnostics
// event `connection_gap`, durations only).
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { onShinyEvent } from "./shiny-events";

// paused: the app answers but automatic reloads hit their limit (manual only).
export type ConnectionPhase = "connected" | "lost" | "checking" | "unreachable" | "paused";
export type ConnectionRecovery = { phase: ConnectionPhase; reconnect: () => void };
export type ConnectionGap = {
  durationMs: number;
  visibility: "visible" | "hidden" | "unknown";
  recovery: "auto_reload" | "manual_reload" | "page_reload";
};

const GAP_KEY = "aui-connection-lost-at";
const VISIBILITY_KEY = "aui-connection-lost-visibility";
const REASON_KEY = "aui-connection-reload-reason";
const RELOADS_KEY = "aui-connection-auto-reloads";
export const AUTO_RELOAD_LIMIT = 3;
export const AUTO_RELOAD_WINDOW_MS = 5 * 60_000;
export const RETRY_MS = 10_000;

export function parseConnectionRecoveryAddon(config: Record<string, unknown> | undefined): boolean {
  const addons = config?.addons;
  if (!addons || typeof addons !== "object") return false;
  const candidate = (addons as Record<string, unknown>).connectionRecovery as { version?: unknown } | undefined;
  return !!candidate && candidate.version === 1;
}

type StorageLike = Pick<Storage, "getItem" | "setItem" | "removeItem">;

const safe = <T,>(fn: () => T, fallback: T): T => {
  try { return fn(); } catch { return fallback; }
};

export function rememberDisconnect(storage: StorageLike | undefined, now: number, visible: boolean) {
  if (!storage) return;
  safe(() => {
    if (!storage.getItem(GAP_KEY)) storage.setItem(GAP_KEY, String(now));
    if (!storage.getItem(VISIBILITY_KEY)) storage.setItem(VISIBILITY_KEY, visible ? "visible" : "hidden");
  }, undefined);
}

/** Read and clear the gap left by the previous page, if any. */
export function takeConnectionGap(storage: StorageLike | undefined, now: number): ConnectionGap | null {
  if (!storage) return null;
  return safe(() => {
    const at = Number(storage.getItem(GAP_KEY));
    const visibility = storage.getItem(VISIBILITY_KEY);
    const reason = storage.getItem(REASON_KEY);
    storage.removeItem(GAP_KEY);
    storage.removeItem(VISIBILITY_KEY);
    storage.removeItem(REASON_KEY);
    if (!Number.isFinite(at) || at <= 0 || at > now) return null;
    return {
      durationMs: Math.round(now - at),
      visibility: visibility === "visible" || visibility === "hidden" ? visibility : "unknown",
      recovery: reason === "auto_reload" || reason === "manual_reload" ? reason : "page_reload",
    };
  }, null);
}

/** True when another automatic reload is allowed; records it when it is. */
export function allowAutoReload(storage: StorageLike | undefined, now: number): boolean {
  if (!storage) return true;
  return safe(() => {
    const recent = (JSON.parse(storage.getItem(RELOADS_KEY) ?? "[]") as unknown[])
      .filter((value): value is number => typeof value === "number" && now - value < AUTO_RELOAD_WINDOW_MS);
    if (recent.length >= AUTO_RELOAD_LIMIT) return false;
    storage.setItem(RELOADS_KEY, JSON.stringify([...recent, now]));
    return true;
  }, true);
}

export type ConnectionRecoveryDeps = {
  probe?: () => Promise<boolean>;
  reload?: () => void;
  storage?: StorageLike;
  now?: () => number;
};

const defaultProbe = async () => {
  try {
    const response = await fetch(window.location.href, { cache: "no-store", credentials: "include" });
    return response.ok;
  } catch {
    return false;
  }
};

const sessionStore = (): StorageLike | undefined => safe(() => window.sessionStorage, undefined);

/**
 * Undefined unless the addin declared the addon. `suppressed` (Quit addin in
 * progress or done) turns recovery off: that disconnect is intended.
 */
export function useConnectionRecovery(
  config: Record<string, unknown> | undefined,
  suppressed: boolean,
  deps: ConnectionRecoveryDeps = {},
): ConnectionRecovery | undefined {
  const enabled = useMemo(() => parseConnectionRecoveryAddon(config), [config]);
  const [phase, setPhase] = useState<ConnectionPhase>("connected");
  const phaseRef = useRef(phase);
  phaseRef.current = phase;
  const suppressedRef = useRef(suppressed);
  suppressedRef.current = suppressed;
  const depsRef = useRef(deps);
  depsRef.current = deps;
  const checking = useRef(false);

  const attempt = useCallback(async (reason: "auto_reload" | "manual_reload") => {
    if (checking.current || suppressedRef.current) return;
    const { probe = defaultProbe, reload = () => window.location.reload(), storage = sessionStore(), now = Date.now } = depsRef.current;
    checking.current = true;
    setPhase("checking");
    const ok = await probe();
    checking.current = false;
    if (suppressedRef.current) return;
    // Only a reload counts against the limit, so a job that is briefly
    // unreachable can still be picked up by a later automatic check.
    if (ok && (reason === "manual_reload" || allowAutoReload(storage, now()))) {
      safe(() => storage?.setItem(REASON_KEY, reason), undefined);
      reload();
      return;
    }
    setPhase(ok ? "paused" : "unreachable");
  }, []);

  useEffect(() => {
    if (!enabled) return undefined;
    const visible = () => typeof document === "undefined" || document.visibilityState !== "hidden";
    const online = () => typeof navigator === "undefined" || navigator.onLine !== false;
    const tryAuto = () => {
      const current = phaseRef.current;
      if ((current === "lost" || current === "unreachable") && visible() && online()) void attempt("auto_reload");
    };
    const onDisconnect = () => {
      if (suppressedRef.current) return;
      const { storage = sessionStore(), now = Date.now } = depsRef.current;
      rememberDisconnect(storage, now(), visible());
      setPhase("lost");
      // Shiny's own reconnect attempt (if any) gets a moment first.
      window.setTimeout(tryAuto, 2_000);
    };
    const onConnect = () => {
      if (phaseRef.current !== "connected") setPhase("connected");
    };
    const offDisconnect = onShinyEvent("shiny:disconnected", onDisconnect);
    const offConnect = onShinyEvent("shiny:connected", onConnect);
    document.addEventListener("visibilitychange", tryAuto);
    window.addEventListener("online", tryAuto);
    window.addEventListener("focus", tryAuto);
    const timer = window.setInterval(tryAuto, RETRY_MS);
    return () => {
      offDisconnect();
      offConnect();
      document.removeEventListener("visibilitychange", tryAuto);
      window.removeEventListener("online", tryAuto);
      window.removeEventListener("focus", tryAuto);
      window.clearInterval(timer);
    };
  }, [enabled, attempt]);

  const reconnect = useCallback(() => { void attempt("manual_reload"); }, [attempt]);
  if (!enabled) return undefined;
  return { phase, reconnect };
}
