// Fast renderer for react-syntax-highlighter (Plan 178 / OPT-004).
//
// The library's default `createElement` (15.6.1, inline-style path) rebuilds the
// list of every stylesheet selector for EACH token with `Array#includes`, i.e.
// O(K^2) per token for a ~100-key Prism theme. Measured ~10 ms per R source line
// (a 5,000-line Write card blocked the main thread for ~45 s). This renderer is
// passed through the official `renderer` prop and produces byte-identical markup,
// but caches the selector set and the computed style object per stylesheet.
import { createElement, type CSSProperties, type ReactNode } from "react";

type HastNode = {
  type: string;
  tagName?: string;
  value?: string;
  properties?: { className?: string[]; style?: CSSProperties; [key: string]: unknown };
  children?: HastNode[];
};

type Stylesheet = Record<string, CSSProperties>;
type SheetCache = { selectors: Set<string>; styles: Map<string, CSSProperties> };

const sheetCaches = new WeakMap<Stylesheet, SheetCache>();

function sheetCache(stylesheet: Stylesheet): SheetCache {
  let cache = sheetCaches.get(stylesheet);
  if (!cache) {
    const selectors = new Set<string>();
    for (const selector of Object.keys(stylesheet)) {
      for (const className of selector.split(".")) selectors.add(className);
    }
    cache = { selectors, styles: new Map() };
    sheetCaches.set(stylesheet, cache);
  }
  return cache;
}

// Same ordering as the library's powerSetPermutations (only <= 4 classes matter).
function permutations(arr: string[]): string[] {
  const n = arr.length;
  if (n <= 1) return arr;
  const out: string[] = [...arr.slice(0, Math.min(n, 4))];
  const limit = Math.min(n, 4);
  const pick = (prefix: string[], used: Set<number>, size: number) => {
    if (prefix.length === size) {
      out.push(prefix.join("."));
      return;
    }
    for (let i = 0; i < limit; i++) {
      if (used.has(i)) continue;
      used.add(i);
      pick([...prefix, arr[i]!], used, size);
      used.delete(i);
    }
  };
  for (let size = 2; size <= limit; size++) pick([], new Set(), size);
  return out;
}

function styleFor(classNames: string[], base: CSSProperties, stylesheet: Stylesheet): CSSProperties {
  const nonToken = classNames.filter((name) => name !== "token");
  let style: CSSProperties = base;
  for (const name of permutations(nonToken)) {
    style = { ...style, ...stylesheet[name] };
  }
  return style;
}

function renderNode(
  node: HastNode, stylesheet: Stylesheet, useInlineStyles: boolean, key: string,
): ReactNode {
  if (node.type === "text") return node.value;
  if (!node.tagName) return undefined;
  const properties = node.properties ?? {};
  const classNames = properties.className ?? [];
  let props: Record<string, unknown>;
  if (!useInlineStyles) {
    props = { ...properties, className: classNames.join(" ") };
  } else {
    const cache = sheetCache(stylesheet);
    const starting = classNames.includes("token") ? ["token"] : [];
    const className = properties.className &&
      starting.concat(classNames.filter((name) => !cache.selectors.has(name)));
    let style: CSSProperties;
    if (properties.style === undefined) {
      const cacheKey = classNames.join(" ");
      style = cache.styles.get(cacheKey) ?? styleFor(classNames, {}, stylesheet);
      cache.styles.set(cacheKey, style);
    } else {
      style = styleFor(classNames, { ...properties.style }, stylesheet);
    }
    props = {
      ...properties,
      className: (className && className.join(" ")) || undefined,
      style,
    };
  }
  const children = node.children ?? [];
  // The library numbers child groups per element; keys only need sibling uniqueness.
  return createElement(
    node.tagName,
    { key, ...props },
    children.map((child, index) => renderNode(child, stylesheet, useInlineStyles, `code-segment-1-${index}`)),
  );
}

export function fastPrismRenderer({
  rows, stylesheet, useInlineStyles,
}: {
  rows: HastNode[];
  stylesheet: Stylesheet;
  useInlineStyles: boolean;
}): ReactNode[] {
  return rows.map((node, index) =>
    renderNode(node, stylesheet, useInlineStyles, `code-segement${index}`));
}
