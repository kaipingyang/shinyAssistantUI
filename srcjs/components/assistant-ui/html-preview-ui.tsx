// 0.5.9.9016: multi-file HTML preview in the Files tab (logic in @/html-preview).
// The iframe loads the page from R's static mount of its folder, so relative CSS,
// images, fonts and links work. Isolated (default): sandboxed, opaque origin.
// Trusted (per folder, after a confirm): no sandbox. The page may post a few
// requests to the addin (insert / send after a confirm / open a project file); only
// messages from this iframe are read. No timer, no polling.
import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState, type FC, type PropsWithChildren, type ReactNode } from "react";
import { useAui } from "@assistant-ui/react";
import { ExternalLinkIcon, LockIcon, ShieldCheckIcon } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Dialog, DialogClose, DialogContent, DialogDescription, DialogTitle } from "@/components/ui/dialog";
import { useShinyConfig } from "@/shiny-config-context";
import {
  bridgeReply, checkBridgeMessage, createHtmlTrustClient, htmlFrameSandbox, htmlMountHref, HTML_MOUNT_REASONS,
  insertIntoDraft, parseHtmlPreviewConfig, type HtmlMount, type HtmlTrustClient,
} from "@/html-preview";

declare const Shiny: {
  setInputValue: (id: string, value: unknown, opts?: { priority?: string }) => void;
  addCustomMessageHandler: (type: string, handler: (data: unknown) => void) => void;
} | undefined;

type HtmlPreviewApi = { client: HtmlTrustClient };
const HtmlPreviewContext = createContext<HtmlPreviewApi | null>(null);
export const useHtmlPreview = () => useContext(HtmlPreviewContext);

/** Provides the trust channel when R turned the feature on (`config$html_preview`). */
export const HtmlPreviewProvider: FC<PropsWithChildren<{ inputId: string; config: Record<string, unknown> | undefined }>> = ({ inputId, config, children }) => {
  const enabled = useMemo(() => parseHtmlPreviewConfig(config), [config]);
  const api = useRef<HtmlPreviewApi | null>(null);
  if (enabled && !api.current && typeof Shiny !== "undefined") {
    const client = createHtmlTrustClient((request) => Shiny!.setInputValue(`${inputId}_html_preview`, request, { priority: "event" }));
    Shiny.addCustomMessageHandler(`${inputId}:html-preview`, (data) => client.accept(data));
    api.current = { client };
  }
  useEffect(() => () => api.current?.client.clear(), []);
  return <HtmlPreviewContext.Provider value={enabled ? api.current : null}>{children}</HtmlPreviewContext.Provider>;
};

/**
 * The Files tab's rendered HTML view. Without a usable mount (feature off, R had no
 * server, or the folder is refused) it shows `fallback` (the srcdoc preview).
 */
export const HtmlPreview: FC<{ path: string; mount?: HtmlMount | null; hidden: boolean; fallback: ReactNode }> = ({ path, mount, hidden, fallback }) => {
  const api = useHtmlPreview();
  if (!api || !mount) return <>{fallback}</>;
  if (!mount.ok) {
    return (
      <div data-slot="aui_html_preview" data-mode="inline" hidden={hidden} className="absolute inset-0 flex flex-col">
        <p data-slot="aui_html_mount_note" className="text-muted-foreground border-border border-b px-3 py-1 text-xs">
          {HTML_MOUNT_REASONS[mount.reason] ?? "Linked files cannot be served for this folder."} Relative links, styles and images are not loaded.
        </p>
        <div className="relative min-h-0 flex-1">{fallback}</div>
      </div>
    );
  }
  return <MountedHtml path={path} initial={mount} hidden={hidden} client={api.client} />;
};

const MountedHtml: FC<{ path: string; initial: Extract<HtmlMount, { ok: true }>; hidden: boolean; client: HtmlTrustClient }> = ({ path, initial, hidden, client }) => {
  const aui = useAui();
  const config = useShinyConfig();
  const [mount, setMount] = useState(initial);
  useEffect(() => setMount(initial), [initial]);
  const [askTrust, setAskTrust] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [pendingSend, setPendingSend] = useState<{ text: string; reply: (ok: boolean, error?: string) => void } | null>(null);
  const pendingSendRef = useRef(pendingSend);
  pendingSendRef.current = pendingSend;
  const frameRef = useRef<HTMLIFrameElement>(null);
  const href = useMemo(() => htmlMountHref(mount.url, document.baseURI), [mount.url]);

  const change = useCallback(async (op: "trust" | "revoke") => {
    setBusy(true);
    setError(null);
    const reply = await client.request(op, { mountId: mount.mountId });
    setBusy(false);
    if (reply.ok && reply.mount && reply.mount.ok) setMount(reply.mount);
    else setError(op === "trust" ? "Could not trust this folder." : "Could not revoke trust.");
  }, [client, mount.mountId]);

  // postMessage bridge: only this iframe's window, whitelisted actions.
  useEffect(() => {
    const onMessage = (event: MessageEvent) => {
      const frame = frameRef.current?.contentWindow ?? null;
      if (!frame || event.source !== frame) return;
      const check = checkBridgeMessage(event.source, event.data, frame);
      const post = (message: Record<string, unknown>) => {
        try { frame.postMessage(message, "*"); } catch { /* frame gone */ }
      };
      if (!check.ok) {
        if (check.id !== undefined) post(bridgeReply(check.id, false, { error: check.error }));
        return;
      }
      const action = check.action;
      if (action.type === "aui:insert") {
        try {
          const composer = aui.thread().composer();
          const draft = ((composer.getState() as { text?: string }).text) ?? "";
          composer.setText(insertIntoDraft(draft, action.text));
          post(bridgeReply(action.id, true));
        } catch {
          post(bridgeReply(action.id, false, { error: "unavailable" }));
        }
      } else if (action.type === "aui:send") {
        if (pendingSendRef.current) { post(bridgeReply(action.id, false, { error: "busy" })); return; }
        setPendingSend({ text: action.text, reply: (ok, err) => post(bridgeReply(action.id, ok, err ? { error: err } : {})) });
      } else {
        const open = config.onOpenFile;
        if (!open) { post(bridgeReply(action.id, false, { error: "unavailable" })); return; }
        Promise.resolve(open(action.path))
          .then((result) => post(bridgeReply(action.id, result !== false, result === false ? { error: "not_opened" } : {})))
          .catch(() => post(bridgeReply(action.id, false, { error: "not_opened" })));
      }
    };
    window.addEventListener("message", onMessage);
    return () => window.removeEventListener("message", onMessage);
  }, [aui, config.onOpenFile]);
  // A send that was never answered is declined when the preview goes away.
  useEffect(() => () => pendingSendRef.current?.reply(false, "declined"), []);

  const confirmSend = (ok: boolean) => {
    const pending = pendingSendRef.current;
    setPendingSend(null);
    if (!pending) return;
    if (!ok) { pending.reply(false, "declined"); return; }
    try {
      aui.thread().append({ role: "user", content: [{ type: "text", text: pending.text }] });
      pending.reply(true);
    } catch {
      pending.reply(false, "unavailable");
    }
  };

  const trusted = mount.mode === "trusted";
  const name = path.split("/").pop() || path;
  return (
    <div data-slot="aui_html_preview" data-mode={mount.mode} hidden={hidden} className="absolute inset-0 flex flex-col">
      <div className="border-border text-muted-foreground flex items-center gap-2 border-b px-3 py-1 text-xs">
        <span data-slot="aui_html_mode" data-mode={mount.mode}
          title={trusted ? "Runs with the addin's access" : "Sandboxed: scripts run, no access to the addin"}
          className={trusted ? "inline-flex items-center gap-1 font-medium text-amber-700" : "inline-flex items-center gap-1 font-medium"}>
          {trusted ? <ShieldCheckIcon className="size-3" aria-hidden="true" /> : <LockIcon className="size-3" aria-hidden="true" />}
          {trusted ? "Trusted" : "Isolated"}
        </span>
        {trusted ? (
          <button type="button" data-slot="aui_html_revoke" disabled={busy} onClick={() => void change("revoke")}
            className="border-border hover:border-[var(--aui-link-color)] rounded-md border px-1.5 py-px text-xs">Revoke</button>
        ) : (
          <button type="button" data-slot="aui_html_trust" disabled={busy} onClick={() => setAskTrust(true)}
            className="border-border hover:border-[var(--aui-link-color)] rounded-md border px-1.5 py-px text-xs">Trust this folder</button>
        )}
        {error && <span role="alert" className="text-destructive">{error}</span>}
        <a data-slot="aui_html_open_tab" href={href} target="_blank" rel="noopener noreferrer"
          className="aui-web-link ms-auto inline-flex items-center gap-1">
          Open in new tab<ExternalLinkIcon className="size-3" aria-hidden="true" />
        </a>
      </div>
      <iframe key={`${mount.mode}:${mount.url}`} ref={frameRef} data-slot="aui_html_frame" data-mode={mount.mode}
        title={`${name} preview`} src={href} sandbox={htmlFrameSandbox(mount.mode)} referrerPolicy="no-referrer"
        className="min-h-0 w-full flex-1 border-0 bg-white" />
      <Dialog open={askTrust} onOpenChange={(open) => { if (!open) setAskTrust(false); }}>
        <DialogContent data-slot="aui_html_trust_confirm" showCloseButton={false} className="w-[min(26rem,90vw)] gap-0">
          <DialogTitle className="text-base font-semibold">Trust this folder?</DialogTitle>
          <DialogDescription className="text-muted-foreground mt-1.5 text-sm">
            Pages in <code className="break-all">{mount.folder}</code> will run without the sandbox, with the same
            access as the addin: they can read your conversations, send messages and use every action the addin can.
            Only trust pages you wrote or checked. You can revoke this here or in Settings.
          </DialogDescription>
          <div className="mt-4 flex justify-end gap-2">
            <DialogClose render={<Button variant="outline" size="sm" data-html-trust-cancel>Cancel</Button>} />
            <Button variant="destructive" size="sm" data-html-trust-confirm onClick={() => { setAskTrust(false); void change("trust"); }}>
              Trust folder
            </Button>
          </div>
        </DialogContent>
      </Dialog>
      <Dialog open={!!pendingSend} onOpenChange={(open) => { if (!open) confirmSend(false); }}>
        <DialogContent data-slot="aui_html_send_confirm" showCloseButton={false} className="w-[min(28rem,90vw)] gap-0">
          <DialogTitle className="text-base font-semibold">Send this message from {name}?</DialogTitle>
          <DialogDescription className="text-muted-foreground mt-1.5 text-sm">The previewed page asks to send:</DialogDescription>
          <pre data-slot="aui_html_send_text" className="bg-muted mt-2 max-h-48 overflow-auto rounded-md p-2 text-xs whitespace-pre-wrap">{pendingSend?.text}</pre>
          <div className="mt-4 flex justify-end gap-2">
            <Button variant="outline" size="sm" data-html-send-cancel onClick={() => confirmSend(false)}>Cancel</Button>
            <Button size="sm" data-html-send-confirm onClick={() => confirmSend(true)}>Send</Button>
          </div>
        </DialogContent>
      </Dialog>
    </div>
  );
};

/** Settings: the trusted folders, each with Remove. Read when Settings opens. */
export const TrustedHtmlFoldersControl: FC = () => {
  const api = useHtmlPreview();
  const [folders, setFolders] = useState<string[] | null>(null);
  useEffect(() => {
    if (!api) return undefined;
    let live = true;
    void api.client.request("list").then((reply) => { if (live) setFolders(reply.ok ? reply.trusted : []); });
    return () => { live = false; };
  }, [api]);
  if (!api) return null;
  const remove = async (folder: string) => {
    const reply = await api.client.request("revoke", { folder });
    if (reply.ok) setFolders(reply.trusted);
  };
  return (
    <div data-slot="aui_html_trusted_list" className="space-y-1 text-xs">
      <div className="font-medium">Trusted HTML folders</div>
      <p className="text-muted-foreground">HTML pages in these folders preview without the sandbox. Pages already open keep their mode until reopened.</p>
      {folders === null ? <p className="text-muted-foreground">Loading…</p>
        : folders.length === 0 ? <p data-slot="aui_html_trusted_empty" className="text-muted-foreground">None.</p>
        : (
          <ul className="space-y-1">
            {folders.map((folder) => (
              <li key={folder} data-slot="aui_html_trusted_item" className="flex items-center gap-2">
                <code className="min-w-0 flex-1 truncate" title={folder}>{folder}</code>
                <button type="button" data-slot="aui_html_trusted_remove" onClick={() => void remove(folder)}
                  className="border-border hover:border-[var(--aui-link-color)] rounded-md border px-1.5 py-px">Remove</button>
              </li>
            ))}
          </ul>
        )}
    </div>
  );
};

export const useHtmlPreviewEnabled = () => !!useHtmlPreview();
