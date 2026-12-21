// 0.5.8.9015: the Performance view's Warning tone is amber (was a calm blue). The amber
// mark must stay clearly apart from the Critical red, and chip text must stay readable.
import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const css = readFileSync("srcjs/globals.css", "utf8");
const lightBlock = css.slice(css.indexOf("--aui-perf-surface: #ffffff"));
const token = (name: string) => {
  const match = lightBlock.match(new RegExp(`--aui-perf-${name}:\\s*(#[0-9A-Fa-f]{6})`));
  return match ? match[1].toLowerCase() : null;
};
const lin = (v: number) => (v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4);
const luminance = (hex: string) => {
  const [r, g, b] = [1, 3, 5].map((i) => lin(parseInt(hex.slice(i, i + 2), 16) / 255));
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
};
const contrast = (a: string, b: string) => {
  const [x, y] = [luminance(a), luminance(b)].sort((p, q) => q - p);
  return (x + 0.05) / (y + 0.05);
};
const hue = (hex: string) => {
  const [r, g, b] = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255);
  const max = Math.max(r, g, b), min = Math.min(r, g, b), d = max - min;
  if (d === 0) return 0;
  let h = max === r ? ((g - b) / d) % 6 : max === g ? (b - r) / d + 2 : (r - g) / d + 4;
  h *= 60;
  return h < 0 ? h + 360 : h;
};

describe("Performance view status palette", () => {
  it("uses amber for Warning", () => {
    expect(token("warn")).toBe("#d99100");
    expect(token("warn-bg")).toBe("#fdf0d5");
    expect(token("warn-ink")).toBe("#8a5300");
    const h = hue(token("warn")!);
    expect(h).toBeGreaterThanOrEqual(30);
    expect(h).toBeLessThanOrEqual(50);
  });

  it("keeps the Warning mark much lighter than the Critical red (CVD-safe by lightness)", () => {
    expect(luminance(token("warn")!) / luminance(token("crit")!)).toBeGreaterThan(2);
  });

  it("keeps Warning chip text and the triangle's mark readable", () => {
    expect(contrast(token("warn-ink")!, token("warn-bg")!)).toBeGreaterThanOrEqual(4.5);
    expect(contrast(token("warn-mark")!, token("warn")!)).toBeGreaterThanOrEqual(4.5);
    expect(css).toMatch(/aui-perf-chip\[data-status="warning"\] \{[^}]*color: var\(--aui-perf-warn-ink\)/);
  });
});
