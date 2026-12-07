// OPT-021 diagnostic: attribute the main-thread long tasks recorded by
// tests/verify/probe_heavy_history_trace.R. Usage:
//   node tests/verify/analyze_heavy_history_trace.mjs <out_dir> [bundle.js.map]
// Buckets CPU-profile self time by original source (via the source map of an
// unminified build) and timeline events (layout/style/paint) inside long tasks.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { TraceMap, originalPositionFor } from "@jridgewell/trace-mapping";

const [outDir, mapPath] = process.argv.slice(2);
const profile = JSON.parse(readFileSync(join(outDir, "profile.json"), "utf8"));
const trace = JSON.parse(readFileSync(join(outDir, "trace.json"), "utf8"));
const map = mapPath ? new TraceMap(readFileSync(mapPath, "utf8")) : null;

const BUCKETS = [
  ["markdown parse (micromark/mdast/remark/hast)", /micromark|mdast-util|remark-|\/unified\/|hast-util|unist-util|vfile|property-information|decode-named|character-entities|react-markdown\/lib|markdown-table|ccount|longest-streak|zwitch|trim-lines|space-separated|comma-separated|html-url-attributes/],
  ["syntax highlight (prism/refractor/renderer)", /refractor|prismjs|react-syntax-highlighter|fast-prism-renderer|syntax-highlighter\.tsx|progressive-lines|diff-viewer|\/diff\//],
  ["assistant markdown components (app)", /markdown-text\.tsx|@assistant-ui\/react-markdown/],
  ["tool cards (app)", /shiny-tool-|tool-fallback|tool-group|tool-card/],
  ["react-dom reconcile/commit", /react-dom|scheduler/],
  ["assistant-ui runtime/store", /@assistant-ui\/(react|store|core|tap)\//],
  ["lexical/composer", /lexical/],
  ["other app (srcjs)", /srcjs\//],
];
const bucketOf = (frame) => {
  if (frame.functionName === "(garbage collector)") return "GC";
  if (frame.functionName === "(program)") return "(program: native/layout/style)";
  if (frame.functionName === "(idle)") return "(idle)";
  if (!frame.url) return `native:${frame.functionName || "?"}`;
  let source = frame.url;
  if (map && /shinyAssistantUI\.js/.test(frame.url)) {
    const pos = frame.lineNumber < 0 ? {} :
      originalPositionFor(map, { line: frame.lineNumber + 1, column: Math.max(0, frame.columnNumber) });
    source = pos.source ?? frame.url;
  }
  for (const [name, re] of BUCKETS) if (re.test(source)) return name;
  if (/shinyAssistantUI\.js/.test(frame.url)) return `bundle other: ${source.replace(/.*node_modules\//, "").split("/").slice(0, 2).join("/")}`;
  return `other js: ${source.split("/").slice(-1)[0]}`;
};

// Main renderer thread: the one with the most RunTask time.
const runTime = new Map();
for (const e of trace) if (e.name === "RunTask" && e.ph === "X") runTime.set(`${e.pid}:${e.tid}`, (runTime.get(`${e.pid}:${e.tid}`) ?? 0) + (e.dur ?? 0));
const main = [...runTime.entries()].sort((a, b) => b[1] - a[1])[0]?.[0];
const onMain = (e) => `${e.pid}:${e.tid}` === main;
const tasks = trace.filter((e) => onMain(e) && e.name === "RunTask" && e.ph === "X" && e.dur > 50_000)
  .sort((a, b) => a.ts - b.ts);
const longest = [...tasks].sort((a, b) => b.dur - a.dur)[0];
const windows = tasks.map((t) => [t.ts, t.ts + t.dur]);
const inLong = (ts) => windows.some(([a, b]) => ts >= a && ts < b);

// Timeline categories inside long tasks (self time approximated by the event names
// the DevTools Performance panel shows as top-level non-script work).
const TIMELINE = ["Layout", "UpdateLayoutTree", "RecalculateStyles", "Paint", "PrePaint", "Layerize", "HitTest", "ParseHTML", "IntersectionObserverController::computeIntersections", "UpdateLayer"];
const timeline = {};
for (const e of trace) {
  if (!onMain(e) || e.ph !== "X" || !TIMELINE.includes(e.name) || !inLong(e.ts)) continue;
  timeline[e.name] = (timeline[e.name] ?? 0) + e.dur / 1000;
}

// CPU profile self time inside the long tasks (and inside the single longest).
const nodes = new Map(profile.nodes.map((n) => [n.id, n]));
const byBucket = {}; const longestBucket = {};
let t = profile.startTime;
profile.samples.forEach((id, i) => {
  t += profile.timeDeltas[i];
  const dt = (profile.timeDeltas[i + 1] ?? 0) / 1000;
  if (!inLong(t)) return;
  const b = bucketOf(nodes.get(id).callFrame);
  byBucket[b] = (byBucket[b] ?? 0) + dt;
  if (longest && t >= longest.ts && t < longest.ts + longest.dur) longestBucket[b] = (longestBucket[b] ?? 0) + dt;
});
const fmt = (o) => Object.entries(o).sort((a, b) => b[1] - a[1]).map(([k, v]) => `  ${v.toFixed(0).padStart(7)} ms  ${k}`).join("\n");
console.log(`long tasks (>50ms): ${tasks.length}; durations ms: ${tasks.map((x) => (x.dur / 1000).toFixed(0)).join(", ")}`);
console.log(`longest: ${longest ? (longest.dur / 1000).toFixed(0) : 0} ms; total long-task time ${(tasks.reduce((s, x) => s + x.dur, 0) / 1000).toFixed(0)} ms`);
console.log("CPU profile self time inside all long tasks:\n" + fmt(byBucket));
console.log("CPU profile self time inside the longest task:\n" + fmt(longestBucket));
console.log("Timeline events inside long tasks (inclusive ms):\n" + fmt(timeline));

// Per long task (>= 250 ms): top buckets, so separate causes are not averaged together.
const perTask = tasks.filter((x) => x.dur >= 250_000).map((x) => ({ task: x, buckets: {} }));
t = profile.startTime;
profile.samples.forEach((id, i) => {
  t += profile.timeDeltas[i];
  const dt = (profile.timeDeltas[i + 1] ?? 0) / 1000;
  const hit = perTask.find(({ task }) => t >= task.ts && t < task.ts + task.dur);
  if (!hit) return;
  const b = bucketOf(nodes.get(id).callFrame);
  hit.buckets[b] = (hit.buckets[b] ?? 0) + dt;
});
const t0 = tasks[0]?.ts ?? 0;
for (const { task, buckets } of perTask) {
  const top = Object.entries(buckets).sort((a, b) => b[1] - a[1]).slice(0, 6)
    .map(([k, v]) => `${k} ${v.toFixed(0)}`).join("; ");
  console.log(`task @+${((task.ts - t0) / 1000).toFixed(0)}ms ${(task.dur / 1000).toFixed(0)}ms: ${top}`);
}

for (const e of trace) {
  if (onMain(e) && /^aui-history-/.test(e.name) && (e.ph === "R" || e.ph === "I" || e.ph === "b" || e.ph === "n")) {
    console.log(`mark ${e.name} @+${((e.ts - t0) / 1000).toFixed(0)}ms`);
  }
}
