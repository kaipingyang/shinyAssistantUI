// 0.5.9.9021: SAS datasets (.sas7bdat / .xpt) in the Files tab (R/dataset-preview.R).
// The preview reply says `kind: "dataset"` with `dataset {id, format}`; the page then
// asks `op: "dataset"` and R answers, when haven has read the first rows in a worker,
// `kind: "dataset-view"` with column metadata and the cell text per column.

export type DatasetInfo = { id: string; format: "sas7bdat" | "xpt" };
export type DatasetColumn = { name: string; type: string; label?: string; format?: string };
export type DatasetViewResult =
  | { ok: true; columns: DatasetColumn[]; values: (string | null)[][]; rows: number; totalColumns: number; maxRows: number; ms?: number }
  | { ok: false; error: string; detail?: string };

const record = (value: unknown): value is Record<string, unknown> =>
  value !== null && typeof value === "object" && !Array.isArray(value);
const str = (value: unknown): string | undefined => (typeof value === "string" && value.length <= 2000 ? value : undefined);
const count = (value: unknown, max: number): number | null =>
  typeof value === "number" && Number.isInteger(value) && value >= 0 && value <= max ? value : null;

/** Rows and columns R sends at most (R `.dataset_max_rows` / `.dataset_max_cols`). */
export const DATASET_MAX_ROWS = 200;
export const DATASET_MAX_COLS = 500;
/** One read may wait behind others (each up to 60 s in R). */
export const DATASET_TIMEOUT_MS = 120_000;

export function parseDatasetInfo(value: unknown): DatasetInfo | null {
  if (!record(value) || typeof value.id !== "string" || !/^[0-9a-f]{32}$/.test(value.id)) return null;
  if (value.format !== "sas7bdat" && value.format !== "xpt") return null;
  return { id: value.id, format: value.format };
}

// A one-row column may come as a scalar; anything that is not text or null is dropped.
const cells = (value: unknown, rows: number): (string | null)[] | null => {
  const list = Array.isArray(value) ? value : value === null || typeof value === "string" ? [value] : null;
  if (!list || list.length !== rows) return null;
  return list.map((cell) => (typeof cell === "string" ? cell : null));
};

export function parseDatasetView(data: unknown): DatasetViewResult {
  if (!record(data)) return { ok: false, error: "read_failed" };
  if (data.ok !== true || data.kind !== "dataset-view") {
    return { ok: false, error: str(data.error) ?? "read_failed", ...(str(data.detail) ? { detail: str(data.detail) } : {}) };
  }
  const rows = count(data.rows, DATASET_MAX_ROWS);
  const columns = Array.isArray(data.columns) ? data.columns : null;
  const values = Array.isArray(data.values) ? data.values : null;
  if (rows === null || !columns || !values || columns.length !== values.length || columns.length > DATASET_MAX_COLS) {
    return { ok: false, error: "read_failed" };
  }
  const outColumns: DatasetColumn[] = [];
  const outValues: (string | null)[][] = [];
  for (let i = 0; i < columns.length; i++) {
    const column = columns[i];
    const name = record(column) ? str(column.name) : undefined;
    const columnCells = cells(values[i], rows);
    if (!record(column) || name === undefined || !columnCells) return { ok: false, error: "read_failed" };
    const label = str(column.label);
    const format = str(column.format);
    outColumns.push({ name, type: str(column.type) ?? "unknown", ...(label ? { label } : {}), ...(format ? { format } : {}) });
    outValues.push(columnCells);
  }
  const total = count(data.totalColumns, 1_000_000) ?? outColumns.length;
  const maxRows = count(data.maxRows, 100_000) ?? DATASET_MAX_ROWS;
  return {
    ok: true, columns: outColumns, values: outValues, rows, maxRows,
    totalColumns: Math.max(total, outColumns.length),
    ...(typeof data.ms === "number" ? { ms: data.ms } : {}),
  };
}

/** The header line: "First 200 rows" when R stopped at its limit, else the exact count. */
export function datasetSummary(view: Extract<DatasetViewResult, { ok: true }>): string {
  const rows = view.rows >= view.maxRows ? `First ${view.maxRows} rows` : `${view.rows} ${view.rows === 1 ? "row" : "rows"}`;
  const cols = view.totalColumns > view.columns.length
    ? `first ${view.columns.length} of ${view.totalColumns} columns`
    : `${view.columns.length} ${view.columns.length === 1 ? "column" : "columns"}`;
  return `${rows} · ${cols}`;
}

/**
 * Items to draw for a scrolled list of fixed-size items: [start, end) with `overscan`
 * extra items on both sides.
 */
export function windowRange(offset: number, viewport: number, itemSize: number, total: number, overscan = 4): [number, number] {
  if (total <= 0 || itemSize <= 0) return [0, 0];
  const first = Math.max(0, Math.floor(Math.max(0, offset) / itemSize) - overscan);
  const visible = Math.ceil(Math.max(0, viewport) / itemSize) + 1;
  return [Math.min(first, total), Math.min(total, first + visible + overscan * 2)];
}

export const DATASET_ERROR_TEXT: Record<string, string> = {
  read_failed: "haven could not read this dataset.",
  timeout: "Reading the dataset took too long.",
  worker_failed: "The dataset reader stopped unexpectedly.",
  busy: "Too many previews are waiting. Try again.",
  superseded: "Another preview replaced this one.",
  not_found: "The file is no longer available.",
  unsupported: "This dataset format is not supported.",
  unavailable: "Dataset preview is not available here.",
};
