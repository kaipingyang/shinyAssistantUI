// YAML front matter at the top of a Markdown document (file previews only, never chat
// messages). The first line must be exactly `---`, the block ends at the next line that is
// `---` or `...`. Without a closer, or when `---` is followed by a blank line (a thematic
// break), the text is left alone. One scan of the first lines, memoised per content.

export type FrontMatterSplit = { frontMatter: string | null; body: string };

// A block longer than this is not treated as front matter (keeps the scan bounded).
const MAX_FRONT_MATTER_LINES = 400;
const CACHE_SIZE = 16;
const cache = new Map<string, FrontMatterSplit>();

const lineEnd = (text: string, from: number): number => {
  const i = text.indexOf("\n", from);
  return i < 0 ? text.length : i;
};
const lineAt = (text: string, start: number, end: number): string =>
  text.slice(start, end > start && text[end - 1] === "\r" ? end - 1 : end);

function scan(text: string): FrontMatterSplit {
  const none = { frontMatter: null, body: text };
  let end = lineEnd(text, 0);
  if (lineAt(text, 0, end) !== "---" || end >= text.length) return none;
  const lines: string[] = [];
  for (let n = 0; n < MAX_FRONT_MATTER_LINES && end < text.length; n++) {
    const start = end + 1;
    end = lineEnd(text, start);
    const line = lineAt(text, start, end);
    if (line === "---" || line === "...") {
      return { frontMatter: lines.join("\n"), body: text.slice(Math.min(end + 1, text.length)) };
    }
    if (n === 0 && line.trim() === "") return none;
    lines.push(line);
  }
  return none;
}

export function splitFrontMatter(text: string): FrontMatterSplit {
  if (!text.startsWith("---")) return { frontMatter: null, body: text };
  const hit = cache.get(text);
  if (hit) return hit;
  const result = scan(text);
  if (cache.size >= CACHE_SIZE) cache.delete(cache.keys().next().value as string);
  cache.set(text, result);
  return result;
}

export const markdownBody = (text: string): string => splitFrontMatter(text).body;
