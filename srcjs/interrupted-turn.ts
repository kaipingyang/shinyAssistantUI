// Plan 191: a history transcript that stops right after a tool call means the
// Claude Code process ended mid-turn. The browser offers to continue it; the
// turn is only resumed after the user agrees (button, or typing "continue").

type PartLike = { type?: string; toolName?: string };
type MessageLike = {
  id?: string;
  role?: string;
  content?: unknown;
  metadata?: { custom?: Record<string, unknown> };
};

export type InterruptedTurn = {
  messageId: string;
  toolName?: string;
  endedAt?: string;
};

export function detectInterruptedTurn(messages: readonly MessageLike[] | undefined): InterruptedTurn | null {
  if (!messages || messages.length === 0) return null;
  const last = messages[messages.length - 1];
  // Only restored history can be judged; a live run has its own state.
  if (!last || last.role !== "assistant" || typeof last.id !== "string" || !last.id.startsWith("h-")) {
    return null;
  }
  const custom = last.metadata?.custom ?? {};
  if (custom.userStopped === true) return null;
  // Plan 203: the reply is still running in the background (its page had left).
  if (custom.stillRunning === true) return null;
  const parts = Array.isArray(last.content) ? (last.content as PartLike[]) : [];
  const tail = parts[parts.length - 1];
  if (!tail || tail.type !== "tool-call") return null;
  return {
    messageId: last.id,
    toolName: typeof tail.toolName === "string" ? tail.toolName : undefined,
    endedAt: typeof custom.endedAt === "string" ? custom.endedAt : undefined,
  };
}

const CONTINUE_WORDS = /^(继续|繼續|接着|接着做|继续吧|继续做|go on|continue|keep going|resume|carry on)[\s.!。！~～]*$/i;

export function isContinueText(text: string): boolean {
  return CONTINUE_WORDS.test(text.trim());
}

export function formatInterruptedAt(endedAt: string | undefined): string | undefined {
  if (!endedAt) return undefined;
  const date = new Date(endedAt);
  if (Number.isNaN(date.getTime())) return undefined;
  return date.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
}
