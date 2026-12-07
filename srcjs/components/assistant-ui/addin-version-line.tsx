// LOCAL-011 (0.5.7.9055): muted version line with a copy button (Settings footer).
import { useState, type FC } from "react";
import { CheckIcon, CopyIcon } from "lucide-react";
import { addinVersionText, type AddinVersionInfo } from "../../addin-version-addon";

export const AddinVersionLine: FC<{ info: AddinVersionInfo | undefined }> = ({ info }) => {
  const [copied, setCopied] = useState(false);
  if (!info) return null;
  const text = addinVersionText(info);
  const copy = () => {
    const done = () => { setCopied(true); setTimeout(() => setCopied(false), 1500); };
    try {
      const pending = navigator.clipboard?.writeText(text);
      if (pending && typeof pending.then === "function") pending.then(done, () => {});
    } catch {
      // Clipboard refused (older Viewer): the text stays selectable.
    }
  };
  return (
    <div data-slot="aui_addin_version"
      className="text-muted-foreground flex min-w-0 items-center gap-1.5 text-[11px] leading-4">
      <span className="min-w-0 truncate select-text" title={text}>{text}</span>
      <button type="button" aria-label="Copy version" title="Copy version" onClick={copy}
        data-slot="aui_addin_version_copy"
        className="hover:bg-accent hover:text-foreground shrink-0 rounded p-0.5">
        {copied ? <CheckIcon className="size-3" /> : <CopyIcon className="size-3" />}
      </button>
    </div>
  );
};
