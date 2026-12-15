// Native-bottom rule shared by the thread's streaming follow, its scroll-to-bottom
// control and approval-card reveal. assistant-ui >= 0.15.30 counts the sticky footer
// as a content inset ("at bottom" earlier); this app keeps one scroll owner and one rule.
export type ViewportMetrics = { scrollTop: number; scrollHeight: number; clientHeight: number };

export const STREAMING_BOTTOM_TOLERANCE = 8;

export function nativeBottomDistance(metrics: ViewportMetrics): number {
  return metrics.scrollHeight - metrics.clientHeight - metrics.scrollTop;
}

export function isAwayFromNativeBottom(metrics: ViewportMetrics): boolean {
  if (metrics.scrollHeight <= metrics.clientHeight + 1) return false;
  return nativeBottomDistance(metrics) > STREAMING_BOTTOM_TOLERANCE;
}

// Plan 190: following the bottom must not push a pending approval out of view.
// Cards appended after the approval card (a parallel sub-agent, other tools) grow
// the thread below it; a plain bottom follow then scrolls the Approve buttons up
// under the sticky "current question" header. While an approval is pending the
// follow target is capped so the approval block stays just below that header;
// the scroll-to-bottom arrow shows that more content is below. A reader who
// scrolled up is never moved (callers only use this while following).
export const APPROVAL_TOP_MARGIN = 12;
export const PENDING_APPROVAL_SELECTOR = ".aui-shiny-approval";
const STICKY_HEADER_SELECTOR = "[data-slot=aui_current_question]";

/** Pure rule: the bottom, or less when that would hide the approval block. */
export function cappedFollowScrollTop(input: {
  bottomTop: number;
  scrollTop: number;
  viewportTop: number;
  approvalTop: number | null;
  stickyHeight: number;
}): number {
  const bottom = Math.max(0, input.bottomTop);
  if (input.approvalTop === null) return bottom;
  const approvalContentTop = input.scrollTop + (input.approvalTop - input.viewportTop);
  const cap = approvalContentTop - input.stickyHeight - APPROVAL_TOP_MARGIN;
  return Math.max(0, Math.min(bottom, cap));
}

/** Where a following viewport should scroll to (DOM reading of the rule above). */
export function followTargetScrollTop(viewport: HTMLElement): number {
  const bottomTop = viewport.scrollHeight - viewport.clientHeight;
  const approval = viewport.querySelector<HTMLElement>(PENDING_APPROVAL_SELECTOR);
  if (!approval) return Math.max(0, bottomTop);
  const header = viewport.querySelector<HTMLElement>(STICKY_HEADER_SELECTOR);
  return cappedFollowScrollTop({
    bottomTop,
    scrollTop: viewport.scrollTop,
    viewportTop: viewport.getBoundingClientRect().top,
    approvalTop: approval.getBoundingClientRect().top,
    stickyHeight: header ? header.getBoundingClientRect().height : 0,
  });
}

// Plan 190: the thread's follow intent, readable by tool cards. The thread owns
// one `followingRef` (explicit upward scrolling clears it); a card asks it instead
// of re-deriving "following" from an 8 px bottom distance that lags while text
// streams.
const followRefs = new WeakMap<HTMLElement, { current: boolean }>();
export function registerViewportFollowing(viewport: HTMLElement, ref: { current: boolean }): () => void {
  followRefs.set(viewport, ref);
  return () => { if (followRefs.get(viewport) === ref) followRefs.delete(viewport); };
}
/** The thread's follow intent, or undefined when no thread registered the viewport. */
export function isViewportFollowing(viewport: HTMLElement): boolean | undefined {
  return followRefs.get(viewport)?.current;
}
/**
 * 0.5.8.9038: a reader action that grows content in place (a card's "Show N more")
 * stops the bottom follow, as scrolling up does; otherwise the next height correction
 * scrolls to the new bottom and the card jumps up one frame after it grew. The next
 * submitted turn, or scrolling back to the bottom, follows again.
 */
export function stopViewportFollowing(viewport: HTMLElement): void {
  const ref = followRefs.get(viewport);
  if (ref) ref.current = false;
}
