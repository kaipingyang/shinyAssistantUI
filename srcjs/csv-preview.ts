// 0.5.8.9032: CSV/TSV grid of the Files tab. R sends the header and the first 100
// rows; later rows come in pages of 100 from a byte-offset cursor, asked for only
// when the reader scrolls near the bottom. At most `CSV_MAX_ROWS` rows stay in the
// page. The filter works on the loaded rows only; it never asks R to scan the file.
import type { FilePreviewTable } from "./file-preview";

export const CSV_MAX_ROWS = 5000;
export const CSV_ROW_HEIGHT = 22;
export const CSV_FILTER_DEBOUNCE_MS = 150;

export type CsvPage = { rows: string[][]; nextCursor?: number; tooLong?: boolean };
export type CsvPageResult = { ok: true; page: CsvPage; bytes?: number } | { ok: false; error: string };
export type CsvPagerState = {
  rows: string[][];
  /** Widest row so far (later pages may be wider than the header). */
  width: number;
  nextCursor?: number;
  loading: boolean;
  error?: string;
  /** The row limit was reached while the file has more rows. */
  capped: boolean;
  /** Every row of the file is loaded. */
  done: boolean;
};

const widest = (rows: readonly string[][], start: number) => {
  let width = start;
  for (const row of rows) if (row.length > width) width = row.length;
  return width;
};

/**
 * Pages of one CSV preview. `loadMore` sends at most one request at a time (a second
 * call while one is in flight returns the same promise) and does nothing once the
 * file is done, capped or failed. Replies after `dispose` are dropped.
 */
export function createCsvPager(
  first: FilePreviewTable,
  fetchPage: (cursor: number) => Promise<CsvPageResult>,
  onChange: (state: CsvPagerState) => void,
  options: { maxRows?: number; bytes?: number } = {},
) {
  const maxRows = options.maxRows ?? CSV_MAX_ROWS;
  const initial = first.rows.slice(0, maxRows);
  let state: CsvPagerState = {
    rows: initial,
    width: widest(initial, first.columns.length),
    nextCursor: first.nextCursor,
    loading: false,
    capped: first.rows.length > maxRows || (initial.length >= maxRows && first.nextCursor !== undefined),
    done: first.nextCursor === undefined,
  };
  let inFlight: Promise<void> | null = null;
  let disposed = false;
  const set = (next: CsvPagerState) => { state = next; onChange(state); };
  return {
    get state() { return state; },
    canLoad: () => !disposed && !inFlight && state.nextCursor !== undefined && !state.capped && !state.error,
    loadMore(): Promise<void> | null {
      if (inFlight) return inFlight;
      if (disposed || state.nextCursor === undefined || state.capped || state.error) return null;
      const cursor = state.nextCursor;
      set({ ...state, loading: true });
      inFlight = fetchPage(cursor).then((result) => {
        inFlight = null;
        if (disposed) return;
        if (!result.ok) { set({ ...state, loading: false, error: result.error }); return; }
        if (options.bytes !== undefined && result.bytes !== undefined && result.bytes !== options.bytes) {
          set({ ...state, loading: false, error: "changed" });
          return;
        }
        const room = maxRows - state.rows.length;
        const add = result.page.rows.length > room ? result.page.rows.slice(0, room) : result.page.rows;
        const rows = add.length ? state.rows.concat(add) : state.rows;
        const nextCursor = result.page.tooLong ? undefined : result.page.nextCursor;
        const more = result.page.rows.length > add.length || nextCursor !== undefined;
        set({
          rows, width: widest(add, state.width), nextCursor, loading: false,
          capped: rows.length >= maxRows && more,
          done: !more && !result.page.tooLong,
          error: result.page.tooLong ? "too_long" : undefined,
        });
      });
      return inFlight;
    },
    /** After a failed page (not after a changed file or a too-long row), allow another try. */
    retry() {
      if (!disposed && !inFlight && state.error && state.error !== "changed" && state.error !== "too_long") {
        set({ ...state, error: undefined });
      }
    },
    dispose() { disposed = true; },
  };
}

// ── filter ─────────────────────────────────────────────────────────────────
// Lower-cased text per row, cached by row array (rows are never changed in place).
const rowText = new WeakMap<readonly string[], string>();
const SEP = "\u0001";

/**
 * Indexes of the loaded rows that contain `query` (case-insensitive substring), in
 * every column (`column` null) or one column. Null when the query is empty.
 */
export function filterCsvRows(rows: readonly string[][], query: string, column: number | null): number[] | null {
  const needle = query.toLowerCase();
  if (!needle) return null;
  const out: number[] = [];
  for (let i = 0; i < rows.length; i++) {
    const row = rows[i];
    if (column === null) {
      let text = rowText.get(row);
      if (text === undefined) { text = row.join(SEP).toLowerCase(); rowText.set(row, text); }
      if (text.includes(needle)) out.push(i);
    } else {
      // One cell per row: lower-casing it each time is cheaper than caching every cell.
      const cell = row[column];
      if (cell !== undefined && cell.toLowerCase().includes(needle)) out.push(i);
    }
  }
  return out;
}

// ── window ─────────────────────────────────────────────────────────────────
/** Rows [start, end) to render for a scroll position; `viewport` 0 (not laid out) uses 480 px. */
export function csvWindow(scrollTop: number, viewport: number, count: number,
  rowHeight = CSV_ROW_HEIGHT, overscan = 8): { start: number; end: number } {
  const height = viewport > 0 ? viewport : 480;
  const start = Math.max(0, Math.floor(Math.max(0, scrollTop) / rowHeight) - overscan);
  const end = Math.min(count, Math.ceil((Math.max(0, scrollTop) + height) / rowHeight) + overscan);
  return { start: Math.min(start, end), end };
}

/** True when the scroll position is within `rows` rows of the bottom. */
export function csvNearBottom(scrollTop: number, viewport: number, scrollHeight: number,
  rows = 10, rowHeight = CSV_ROW_HEIGHT): boolean {
  return scrollTop + viewport >= scrollHeight - rows * rowHeight;
}

const count = (n: number) => n.toLocaleString("en-US");

/** Header line of the grid. */
export function csvRowsLabel(state: Pick<CsvPagerState, "rows" | "done">, total: number | undefined): string {
  const loaded = state.rows.length;
  if (state.done) return `${count(loaded)} ${loaded === 1 ? "row" : "rows"}`;
  if (total !== undefined && total > loaded) return `Showing first ${count(loaded)} of ${count(total)} rows`;
  return `Showing first ${count(loaded)} rows`;
}
