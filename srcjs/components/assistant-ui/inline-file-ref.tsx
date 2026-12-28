"use client";

// Inline file / folder references with the eye button and hover card, moved out
// of file-preview-ui.tsx unchanged (0.5.9.9018).
import { useContext, useEffect, useRef, useState, type FC, type ReactNode } from "react";
import { createPortal } from "react-dom";
import { EyeIcon, FolderIcon } from "lucide-react";
import { cn } from "@/lib/utils";
import { useShinyConfig } from "@/shiny-config-context";
import type { DirReference } from "@/file-reference";
import type { DirReferenceAction } from "@/dir-reference";
import { useOpeningFile } from "@/hooks/use-opening-file";
import { isPreviewImagePath } from "@/helpers";
import { isDatasetPath } from "@/file-ref-candidate";
import { fileBaseName } from "@/file-preview";
import { changedRowFor, isSensitivePath, type TurnFileRow } from "@/turn-files";
import { projectRelative } from "@/file-menu";
import { fileMenuRowHandlers, useFileMenu } from "./file-context-menu";
import { useFilePreview } from "./file-ui-common";
import { TurnRefsContext } from "./turn-files-card";

// ── inline file reference: eye, changed dot, hover card ─────────────────────
const CARD_OPEN_DELAY = 400;
const CARD_CLOSE_DELAY = 200;

/** Hover / focus card anchored under (or above) an inline reference; portals into `.aui-root`. */
function useRefHoverCard() {
  const wrapRef = useRef<HTMLSpanElement>(null);
  const [card, setCard] = useState<{ top: number; left: number; above: boolean } | null>(null);
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const clear = () => { if (timer.current) clearTimeout(timer.current); timer.current = null; };
  useEffect(() => clear, []);
  const show = (delay: number) => {
    clear();
    timer.current = setTimeout(() => {
      const rect = wrapRef.current?.getBoundingClientRect();
      if (!rect) return;
      const above = rect.bottom + 150 > window.innerHeight && rect.top > 160;
      setCard({ top: above ? rect.top - 6 : rect.bottom + 6, left: Math.max(8, Math.min(rect.left, window.innerWidth - 316)), above });
    }, delay);
  };
  const hide = (delay: number) => { clear(); timer.current = setTimeout(() => setCard(null), delay); };
  const portalRoot = wrapRef.current?.closest(".aui-root") ?? null;
  return { wrapRef, card, setCard, clear, show, hide, portalRoot };
}

/**
 * Wraps a confirmed inline reference (the `<code>` keeps its click = open in
 * RStudio). The eye button shows on hover / keyboard focus and opens the Files
 * preview; the hover card names the file, says whether this turn changed it and
 * offers Preview / Open in RStudio.
 */
export const InlineFileRef: FC<{
  path: string; resolved: string; line?: number;
  /** `previewImage` is set for an image the Files tab can show (0.5.8.9040): the
   *  name's click should call it instead of opening RStudio, which refuses binary files. */
  render: (changed: TurnFileRow | undefined, previewImage: (() => void) | undefined) => ReactNode;
}> = ({ path, resolved, line, render }) => {
  const api = useFilePreview();
  const refs = useContext(TurnRefsContext);
  const { onOpenFile, onRevealFile } = useShinyConfig();
  const { open: openFile } = useOpeningFile(onOpenFile);
  const changed = refs ? changedRowFor(refs.rows, resolved, path, refs.project) : undefined;
  const canPreview = !!api?.enabled && !!api.project && !isSensitivePath(resolved);
  const { wrapRef, card, setCard, clear, show, hide, portalRoot } = useRefHoverCard();
  const preview = () => { setCard(null); api?.open(resolved, changed?.change ? { view: "changes", change: changed.change, line } : { line }); };
  // 0.5.9.9021: SAS datasets too (RStudio's editor refuses them; the Files tab shows a table).
  const imagePreview = canPreview && (isPreviewImagePath(resolved) || isDatasetPath(resolved)) ? preview : undefined;
  // 0.5.8.9055: the shared file menu on right click / Shift+F10.
  const menu = fileMenuRowHandlers(useFileMenu(), () => {
    const project = api?.project;
    const path = resolved.startsWith("/") || !project ? resolved : `${project.replace(/\/+$/, "")}/${resolved}`;
    const rel = projectRelative(path, project);
    return { kind: "file", path, ...(rel !== null ? { projectPath: rel } : {}), ...(isSensitivePath(path) ? { sensitive: true } : {}) };
  }, "inline");
  const status = !refs ? null : changed
    ? <>{changed.added != null && <span className="text-green-700">+{changed.added}</span>} {changed.removed != null && changed.removed > 0 && <span className="text-red-700">−{changed.removed}</span>} · changed this turn</>
    : "not changed this turn";
  return (
    <span ref={wrapRef} data-slot="aui_file_ref" data-turn-changed={changed ? "true" : undefined}
      className="aui-file-ref-wrap relative inline"
      onMouseEnter={() => show(CARD_OPEN_DELAY)} onMouseLeave={() => hide(CARD_CLOSE_DELAY)}
      onFocus={() => show(0)}
      onBlur={(event) => { if (!event.currentTarget.contains(event.relatedTarget as Node | null)) hide(CARD_CLOSE_DELAY); }}
      onContextMenu={(event) => { setCard(null); menu.onContextMenu(event); }}
      onKeyDown={(event) => {
        if (menu.onMenuKey(event)) { setCard(null); return; }
        if (event.key === "Escape" && card) { event.stopPropagation(); clear(); setCard(null); }
      }}>
      {render(changed, imagePreview)}
      {canPreview && (
        <button type="button" data-slot="aui_file_ref_eye" aria-label={`Preview ${resolved}`} title={`Preview ${resolved}`}
          onClick={preview}
          className="aui-file-ref-eye border-border bg-background text-muted-foreground hover:text-[var(--aui-link-color)] hover:border-[var(--aui-link-color)]">
          <EyeIcon className="size-3" aria-hidden="true" />
        </button>
      )}
      {card && portalRoot && createPortal(
        <span role="dialog" aria-label="File reference" data-slot="aui_file_ref_card"
          onMouseEnter={clear} onMouseLeave={() => hide(CARD_CLOSE_DELAY)}
          style={{ position: "fixed", top: card.top, left: card.left, transform: card.above ? "translateY(-100%)" : undefined }}
          className="bg-background border-border z-50 grid w-[min(300px,78vw)] gap-1.5 rounded-[10px] border px-3 py-2.5 text-[12.5px] shadow-lg">
          <b className="font-semibold">{fileBaseName(resolved)}</b>
          <span className="text-muted-foreground font-mono text-xs [overflow-wrap:anywhere]">
            {resolved}{status && <> · {status}</>}
          </span>
          <span className="flex flex-wrap items-center gap-2">
            {canPreview && (
              <button type="button" data-slot="aui_file_ref_card_preview" onClick={preview}
                className="aui-open-panel-chip rounded-full px-3 py-0.5 text-[12.5px] font-semibold">Preview ↗</button>
            )}
            {onOpenFile && !isPreviewImagePath(resolved) && (
              <button type="button" data-slot="aui_file_ref_card_open" onClick={() => { setCard(null); openFile(resolved, line); }}
                className="aui-web-link-color text-[12.5px] font-medium hover:underline">Open in RStudio</button>
            )}
            {isPreviewImagePath(resolved) && onRevealFile && (
              <button type="button" data-slot="aui_file_ref_card_reveal" onClick={() => { setCard(null); onRevealFile(resolved); }}
                className="aui-web-link-color text-[12.5px] font-medium hover:underline">Show in Files pane</button>
            )}
          </span>
        </span>,
        portalRoot,
      )}
    </span>
  );
};

/**
 * 0.5.8.9046: a confirmed inline folder reference. Inside the project the click
 * opens the Project tab unfolded at the folder; elsewhere (0.5.8.9050) it lists the
 * folder in the Files tab, and the hover card's "Show in Files pane" moves RStudio's
 * Files pane to it. The hover card names the folder and says where it is.
 */
export const InlineDirRef: FC<{
  path: string; dir: DirReference; action: DirReferenceAction; className?: string; children: ReactNode;
}> = ({ path, dir, action, className, children }) => {
  const { onShowProjectDir, onRevealFile } = useShinyConfig();
  const api = useFilePreview();
  const { wrapRef, card, setCard, clear, show, hide, portalRoot } = useRefHoverCard();
  const label = action.kind === "project" ? "Show in Project tab" : "Show in Files pane";
  const go = () => {
    setCard(null);
    if (action.kind === "project") onShowProjectDir?.(action.projectPath);
    else onRevealFile?.(action.path);
  };
  // 0.5.8.9050: the eye. In the project it opens the Project tab at the folder (as the
  // name does); elsewhere the Files tab lists the folder (one level, read-only).
  const projectPath = dir.projectPath !== undefined && onShowProjectDir ? dir.projectPath : undefined;
  const canPreview = projectPath !== undefined || (!!api?.enabled && !!api.openDir && !isSensitivePath(`${dir.path.replace(/\/+$/, "")}/`));
  const preview = () => {
    setCard(null);
    if (projectPath !== undefined) onShowProjectDir?.(projectPath);
    // 0.5.8.9057: a `~/` reference is listed as written, so the Files tab learns the home
    // folder from R's resolved path and the breadcrumb can start with `~`.
    else api?.openDir?.(path === "~/" || path.startsWith("~/") ? path : dir.path);
  };
  // 0.5.8.9050: a folder the Files tab can list opens there when its name is clicked, so
  // the addin stays in front. Moving RStudio's Files pane (which hides the addin behind
  // the Files tab) is only the hover card's "Show in Files pane". A folder the Files tab
  // cannot list (credential folders, no folder listing) still goes to the Files pane.
  const nameInFilesTab = action.kind === "files-pane" && canPreview;
  const nameAction = nameInFilesTab ? "files-tab" : action.kind;
  const nameLabel = nameInFilesTab ? "Preview in Files tab" : label;
  const onName = nameInFilesTab ? preview : go;
  const name = fileBaseName(dir.path.replace(/\/+$/, "")) || dir.path;
  const menu = fileMenuRowHandlers(useFileMenu(), () => {
    const folder = `${dir.path.replace(/\/+$/, "")}/`;
    return {
      kind: "dir", path: dir.path.replace(/\/+$/, "") || dir.path,
      ...(dir.projectPath !== undefined ? { projectPath: dir.projectPath } : {}),
      ...(isSensitivePath(folder) ? { sensitive: true } : {}),
    };
  }, "inline");
  return (
    <span ref={wrapRef} data-slot="aui_dir_ref" className="aui-file-ref-wrap relative inline"
      onMouseEnter={() => show(CARD_OPEN_DELAY)} onMouseLeave={() => hide(CARD_CLOSE_DELAY)}
      onFocus={() => show(0)}
      onBlur={(event) => { if (!event.currentTarget.contains(event.relatedTarget as Node | null)) hide(CARD_CLOSE_DELAY); }}
      onContextMenu={(event) => { setCard(null); menu.onContextMenu(event); }}
      onKeyDown={(event) => {
        if (menu.onMenuKey(event)) { setCard(null); return; }
        if (event.key === "Escape" && card) { event.stopPropagation(); clear(); setCard(null); }
      }}>
      <code role="button" tabIndex={0} data-dir-ref={path} data-dir-ref-action={nameAction} data-resolved-dir={dir.path}
        aria-label={`${nameLabel}: ${dir.path}`} title={`${nameLabel}: ${dir.path}`}
        onClick={onName}
        onKeyDown={(event) => { if (event.key === "Enter" || event.key === " ") { event.preventDefault(); onName(); } }}
        className={cn(
          "aui-md-inline-code aui-file-ref aui-dir-ref bg-blue-500/10 text-blue-700 dark:text-blue-300 hover:bg-blue-500/20 cursor-pointer rounded-md px-1.5 py-0.5 font-mono text-[0.85em] underline decoration-dotted underline-offset-2",
          className,
        )}>
        <FolderIcon data-slot="aui_dir_ref_icon" aria-hidden="true" className="me-1 inline size-3 align-[-2px]" />
        {children}
      </code>
      {/* A zero-width anchor after the name: a long folder path wraps, and the eye then
          sits after the last line instead of past the right edge of the reply. */}
      {canPreview && (
        <span className="aui-ref-eye-anchor">
          <button type="button" data-slot="aui_dir_ref_eye" aria-label={`Preview ${dir.path}`} title={`Preview ${dir.path}`}
            onClick={preview}
            className="aui-file-ref-eye border-border bg-background text-muted-foreground hover:text-[var(--aui-link-color)] hover:border-[var(--aui-link-color)]">
            <EyeIcon className="size-3" aria-hidden="true" />
          </button>
        </span>
      )}
      {card && portalRoot && createPortal(
        <span role="dialog" aria-label="Folder reference" data-slot="aui_dir_ref_card"
          onMouseEnter={clear} onMouseLeave={() => hide(CARD_CLOSE_DELAY)}
          style={{ position: "fixed", top: card.top, left: card.left, transform: card.above ? "translateY(-100%)" : undefined }}
          className="bg-background border-border z-50 grid w-[min(300px,78vw)] gap-1.5 rounded-[10px] border px-3 py-2.5 text-[12.5px] shadow-lg">
          <b className="font-semibold">{name}/</b>
          <span className="text-muted-foreground font-mono text-xs [overflow-wrap:anywhere]">
            {dir.path}{action.kind === "files-pane" && dir.projectPath === undefined && <> · outside the project</>}
          </span>
          <span className="flex flex-wrap items-center gap-2">
            {canPreview && (
              <button type="button" data-slot="aui_dir_ref_card_preview" onClick={preview}
                className="aui-open-panel-chip rounded-full px-3 py-0.5 text-[12.5px] font-semibold">Preview ↗</button>
            )}
            <button type="button" data-slot="aui_dir_ref_card_go" onClick={go}
              className="aui-web-link-color text-[12.5px] font-medium hover:underline">{label}</button>
          </span>
        </span>,
        portalRoot,
      )}
    </span>
  );
};
