// @vitest-environment jsdom
// 0.5.8.9009: resizable side panels.
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render } from "@testing-library/react";
import { useState } from "react";
import { PanelResizer, clampWidth, readPanelWidth, usePanelWidth, KEY_STEP } from "./panel-resize";

beforeEach(() => {
  localStorage.clear();
  vi.spyOn(window, "requestAnimationFrame").mockImplementation((cb: FrameRequestCallback) => { cb(0); return 1; });
});
afterEach(() => { cleanup(); vi.restoreAllMocks(); });

function Harness({ edge = "end" as "start" | "end", initial = 240 }) {
  const [stored, setStored] = usePanelWidth("test");
  const [width] = useState(initial);
  const current = stored ?? width;
  return (
    <div>
      <span data-testid="width">{stored === null ? "default" : String(stored)}</span>
      <PanelResizer edge={edge} label="Resize test" slot="test_resizer"
        current={() => current} range={() => ({ min: 200, max: 420 })} onResize={setStored} />
    </div>
  );
}

describe("panel resize", () => {
  it("clamps into the range", () => {
    expect(clampWidth(100, { min: 200, max: 420 })).toBe(200);
    expect(clampWidth(999, { min: 200, max: 420 })).toBe(420);
    expect(clampWidth(300.4, { min: 200, max: 420 })).toBe(300);
    expect(clampWidth(300, { min: 320, max: 100 })).toBe(320); // max below min: min wins
  });

  it("drags the end edge to widen, remembers the width, and double click resets", () => {
    const view = render(<Harness />);
    const handle = view.getByRole("separator", { name: "Resize test" });
    fireEvent.pointerDown(handle, { button: 0, clientX: 100, pointerId: 1 });
    fireEvent.pointerMove(handle, { clientX: 160, pointerId: 1 });
    fireEvent.pointerUp(handle, { clientX: 160, pointerId: 1 });
    expect(view.getByTestId("width").textContent).toBe("300");
    expect(readPanelWidth("test")).toBe(300);
    fireEvent.doubleClick(handle);
    expect(view.getByTestId("width").textContent).toBe("default");
    expect(readPanelWidth("test")).toBeNull();
  });

  it("drags the start edge the other way and stops at the range", () => {
    const view = render(<Harness edge="start" />);
    const handle = view.getByRole("separator");
    fireEvent.pointerDown(handle, { button: 0, clientX: 500, pointerId: 1 });
    fireEvent.pointerMove(handle, { clientX: 100, pointerId: 1 }); // 400 px to the left
    fireEvent.pointerUp(handle, { clientX: 100, pointerId: 1 });
    expect(view.getByTestId("width").textContent).toBe("420");
  });

  it("writes localStorage once, when the drag ends", () => {
    const view = render(<Harness />);
    const handle = view.getByRole("separator");
    fireEvent.pointerDown(handle, { button: 0, clientX: 100, pointerId: 1 });
    fireEvent.pointerMove(handle, { clientX: 130, pointerId: 1 });
    expect(view.getByTestId("width").textContent).toBe("270");
    expect(readPanelWidth("test")).toBeNull();
    fireEvent.pointerMove(handle, { clientX: 100, pointerId: 1 }); // back to the start
    fireEvent.pointerUp(handle, { clientX: 100, pointerId: 1 });
    expect(readPanelWidth("test")).toBe(240);
  });

  it("a click without movement changes nothing", () => {
    const view = render(<Harness />);
    const handle = view.getByRole("separator");
    fireEvent.pointerDown(handle, { button: 0, clientX: 100, pointerId: 1 });
    fireEvent.pointerUp(handle, { clientX: 100, pointerId: 1 });
    expect(view.getByTestId("width").textContent).toBe("default");
    expect(readPanelWidth("test")).toBeNull();
  });

  it("switching the key reads that panel's width in the same render", () => {
    localStorage.setItem("aui-panel-width:v1:a", "300");
    localStorage.setItem("aui-panel-width:v1:b", "500");
    const seen: Array<number | null> = [];
    function Keyed({ k }: { k: string }) { const [w] = usePanelWidth(k); seen.push(w); return null; }
    const view = render(<Keyed k="a" />);
    view.rerender(<Keyed k="b" />);
    expect(seen[0]).toBe(300);
    expect(seen.slice(1).every((w) => w === 500)).toBe(true);
  });

  it("moves by a fixed step with the arrow keys", () => {
    const view = render(<Harness />);
    fireEvent.keyDown(view.getByRole("separator"), { key: "ArrowRight" });
    expect(view.getByTestId("width").textContent).toBe(String(240 + KEY_STEP));
  });

  it("ignores a stored value that is not a positive number", () => {
    localStorage.setItem("aui-panel-width:v1:test", "abc");
    expect(readPanelWidth("test")).toBeNull();
  });
});
