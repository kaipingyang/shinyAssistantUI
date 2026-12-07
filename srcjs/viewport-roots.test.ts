/** @vitest-environment jsdom */
import { afterEach, describe, expect, it } from "vitest";
import { nearestScrollRoot, threadScrollRoot } from "./viewport-roots";

afterEach(() => { document.body.innerHTML = ""; });

describe("viewport roots", () => {
  it("uses the thread viewport for cards and html frames", () => {
    document.body.innerHTML = `<div data-slot="aui_thread-viewport"><div style="overflow:auto"><span id="t"></span></div></div>`;
    const target = document.getElementById("t");
    expect(threadScrollRoot(target)?.getAttribute("data-slot")).toBe("aui_thread-viewport");
  });

  it("uses the nearest scrollable region for chunk placeholders", () => {
    document.body.innerHTML = `<div data-slot="aui_thread-viewport"><div id="region" style="overflow-y:auto"><div id="wide" style="overflow-x:auto"><span id="t"></span></div></div></div>`;
    const region = document.getElementById("region")!;
    Object.defineProperty(region, "scrollHeight", { configurable: true, value: 2000 });
    Object.defineProperty(region, "clientHeight", { configurable: true, value: 384 });
    // #wide computes overflow-y:auto too but does not overflow vertically: skipped.
    expect(nearestScrollRoot(document.getElementById("t"))?.id).toBe("region");
  });

  it("falls back to the thread viewport, then to the document viewport", () => {
    document.body.innerHTML = `<div data-slot="aui_thread-viewport"><div><span id="t"></span></div></div><p id="o"></p>`;
    expect(nearestScrollRoot(document.getElementById("t"))?.getAttribute("data-slot")).toBe("aui_thread-viewport");
    expect(nearestScrollRoot(document.getElementById("o"))).toBeNull();
    expect(threadScrollRoot(document.getElementById("o"))).toBeNull();
  });
});
