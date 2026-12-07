// LOCAL-012 (0.5.7.9055): Edit / Write tiles are indigo (the user's pick); Read stays
// blue; the Agent tile must stay visibly different from the indigo edit tile.
import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const css = readFileSync("srcjs/globals.css", "utf8");
const token = (name: string) => {
  const match = css.match(new RegExp(`--aui-tile-${name}:\\s*(#[0-9A-Fa-f]{6})`));
  return match ? match[1].toUpperCase() : null;
};
const rgb = (hex: string) => [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16));
const hue = (hex: string) => {
  const [r, g, b] = rgb(hex).map((v) => v / 255);
  const max = Math.max(r, g, b), min = Math.min(r, g, b), d = max - min;
  if (d === 0) return 0;
  let h = max === r ? ((g - b) / d) % 6 : max === g ? (b - r) / d + 2 : (r - g) / d + 4;
  h *= 60;
  return h < 0 ? h + 360 : h;
};

describe("LOCAL-012 tile palette", () => {
  it("uses indigo for Edit / Write", () => {
    expect(token("edit-bg")).toBe("#ECEEFE");
    expect(token("edit-fg")).toBe("#4338CA");
  });

  it("keeps Read blue", () => {
    expect(token("read-bg")).toBe("#E6EFFC");
    expect(token("read-fg")).toBe("#1D4ED8");
  });

  it("keeps the Agent ink at least 25 degrees of hue away from the indigo edit ink", () => {
    const agent = token("agent-fg"), edit = token("edit-fg");
    expect(agent && edit).toBeTruthy();
    expect(Math.abs(hue(agent!) - hue(edit!))).toBeGreaterThanOrEqual(25);
  });
});
