import { useLayoutEffect, type RefObject } from "react";

export const FOOTER_HEIGHT_VAR = "--aui-thread-footer-height";
const FOOTER_SELECTOR = '[data-slot="aui_thread-viewport-footer"]';

// Publish the sticky thread footer's height on the viewport so content that sticks
// to the bottom (a long form's button row) can sit just above the composer. The
// footer can appear or be replaced after mount, so the viewport is watched too.
export function observeFooterHeight(viewport: HTMLElement): () => void {
  if (typeof ResizeObserver === "undefined") return () => undefined;
  let footer: HTMLElement | null = null;
  const publish = () => {
    if (!footer) return;
    viewport.style.setProperty(FOOTER_HEIGHT_VAR, `${Math.ceil(footer.getBoundingClientRect().height)}px`);
  };
  const resize = new ResizeObserver(publish);
  const attach = () => {
    const next = viewport.querySelector<HTMLElement>(FOOTER_SELECTOR);
    if (next === footer) return;
    if (footer) resize.unobserve(footer);
    footer = next;
    if (footer) {
      resize.observe(footer);
      publish();
    } else {
      viewport.style.removeProperty(FOOTER_HEIGHT_VAR);
    }
  };
  attach();
  const mutations = typeof MutationObserver === "undefined" ? null : new MutationObserver(attach);
  mutations?.observe(viewport, { childList: true, subtree: true });
  return () => {
    mutations?.disconnect();
    resize.disconnect();
    viewport.style.removeProperty(FOOTER_HEIGHT_VAR);
  };
}

export function useFooterHeightVar(viewportRef: RefObject<HTMLElement | null>): void {
  useLayoutEffect(() => {
    const viewport = viewportRef.current;
    return viewport ? observeFooterHeight(viewport) : undefined;
  }, [viewportRef]);
}
