// @vitest-environment jsdom
import { afterEach, describe, expect, it } from "vitest";
import { cleanup, render, screen } from "@testing-library/react";
import { createPerformanceOrbController, orbBottomOffset, PerformanceOrb } from "./performance-orb";

// OPT-025: the orb sits in the bottom-right corner unless something composer-related is there.
const host = { top: 0, left: 0, right: 400, bottom: 800 };
const orb = { width: 36, height: 36 };

afterEach(() => cleanup());

describe("orbBottomOffset", () => {
  it("keeps the 12 px corner without obstacles", () => {
    expect(orbBottomOffset(host, orb, [])).toBe(12);
  });

  it("ignores empty rects and obstacles that do not reach the orb horizontally", () => {
    const narrowColumn = { top: 600, left: 40, right: 300, bottom: 800 };
    const empty = { top: 0, left: 0, right: 0, bottom: 0 };
    expect(orbBottomOffset(host, orb, [narrowColumn, empty])).toBe(12);
  });

  it("ignores a composer that is vertically away from the corner (empty new chat)", () => {
    const centred = { top: 300, left: 10, right: 390, bottom: 460 };
    expect(orbBottomOffset(host, orb, [centred])).toBe(12);
  });

  it("moves above a full-width composer footer with an 8 px gap", () => {
    const footer = { top: 640, left: 16, right: 384, bottom: 800 };
    expect(orbBottomOffset(host, orb, [footer])).toBe(800 - 640 + 8);
  });

  it("keeps clearing obstacles that the first move lands on", () => {
    const footer = { top: 640, left: 16, right: 384, bottom: 800 };
    const scroll = { top: 600, left: 340, right: 380, bottom: 632 };
    expect(orbBottomOffset(host, orb, [scroll, footer])).toBe(800 - 600 + 8);
  });

  it("stays inside the host when the footer fills it", () => {
    const footer = { top: 10, left: 0, right: 400, bottom: 800 };
    const small = { top: 0, left: 0, right: 400, bottom: 100 };
    expect(orbBottomOffset(small, orb, [{ ...footer, bottom: 100 }])).toBe(100 - 36 - 8);
  });
});

describe("PerformanceOrb placement", () => {
  it("renders at the default corner offset", () => {
    const controller = createPerformanceOrbController({ document });
    render(<PerformanceOrb controller={controller} />);
    const root = screen.getByRole("button", { name: "Performance diagnostics" }).parentElement!;
    expect(root.style.bottom).toBe("12px");
  });
});
