"use client";

// Files tab path line (moved from file-preview-ui.tsx, 0.5.9.9029).
import { useEffect, useMemo, useRef, useState, type FC, type ReactNode } from "react";
import { CheckIcon, CopyIcon } from "lucide-react";
import { cn } from "@/lib/utils";
import { breadcrumbCrumbs, displayPath, type Crumb } from "@/files-tab-history";
import { useMiddleEllipsis } from "./middle-ellipsis";

/**
 * Full path, shortened in the middle to the measured width; hover shows it whole; copy button.
 * 0.5.8.9057: a breadcrumb. `~` stands for the home folder once known; every folder before
 * the last segment lists in the Files tab (when `openDir` is given); the folders the middle
 * ellipsis leaves out become one "…" button that shows them all.
 */
export const PathLine: FC<{ path: string; dir?: boolean; home?: string; openDir?: (path: string) => void }> = ({ path, dir = false, home, openDir }) => {
  const [copy, setCopy] = useState<"idle" | "copied" | "selected">("idle");
  const [allCrumbs, setAllCrumbs] = useState(false);
  const display = displayPath(path, home);
  const measured = display.length > 1 ? display.replace(/\/+$/, "") : display;
  const { boxRef, textRef, shown } = useMiddleEllipsis<HTMLSpanElement, HTMLSpanElement>(measured, copy !== "selected" && !allCrumbs);
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);
  useEffect(() => { setCopy("idle"); setAllCrumbs(false); }, [path]);
  useEffect(() => () => { if (timer.current) clearTimeout(timer.current); }, []);
  useEffect(() => {
    if (copy !== "selected" || !textRef.current) return;
    const range = document.createRange();
    range.selectNodeContents(textRef.current);
    const selection = window.getSelection();
    selection?.removeAllRanges();
    selection?.addRange(range);
  }, [copy]);
  const onCopy = () => {
    const done = () => {
      setCopy("copied");
      if (timer.current) clearTimeout(timer.current);
      timer.current = setTimeout(() => setCopy("idle"), 1400);
    };
    // RStudio's Viewer may refuse the clipboard: then select the text for Ctrl+C.
    const fallback = () => setCopy("selected");
    try {
      const write = navigator.clipboard?.writeText(path);
      if (write) write.then(done, fallback); else fallback();
    } catch { fallback(); }
  };
  const crumbs = useMemo(() => breadcrumbCrumbs(measured, { dir, shown: allCrumbs ? undefined : shown }), [measured, dir, shown, allCrumbs]);
  const target = (crumb: Crumb) => {
    const folder = crumb.path ?? "";
    return home && (folder === "~/" || folder.startsWith("~/")) ? `${home}${folder.slice(1)}` : folder;
  };
  const crumbNodes: ReactNode[] = [];
  crumbs.forEach((crumb, i) => {
    if (i > 0 && crumbs[i - 1].label !== "/") crumbNodes.push(<span key={`s${i}`} aria-hidden="true">/</span>);
    if (crumb.ellipsis) {
      crumbNodes.push(
        <button key={`c${i}`} type="button" data-slot="aui_files_crumb_more" aria-label="Show the whole path"
          title={(crumb.hidden ?? []).map((item) => item.label).join("/")} onClick={() => setAllCrumbs(true)}
          className="hover:text-foreground shrink-0 hover:underline">…</button>,
      );
    } else if (crumb.current) {
      crumbNodes.push(
        <span key={`c${i}`} data-slot="aui_files_crumb" aria-current="location" className="text-foreground min-w-0 truncate">
          {crumb.label}
        </span>,
      );
    } else if (openDir) {
      const folder = target(crumb);
      crumbNodes.push(
        <button key={`c${i}`} type="button" data-slot="aui_files_crumb" title={`List ${folder}`} onClick={() => openDir(folder)}
          className="hover:text-foreground min-w-0 shrink truncate hover:underline">{crumb.label}</button>,
      );
    } else {
      crumbNodes.push(<span key={`c${i}`} data-slot="aui_files_crumb" className="min-w-0 shrink truncate">{crumb.label}</span>);
    }
  });
  if (dir && crumbs.length && crumbs[crumbs.length - 1].label !== "/") crumbNodes.push(<span key="end" aria-hidden="true" className="shrink-0">/</span>);
  return (
    <div className="flex min-w-0 items-center gap-1">
      <span ref={boxRef} className="min-w-0 flex-1 overflow-hidden">
        <span ref={textRef} data-slot="aui_files_path" title={path} role={copy === "selected" ? undefined : "navigation"}
          aria-label={copy === "selected" ? undefined : "Path"}
          className={cn("text-muted-foreground font-mono text-xs whitespace-nowrap",
            copy === "selected" ? "block overflow-x-auto" : allCrumbs ? "flex flex-wrap items-center" : "flex min-w-0 items-center overflow-hidden")}>
          {copy === "selected" ? path : crumbNodes}
        </span>
      </span>
      <button type="button" data-slot="aui_files_copy" aria-label="Copy path" title={copy === "copied" ? "Copied" : "Copy full path"} onClick={onCopy}
        className={cn("text-muted-foreground hover:text-foreground hover:bg-muted inline-flex size-6 shrink-0 items-center justify-center rounded-md", copy === "copied" && "text-green-700")}>
        {copy === "copied" ? <CheckIcon className="size-3.5" aria-hidden="true" /> : <CopyIcon className="size-3.5" aria-hidden="true" />}
      </button>
      <span aria-live="polite" className="sr-only">
        {copy === "copied" ? "Path copied" : copy === "selected" ? "Path selected; press Ctrl+C" : ""}
      </span>
    </div>
  );
};
