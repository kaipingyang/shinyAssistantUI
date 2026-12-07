// @vitest-environment jsdom
// Plan 190: the follow target is capped so a pending approval stays visible.
import { describe, expect, it } from "vitest";
import { APPROVAL_TOP_MARGIN, cappedFollowScrollTop, followTargetScrollTop } from "./viewport-bottom";

describe("cappedFollowScrollTop", () => {
  const base = { bottomTop: 5000, scrollTop: 4000, viewportTop: 100, stickyHeight: 32 };

  it("follows the bottom when no approval is pending", () => {
    expect(cappedFollowScrollTop({ ...base, approvalTop: null })).toBe(5000);
  });

  it("follows the bottom when the approval stays visible there", () => {
    // approval at content y = 4000 + (5100 - 100) = 9000 -> cap far below the bottom
    expect(cappedFollowScrollTop({ ...base, approvalTop: 5100 })).toBe(5000);
  });

  it("stops where the approval block sits just below the sticky header", () => {
    // approval at content y = 4000 + (400 - 100) = 4300
    expect(cappedFollowScrollTop({ ...base, approvalTop: 400 }))
      .toBe(4300 - 32 - APPROVAL_TOP_MARGIN);
  });

  it("scrolls back up to an approval already pushed above the view", () => {
    // approval at content y = 4000 + (20 - 100) = 3920 (above the visible top)
    expect(cappedFollowScrollTop({ ...base, approvalTop: 20 }))
      .toBe(3920 - 32 - APPROVAL_TOP_MARGIN);
  });

  it("never returns a negative position", () => {
    expect(cappedFollowScrollTop({ ...base, scrollTop: 0, approvalTop: 105 })).toBe(0);
  });
});

describe("followTargetScrollTop (DOM)", () => {
  const rect = (top: number, height: number) =>
    ({ top, bottom: top + height, height, left: 0, right: 0, width: 0, x: 0, y: top, toJSON: () => ({}) });
  const build = (withApproval: boolean, withHeader: boolean) => {
    const viewport = document.createElement("div");
    Object.defineProperty(viewport, "scrollHeight", { value: 6000 });
    Object.defineProperty(viewport, "clientHeight", { value: 500 });
    viewport.scrollTop = 4000;
    viewport.getBoundingClientRect = () => rect(100, 500) as DOMRect;
    if (withHeader) {
      const header = document.createElement("div");
      header.dataset.slot = "aui_current_question";
      header.getBoundingClientRect = () => rect(100, 30) as DOMRect;
      viewport.appendChild(header);
    }
    if (withApproval) {
      const approval = document.createElement("div");
      approval.className = "aui-shiny-approval";
      approval.getBoundingClientRect = () => rect(250, 40) as DOMRect;
      viewport.appendChild(approval);
    }
    return viewport;
  };

  it("is the bottom without a pending approval", () => {
    expect(followTargetScrollTop(build(false, true))).toBe(5500);
  });

  it("caps at the approval, below the sticky header", () => {
    // approval content y = 4000 + 150 = 4150; minus header 30, minus margin
    expect(followTargetScrollTop(build(true, true))).toBe(4150 - 30 - APPROVAL_TOP_MARGIN);
    expect(followTargetScrollTop(build(true, false))).toBe(4150 - APPROVAL_TOP_MARGIN);
  });
});
