// 0.5.8.9054: image sizing in the Files tab. "fit" scales the image down (never up) so
// it fits the panel's width and visible height, keeping its aspect ratio; "actual" shows
// it at its own size and the frame around it scrolls. An SVG without a fixed width and
// height has no own size: it is drawn at the panel's width and cannot be switched.
// The page sets the image's width and height in pixels from these numbers, so the
// result does not depend on how a browser sizes flex and grid items around an img.

export type ImageZoom = "fit" | "actual";
export type Size = { width: number; height: number };
/** What the SVG source says about its size; `null` for other images. */
export type SvgSizeInfo = { fixed: Size | null; ratio: number | null };
export type ImageLayout = {
  width: number;
  height: number;
  /** Drawn size / own size; null for an SVG without a fixed size. */
  scale: number | null;
  /** Fit and 100% differ (the image is larger than the panel). */
  canToggle: boolean;
  zoom: ImageZoom;
};

const positive = (value: number) => Number.isFinite(value) && value > 0;

/** Absolute length of an SVG width/height attribute (unitless or px); null otherwise. */
function svgLength(value: string | undefined): number | null {
  if (value === undefined) return null;
  const match = /^\s*([0-9]*\.?[0-9]+(?:e[+-]?[0-9]+)?)\s*(px)?\s*$/i.exec(value);
  if (!match) return null;
  const n = Number(match[1]);
  return positive(n) ? n : null;
}

function svgAttribute(tag: string, name: string): string | undefined {
  const match = new RegExp(`\\s${name}\\s*=\\s*(?:"([^"]*)"|'([^']*)')`, "i").exec(tag);
  return match ? (match[1] ?? match[2]) : undefined;
}

/** Size information from an SVG's root tag (its source text). */
export function svgSizeInfo(source: string): SvgSizeInfo {
  const tag = /<svg\b[^>]*>/i.exec(source)?.[0] ?? "";
  const width = svgLength(svgAttribute(tag, "width"));
  const height = svgLength(svgAttribute(tag, "height"));
  const box = (svgAttribute(tag, "viewBox") ?? "").trim().split(/[\s,]+/).map(Number);
  const ratio = box.length === 4 && positive(box[2]) && positive(box[3]) ? box[3] / box[2] : null;
  if (width !== null && height !== null) return { fixed: { width, height }, ratio: height / width };
  // One side given: the other follows the viewBox, as browsers do.
  if (width !== null && ratio !== null) return { fixed: { width, height: width * ratio }, ratio };
  if (height !== null && ratio !== null) return { fixed: { width: height / ratio, height }, ratio };
  return { fixed: null, ratio };
}

/** Size information for an SVG data URI; null for other images or an unreadable URI. */
export function svgSizeFromDataUri(uri: string): SvgSizeInfo | null {
  const match = /^data:image\/svg\+xml(;[^,]*)?,(.*)$/is.exec(uri);
  if (!match) return null;
  try {
    // Only the root tag is needed; the first 4 KB of text hold it.
    const body = match[2];
    const text = /;base64/i.test(match[1] ?? "") ? atob(body.slice(0, 5464)) : decodeURIComponent(body.slice(0, 4096));
    return svgSizeInfo(text);
  } catch {
    return null;
  }
}

/**
 * The drawn size. `natural` is the img's naturalWidth/Height; `box` the room inside the
 * frame (width and visible height). Returns null until both are known.
 */
export function imageLayout(natural: Size, box: Size, zoom: ImageZoom, svg: SvgSizeInfo | null = null): ImageLayout | null {
  if (!positive(box.width) || !positive(box.height)) return null;
  if (svg && !svg.fixed) {
    // No own size: the panel's width, height from the viewBox (else the img's ratio),
    // and smaller if that is taller than the panel.
    const ratio = svg.ratio ?? (positive(natural.width) && positive(natural.height) ? natural.height / natural.width : 0.5);
    const width = Math.min(box.width, box.height / ratio);
    return { width: Math.floor(width), height: Math.floor(width * ratio), scale: null, canToggle: false, zoom: "fit" };
  }
  const own = svg?.fixed ?? natural;
  if (!positive(own.width) || !positive(own.height)) return null;
  const fit = Math.min(1, box.width / own.width, box.height / own.height);
  const canToggle = fit < 1;
  const shown: ImageZoom = canToggle ? zoom : "fit";
  const scale = shown === "actual" ? 1 : fit;
  return {
    width: shown === "actual" ? own.width : Math.max(1, Math.floor(own.width * scale)),
    height: shown === "actual" ? own.height : Math.max(1, Math.floor(own.height * scale)),
    scale, canToggle, zoom: shown,
  };
}

/** Next zoom after a click on the image or the toolbar button. */
export const toggleImageZoom = (zoom: ImageZoom, canToggle: boolean): ImageZoom =>
  canToggle && zoom === "fit" ? "actual" : "fit";

/** Whole percent; below 100 % it never rounds up to 100 (and never shows 0). */
export function zoomPercent(scale: number): number {
  if (scale >= 1) return Math.round(scale * 100);
  return Math.max(1, Math.min(99, Math.round(scale * 100)));
}

/** The size line: "800 × 300 px · 65%", or "SVG without a fixed size · fits the panel width". */
export function imageSizeLabel(natural: Size, layout: ImageLayout | null, svg: SvgSizeInfo | null = null): string {
  if (svg && !svg.fixed) return "No fixed size · fits the panel width";
  const own = svg?.fixed ?? natural;
  const base = `${Math.round(own.width)} × ${Math.round(own.height)} px`;
  return layout && layout.scale !== null ? `${base} · ${zoomPercent(layout.scale)}%` : base;
}
