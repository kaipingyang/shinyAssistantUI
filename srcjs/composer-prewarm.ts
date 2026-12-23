// 0.5.9.9015: the first click or keystroke in the composer of a loaded history
// conversation asks R to connect and resume its CLI in the background
// (`<id>_prewarm`), so the first Send reuses a warm client. At most one signal
// per conversation per page; nothing is sent while the conversation is not
// eligible (not a loaded history conversation, running, warming, or already
// used for a run on this page). `trigger` runs on every composer keydown, so
// it only does Set lookups and the caller's cheap checks.

export interface ComposerPrewarmDeps {
  isEligible: (threadId: string) => boolean;
  send: (threadId: string) => void;
}

export interface ComposerPrewarm {
  trigger: (threadId: string | null | undefined) => boolean;
  /** The conversation no longer needs a prewarm (it ran, or was warmed). */
  markDone: (threadId: string) => void;
}

export function createComposerPrewarm(deps: ComposerPrewarmDeps): ComposerPrewarm {
  const done = new Set<string>();
  return {
    trigger(threadId) {
      if (!threadId || done.has(threadId)) return false;
      if (!deps.isEligible(threadId)) return false;
      done.add(threadId);
      deps.send(threadId);
      return true;
    },
    markDone(threadId) {
      if (threadId) done.add(threadId);
    },
  };
}
