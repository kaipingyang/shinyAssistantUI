// Compact, muted YAML block for a Markdown file's front matter (see markdown-front-matter.ts).
// Rendered above the body in file previews; nothing when the document has none or it is empty.
import { memo, type FC } from "react";
import { splitFrontMatter } from "@/markdown-front-matter";
import { SyntaxHighlighter } from "./syntax-highlighter";

export const FrontMatterBlock: FC<{ text: string }> = memo(({ text }) => {
  const { frontMatter } = splitFrontMatter(text);
  if (!frontMatter || !frontMatter.trim()) return null;
  return (
    <div data-slot="aui_front_matter" aria-label="Front matter"
      className="text-muted-foreground mb-3 overflow-x-auto text-xs">
      <SyntaxHighlighter language="yaml" code={frontMatter} />
    </div>
  );
});
FrontMatterBlock.displayName = "FrontMatterBlock";
