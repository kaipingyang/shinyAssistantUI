// 0.5.8.9055: one order for the drawer's file lists (Project tab, Files tab): folders
// first, then files, by name case-insensitively. The Files tab can sort by size or
// modification time instead; folders always stay on top. Pure, no DOM.

export type ListSortKey = "name" | "size" | "mtime";
export type ListSort = { key: ListSortKey; desc: boolean };
export const DEFAULT_LIST_SORT: ListSort = { key: "name", desc: false };
type Sortable = { name: string; dir: boolean; size?: number; mtime?: number };

const collator = new Intl.Collator(undefined, { sensitivity: "base", numeric: false });
const byName = (a: Sortable, b: Sortable) => collator.compare(a.name, b.name) || (a.name < b.name ? -1 : a.name > b.name ? 1 : 0);

/** Folders before files, then by name (case-insensitive; exact name breaks ties). */
export function compareEntries(a: Sortable, b: Sortable): number {
  if (a.dir !== b.dir) return a.dir ? -1 : 1;
  return byName(a, b);
}

/** A sorted copy; the sort key only orders within the folder group and the file group. */
export function sortListEntries<T extends Sortable>(entries: readonly T[], sort: ListSort): T[] {
  const sign = sort.desc ? -1 : 1;
  const value = (entry: T): number | undefined => (sort.key === "size" ? entry.size : sort.key === "mtime" ? entry.mtime : undefined);
  return [...entries].sort((a, b) => {
    if (a.dir !== b.dir) return a.dir ? -1 : 1;
    if (sort.key !== "name") {
      const x = value(a);
      const y = value(b);
      // Missing values (folders have no size) fall back to the name order.
      if (x !== undefined && y !== undefined && x !== y) return sign * (x - y);
      if (x !== undefined && y === undefined) return -1;
      if (x === undefined && y !== undefined) return 1;
    }
    return sign * byName(a, b);
  });
}

/** The next sort after a click on a column header: same column reverses, a new one starts ascending. */
export const nextListSort = (current: ListSort, key: ListSortKey): ListSort =>
  current.key === key ? { key, desc: !current.desc } : { key, desc: false };

const pad = (n: number) => String(n).padStart(2, "0");
/** Short time for the Project tree: "MM-DD HH:MM" this year, "YYYY-MM-DD" otherwise. */
export function formatTreeTime(ms: number, now = Date.now()): string {
  const d = new Date(ms);
  if (d.getFullYear() === new Date(now).getFullYear()) {
    return `${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
  }
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
}

/** Files list time: "YYYY-MM-DD HH:MM" in local time. */
export function formatListDate(ms: number): string {
  const d = new Date(ms);
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

/** Full local date and time for a tooltip (one shared formatter; rows call it while scrolling). */
let fullFormat: Intl.DateTimeFormat | null = null;
export function fullTime(ms: number): string {
  fullFormat ??= new Intl.DateTimeFormat(undefined, {
    year: "numeric", month: "short", day: "numeric", hour: "2-digit", minute: "2-digit", second: "2-digit",
  });
  return fullFormat.format(ms);
}
