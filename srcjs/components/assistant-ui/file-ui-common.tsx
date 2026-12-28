"use client";

// Small file UI pieces shared by the Files tab, the Project tab, the file context menu and
// tool cards. Moved out of file-preview-ui.tsx (0.5.9.9017) so file-context-menu.tsx no
// longer imports file-preview-ui.tsx (which imports it back).
import { createContext, memo, useContext, type FC } from "react";
import { DownloadIcon, EyeIcon, ExternalLinkIcon, FolderIcon, FolderOpenIcon, LoaderCircleIcon, LockIcon } from "lucide-react";
import { cn } from "@/lib/utils";
import { useShinyConfig } from "@/shiny-config-context";
import { useResolvedFileReference } from "@/file-reference";
import { useOpeningFile } from "@/hooks/use-opening-file";
import { isPreviewImagePath } from "@/helpers";
import { entryTile, fileBaseName, fileTile, type FileChange, type FileTileTone, type FilePreviewView } from "@/file-preview";
import { isSensitivePath } from "@/turn-files";

export type FilePreviewOpenOptions = { view?: FilePreviewView; change?: FileChange; line?: number };
export type FilePreviewApi = {
  enabled: boolean; project?: string; open: (path: string, options?: FilePreviewOpenOptions) => void;
  /** 0.5.8.9050: list one level of a folder in the Files tab (R config dir_list_protocol). */
  openDir?: (path: string) => void;
};
export const FilePreviewContext = createContext<FilePreviewApi | null>(null);
export const useFilePreview = () => useContext(FilePreviewContext);

/**
 * 0.5.8.9055: the shared file tile. With `tone` (Changed card, Files tab header) it keeps
 * the action colour; without, it is coloured by the file type. `dir` / `sensitive` draw a
 * folder (open when `open`) or lock glyph; `dim` (hidden, git-ignored) draws it at 50 %.
 * `size={20}` is the drawer row size.
 */
// Plain string (no tailwind-merge per tile): callers only add `!`-important overrides.
const TILE_CLASS = "aui-tool-tile inline-flex size-6 shrink-0 items-center justify-center rounded-md font-mono text-[9.5px] font-semibold whitespace-nowrap";
export const FileTypeTile: FC<{
  path: string; tone?: FileTileTone; className?: string; label?: string;
  size?: 20 | 24; dir?: boolean; open?: boolean; sensitive?: boolean; dim?: boolean;
}> = memo(({ path, tone, className, label, size = 24, dir, open, sensitive, dim }) => {
  const entry = tone ? null : entryTile(path, { dir, open, sensitive });
  const text = label ?? (entry ? entry.label : fileTile(path, tone).label);
  const Icon = entry?.icon === "folder" ? FolderIcon : entry?.icon === "folder-open" ? FolderOpenIcon : entry?.icon === "lock" ? LockIcon : null;
  return (
    <span aria-hidden="true" data-slot="aui_file_tile" data-tone={tone} data-kind={entry?.kind}
      data-dim={dim ? "true" : undefined}
      className={TILE_CLASS + (size === 20 ? " aui-tile-20" : "") + (className ? ` ${className}` : "")}>
      {Icon && !label ? <Icon className="aui-tool-tile-icon" strokeWidth={2} aria-hidden="true" /> : text}
    </span>
  );
});
FileTypeTile.displayName = "FileTypeTile";

/** 0.5.8.9041: images go to the Files pane (the RStudio editor refuses binary files). */
const ShowInFilesPane: FC<{ path: string; className?: string }> = ({ path, className }) => {
  const { onRevealFile } = useShinyConfig();
  if (!onRevealFile) return null;
  return (
    <button type="button" data-slot="aui_file_reveal" aria-label={`Show ${path} in the Files pane`}
      title="Shows the file's folder in RStudio's Files pane"
      onClick={() => onRevealFile(path)}
      className={cn("text-[12.5px] font-medium aui-web-link-color hover:underline inline-flex items-center gap-1", className)}>
      Show in Files pane <FolderOpenIcon className="size-3" aria-hidden="true" />
    </button>
  );
};

export const OpenInRStudio: FC<{ path: string; line?: number; label?: string; className?: string }> = ({ path, line, label, className }) => {
  const { onOpenFile } = useShinyConfig();
  const { opening, failed, open } = useOpeningFile(onOpenFile);
  if (isPreviewImagePath(path)) return <ShowInFilesPane path={path} className={className} />;
  if (!onOpenFile) return null;
  return (
    <button type="button" data-slot="aui_file_open_rstudio" aria-label={`Open ${path} in RStudio`}
      onClick={() => open(path, line)}
      className={cn("text-[12.5px] font-medium aui-web-link-color hover:underline inline-flex items-center gap-1", failed && "text-destructive", className)}>
      {opening ? <LoaderCircleIcon className="size-3 animate-spin" aria-hidden="true" /> : null}
      {label ?? "Open in RStudio"} <ExternalLinkIcon className="size-3" aria-hidden="true" />
    </button>
  );
};

/** Whether the Files tab can preview `path`: the backend confirmed it (the eye's condition). */
export function usePreviewableFile(path: string): boolean {
  const api = useFilePreview();
  const { onOpenFile, fileReferences } = useShinyConfig();
  const confirmed = useResolvedFileReference(api?.enabled && onOpenFile ? fileReferences : undefined, path);
  return !!(api?.enabled && confirmed && api.project && !isSensitivePath(confirmed));
}

/** Eye button beside a tool card's file path; only for file references the backend confirmed. */
export const PreviewFileButton: FC<{ path: string; change?: FileChange }> = ({ path, change }) => {
  const api = useFilePreview();
  const previewable = usePreviewableFile(path);
  if (!api || !previewable) return null;
  return (
    <button type="button" data-slot="aui_file_preview_button" aria-label={`Preview ${path}`} title={`Preview ${path}`}
      onClick={() => api.open(path, { change })}
      className="border-border bg-background text-muted-foreground hover:text-foreground hover:border-[var(--aui-link-color)] inline-flex h-[22px] w-6 shrink-0 items-center justify-center rounded-md border transition-colors">
      <EyeIcon className="size-3.5" aria-hidden="true" />
    </button>
  );
};

export const iconButton = "text-muted-foreground hover:text-foreground hover:bg-muted inline-flex size-6 shrink-0 items-center justify-center rounded-md";

/**
 * 0.5.8.9035: download the previewed file. A plain link with `download`: R answers with
 * `Content-Disposition: attachment`, so the browser saves it and the page stays.
 */
export const DownloadFileButton: FC<{ url: string; path: string }> = ({ url, path }) => (
  <a href={url} download={fileBaseName(path)} data-slot="aui_files_download" aria-label="Download file"
    title={`Download ${fileBaseName(path)}`} className={iconButton}>
    <DownloadIcon className="size-3.5" aria-hidden="true" />
  </a>
);
