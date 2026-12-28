"use client";

// 0.5.9.9021: the Files tab's view of a file it cannot show as text (R sniffed its first
// 8 KB: NUL bytes; 0.5.9.9022: other non-UTF-8 text is decoded), or one that is too large. Offers the existing open
// and reveal paths; `note` is R's one-line reason (e.g. haven missing for a dataset).
import type { FC } from "react";
import { FolderOpenIcon } from "lucide-react";
import { useShinyConfig } from "@/shiny-config-context";
import { isPreviewImagePath } from "@/helpers";
import { OpenInRStudio } from "./file-ui-common";

export const BinaryFileView: FC<{ path: string; tooLarge?: boolean; note?: string }> = ({ path, tooLarge, note }) => {
  const { onRevealFile } = useShinyConfig();
  const text = tooLarge ? "This file is too large to preview." : "Binary file";
  return (
    <div data-slot="aui_binary_file_view" data-too-large={tooLarge ? "true" : undefined}
      className="text-muted-foreground flex flex-col gap-2 p-3 text-sm">
      <p className="text-foreground font-medium">{text}</p>
      {note && <p data-slot="aui_binary_file_note" className="text-xs">{note}</p>}
      {!tooLarge && !note && <p className="text-xs">It holds NUL bytes, so it is not text that can be shown here.</p>}
      <div className="flex flex-wrap items-center gap-3">
        <OpenInRStudio path={path} />
        {/* OpenInRStudio already offers the Files pane for images. */}
        {onRevealFile && !isPreviewImagePath(path) && (
          <button type="button" data-slot="aui_binary_file_reveal" aria-label={`Show ${path} in the Files pane`}
            title="Shows the file's folder in RStudio's Files pane" onClick={() => onRevealFile(path)}
            className="aui-web-link-color inline-flex items-center gap-1 text-[12.5px] font-medium hover:underline">
            Show in Files pane <FolderOpenIcon className="size-3" aria-hidden="true" />
          </button>
        )}
      </div>
    </div>
  );
};

/** 0.5.9.9022: one muted line above text R decoded from a legacy encoding (GB18030, latin1, ...). */
export const EncodingLine: FC<{ encoding?: string }> = ({ encoding }) =>
  encoding ? <p data-slot="aui_files_encoding" className="text-muted-foreground px-3 pb-1.5 text-xs">Shown as {encoding}</p> : null;
