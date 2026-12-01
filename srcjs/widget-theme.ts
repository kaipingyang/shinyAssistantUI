// Widget theme application (moved out of index.tsx for unit tests, Plan 186).
// Writes config.theme tokens as scoped inline CSS variables on the widget element
// and applies the colour scheme from resolveColorScheme().
//
// OPT-018: the scheme is always light for now. The element is also pinned to
// Bootstrap's light variables (`data-bs-theme="light"`, so a host page in bslib
// dark mode cannot leak light text into our white surfaces) and to native light
// controls (`color-scheme: light`). The palette class is the widget-owned
// `aui-dark` (not the generic `dark`), so a host `<html class="dark">` cannot flip
// our CSS variables either.
import { resolveColorScheme, themeToCssVars } from "./helpers";

export const WIDGET_DARK_CLASS = "aui-dark";

/** Apply theme + scheme; returns a cleanup for any listener it installed. */
export function applyWidgetTheme(
  el: HTMLElement,
  config: Record<string, unknown> | null | undefined,
): (() => void) | null {
  const vars = themeToCssVars(config?.theme as Record<string, unknown> | undefined);
  for (const [cssVar, value] of vars) el.style.setProperty(cssVar, value);
  const scheme = resolveColorScheme(config?.dark_mode, false);
  el.classList.remove("dark");
  el.classList.toggle(WIDGET_DARK_CLASS, scheme === "dark");
  el.setAttribute("data-bs-theme", scheme);
  el.style.colorScheme = scheme;
  return null;
}
