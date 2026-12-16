"use client";

// 0.5.8.9055: one right-click menu per widget for file and folder rows (Project tab,
// Files tab) and inline references. Rows only call `openMenu()` from their
// contextmenu / Shift+F10 / ContextMenu-key handlers; the single base-ui Menu below
// renders the items (portalled into `.aui-root`, fixed position at the pointer or
// under the row). Every action reuses an existing channel; nothing polls.
import { createContext, useCallback, useContext, useMemo, useRef, useState, type FC, type KeyboardEvent, type MouseEvent, type ReactNode, type RefObject } from "react";
import { Menu } from "@base-ui/react/menu";
import {
  ArchiveIcon, AtSignIcon, CopyIcon, DownloadIcon, EyeIcon, LoaderCircleIcon, PanelLeftIcon, PencilIcon,
} from "lucide-react";
import { cn } from "@/lib/utils";
import { fileBaseName } from "@/file-preview";
import {
  copyText, fileMenuItems, isMenuKey, referenceText,
  type FileMenuCaps, type FileMenuItemId, type FileMenuTarget,
} from "@/file-menu";
import { FileTypeTile } from "./file-preview-ui";

export type FileMenuSource = "project" | "files" | "inline";
/** What the widget can do with a target; a missing action hides its item. */
export type FileMenuActions = {
  preview?: (target: FileMenuTarget, source: FileMenuSource) => void;
  /** Whether a folder target can be previewed from `source` (listing or Project tab). */
  canPreviewDir?: (target: FileMenuTarget, source: FileMenuSource) => boolean;
  open?: (path: string) => void;
  reveal?: (path: string) => void;
  insert?: (text: string) => void;
  /** Resolves true once the browser was asked to save the file. */
  download?: (path: string) => Promise<boolean>;
};
type Anchor = { x: number; y: number } | HTMLElement;
type MenuRequest = { target: FileMenuTarget; source: FileMenuSource; anchor: Anchor; opener?: HTMLElement | null };
type OpenMenu = (request: MenuRequest) => void;

const FileMenuContext = createContext<OpenMenu | null>(null);
export const useFileMenu = () => useContext(FileMenuContext);

/**
 * Handlers for a row: right click opens at the pointer; Shift+F10 / the ContextMenu key
 * open under the row. `onKeyDown` returns true when it handled the key.
 */
export function fileMenuRowHandlers(openMenu: OpenMenu | null, target: () => FileMenuTarget, source: FileMenuSource) {
  return {
    onContextMenu: (event: MouseEvent<HTMLElement>) => {
      if (!openMenu) return;
      event.preventDefault();
      event.stopPropagation();
      openMenu({ target: target(), source, anchor: { x: event.clientX, y: event.clientY }, opener: event.currentTarget });
    },
    onMenuKey: (event: KeyboardEvent<HTMLElement>): boolean => {
      if (!openMenu || !isMenuKey(event)) return false;
      event.preventDefault();
      event.stopPropagation();
      openMenu({ target: target(), source, anchor: event.currentTarget, opener: event.currentTarget });
      return true;
    },
  };
}

const ICONS: Record<FileMenuItemId, typeof EyeIcon> = {
  preview: EyeIcon, open: PencilIcon, reveal: PanelLeftIcon, "copy-path": CopyIcon, "copy-relative": CopyIcon,
  insert: AtSignIcon, download: DownloadIcon, "download-zip": ArchiveIcon,
};

const virtualAnchor = (anchor: Anchor) => anchor instanceof HTMLElement ? anchor : {
  getBoundingClientRect: () => new DOMRect(anchor.x, anchor.y, 0, 0),
};

export const FileMenuProvider: FC<{
  actions: FileMenuActions; container: RefObject<HTMLElement | null>; children: ReactNode;
}> = ({ actions, container, children }) => {
  const [request, setRequest] = useState<MenuRequest | null>(null);
  const [status, setStatus] = useState<{ id: FileMenuItemId; text: string; busy?: boolean } | null>(null);
  const openerRef = useRef<HTMLElement | null>(null);
  const openMenu = useCallback<OpenMenu>((next) => {
    openerRef.current = next.opener ?? null;
    setStatus(null);
    setRequest(next);
  }, []);
  const close = useCallback(() => { setRequest(null); setStatus(null); }, []);
  const target = request?.target;
  const caps: FileMenuCaps | null = useMemo(() => request ? {
    preview: !!actions.preview,
    previewDir: !!actions.preview && (actions.canPreviewDir?.(request.target, request.source) ?? false),
    open: !!actions.open, reveal: !!actions.reveal, insert: !!actions.insert, download: !!actions.download,
  } : null, [actions, request]);
  const items = target && caps ? fileMenuItems(target, caps) : [];
  const run = (id: FileMenuItemId) => {
    if (!request || !target) return;
    const relative = target.projectPath;
    switch (id) {
      case "preview": actions.preview?.(target, request.source); close(); break;
      case "open": actions.open?.(target.path); close(); break;
      case "reveal": actions.reveal?.(target.path); close(); break;
      case "insert": actions.insert?.(referenceText(target)); close(); break;
      case "copy-path":
      case "copy-relative": {
        const text = id === "copy-path" ? target.path : relative ?? "";
        void copyText(id === "copy-relative" && target.kind === "dir" && text === "" ? "." : text).then((ok) => {
          setStatus({ id, text: ok ? "Copied" : "Copy failed" });
          if (ok) setTimeout(close, 500);
        });
        break;
      }
      case "download": {
        if (!actions.download) return;
        setStatus({ id, text: "Preparing…", busy: true });
        void actions.download(target.path).then((ok) => {
          if (ok) close(); else setStatus({ id, text: "Download unavailable" });
        });
        break;
      }
      default: break;
    }
  };
  return (
    <FileMenuContext.Provider value={openMenu}>
      {children}
      <Menu.Root open={!!request} modal={false} onOpenChange={(open) => { if (!open) close(); }}>
        <Menu.Portal container={container}>
          <Menu.Positioner anchor={request ? virtualAnchor(request.anchor) : null} positionMethod="fixed"
            side="bottom" align="start" sideOffset={2} collisionPadding={8} className="z-50 outline-none">
            <Menu.Popup data-slot="aui_file_menu" data-kind={target?.kind}
              finalFocus={() => (openerRef.current?.isConnected ? openerRef.current : true)}
              onKeyDown={(event) => {
                // The drawer closes on Esc unless the event was handled here first.
                if (event.key === "Escape") { event.preventDefault(); close(); }
              }}
              className="bg-background text-foreground border-border w-[268px] rounded-[10px] border p-1 text-[12.5px] shadow-[0_8px_24px_rgba(15,23,42,.12),0_1px_3px_rgba(15,23,42,.08)] outline-none">
              {target && (
                <div data-slot="aui_file_menu_header" className="border-border mb-1 flex min-w-0 items-center gap-2 border-b px-2 pt-1.5 pb-2 font-semibold">
                  <FileTypeTile path={target.path} size={20} dir={target.kind === "dir"} sensitive={target.sensitive} />
                  <span className="min-w-0 truncate font-mono" title={target.path}>
                    {fileBaseName(target.path) || target.path}{target.kind === "dir" ? "/" : ""}
                  </span>
                </div>
              )}
              {items.map((entry) => {
                if (entry.kind === "sep") return <Menu.Separator key={entry.id} className="bg-border mx-0.5 my-1 h-px" />;
                const Icon = ICONS[entry.id];
                const note = status?.id === entry.id ? status : null;
                return (
                  <Menu.Item key={entry.id} data-slot="aui_file_menu_item" data-action={entry.id}
                    disabled={entry.disabled} closeOnClick={false} title={entry.title}
                    onClick={() => run(entry.id)}
                    className={cn("flex cursor-default items-center gap-2.5 rounded-md px-2 py-[5px] outline-none select-none",
                      "data-[highlighted]:bg-accent data-[disabled]:text-muted-foreground data-[disabled]:opacity-60")}>
                    {note?.busy ? <LoaderCircleIcon className="text-muted-foreground size-3.5 shrink-0 animate-spin" aria-hidden="true" />
                      : <Icon className="text-muted-foreground size-3.5 shrink-0" aria-hidden="true" />}
                    <span>{entry.label}</span>
                    {note ? <span data-slot="aui_file_menu_status" className="text-muted-foreground ms-auto text-[11px]">{note.text}</span>
                      : entry.note ? <span className="border-border ms-auto rounded-full border px-1.5 text-[10.5px]">{entry.note}</span> : null}
                  </Menu.Item>
                );
              })}
            </Menu.Popup>
          </Menu.Positioner>
        </Menu.Portal>
      </Menu.Root>
    </FileMenuContext.Provider>
  );
};
