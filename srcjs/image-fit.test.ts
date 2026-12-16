// 0.5.8.9054: Files tab image sizing (fit / 100%) and the size line.
import { describe, expect, it } from "vitest";
import { imageLayout, imageSizeLabel, svgSizeFromDataUri, svgSizeInfo, toggleImageZoom, zoomPercent } from "./image-fit";

const box = (width: number, height: number) => ({ width, height });

describe("imageLayout fit", () => {
  it("scales a wide image down to the panel width, keeping the ratio", () => {
    const layout = imageLayout(box(800, 300), box(500, 600), "fit")!;
    expect(layout).toMatchObject({ width: 500, height: 187, canToggle: true, zoom: "fit" });
    expect(layout.scale).toBeCloseTo(0.625);
  });
  it("caps a tall image at the visible height", () => {
    const layout = imageLayout(box(300, 1600), box(500, 400), "fit")!;
    expect(layout).toMatchObject({ width: 75, height: 400, canToggle: true });
    expect(layout.scale).toBeCloseTo(0.25);
  });
  it("uses the tighter of width and height", () => {
    const layout = imageLayout(box(1600, 1200), box(400, 200), "fit")!;
    expect(layout.width).toBeLessThanOrEqual(400);
    expect(layout.height).toBeLessThanOrEqual(200);
    expect(layout.scale).toBeCloseTo(1 / 6);
  });
  it("never enlarges a small image, and then there is nothing to switch", () => {
    expect(imageLayout(box(40, 40), box(500, 600), "fit")).toEqual({ width: 40, height: 40, scale: 1, canToggle: false, zoom: "fit" });
    expect(imageLayout(box(40, 40), box(500, 600), "actual")).toEqual({ width: 40, height: 40, scale: 1, canToggle: false, zoom: "fit" });
  });
  it("an image exactly the panel size is not scaled", () => {
    expect(imageLayout(box(500, 600), box(500, 600), "fit")).toMatchObject({ width: 500, height: 600, scale: 1, canToggle: false });
  });
  it("waits for the size of the image and of the panel", () => {
    expect(imageLayout(box(800, 300), box(0, 600), "fit")).toBeNull();
    expect(imageLayout(box(0, 0), box(500, 600), "fit")).toBeNull();
  });
});

describe("imageLayout 100%", () => {
  it("shows the image at its own size", () => {
    expect(imageLayout(box(1600, 300), box(400, 600), "actual")).toEqual({ width: 1600, height: 300, scale: 1, canToggle: true, zoom: "actual" });
  });
});

describe("toggleImageZoom", () => {
  it("switches between fit and 100% when they differ", () => {
    expect(toggleImageZoom("fit", true)).toBe("actual");
    expect(toggleImageZoom("actual", true)).toBe("fit");
  });
  it("stays on fit when there is nothing to switch", () => {
    expect(toggleImageZoom("fit", false)).toBe("fit");
    expect(toggleImageZoom("actual", false)).toBe("fit");
  });
});

describe("size line", () => {
  it("shows the own size and the current scale", () => {
    const fit = imageLayout(box(800, 300), box(520, 600), "fit");
    expect(imageSizeLabel(box(800, 300), fit)).toBe("800 × 300 px · 65%");
    const actual = imageLayout(box(800, 300), box(520, 600), "actual");
    expect(imageSizeLabel(box(800, 300), actual)).toBe("800 × 300 px · 100%");
    expect(imageSizeLabel(box(800, 300), null)).toBe("800 × 300 px");
  });
  it("never rounds a reduced image up to 100% or down to 0%", () => {
    expect(zoomPercent(0.996)).toBe(99);
    expect(zoomPercent(0.001)).toBe(1);
    expect(zoomPercent(1)).toBe(100);
    expect(zoomPercent(0.654)).toBe(65);
  });
});

describe("SVG size", () => {
  const b64 = (text: string) => `data:image/svg+xml;base64,${btoa(text)}`;
  it("reads a fixed width and height (unitless or px)", () => {
    expect(svgSizeInfo('<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20px">')).toEqual({ fixed: { width: 40, height: 20 }, ratio: 0.5 });
  });
  it("one side plus a viewBox gives the other side", () => {
    expect(svgSizeInfo("<svg width='200' viewBox='0 0 100 50'>").fixed).toEqual({ width: 200, height: 100 });
  });
  it("no width/height, or relative units, is no fixed size", () => {
    expect(svgSizeInfo('<svg viewBox="0 0 100 50">')).toEqual({ fixed: null, ratio: 0.5 });
    expect(svgSizeInfo('<svg width="100%" height="100%" viewBox="0,0,300,100">')).toEqual({ fixed: null, ratio: 1 / 3 });
    expect(svgSizeInfo("<svg>")).toEqual({ fixed: null, ratio: null });
  });
  it("reads base64 and percent-encoded data URIs; other images are not SVG", () => {
    expect(svgSizeFromDataUri(b64('<?xml version="1.0"?><svg width="10" height="5"></svg>'))?.fixed).toEqual({ width: 10, height: 5 });
    expect(svgSizeFromDataUri(`data:image/svg+xml,${encodeURIComponent('<svg viewBox="0 0 4 1"/>')}`)).toEqual({ fixed: null, ratio: 0.25 });
    expect(svgSizeFromDataUri("data:image/png;base64,AAAA")).toBeNull();
  });
  it("without a fixed size: panel width, viewBox ratio, no scale, no switch", () => {
    const svg = svgSizeInfo('<svg viewBox="0 0 100 50">');
    expect(imageLayout(box(300, 150), box(480, 600), "fit", svg)).toEqual({ width: 480, height: 240, scale: null, canToggle: false, zoom: "fit" });
    // Taller than the panel: smaller, same ratio.
    expect(imageLayout(box(300, 150), box(480, 100), "actual", svg)).toEqual({ width: 200, height: 100, scale: null, canToggle: false, zoom: "fit" });
    expect(imageSizeLabel(box(300, 150), null, svg)).toBe("No fixed size · fits the panel width");
  });
  it("with a fixed size: the same rules as a bitmap", () => {
    const svg = svgSizeInfo('<svg width="1000" height="100">');
    expect(imageLayout(box(1000, 100), box(500, 600), "fit", svg)).toMatchObject({ width: 500, height: 50, canToggle: true });
  });
});
