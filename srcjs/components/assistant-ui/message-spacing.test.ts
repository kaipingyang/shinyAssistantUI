import { describe, expect, it } from "vitest";
import {
  COMFORTABLE_MESSAGE_SPACING,
  COMPACT_MESSAGE_SPACING,
  hoverableTurnEnd,
  messageFooterStates,
  messageRowGap,
  messageRowGaps,
  messageRowKind,
  messageRowKindSignature,
  messageTurnEnds,
  parseMessageRowKinds,
  type MessageRowKind,
} from "./message-spacing";

const tool = (id: string) => ({ type: "tool-call", toolCallId: id, toolName: "Bash", args: {} });
const text = (value: string) => ({ type: "text", text: value });
// The verify_message_spacing.R fixture: text -> tool x4 (one approval) -> text, then a tool-only turn.
const fixture: MessageRowKind[] =
  ["user", "text", "tool", "tool", "tool", "tool", "text", "user", "tool"];

describe("messageRowKind", () => {
  it("classifies user, bare tool-card and text rows", () => {
    expect(messageRowKind({ role: "user", content: [text("hi")] })).toBe("user");
    expect(messageRowKind({ role: "assistant", content: [tool("a")] })).toBe("tool");
    expect(messageRowKind({ role: "assistant", content: [tool("a"), tool("b")] })).toBe("tool");
    expect(messageRowKind({ role: "assistant", content: [text("x"), tool("a")] })).toBe("text");
    expect(messageRowKind({ role: "assistant", content: [] })).toBe("text");
    expect(messageRowKind({ role: "system", content: [text("s")] })).toBe("text");
  });

  it("round-trips a primitive signature", () => {
    const signature = messageRowKindSignature([
      { role: "user", content: [text("q")] },
      { role: "assistant", content: [text("a")] },
      { role: "assistant", content: [tool("t")] },
    ]);
    expect(signature).toBe("utk");
    expect(parseMessageRowKinds(signature)).toEqual(["user", "text", "tool"]);
  });
});

describe("messageRowGap", () => {
  it("keeps turn gaps around user rows and tightens rows within a turn", () => {
    const s = COMFORTABLE_MESSAGE_SPACING;
    expect(messageRowGap("user", "text", s)).toBe(24);
    expect(messageRowGap("tool", "user", s)).toBe(24);
    expect(messageRowGap("tool", "tool", s)).toBe(2);
    expect(messageRowGap("text", "tool", s)).toBe(8);
    expect(messageRowGap("tool", "text", s)).toBe(8);
    expect(messageRowGap("text", "text", s)).toBe(8);
    expect(messageRowGap("text", undefined, s)).toBe(0);
  });

  it("uses the compact values", () => {
    expect(messageRowGaps(fixture, COMPACT_MESSAGE_SPACING)).toEqual([8, 4, 2, 2, 2, 4, 8, 8, 0]);
    expect(messageRowGaps(fixture, COMFORTABLE_MESSAGE_SPACING))
      .toEqual([24, 8, 2, 2, 2, 8, 24, 24, 0]);
  });
});

describe("turn footers", () => {
  it("finds the end of each turn", () => {
    expect(messageTurnEnds(fixture)).toEqual([-1, 6, 6, 6, 6, 6, 6, -1, 8]);
    expect(messageTurnEnds([])).toEqual([]);
    expect(messageTurnEnds(["text", "tool"])).toEqual([1, 1]);
  });

  it("opens only the last turn footer by default, including a tool-only turn", () => {
    expect(messageFooterStates(fixture, null))
      .toEqual(["none", "none", "none", "none", "none", "none", "closed", "none", "open"]);
  });

  it("opens an earlier turn's footer while it is hovered", () => {
    expect(messageFooterStates(fixture, 6)[6]).toBe("open");
    expect(messageFooterStates(fixture, 6)[8]).toBe("open");
  });

  it("shows no footer while the latest row is a user message", () => {
    expect(messageFooterStates(["user", "text", "user"], null)).toEqual(["none", "closed", "none"]);
  });

  it("maps a hovered row to its earlier turn end only", () => {
    expect(hoverableTurnEnd(fixture, 3)).toBe(6);
    expect(hoverableTurnEnd(fixture, 6)).toBe(6);
    expect(hoverableTurnEnd(fixture, 0)).toBeNull();
    expect(hoverableTurnEnd(fixture, 8)).toBeNull();
    expect(hoverableTurnEnd(fixture, 99)).toBeNull();
  });
});

describe("0.5.8.9006 floating hover footers", () => {
  it("marks only turn ends before the last turn", async () => {
    const { overlayFooterRows } = await import("./message-spacing");
    //          u    t    k    u    t    u    t
    const kinds = ["user", "text", "tool", "user", "text", "user", "text"] as const;
    expect(overlayFooterRows([...kinds])).toEqual([false, false, true, false, true, false, false]);
  });

  it("reserves the footer height in the gap whatever the hover state", async () => {
    const { overlayFooterRows, withOverlayFooterGaps, messageRowGaps, COMFORTABLE_MESSAGE_SPACING,
      COMPACT_MESSAGE_SPACING, FOOTER_OVERLAY_HEIGHT } = await import("./message-spacing");
    const kinds = ["user", "text", "user", "text"] as const;
    const overlay = overlayFooterRows([...kinds]);
    expect(withOverlayFooterGaps(messageRowGaps([...kinds], COMFORTABLE_MESSAGE_SPACING), overlay))
      .toEqual([24, FOOTER_OVERLAY_HEIGHT, 24, 0]);
    expect(withOverlayFooterGaps(messageRowGaps([...kinds], COMPACT_MESSAGE_SPACING), overlay))
      .toEqual([8, FOOTER_OVERLAY_HEIGHT, 8, 0]);
  });
});
