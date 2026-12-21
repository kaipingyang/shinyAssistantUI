// 0.5.8.9019: model picker options from the CLI.
//
// R sends the CLI's own model list (initialize -> models) with
// `<id>:server-commands` as `models: [{value, label, description?}]` once a
// client is connected. Until then (or when R sends none) the picker keeps the
// built-in options from ui_capabilities.model. Values are passed back to R
// unchanged.

import type { PermissionModeOption } from "./shiny-config-context";

export const NOT_OFFERED_NOTE = "(not offered by the CLI)";

export interface ModelOption extends PermissionModeOption {
  notOffered?: boolean;
}

/** Parse the `models` field of a server-commands message; null when unusable. */
export function parseServerModelOptions(raw: unknown): ModelOption[] | null {
  if (!Array.isArray(raw)) return null;
  const seen = new Set<string>();
  const options: ModelOption[] = [];
  for (const item of raw) {
    if (!item || typeof item !== "object") continue;
    const entry = item as Record<string, unknown>;
    const value = entry.value;
    if (typeof value !== "string" || !value.trim() || seen.has(value)) continue;
    const label = typeof entry.label === "string" && entry.label.trim() ? entry.label : value;
    const option: ModelOption = { value, label };
    if (typeof entry.description === "string" && entry.description.trim()) {
      option.description = entry.description;
    }
    seen.add(value);
    options.push(option);
  }
  return options.length ? options : null;
}

/**
 * Options shown for one thread: the CLI list when known, else the built-in
 * list. A current selection missing from the list stays, marked as not offered,
 * so the picker never silently shows a different model.
 */
export function effectiveModelOptions(
  base: readonly ModelOption[],
  cli: readonly ModelOption[] | null,
  current: string | undefined,
): ModelOption[] {
  const options = [...(cli ?? base)];
  if (current && !options.some((option) => option.value === current)) {
    const known = base.find((option) => option.value === current);
    options.push({
      value: current,
      label: `${known?.label ?? current} ${NOT_OFFERED_NOTE}`,
      description: "Still selected. Pick another model to switch.",
      notOffered: true,
    });
  }
  return options;
}
