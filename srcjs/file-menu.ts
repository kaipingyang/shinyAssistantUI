// 0.5.8.9055: the right-click menu of a file or folder row (Project tab, Files tab,
// inline references). Pure parts: which items to show for a target and what the
// backend can do, project-relative paths, the @ reference text and the menu keys.
import { isPreviewImagePath, mentionInsertText } from "./helpers";
import { projectRelative as treeProjectRelative } from "./project-tree";

export type FileMenuTarget = {
  kind: "file" | "dir";
  /** Absolute path (or the path as the backend confirmed it). */
  path: string;
  /** Path relative to the conversation's project ("" = the project folder); absent outside it. */
  projectPath?: string;
  /** May hold credentials: never previewed or downloaded. */
  sensitive?: boolean;
};
/** What this widget can do; items for a missing capability are left out. */
export type FileMenuCaps = {
  preview: boolean; previewDir: boolean; open: boolean; reveal: boolean; insert: boolean; download: boolean;
};
export type FileMenuItemId =
  | "preview" | "open" | "reveal" | "copy-path" | "copy-relative" | "insert" | "download" | "download-zip";
export type FileMenuItem =
  | { kind: "item"; id: FileMenuItemId; label: string; disabled?: boolean; note?: string; title?: string }
  | { kind: "sep"; id: string };

const item = (id: FileMenuItemId, label: string, extra: Partial<Extract<FileMenuItem, { kind: "item" }>> = {}): FileMenuItem =>
  ({ kind: "item", id, label, ...extra });

export function fileMenuItems(target: FileMenuTarget, caps: FileMenuCaps): FileMenuItem[] {
  const dir = target.kind === "dir";
  const groups: FileMenuItem[][] = [[], [], []];
  if (dir ? caps.previewDir : caps.preview) {
    groups[0].push(item("preview", "Preview", target.sensitive
      ? { disabled: true, title: dir ? "May hold credentials; not listed" : "May hold credentials; not previewed" }
      : {}));
  }
  if (!dir && caps.open && !isPreviewImagePath(target.path)) groups[0].push(item("open", "Open in editor"));
  if (caps.reveal) groups[0].push(item("reveal", "Show in Files pane"));
  groups[1].push(item("copy-path", "Copy path"));
  groups[1].push(item("copy-relative", "Copy relative path", target.projectPath === undefined
    ? { disabled: true, title: "Outside the project" } : {}));
  if (caps.insert) groups[1].push(item("insert", "Insert as @ reference"));
  if (dir) groups[2].push(item("download-zip", "Download as zip", { disabled: true, note: "coming later" }));
  else if (caps.download) {
    groups[2].push(item("download", "Download", target.sensitive ? { disabled: true, title: "May hold credentials" } : {}));
  }
  const out: FileMenuItem[] = [];
  groups.filter((g) => g.length).forEach((g, i) => {
    if (i > 0) out.push({ kind: "sep", id: `sep-${i}` });
    out.push(...g);
  });
  return out;
}

/** `path` relative to `project`, "" for the project itself; null when outside or no project. */
export const projectRelative = (path: string, project: string | undefined): string | null =>
  project ? treeProjectRelative(path, [project]) : null;

/** The composer text for "Insert as @ reference" (the `@` menu's format; folders end with "/"). */
export function referenceText(target: FileMenuTarget): string {
  const base = target.projectPath !== undefined ? target.projectPath : target.path.replace(/\/+$/, "");
  if (target.kind === "dir") {
    return mentionInsertText({ kind: "folder", path: base === "" ? "./" : `${base}/` } as Parameters<typeof mentionInsertText>[0]);
  }
  return mentionInsertText({ kind: "file", path: base } as Parameters<typeof mentionInsertText>[0]);
}

/** The keyboard shortcut that opens a context menu: Shift+F10 or the ContextMenu key. */
export const isMenuKey = (event: { key: string; shiftKey: boolean }) =>
  event.key === "ContextMenu" || (event.key === "F10" && event.shiftKey);

/** Copy text; falls back to a hidden textarea where the async clipboard is blocked (Viewer iframe). */
export async function copyText(text: string): Promise<boolean> {
  try {
    if (typeof navigator !== "undefined" && navigator.clipboard?.writeText) {
      await navigator.clipboard.writeText(text);
      return true;
    }
  } catch { /* fall back below */ }
  if (typeof document === "undefined") return false;
  const area = document.createElement("textarea");
  area.value = text;
  area.setAttribute("readonly", "");
  area.style.position = "fixed";
  area.style.opacity = "0";
  document.body.appendChild(area);
  area.select();
  let ok = false;
  try { ok = document.execCommand("copy"); } catch { ok = false; }
  area.remove();
  return ok;
}
