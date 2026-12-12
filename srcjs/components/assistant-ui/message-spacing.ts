import { classifyCanonicalPart } from "@/a2ui/protocol";

/**
 * Plan 172 / OPT-001 message spacing (documents/UI-BEHAVIOR-CONTRACT.md "Message spacing").
 *
 * Each row of the message list is one runtime message. A live turn is split into several
 * assistant rows (streamed text, then one `tool-${id}` row per tool call), so spacing is a
 * property of the PAIR of adjacent rows, not of a single message.
 */
export type MessageRowKind = "user" | "text" | "tool";

export type MessageSpacing = {
  /** Row gap before and after a user message (between turns). */
  turn: number;
  /** Row gap between two assistant rows when at least one is not a bare tool card. */
  text: number;
  /** Row gap between two consecutive tool-card rows. */
  tool: number;
};

export const COMFORTABLE_MESSAGE_SPACING: MessageSpacing = { turn: 24, text: 8, tool: 2 };
export const COMPACT_MESSAGE_SPACING: MessageSpacing = { turn: 8, text: 4, tool: 2 };

/** `open`: footer visible; `closed`: turn end whose footer is collapsed; `none`: no footer slot. */
export type MessageFooterState = "open" | "closed" | "none";

type MessageLike = { readonly role: string; readonly content: readonly unknown[] };

const isPart = (part: unknown): part is { type?: unknown } =>
  typeof part === "object" && part !== null;

/** A row is a bare tool card when every part is a non-A2UI tool call. */
export const messageRowKind = (message: MessageLike): MessageRowKind => {
  if (message.role === "user") return "user";
  const { content } = message;
  if (content.length === 0) return "text";
  return content.every((part) => isPart(part) && part.type === "tool-call" &&
    classifyCanonicalPart(part) !== "valid")
    ? "tool" : "text";
};

const KIND_CODE: Record<MessageRowKind, string> = { user: "u", text: "t", tool: "k" };
const CODE_KIND: Record<string, MessageRowKind> = { u: "user", t: "text", k: "tool" };

/** A primitive selector result: stable under streaming as long as no row changes kind. */
export const messageRowKindSignature = (messages: readonly MessageLike[]): string =>
  messages.map((message) => KIND_CODE[messageRowKind(message)]).join("");

export const parseMessageRowKinds = (signature: string): MessageRowKind[] =>
  Array.from(signature, (code) => CODE_KIND[code] ?? "text");

/** Gap below `current` when `next` follows it; the last row has none. */
export const messageRowGap = (
  current: MessageRowKind,
  next: MessageRowKind | undefined,
  spacing: MessageSpacing,
): number => {
  if (next === undefined) return 0;
  if (current === "user" || next === "user") return spacing.turn;
  if (current === "tool" && next === "tool") return spacing.tool;
  return spacing.text;
};

export const messageRowGaps = (
  kinds: readonly MessageRowKind[],
  spacing: MessageSpacing,
): number[] => kinds.map((kind, index) => messageRowGap(kind, kinds[index + 1], spacing));

/**
 * A turn is a maximal run of non-user rows. `turnEnd[i]` is the index of the last row of the
 * turn containing row i, or -1 for user rows.
 */
export const messageTurnEnds = (kinds: readonly MessageRowKind[]): number[] => {
  const ends = new Array<number>(kinds.length).fill(-1);
  let end = -1;
  for (let index = kinds.length - 1; index >= 0; index -= 1) {
    if (kinds[index] === "user") {
      end = -1;
      continue;
    }
    if (end < 0) end = index;
    ends[index] = end;
  }
  return ends;
};

/**
 * The last turn's footer is always open; an earlier turn's footer opens only while that turn
 * is hovered/focused (`openEnd`); rows that do not end a turn have no footer.
 */
export const messageFooterStates = (
  kinds: readonly MessageRowKind[],
  openEnd: number | null,
): MessageFooterState[] => {
  const ends = messageTurnEnds(kinds);
  const last = kinds.length - 1;
  return kinds.map((kind, index): MessageFooterState => {
    if (kind === "user" || ends[index] !== index) return "none";
    return index === last || index === openEnd ? "open" : "closed";
  });
};

/** The turn end an earlier-turn hover may open; null for user rows and the last turn. */
export const hoverableTurnEnd = (
  kinds: readonly MessageRowKind[],
  index: number,
): number | null => {
  if (index < 0 || index >= kinds.length || kinds[index] === "user") return null;
  let end = index;
  while (end + 1 < kinds.length && kinds[end + 1] !== "user") end += 1;
  return end === kinds.length - 1 ? null : end;
};

/** Height of the Copy / Reload footer under an assistant turn (`min-h-7.5`). */
export const FOOTER_OVERLAY_HEIGHT = 30;

/**
 * 0.5.8.9006: rows whose footer only shows on hover (turn ends before the last turn).
 * Their footer floats in the row gap instead of taking layout, so hovering never
 * changes a row's height (it used to move the content 30 px against the wheel).
 */
export const overlayFooterRows = (kinds: readonly MessageRowKind[]): boolean[] => {
  const ends = messageTurnEnds(kinds);
  const last = kinds.length - 1;
  return kinds.map((kind, index) => kind !== "user" && ends[index] === index && index !== last);
};

/** Gaps with room for a floating footer below every hover-only turn end. */
export const withOverlayFooterGaps = (
  gaps: readonly number[],
  overlay: readonly boolean[],
  footerHeight: number = FOOTER_OVERLAY_HEIGHT,
): number[] => gaps.map((gap, index) => (overlay[index] ? Math.max(gap, footerHeight) : gap));
