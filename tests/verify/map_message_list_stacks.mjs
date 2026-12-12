// Map the minified stack frames recorded by verify_message_list_scroll.R back to
// source with the bundle's source map (build with `vite build --sourcemap`).
// usage: node tests/verify/map_message_list_stacks.mjs <result.json> <bundle.js.map>
import { readFileSync } from "node:fs";
import { SourceMapConsumer } from "source-map-js";

const [resultPath, mapPath] = process.argv.slice(2);
const result = JSON.parse(readFileSync(resultPath, "utf8"));
const consumer = new SourceMapConsumer(JSON.parse(readFileSync(mapPath, "utf8")));
const mapFrame = (frame) => {
  const m = frame.match(/shinyAssistantUI\.js[^:]*:(\d+):(\d+)/);
  if (!m) return frame.replace(/\(.*\//, "(");
  const pos = consumer.originalPositionFor({ line: Number(m[1]), column: Number(m[2]) - 1 });
  if (!pos.source) return frame;
  const src = pos.source.replace(/^.*?(srcjs\/|node_modules\/)/, "$1");
  return `${pos.name ?? "?"} @ ${src}:${pos.line}`;
};
for (const phase of result.wheel) {
  console.log(`== ${result.mode} n=${result.n} ${phase.label}: moving writes ${phase.programmaticMovingWrites}`);
  const stacks = [].concat(phase.stacks ?? []);
  const counts = [].concat(phase.stackCounts ?? []);
  stacks.forEach((stack, i) => {
    console.log(`  [${counts[i] ?? "?"}x]`);
    for (const frame of stack.split(" | ")) console.log(`      ${mapFrame(frame)}`);
  });
}
