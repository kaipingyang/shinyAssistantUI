// 0.5.8.9012: generic field view (short scalars in a key/value table, long text as
// Markdown, nested values as collapsed JSON) plus the SendMessage and task views.
// Collapsed state is decided from the content at mount; only clicks change height.
import { useState, type FC, type ReactNode } from "react";
import { TextMessagePartProvider } from "@assistant-ui/react";
import { MarkdownText } from "@/components/assistant-ui/markdown-text";
import { JsonHighlighter, SyntaxHighlighter } from "@/components/assistant-ui/syntax-highlighter";
import { ChevronDownIcon, ChevronRightIcon } from "lucide-react";
import type { FieldEntry } from "./types";
import { textNeedsCollapse } from "./fields";

const LINK_BUTTON = "text-muted-foreground hover:text-foreground rounded px-1 text-[11px] font-medium";

/** Markdown text that starts collapsed (with a fade) when long. */
export const CollapsibleMarkdown: FC<{ text: string; slot?: string }> = ({ text, slot = "aui_field_text" }) => {
  const [collapsible] = useState(() => textNeedsCollapse(text));
  const [open, setOpen] = useState(false);
  const collapsed = collapsible && !open;
  return (
    <div data-slot={slot} data-collapsed={collapsible ? (collapsed ? "true" : "false") : undefined}>
      <div
        data-slot="aui_field_text_body"
        className={collapsed ? "aui-field-text-collapsed relative max-h-36 overflow-hidden" : undefined}
      >
        <TextMessagePartProvider text={text} isRunning={false}>
          <MarkdownText />
        </TextMessagePartProvider>
      </div>
      {collapsible && (
        <button type="button" data-slot="aui_field_text_toggle" aria-expanded={open}
          className={LINK_BUTTON} onClick={() => setOpen((v) => !v)}>
          {open ? "Show less" : "Show more"}
        </button>
      )}
    </div>
  );
};

const NestedJson: FC<{ entry: Extract<FieldEntry, { type: "json" }> }> = ({ entry }) => {
  const [open, setOpen] = useState(false);
  return (
    <div data-field-key={entry.key} data-field-type="json" data-json-open={open ? "true" : "false"}>
      <button type="button" aria-expanded={open} data-slot="aui_field_json_toggle"
        onClick={() => setOpen((v) => !v)}
        className="text-muted-foreground hover:text-foreground inline-flex items-center gap-1 text-xs">
        {open ? <ChevronDownIcon className="size-3" /> : <ChevronRightIcon className="size-3" />}
        <span className="font-medium">{entry.key}</span>
        <span className="opacity-70">{entry.size}</span>
      </button>
      {open && (
        <div className="bg-background/60 mt-1 overflow-x-auto rounded p-2 text-xs">
          <JsonHighlighter code={entry.value} />
        </div>
      )}
    </div>
  );
};

/** The field list itself (no frame). */
export const FieldList: FC<{ entries: readonly FieldEntry[] }> = ({ entries }) => {
  const scalars = entries.filter((e) => e.type === "scalar");
  const rest = entries.filter((e) => e.type !== "scalar");
  if (!entries.length) {
    return <p data-slot="aui_fields_empty" className="text-muted-foreground text-xs">No arguments</p>;
  }
  return (
    <div className="flex flex-col gap-2">
      {scalars.length > 0 && (
        <table data-slot="aui_fields_table" className="w-full border-collapse text-xs">
          <tbody>
            {scalars.map((e) => (
              <tr key={e.key} data-field-key={e.key} data-field-type="scalar">
                <th scope="row" className="text-muted-foreground w-px py-0.5 pe-3 text-start align-top font-medium whitespace-nowrap">
                  {e.key}
                </th>
                <td className="text-foreground/90 py-0.5 font-mono break-all">{e.value}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
      {rest.map((e) => e.type === "json" ? <NestedJson key={e.key} entry={e} /> : (
        <div key={e.key} data-field-key={e.key} data-field-type="text" className="flex flex-col gap-0.5">
          <span className="text-muted-foreground text-xs font-medium">{e.key}</span>
          <div className="text-sm"><CollapsibleMarkdown text={e.value} /></div>
        </div>
      ))}
    </div>
  );
};

/** Frame with a small Raw toggle that swaps the body for the pretty JSON. */
export const RawToggleFrame: FC<{
  view: string; raw: string; children: ReactNode; className?: string;
  attrs?: Record<string, string | undefined>;
}> = ({ view, raw, children, className, attrs }) => {
  const [showRaw, setShowRaw] = useState(false);
  return (
    <div
      data-arg-view={view}
      data-slot="tool-fallback-args"
      data-raw-open={showRaw ? "true" : "false"}
      className={"aui-tool-fields bg-muted/50 relative mt-1 rounded-md p-2.5 text-xs " + (className ?? "")}
      {...attrs}
    >
      <button type="button" data-slot="aui_fields_raw_toggle" aria-pressed={showRaw}
        title={showRaw ? "Show formatted view" : "Show raw JSON"}
        className={LINK_BUTTON + " absolute end-1.5 top-1.5"} onClick={() => setShowRaw((v) => !v)}>
        {showRaw ? "Formatted" : "Raw"}
      </button>
      {showRaw ? (
        <div data-slot="aui_fields_raw" className="overflow-x-auto pe-12"><JsonHighlighter code={raw} /></div>
      ) : (
        <div className="pe-12">{children}</div>
      )}
    </div>
  );
};

export const FieldsView: FC<{ entries: readonly FieldEntry[]; raw: string }> = ({ entries, raw }) => (
  <RawToggleFrame view="fields" raw={raw}><FieldList entries={entries} /></RawToggleFrame>
);

export const MessageView: FC<{
  to?: string; text?: string; subtitle?: string; entries: readonly FieldEntry[]; raw: string;
}> = ({ to, text, subtitle, entries, raw }) => (
  <RawToggleFrame view="message" raw={raw} attrs={{ "data-message-to": to }}>
    <div className="flex flex-col gap-1.5">
      {to && <p data-slot="aui_message_to" className="text-muted-foreground text-xs font-medium">→ {to}</p>}
      {subtitle && <p data-slot="aui_message_subtitle" className="text-muted-foreground text-xs italic">{subtitle}</p>}
      {text !== undefined && (
        <div data-slot="aui_message_body" className="text-sm"><CollapsibleMarkdown text={text} /></div>
      )}
      {entries.length > 0 && <FieldList entries={entries} />}
    </div>
  </RawToggleFrame>
);

export const TaskRefFields: FC<{ description?: string; command?: string; entries: readonly FieldEntry[] }> = ({
  description, command, entries,
}) => (
  <>
    {description && <p data-slot="aui_task_ref_description" className="text-foreground/90 text-xs">{description}</p>}
    {command && (
      <div className="bg-background/60 overflow-x-auto rounded p-2 text-xs">
        <SyntaxHighlighter language="bash" code={command} />
      </div>
    )}
    {entries.length > 0 && <FieldList entries={entries} />}
  </>
);
