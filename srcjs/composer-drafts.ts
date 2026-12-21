// Per-thread composer drafts (text + pending attachments), memory only.
//
// The ExternalStoreRuntime builds a new composer every time the selected thread
// changes, so whatever the user had in the composer is lost unless the page keeps
// it. Text was kept since Plan 211; attachments were not, so a pasted screenshot
// vanished on the first switch (0.5.9.9000).
//
// Attachments are kept as the composer's own attachment objects: pending ones
// hold the original File (a browser-owned Blob reference, no base64), complete
// ones their content. Nothing here is written to localStorage/sessionStorage;
// a page reload keeps only the text (Plan 211 / 0.5.8.9045 paths) and drops
// attachments.
//
// Memory bound: at most `maxThreads` threads (default 8) keep attachments and
// all kept attachments together stay within `maxBytes` (default 64 MB). Beyond
// that, the least recently remembered threads lose their attachments (their text
// stays). A single draft larger than the budget keeps its earliest attachments
// that fit.

export type DraftAttachment = {
  readonly id: string;
  readonly file?: File;
  readonly content?: readonly unknown[];
  readonly [key: string]: unknown;
};

export const DRAFT_ATTACHMENT_MAX_THREADS = 8;
export const DRAFT_ATTACHMENT_MAX_BYTES = 64 * 1024 * 1024;

export function draftAttachmentBytes(attachment: DraftAttachment): number {
  if (attachment.file && typeof attachment.file.size === "number") return attachment.file.size;
  if (attachment.content) {
    try { return JSON.stringify(attachment.content).length; } catch { return 0; }
  }
  return 0;
}

type Kept = { attachments: readonly DraftAttachment[]; bytes: number };

export class ComposerDrafts {
  private texts = new Map<string, string>();
  // Map order = remember order (oldest first), used for eviction.
  private kept = new Map<string, Kept>();
  private readonly maxThreads: number;
  private readonly maxBytes: number;

  constructor(options: { maxThreads?: number; maxBytes?: number } = {}) {
    this.maxThreads = options.maxThreads ?? DRAFT_ATTACHMENT_MAX_THREADS;
    this.maxBytes = options.maxBytes ?? DRAFT_ATTACHMENT_MAX_BYTES;
  }

  get(threadId: string): string | undefined { return this.texts.get(threadId); }

  /** Sets only the text (attachments of the thread are left as they are). */
  set(threadId: string, text: string): void {
    if (text.length > 0) this.texts.set(threadId, text);
    else this.texts.delete(threadId);
  }

  getAttachments(threadId: string): readonly DraftAttachment[] {
    return this.kept.get(threadId)?.attachments ?? [];
  }

  hasDraft(threadId: string): boolean {
    return (this.texts.get(threadId) ?? "").trim().length > 0 || this.kept.has(threadId);
  }

  totalBytes(): number {
    let total = 0;
    for (const entry of this.kept.values()) total += entry.bytes;
    return total;
  }

  /**
   * Stores what the composer of `threadId` holds when leaving it. Returns the
   * number of this thread's attachments that did not fit the byte budget.
   */
  remember(threadId: string, text: string, attachments: readonly DraftAttachment[]): number {
    this.set(threadId, text);
    this.kept.delete(threadId);
    if (attachments.length === 0) return 0;
    const fitting: DraftAttachment[] = [];
    let bytes = 0;
    for (const attachment of attachments) {
      const size = draftAttachmentBytes(attachment);
      if (bytes + size > this.maxBytes) break;
      fitting.push(attachment);
      bytes += size;
    }
    const dropped = attachments.length - fitting.length;
    if (fitting.length > 0) this.kept.set(threadId, { attachments: fitting, bytes });
    let total = this.totalBytes();
    for (const [id, entry] of this.kept) {
      if (id === threadId) continue;
      if (this.kept.size <= this.maxThreads && total <= this.maxBytes) break;
      this.kept.delete(id);
      total -= entry.bytes;
    }
    return dropped;
  }

  delete(threadId: string): void {
    this.texts.delete(threadId);
    this.kept.delete(threadId);
  }

  clear(): void {
    this.texts.clear();
    this.kept.clear();
  }
}
