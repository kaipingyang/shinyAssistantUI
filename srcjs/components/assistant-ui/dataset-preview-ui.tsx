"use client";

// 0.5.9.9021: a SAS dataset (.sas7bdat / .xpt) as a table in the Files tab. R reads at
// most 200 rows × 500 columns in a worker; the grid draws only the rows and columns in
// view (fixed sizes, absolutely placed), so the DOM stays small.
import { useEffect, useLayoutEffect, useRef, useState, type FC } from "react";
import { LoaderCircleIcon } from "lucide-react";
import {
  DATASET_ERROR_TEXT, datasetSummary, windowRange, type DatasetInfo, type DatasetViewResult,
} from "@/dataset-preview";
import type { LoadDataset } from "./file-preview-store";
import { BinaryFileView } from "./binary-file-view";

const ROW_HEIGHT = 26;
const HEADER_HEIGHT = 58;
const COL_WIDTH = 160;
const INDEX_WIDTH = 52;

type Loaded = Extract<DatasetViewResult, { ok: true }>;

const DatasetGrid: FC<{ view: Loaded }> = ({ view }) => {
  const scrollRef = useRef<HTMLDivElement>(null);
  const [box, setBox] = useState({ top: 0, left: 0, width: 600, height: 400 });
  const frame = useRef<number | null>(null);
  useLayoutEffect(() => {
    const el = scrollRef.current;
    if (!el) return;
    const measure = () => setBox((prev) => {
      const next = { top: el.scrollTop, left: el.scrollLeft, width: el.clientWidth || prev.width, height: el.clientHeight || prev.height };
      return next.top === prev.top && next.left === prev.left && next.width === prev.width && next.height === prev.height ? prev : next;
    });
    measure();
    if (typeof ResizeObserver === "undefined") return;
    const observer = new ResizeObserver(measure);
    observer.observe(el);
    return () => observer.disconnect();
  }, []);
  useEffect(() => () => { if (frame.current !== null) cancelAnimationFrame(frame.current); }, []);
  const onScroll = () => {
    if (frame.current !== null) return;
    frame.current = requestAnimationFrame(() => {
      frame.current = null;
      const el = scrollRef.current;
      if (el) setBox((prev) => ({ ...prev, top: el.scrollTop, left: el.scrollLeft }));
    });
  };
  const [rowStart, rowEnd] = windowRange(box.top, box.height - HEADER_HEIGHT, ROW_HEIGHT, view.rows);
  const [colStart, colEnd] = windowRange(box.left - INDEX_WIDTH, box.width, COL_WIDTH, view.columns.length, 2);
  const cols: number[] = [];
  for (let c = colStart; c < colEnd; c++) cols.push(c);
  const rows: number[] = [];
  for (let r = rowStart; r < rowEnd; r++) rows.push(r);
  const width = INDEX_WIDTH + view.columns.length * COL_WIDTH;
  return (
    <div ref={scrollRef} onScroll={onScroll} data-slot="aui_dataset_grid" role="table"
      aria-rowcount={view.rows + 1} aria-colcount={view.columns.length}
      className="relative min-h-0 flex-1 overflow-auto font-mono text-[12px]">
      <div style={{ width, height: HEADER_HEIGHT + view.rows * ROW_HEIGHT, position: "relative" }}>
        <div role="row" className="bg-muted/60 border-border sticky top-0 z-10 border-b" style={{ height: HEADER_HEIGHT, width }}>
          {cols.map((c) => {
            const column = view.columns[c]!;
            const meta = [column.format, column.type].filter(Boolean).join(" · ");
            return (
              <div key={c} role="columnheader" data-slot="aui_dataset_header" data-col={column.name}
                title={[column.name, column.label, meta].filter(Boolean).join("\n")}
                className="border-border absolute top-0 flex flex-col justify-center gap-0.5 overflow-hidden border-r px-2"
                style={{ left: INDEX_WIDTH + c * COL_WIDTH, width: COL_WIDTH, height: HEADER_HEIGHT }}>
                <b className="text-foreground truncate font-semibold">{column.name}</b>
                <span data-slot="aui_dataset_label" className="text-muted-foreground truncate font-sans text-[11.5px]">{column.label ?? " "}</span>
                <span data-slot="aui_dataset_meta" className="text-muted-foreground truncate text-[10.5px]">{meta}</span>
              </div>
            );
          })}
        </div>
        {rows.map((r) => (
          <div key={r} role="row" aria-rowindex={r + 2} className="border-border absolute border-b"
            style={{ top: HEADER_HEIGHT + r * ROW_HEIGHT, height: ROW_HEIGHT, width }}>
            <span className="text-muted-foreground absolute top-0 truncate px-2 text-right leading-[26px]"
              style={{ left: 0, width: INDEX_WIDTH }}>{r + 1}</span>
            {cols.map((c) => {
              const value = view.values[c]![r];
              return (
                <span key={c} role="cell" data-slot="aui_dataset_cell" title={value ?? "missing"}
                  className={"border-border absolute top-0 truncate border-r px-2 leading-[26px]" + (value === null ? " text-muted-foreground" : "")}
                  style={{ left: INDEX_WIDTH + c * COL_WIDTH, width: COL_WIDTH, height: ROW_HEIGHT }}>
                  {value === null ? "." : value}
                </span>
              );
            })}
          </div>
        ))}
      </div>
    </div>
  );
};

export const DatasetPreview: FC<{ path: string; dataset: DatasetInfo; load?: LoadDataset }> = ({ path, dataset, load }) => {
  const [result, setResult] = useState<DatasetViewResult | "loading">("loading");
  useEffect(() => {
    let live = true;
    setResult("loading");
    if (!load) { setResult({ ok: false, error: "unavailable" }); return; }
    void load(path, dataset.id).then((value) => { if (live) setResult(value); });
    return () => { live = false; };
  }, [path, dataset.id, load]);
  if (result === "loading") {
    return <p className="text-muted-foreground flex items-center gap-2 p-3 text-sm"><LoaderCircleIcon className="size-4 animate-spin" aria-hidden="true" />Reading dataset…</p>;
  }
  if (!result.ok) {
    return <BinaryFileView path={path} note={`Table preview failed: ${DATASET_ERROR_TEXT[result.error] ?? result.error}${result.detail ? ` (${result.detail})` : ""}`} />;
  }
  return (
    <div data-slot="aui_dataset_preview" data-format={dataset.format} className="absolute inset-0 flex min-h-0 flex-col">
      <p data-slot="aui_dataset_summary" className="text-muted-foreground px-3 py-1.5 text-xs">{datasetSummary(result)}</p>
      <DatasetGrid view={result} />
    </div>
  );
};
