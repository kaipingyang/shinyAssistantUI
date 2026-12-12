import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
const require = createRequire(process.cwd() + "/");
const { SourceMapConsumer } = require("source-map-js");
const [res, map] = process.argv.slice(2);
const r = JSON.parse(readFileSync(res, "utf8"));
const c = new SourceMapConsumer(JSON.parse(readFileSync(map, "utf8")));
const rows = r.profileTop;
const get = (k, i) => Array.isArray(rows) ? rows[i][k] : rows[k][i];
for (let i = 0; i < Math.min(25, Array.isArray(rows) ? rows.length : rows.fn.length); i++) {
  let where = get("url", i);
  if (where === "shinyAssistantUI.js") {
    const p = c.originalPositionFor({ line: get("line", i) + 1, column: get("col", i) });
    where = `${(p.source || "").replace(/^.*?(srcjs\/|node_modules\/)/, "$1")}:${p.line} ${p.name || ""}`;
  }
  console.log(get("selfMs", i).toFixed(1).padStart(7), (get("fn", i) || "(anon)").slice(0, 28).padEnd(28), where);
}
