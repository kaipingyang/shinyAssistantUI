// Performance view (0.5.8.9014): small inline-SVG pieces. No chart library, no timers.
// Widths come from a ResizeObserver (never getBoundingClientRect on update) so frame
// statistics re-rendering once a second does not force layout.
import { useCallback, useId, useState, type ReactNode } from "react";
import type { PerfStatus } from "./performance-model";
import { niceTicks, STATUS_WORD } from "./performance-model";

export function useWidth(fallback: number): [(node: Element | null) => void, number] {
  const [width, setWidth] = useState(fallback);
  const ref = useCallback((node: Element | null) => {
    if (!node || typeof ResizeObserver === "undefined") return;
    const observer = new ResizeObserver((entries) => {
      const next = Math.round(entries[0]?.contentRect.width ?? 0);
      if (next > 0) setWidth((previous) => previous === next ? previous : next);
    });
    observer.observe(node);
    // React 19 runs the returned cleanup when the node detaches.
    return () => observer.disconnect();
  }, []) as (node: Element | null) => void;
  return [ref, width];
}

// ---- icons (shapes carry the status, not only colour) ------------------------
export function StatusIcon({ status }: { status: PerfStatus }) {
  if (status === "warning") return (
    <svg viewBox="0 0 16 16" aria-hidden="true" data-shape="triangle">
      <path d="M8 1.2l6.8 12.2H1.2z" fill="currentColor" stroke="currentColor" strokeWidth="1.2" strokeLinejoin="round" />
      <path d="M8 6v3.6" stroke="var(--aui-perf-warn-mark, var(--aui-perf-surface))" strokeWidth="1.7" strokeLinecap="round" />
      <circle cx="8" cy="11.6" r="1" fill="var(--aui-perf-warn-mark, var(--aui-perf-surface))" />
    </svg>
  );
  if (status === "critical") return (
    <svg viewBox="0 0 16 16" aria-hidden="true" data-shape="octagon">
      <path d="M5.1 1h5.8L15 5.1v5.8L10.9 15H5.1L1 10.9V5.1z" fill="currentColor" />
      <path d="M5.6 5.6l4.8 4.8M10.4 5.6l-4.8 4.8" stroke="var(--aui-perf-surface)" strokeWidth="1.7" strokeLinecap="round" />
    </svg>
  );
  if (status === "unknown") return (
    <svg viewBox="0 0 16 16" aria-hidden="true" data-shape="ring">
      <circle cx="8" cy="8" r="6.2" fill="none" stroke="currentColor" strokeWidth="1.6" strokeDasharray="3 2.2" />
    </svg>
  );
  return (
    <svg viewBox="0 0 16 16" aria-hidden="true" data-shape="circle">
      <circle cx="8" cy="8" r="7" fill="currentColor" />
      <path d="M4.8 8.3l2.1 2.1 4.3-4.5" fill="none" stroke="var(--aui-perf-surface)" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" />
    </svg>
  );
}
export const MemoryIcon = () => (
  <svg viewBox="0 0 16 16" aria-hidden="true"><rect x="2" y="4" width="12" height="8" rx="1.5" fill="none" stroke="currentColor" strokeWidth="1.5" /><path d="M5 4v8M8 4v8M11 4v8" stroke="currentColor" strokeWidth="1.2" /></svg>
);
export const CpuIcon = () => (
  <svg viewBox="0 0 16 16" aria-hidden="true"><rect x="4" y="4" width="8" height="8" rx="1.5" fill="none" stroke="currentColor" strokeWidth="1.5" /><path d="M6 1.5v2M10 1.5v2M6 12.5v2M10 12.5v2M1.5 6h2M1.5 10h2M12.5 6h2M12.5 10h2" stroke="currentColor" strokeWidth="1.3" strokeLinecap="round" /></svg>
);
export const BrowserIcon = () => (
  <svg viewBox="0 0 16 16" aria-hidden="true"><rect x="1.8" y="2.8" width="12.4" height="10.4" rx="1.6" fill="none" stroke="currentColor" strokeWidth="1.5" /><path d="M1.8 6h12.4" stroke="currentColor" strokeWidth="1.4" /></svg>
);
export const RefreshIcon = () => (
  <svg viewBox="0 0 16 16" aria-hidden="true"><path d="M13.2 7.2A5.3 5.3 0 1 0 12 11.4" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" /><path d="M13.6 3.2v4.2H9.4" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" strokeLinejoin="round" /></svg>
);

export function StatusChip({ status, label, small = false, slot, state }: {
  status: PerfStatus; label?: string; small?: boolean; slot?: string; state?: string;
}) {
  return (
    <span className={`aui-perf-chip${small ? " aui-perf-chip-small" : ""}`} data-status={status}
      data-slot={slot} data-state={state}>
      <StatusIcon status={status} />{label ?? STATUS_WORD[status]}
    </span>
  );
}

export function TileIcon({ tone, children }: { tone: "mem" | "cpu" | "web"; children: ReactNode }) {
  return <span className="aui-perf-tile-icon" data-tone={tone}>{children}</span>;
}

/** ⓘ: focusable, `title` for pointer users, aria-describedby for screen readers. */
export function InfoTip({ label, text, children }: { label: string; text: string; children?: ReactNode }) {
  const id = useId();
  return (
    <>
      <button type="button" className="aui-perf-info" aria-label={label} title={text} aria-describedby={id}>
        <svg viewBox="0 0 16 16" aria-hidden="true"><circle cx="8" cy="8" r="6.6" fill="none" stroke="currentColor" strokeWidth="1.3" /><path d="M8 7.2v4" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" /><circle cx="8" cy="4.9" r=".95" fill="currentColor" /></svg>
      </button>
      <span id={id} className="sr-only">{text}{children}</span>
    </>
  );
}

export type ChartPoint = { t: number; v: number };
const agoLabel = (last: number, t: number) => {
  const seconds = Math.round((last - t) / 1000);
  return seconds <= 0 ? "now" : `${seconds} s ago`;
};

/** Popover sparkline: fixed 104 × 32 box, time on x, newest dot coloured by status. */
export function Sparkline({ points, name, fmt, status }: {
  points: readonly ChartPoint[]; name: string; fmt: (value: number) => string; status: PerfStatus;
}) {
  const W = 104; const H = 32; const pad = 5;
  const label = points.length
    ? `${name}, ${points.length} sample${points.length === 1 ? "" : "s"}, latest ${fmt(points[points.length - 1]!.v)}`
    : `${name}, no samples yet`;
  if (!points.length) return (
    <svg className="aui-perf-spark" viewBox={`0 0 ${W} ${H}`} role="img" aria-label={label} data-points={0}>
      <line x1={pad} x2={W - pad} y1={H / 2} y2={H / 2} className="aui-perf-baseline" strokeDasharray="3 3" />
    </svg>
  );
  const first = points[0]!.t; const last = points[points.length - 1]!.t;
  const values = points.map((p) => p.v);
  const lo = Math.min(...values); const hi = Math.max(...values);
  const span = (hi - lo) || hi * 0.1 || 1;
  const yMin = Math.max(0, lo - span * 0.6); const yMax = hi + span * 0.25;
  const x = (t: number) => last === first ? W - pad : pad + (t - first) / (last - first) * (W - 2 * pad);
  const y = (v: number) => pad + (1 - (v - yMin) / (yMax - yMin || 1)) * (H - 2 * pad);
  const line = points.map((p) => `${x(p.t).toFixed(1)},${y(p.v).toFixed(1)}`).join(" ");
  const end = points[points.length - 1]!;
  return (
    <svg className="aui-perf-spark" viewBox={`0 0 ${W} ${H}`} role="img" aria-label={label} data-points={points.length}>
      {points.length > 1 && <polyline points={line} className="aui-perf-spark-line" />}
      <circle cx={x(end.t)} cy={y(end.v)} r={3.5} className="aui-perf-end" data-status={status} />
    </svg>
  );
}

/** Drawer line chart with y ticks, optional reference line and max marker. */
export function LineChart({ points, name, fmt, height = 86, reference, markMax = false, slot, collecting }: {
  points: readonly ChartPoint[]; name: string; fmt: (value: number) => string; height?: number;
  reference?: { value: number; label: string }; markMax?: boolean; slot?: string;
  /** Shown under the chart while fewer than two points exist. */
  collecting: string;
}) {
  const [ref, W] = useWidth(320);
  const H = height; const padL = 38; const padR = 8; const padT = 14; const padB = 18;
  const values = points.map((p) => p.v);
  const hi = Math.max(0, ...values, reference?.value ?? 0);
  const yMax = (hi || 1) * 1.15;
  const ticks = niceTicks(yMax);
  const top = Math.max(yMax, ticks[ticks.length - 1] ?? yMax);
  const first = points[0]?.t ?? 0; const last = points[points.length - 1]?.t ?? 0;
  const x = (t: number) => last === first ? W - padR : padL + (t - first) / (last - first) * (W - padL - padR);
  const y = (v: number) => padT + (1 - v / top) * (H - padT - padB);
  const maxPoint = markMax && points.length ? points.reduce((a, b) => b.v > a.v ? b : a) : null;
  const span = Math.round((last - first) / 1000);
  const summary = points.length
    ? `${name}: ${points.length} sample${points.length === 1 ? "" : "s"} over ${span} s, latest ${fmt(points[points.length - 1]!.v)}${maxPoint ? `, max ${fmt(maxPoint.v)}` : ""}`
    : `${name}: no samples yet`;
  return (
    <div ref={ref} className="aui-perf-chart-wrap" data-slot={slot} data-points={points.length}>
      <svg className="aui-perf-chart" width="100%" height={H} viewBox={`0 0 ${W} ${H}`} role="img" aria-label={summary}>
        {ticks.map((tick) => (
          <g key={tick}>
            <line x1={padL} x2={W - padR} y1={y(tick)} y2={y(tick)} className={tick === 0 ? "aui-perf-axis" : "aui-perf-grid"} />
            <text x={padL - 6} y={y(tick) + 3.5} textAnchor="end">{fmt(tick)}</text>
          </g>
        ))}
        {points.length > 0 && <>
          <text x={padL} y={H - 4}>{span > 0 ? `−${span} s` : "now"}</text>
          {span > 0 && <text x={W - padR} y={H - 4} textAnchor="end">now</text>}
        </>}
        {reference && <>
          <line x1={padL} x2={W - padR} y1={y(reference.value)} y2={y(reference.value)} className="aui-perf-ref" strokeDasharray="6 4" />
          <text x={padL + 4} y={y(reference.value) - 5}>{reference.label}</text>
        </>}
        {points.length > 1 && <>
          <path className="aui-perf-area"
            d={`M${x(first)},${y(0)} L${points.map((p) => `${x(p.t).toFixed(1)},${y(p.v).toFixed(1)}`).join(" L")} L${x(last)},${y(0)} Z`} />
          <polyline className="aui-perf-line" points={points.map((p) => `${x(p.t).toFixed(1)},${y(p.v).toFixed(1)}`).join(" ")} />
        </>}
        {maxPoint && points.length > 1 && <>
          <circle cx={x(maxPoint.t)} cy={y(maxPoint.v)} r={4} className="aui-perf-dot" data-slot="aui_chart_max" />
          <text x={Math.min(x(maxPoint.t) + 7, W - padR - 60)} y={y(maxPoint.v) + 3.5}>max {fmt(maxPoint.v)}</text>
        </>}
        {points.map((p, index) => (
          <circle key={`${p.t}-${index}`} cx={x(p.t)} cy={y(p.v)} r={index === points.length - 1 ? 4 : 6}
            className={index === points.length - 1 ? "aui-perf-dot" : "aui-perf-hit"}>
            <title>{`${fmt(p.v)} · ${agoLabel(last, p.t)}`}</title>
          </circle>
        ))}
      </svg>
      {points.length < 2 && (
        <p className="aui-perf-faint" data-slot="aui_chart_collecting">
          {collecting}
        </p>
      )}
    </div>
  );
}
/** Horizontal meter with dashed threshold markers (guard soft/hard, cores scale). */
export function ThresholdBar({ value, max, markers, ticks, tickFmt, status, label, slot }: {
  value: number; max: number; markers: readonly { value: number; label: string }[];
  ticks: readonly number[]; tickFmt: (tick: number) => string; status?: PerfStatus; label: string; slot?: string;
}) {
  const [ref, W] = useWidth(320);
  const H = markers.length ? 44 : 34; const padL = 2; const padR = 2; const barY = markers.length ? 16 : 4; const barH = 8;
  const x = (v: number) => padL + Math.min(1, Math.max(0, v / max)) * (W - padL - padR);
  return (
    <div ref={ref} className="aui-perf-chart-wrap" data-slot={slot} data-value={value} data-max={max}>
      <svg className="aui-perf-chart" width="100%" height={H} viewBox={`0 0 ${W} ${H}`} role="img" aria-label={label}>
        <rect x={padL} y={barY} width={W - padL - padR} height={barH} rx={4} className="aui-perf-track" />
        <rect x={padL} y={barY} width={Math.max(4, x(value) - padL)} height={barH} rx={4}
          className="aui-perf-fill" data-status={status ?? "neutral"}><title>{label}</title></rect>
        {markers.map((marker) => {
          const mx = x(marker.value);
          const anchor = mx > W - 60 ? "end" : "middle";
          return (
            <g key={marker.label}>
              <line x1={mx} x2={mx} y1={barY - 4} y2={barY + barH + 4} className="aui-perf-ref" strokeDasharray="3 2" />
              <text x={anchor === "end" ? mx + 2 : mx} y={barY - 6} textAnchor={anchor}>{marker.label}</text>
            </g>
          );
        })}
        {ticks.map((tick) => (
          <text key={tick} x={x(tick)} y={H - 2}
            textAnchor={tick === 0 ? "start" : x(tick) > W - 20 ? "end" : "middle"}>{tickFmt(tick)}</text>
        ))}
      </svg>
    </div>
  );
}
