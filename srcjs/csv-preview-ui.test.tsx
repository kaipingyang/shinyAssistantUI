// @vitest-environment jsdom
// 0.5.8.9032: the CSV grid in the Files tab: windowed rows, next page near the
// bottom (one request at a time), filter over loaded rows (150 ms debounce), the
// 5,000-row limit, and the time to show one more page at 4,900 loaded rows.
import { afterEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render } from "@testing-library/react";
import { FilesTab, type FilePreviewState, type LoadCsvPage } from "./components/assistant-ui/file-preview-ui";
import { ShinyConfigContext } from "./shiny-config-context";
import type { FilePreviewResult } from "./file-preview";
import type { CsvPageResult } from "./csv-preview";

afterEach(() => { cleanup(); vi.useRealTimers(); });

const baseConfig = {
  tools: [], commands: [], actionItems: [], showTimestamps: false,
  onEnqueue: () => {}, onRename: () => {}, onInvokeAction: () => {},
  selectionVisible: true, setSelectionVisible: () => {}, refreshIdeContext: () => {},
  workspaceMentions: { enabled: false, query: "", items: [], loading: false },
  searchWorkspace: () => {}, readingHistory: false, historyIndexing: false, historyHasMore: false,
  onOpenFile: () => {},
};
const rowsFrom = (from: number, n: number) => Array.from({ length: n }, (_, i) => [`S${from + i}`, i % 3 ? "beta" : "Alpha", String(from + i)]);
const csvResult = (rows: string[][], nextCursor?: number, totalRows?: number): FilePreviewResult => ({
  ok: true, path: "/p/d.csv", resolvedPath: "/p/d.csv", kind: "text", render: "csv", content: "", bytes: 1000,
  table: { columns: ["id", "label", "n"], rows, shown: rows.length, totalRows, nextCursor },
});
const state = (result: FilePreviewResult): FilePreviewState => ({ current: { path: "/p/d.csv", view: null, result }, recent: [] });
const mount = (result: FilePreviewResult, loadCsvPage?: LoadCsvPage) => render(
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  <ShinyConfigContext.Provider value={baseConfig as any}>
    <FilesTab state={state(result)} setView={() => {}} openRecent={() => {}} loadCsvPage={loadCsvPage} />
  </ShinyConfigContext.Provider>,
);
const scrollTo = (el: HTMLElement, top: number, scrollHeight: number, clientHeight = 440) => {
  Object.defineProperty(el, "scrollHeight", { configurable: true, value: scrollHeight });
  Object.defineProperty(el, "clientHeight", { configurable: true, value: clientHeight });
  el.scrollTop = top;
  fireEvent.scroll(el);
};
const dataRows = (view: ReturnType<typeof render>) => view.container.querySelectorAll("[data-slot=aui_files_csv] tbody tr[data-row]");
const flush = () => act(async () => { await Promise.resolve(); await Promise.resolve(); });

describe("CSV grid: window", () => {
  it("puts only the rows in view in the DOM, with spacers for the rest", () => {
    const view = mount(csvResult(rowsFrom(1, 5000)));
    const rendered = dataRows(view);
    expect(rendered.length).toBeGreaterThan(10);
    expect(rendered.length).toBeLessThan(60);
    expect(rendered[0].getAttribute("data-row")).toBe("1");
    expect(view.container.querySelectorAll("[data-slot=aui_files_csv_spacer]")).toHaveLength(1);
    expect(view.container.querySelector("[data-slot=aui_files_csv] thead")!.className).toContain("sticky");
    expect(view.container.textContent).toContain("5,000 rows");
  });
  it("moves the window when scrolled", async () => {
    const view = mount(csvResult(rowsFrom(1, 5000)));
    const scroller = view.container.querySelector<HTMLElement>("[data-slot=aui_files_csv_scroll]")!;
    scrollTo(scroller, 22 * 2000, 22 * 5000);
    await act(async () => { await new Promise((r) => requestAnimationFrame(() => r(null))); });
    const first = Number(dataRows(view)[0].getAttribute("data-row"));
    expect(first).toBeGreaterThan(1980);
    expect(first).toBeLessThan(2001);
  });
});

describe("CSV grid: pages", () => {
  it("asks for the next page only near the bottom, one request at a time", async () => {
    let resolve!: (r: CsvPageResult) => void;
    const load = vi.fn<LoadCsvPage>(() => new Promise((r) => { resolve = r; }));
    const view = mount(csvResult(rowsFrom(1, 100), 4096, 48213), load);
    expect(view.container.textContent).toContain("Showing first 100 of 48,213 rows");
    const scroller = view.container.querySelector<HTMLElement>("[data-slot=aui_files_csv_scroll]")!;
    scrollTo(scroller, 100, 2200);
    expect(load).not.toHaveBeenCalled();
    scrollTo(scroller, 1700, 2200);
    scrollTo(scroller, 1750, 2200);
    scrollTo(scroller, 1760, 2200);
    expect(load).toHaveBeenCalledTimes(1);
    expect(load).toHaveBeenCalledWith("/p/d.csv", 4096);
    expect(view.container.textContent).toContain("Loading rows…");
    await act(async () => { resolve({ ok: true, page: { rows: rowsFrom(101, 100), nextCursor: 8192 } }); });
    expect(view.container.textContent).toContain("Showing first 200 of 48,213 rows");
    scrollTo(scroller, 4000, 4400);
    expect(load).toHaveBeenCalledTimes(2);
    expect(load).toHaveBeenLastCalledWith("/p/d.csv", 8192);
  });
  it("stops at 5,000 rows and offers Open in RStudio for the full file", async () => {
    const load = vi.fn<LoadCsvPage>(async () => ({ ok: true, page: { rows: rowsFrom(4901, 100), nextCursor: 9999 } }));
    const view = mount(csvResult(rowsFrom(1, 4900), 5000), load);
    fireEvent.click(view.container.querySelector("[data-slot=aui_files_csv_more]")!);
    await flush();
    expect(view.container.querySelector("[data-slot=aui_files_csv_capped]")?.textContent).toContain("Open in RStudio for the full file");
    expect(view.container.querySelector("[data-slot=aui_files_csv_more]")).toBeNull();
    const scroller = view.container.querySelector<HTMLElement>("[data-slot=aui_files_csv_scroll]")!;
    scrollTo(scroller, 22 * 5000, 22 * 5000);
    expect(load).toHaveBeenCalledTimes(1);
  });
  it("shows a failed page with Retry", async () => {
    let fail = true;
    const load = vi.fn<LoadCsvPage>(async () => (fail ? { ok: false, error: "timeout" } : { ok: true, page: { rows: rowsFrom(101, 5) } }));
    const view = mount(csvResult(rowsFrom(1, 100), 4096), load);
    fireEvent.click(view.container.querySelector("[data-slot=aui_files_csv_more]")!);
    await flush();
    expect(view.container.querySelector("[data-slot=aui_files_csv_error]")?.textContent).toContain("timeout");
    fail = false;
    fireEvent.click(view.getByRole("button", { name: "Retry" }));
    await flush();
    expect(view.container.textContent).toContain("105 rows");
  });
});

describe("CSV grid: filter", () => {
  it("filters loaded rows after 150 ms, in all columns or one column", () => {
    vi.useFakeTimers();
    const view = mount(csvResult(rowsFrom(1, 300), 4096));
    const input = view.getByRole("searchbox", { name: "Filter loaded rows" });
    fireEvent.change(input, { target: { value: "ALPHA" } });
    act(() => { vi.advanceTimersByTime(100); });
    expect(view.container.querySelector("[data-slot=aui_files_csv_filtering]")).toBeNull();
    act(() => { vi.advanceTimersByTime(60); });
    const note = view.container.querySelector("[data-slot=aui_files_csv_filtering]")!;
    expect(note.textContent).toContain("Filtering 300 loaded rows: 100 matches.");
    expect(note.textContent).toContain("Rows not loaded yet are not searched.");
    expect([...dataRows(view)].slice(0, 3).map((tr) => tr.getAttribute("data-row"))).toEqual(["1", "4", "7"]);
    fireEvent.change(input, { target: { value: "s1" } });
    fireEvent.change(view.getByRole("combobox", { name: "Filter column" }), { target: { value: "1" } });
    act(() => { vi.advanceTimersByTime(150); });
    expect(view.container.querySelector("[data-slot=aui_files_csv_filtering]")!.textContent).toContain(": 0 matches.");
  });
  it("does not load pages on scroll while a filter is on; the footer button still does", async () => {
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
    const load = vi.fn<LoadCsvPage>(async () => ({ ok: true, page: { rows: rowsFrom(301, 100), nextCursor: 9000 } }));
    const view = mount(csvResult(rowsFrom(1, 300), 4096), load);
    fireEvent.change(view.getByRole("searchbox", { name: "Filter loaded rows" }), { target: { value: "S29" } });
    act(() => { vi.advanceTimersByTime(150); });
    const scroller = view.container.querySelector<HTMLElement>("[data-slot=aui_files_csv_scroll]")!;
    scrollTo(scroller, 0, 300);
    scrollTo(scroller, 10, 300);
    expect(load).not.toHaveBeenCalled();
    fireEvent.click(view.container.querySelector("[data-slot=aui_files_csv_more]")!);
    await flush();
    expect(load).toHaveBeenCalledTimes(1);
    expect(view.container.querySelector("[data-slot=aui_files_csv_filtering]")!.textContent).toContain("Filtering 400 loaded rows: 11 matches.");
  });
});

// Under the full suite (many workers on a 4-CPU container) single samples stall for
// reasons unrelated to the grid, so each gate is a median of 11-20 samples against a
// bound well above the idle value (idle in jsdom: page append ~6 ms against 80 ms, filter key
// ~10 ms against 50 ms: a key that takes 50 ms is input lag a user feels).
// Rendering every loaded row instead of the window costs far more than that. Each test
// has its own 60 s timeout instead of vitest's default 5 s.
describe("CSV grid performance", () => {
  it("shows one more page at 4,900 loaded rows in < 80 ms (median of 11)", async () => {
    const times: number[] = [];
    for (let run = 0; run < 11; run++) {
      let resolve!: (r: CsvPageResult) => void;
      const load: LoadCsvPage = () => new Promise((r) => { resolve = r; });
      const view = mount(csvResult(rowsFrom(1, 4900), 5000, 20000), load);
      fireEvent.click(view.container.querySelector("[data-slot=aui_files_csv_more]")!);
      const page = rowsFrom(4901, 100);
      const t0 = performance.now();
      await act(async () => { resolve({ ok: true, page: { rows: page, nextCursor: 6000 } }); });
      times.push(performance.now() - t0);
      expect(view.container.textContent).toContain("5,000 of 20,000");
      cleanup();
    }
    const median = [...times].sort((a, b) => a - b)[Math.floor(times.length / 2)];
    console.log(`[perf] page append (React render, jsdom) median ${median.toFixed(2)} ms, max ${Math.max(...times).toFixed(2)} ms`);
    expect(median).toBeLessThan(80);
  }, 60_000);
  it("filters 5,000 loaded rows in < 50 ms per key (render included, median of 20)", () => {
    // Fake only the debounce timer, so performance.now() stays real.
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
    const view = mount(csvResult(rowsFrom(1, 5000), 9999));
    const input = view.getByRole("searchbox", { name: "Filter loaded rows" });
    const times: number[] = [];
    const values = ["a", "al", "alp", "alph", "alpha", "s1", "s12", "s123", "beta", "bet"];
    for (const value of [...values, ...values]) {
      fireEvent.change(input, { target: { value } });
      const t0 = performance.now();
      act(() => { vi.advanceTimersByTime(150); });
      times.push(performance.now() - t0);
    }
    const median = [...times].sort((a, b) => a - b)[Math.floor(times.length / 2)];
    console.log(`[perf] filter key (React render, jsdom) median ${median.toFixed(2)} ms, max ${Math.max(...times).toFixed(2)} ms`);
    expect(median).toBeLessThan(50);
  }, 60_000);
});
