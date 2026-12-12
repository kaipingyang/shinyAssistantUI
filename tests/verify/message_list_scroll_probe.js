// Page probe for verify_message_list_scroll.R. Installed before any page script runs.
// - long tasks (buffered from page start)
// - every programmatic scroll write on the thread viewport, with a short stack;
//   window.__mlp.blockWrites = true turns those writes into no-ops (diagnostic ablation)
// - per-frame scroll sampler: scrollTop and the visual movement of the row under the
//   viewport centre (content shift compensated by anchoring does not count as movement)
// - open timing and key-to-paint latency helpers
(() => {
  const P = window.__mlp = {
    longtasks: [], writes: [], frames: [], sampling: false, blockWrites: false,
    traceStacks: true, keyTimes: [], open: null,
  };
  try {
    new PerformanceObserver((list) => {
      for (const e of list.getEntries()) P.longtasks.push({ start: e.startTime, duration: e.duration });
    }).observe({ type: "longtask", buffered: true });
  } catch (e) {}

  const isViewport = (el) => el && el.getAttribute && el.getAttribute("data-slot") === "aui_thread-viewport";
  const stack = () => {
    if (!P.traceStacks) return "";
    return String(new Error().stack || "").split("\n").slice(2, 9).map((s) => s.trim()).join(" | ");
  };
  const desc = Object.getOwnPropertyDescriptor(Element.prototype, "scrollTop");
  Object.defineProperty(Element.prototype, "scrollTop", {
    configurable: true, enumerable: desc.enumerable,
    get() { return desc.get.call(this); },
    set(value) {
      if (isViewport(this)) {
        const from = desc.get.call(this);
        P.writes.push({ t: performance.now(), kind: "scrollTop", from, to: Number(value), blocked: P.blockWrites, stack: stack() });
        if (P.blockWrites) return;
      }
      desc.set.call(this, value);
    },
  });
  for (const name of ["scrollTo", "scrollBy"]) {
    const original = Element.prototype[name];
    Element.prototype[name] = function (...args) {
      if (isViewport(this)) {
        const from = desc.get.call(this);
        const to = typeof args[0] === "object" && args[0] ? args[0].top : args[1];
        P.writes.push({ t: performance.now(), kind: name, from, to, blocked: P.blockWrites, stack: stack() });
        if (P.blockWrites) return undefined;
      }
      return original.apply(this, args);
    };
  }

  const viewport = () => document.querySelector("[data-slot=aui_thread-viewport]");
  let tracked = null;
  let trackedTop = 0;
  const pick = (v) => {
    const r = v.getBoundingClientRect();
    const el = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
    return el && el.closest ? el.closest("[data-message-id]") : null;
  };
  const sample = () => {
    if (!P.sampling) return;
    const v = viewport();
    if (v) {
      let visual = null;
      if (tracked && tracked.isConnected) {
        const top = tracked.getBoundingClientRect().top;
        visual = top - trackedTop;
        trackedTop = top;
      } else {
        tracked = pick(v);
        trackedTop = tracked ? tracked.getBoundingClientRect().top : 0;
      }
      const open = [...v.querySelectorAll("[data-footer=open]")].map((el) => el.getAttribute("data-message-id")).join(",");
      P.frames.push({ t: performance.now(), st: v.scrollTop, sh: v.scrollHeight, visual, footers: open });
    }
    requestAnimationFrame(sample);
  };
  P.startSampling = () => {
    P.frames = []; tracked = null; P.sampling = true; requestAnimationFrame(sample);
  };
  P.stopSampling = () => { P.sampling = false; };

  // Open timing: t0 at the pointerdown on the history item; visible when the last row
  // exists with a non-zero height inside the viewport; full when no progressive
  // placeholders are pending.
  P.watchOpen = (lastId) => {
    P.open = { t0: null, visible: null, full: null };
    document.addEventListener("pointerdown", () => {
      if (P.open.t0 !== null) return;
      P.open.t0 = performance.now();
      const step = () => {
        const v = viewport();
        const row = v && v.querySelector(`[data-message-id="${lastId}"]`);
        const now = performance.now();
        if (row && row.getAttribute("data-slot") === "aui_message-slot" && row.getBoundingClientRect().height > 0) {
          const vr = v.getBoundingClientRect();
          const rr = row.getBoundingClientRect();
          if (P.open.visible === null && rr.top < vr.bottom && rr.bottom > vr.top) P.open.visible = now;
          const list = v.querySelector("[data-slot=aui_virtualized-messages]");
          const pending = list ? Number(list.getAttribute("data-progressive-pending") || 0) : 0;
          if (P.open.visible !== null && pending === 0) { P.open.full = now; return; }
        }
        if (now - P.open.t0 < 60000) requestAnimationFrame(step);
      };
      requestAnimationFrame(step);
    }, { capture: true });
  };

  // Key to next paint: beforeinput, then the frame, then a task after that frame.
  document.addEventListener("beforeinput", (event) => {
    if (!event.target || !event.target.closest || !event.target.closest(".aui-lexical-input")) return;
    const start = performance.now();
    requestAnimationFrame(() => {
      const channel = new MessageChannel();
      channel.port1.onmessage = () => P.keyTimes.push(performance.now() - start);
      channel.port2.postMessage(0);
    });
  }, true);
})();
