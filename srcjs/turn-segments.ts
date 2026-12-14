// 0.5.8.9024: the turns of a messages array, with a stable object per turn content.
// Every store update (each streaming chunk) hands the UI a new array of new message and
// tool-call part objects (fromThreadMessageLike), but keeps the args/result/artifact
// objects and untouched text. A turn whose relevant fields are all `===` to last time gets
// the same `Turn` object back, so per-turn results (turn-files summary, file-preview
// changes) can be cached in a WeakMap keyed by it.

export type TurnPart = {
  type?: unknown; toolName?: unknown; toolCallId?: unknown; args?: unknown; artifact?: unknown;
  result?: unknown; isError?: unknown; text?: unknown;
};
export type Turn = {
  /** The turn's last assistant row. */
  endId: string;
  /** Assistant row ids of the turn, in order. */
  ids: string[];
  /** Record parts of the turn's assistant rows, in order. */
  parts: TurnPart[];
  /** Text of its text parts, in order. */
  texts: string[];
};
export type TurnSegments = {
  turns: Turn[];
  byId: Map<string, Turn>;
  /** Id of the array's last assistant row (any type), undefined when there is none. */
  lastAssistantId: unknown;
};

type MessageLike = { id?: unknown; role?: unknown; content?: unknown };
const record = (value: unknown): value is Record<string, unknown> =>
  value !== null && typeof value === "object" && !Array.isArray(value);

/** The fields the turn consumers read; a turn is reused only when all are `===`. */
function signature(ids: string[], parts: TurnPart[]): unknown[] {
  const sig: unknown[] = [ids.length, ...ids, parts.length];
  for (const part of parts) {
    sig.push(part.type);
    if (part.type === "text") sig.push(part.text);
    else if (part.type === "tool-call") sig.push(part.toolName, part.toolCallId, part.args, part.result, part.isError, part.artifact);
  }
  return sig;
}

const sameList = (a: readonly unknown[], b: readonly unknown[]) => {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) return false;
  return true;
};

// Bounded (least recently used first out): turns of the threads seen lately.
const TURNS_MAX = 4096;
const turnStore = new Map<string, { sig: unknown[]; turn: Turn }>();
const segmentCache = new WeakMap<readonly unknown[], TurnSegments>();

function stableTurn(ids: string[], parts: TurnPart[], texts: string[]): Turn {
  const endId = ids[ids.length - 1];
  const sig = signature(ids, parts);
  const hit = turnStore.get(endId);
  if (hit && sameList(hit.sig, sig)) {
    turnStore.delete(endId);
    turnStore.set(endId, hit);
    return hit.turn;
  }
  const turn: Turn = { endId, ids, parts, texts };
  turnStore.delete(endId);
  turnStore.set(endId, { sig, turn });
  if (turnStore.size > TURNS_MAX) turnStore.delete(turnStore.keys().next().value as string);
  return turn;
}

/** Turns of `messages`: assistant rows (string id) between user rows. Cached per array. */
export function turnSegments(messages: readonly unknown[]): TurnSegments {
  const cached = segmentCache.get(messages);
  if (cached) return cached;
  const turns: Turn[] = [];
  const byId = new Map<string, Turn>();
  let lastAssistantId: unknown;
  let ids: string[] = [];
  let parts: TurnPart[] = [];
  let texts: string[] = [];
  const close = () => {
    if (ids.length) {
      const turn = stableTurn(ids, parts, texts);
      turns.push(turn);
      for (const id of ids) byId.set(id, turn);
    }
    ids = []; parts = []; texts = [];
  };
  for (const item of messages) {
    const message = item as MessageLike;
    if (message?.role === "user") { close(); continue; }
    if (message?.role !== "assistant") continue;
    lastAssistantId = message.id;
    if (typeof message.id !== "string") continue;
    ids.push(message.id);
    if (!Array.isArray(message.content)) continue;
    for (const part of message.content) {
      if (!record(part)) continue;
      parts.push(part as TurnPart);
      if (part.type === "text" && typeof part.text === "string") texts.push(part.text);
    }
  }
  close();
  const segments = { turns, byId, lastAssistantId };
  segmentCache.set(messages, segments);
  return segments;
}
