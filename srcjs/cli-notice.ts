// 0.5.9.9024: divider before a turn the CLI started by itself after a
// background task notification. R puts `metadata.custom.cliNotice`
// ({ summary?, status?, at?, count? }, R/cli-notice.R) on the turn's first
// assistant message; the notification text itself never reaches the page.

export type CliNotice = {
  summary?: string;
  status?: string;
  at?: string;
  count?: number;
};

const SUMMARY_MAX = 80;

/** The notice of a message, or null (wrong shape counts as none). */
export function readCliNotice(message: unknown): CliNotice | null {
  const custom = (message as { metadata?: { custom?: Record<string, unknown> } } | null | undefined)
    ?.metadata?.custom;
  const raw = custom?.cliNotice;
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const value = raw as Record<string, unknown>;
  const out: CliNotice = {};
  if (typeof value.summary === "string" && value.summary.trim()) {
    const summary = value.summary.trim();
    out.summary = summary.length > SUMMARY_MAX ? `${summary.slice(0, SUMMARY_MAX - 1)}\u2026` : summary;
  }
  if (typeof value.status === "string") out.status = value.status;
  if (typeof value.at === "string") out.at = value.at;
  if (typeof value.count === "number" && Number.isFinite(value.count) && value.count > 1) {
    out.count = Math.floor(value.count);
  }
  return out;
}

/** True when a message opens a CLI turn (also breaks a tool run, see tool-runs.ts). */
export const hasCliNotice = (message: unknown): boolean => readCliNotice(message) !== null;

/** Local "HH:MM" of an ISO time, or "" when it does not parse. */
export function formatNoticeTime(at: string | undefined): string {
  if (!at) return "";
  const time = Date.parse(at);
  if (!Number.isFinite(time)) return "";
  const date = new Date(time);
  const pad = (n: number) => String(n).padStart(2, "0");
  return `${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

function headline(notice: CliNotice): string {
  if (!notice.summary) return "Background update";
  switch (notice.status) {
    case "failed":
    case "error":
      return "Background task failed";
    case "killed":
    case "stopped":
    case "cancelled":
      return "Background task stopped";
    case "event":
      return "Background update";
    default:
      return "Background task finished";
  }
}

/** Divider text: "Background task finished · <summary> · HH:MM". */
export function cliNoticeLabel(notice: CliNotice): string {
  const parts = [headline(notice)];
  if (notice.summary) {
    parts.push(notice.count && notice.count > 1
      ? `${notice.summary} (+${notice.count - 1} more)`
      : notice.summary);
  } else if (notice.count && notice.count > 1) {
    parts.push(`${notice.count} notifications`);
  }
  const time = formatNoticeTime(notice.at);
  if (time) parts.push(time);
  return parts.join(" \u00b7 ");
}

/** Label of a message's notice, or "" (a string, so selectors stay cheap). */
export const cliNoticeLabelOf = (message: unknown): string => {
  const notice = readCliNotice(message);
  return notice ? cliNoticeLabel(notice) : "";
};
