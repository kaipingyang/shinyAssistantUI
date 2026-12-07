"use client";

import { type ComponentProps, type FC, useMemo, useRef, useState } from "react";
import type { SyntaxHighlighterProps } from "@assistant-ui/react-markdown";
import { cva, type VariantProps } from "class-variance-authority";
import { diffLines } from "diff";

import { cn } from "@/lib/utils";
import {
  PROGRESSIVE_CHUNK_LINES,
  ProgressivePlaceholder,
  progressiveEligible,
  useMeasuredLineHeight,
  useProgressiveChunks,
  type ProgressiveOptions,
} from "./progressive-lines";

type DiffLineType = "add" | "del" | "normal";

interface ParsedLine {
  type: DiffLineType;
  content: string;
  oldLineNumber?: number;
  newLineNumber?: number;
}

interface ParsedFile {
  oldName?: string | undefined;
  newName?: string | undefined;
  lines: ParsedLine[];
  additions: number;
  deletions: number;
}

interface SplitLinePair {
  left: ParsedLine | null;
  right: ParsedLine | null;
}

// 裸 diff 兜底：` ```diff ` 块常只有 +/- 行、无 `@@`/`diff --git` 头，parse-diff 解析不了。
// 按行首归类上色；`+++`/`---`/`diff `/`@@` 头行归 normal（不计增删）。无任何 +/- → 返回 []。
function parseLooseDiff(text: string): ParsedFile[] {
  const raw = text.replace(/\n$/, "").split("\n");
  const lines: ParsedLine[] = [];
  let additions = 0;
  let deletions = 0;
  let oldLine = 1;
  let newLine = 1;
  for (const l of raw) {
    if (l.startsWith("+++") || l.startsWith("---") || l.startsWith("diff ") || l.startsWith("@@")) {
      lines.push({ type: "normal", content: l, oldLineNumber: oldLine, newLineNumber: newLine });
      continue;
    }
    const c0 = l[0];
    if (c0 === "+") {
      additions++;
      lines.push({ type: "add", content: l.slice(1), newLineNumber: newLine++ });
    } else if (c0 === "-") {
      deletions++;
      lines.push({ type: "del", content: l.slice(1), oldLineNumber: oldLine++ });
    } else {
      lines.push({
        type: "normal",
        content: c0 === " " ? l.slice(1) : l,
        oldLineNumber: oldLine++,
        newLineNumber: newLine++,
      });
    }
  }
  if (additions === 0 && deletions === 0) return [];
  return [{ oldName: undefined, newName: undefined, lines, additions, deletions }];
}

function computeDiff(
  oldContent: string,
  newContent: string,
  startLine = 1,
): { lines: ParsedLine[]; additions: number; deletions: number } {
  const changes = diffLines(oldContent, newContent);
  const lines: ParsedLine[] = [];
  let oldLine = startLine;
  let newLine = startLine;
  let additions = 0;
  let deletions = 0;

  for (const change of changes) {
    const contentLines = change.value.replace(/\n$/, "").split("\n");
    for (const content of contentLines) {
      if (change.added) {
        additions++;
        lines.push({ type: "add", content, newLineNumber: newLine++ });
      } else if (change.removed) {
        deletions++;
        lines.push({ type: "del", content, oldLineNumber: oldLine++ });
      } else {
        lines.push({
          type: "normal",
          content,
          oldLineNumber: oldLine++,
          newLineNumber: newLine++,
        });
      }
    }
  }
  return { lines, additions, deletions };
}

function pairLinesForSplit(lines: ParsedLine[]): SplitLinePair[] {
  const pairs: SplitLinePair[] = [];
  let i = 0;

  while (i < lines.length) {
    const line = lines[i]!;
    if (line.type === "normal") {
      pairs.push({ left: line, right: line });
      i++;
    } else if (line.type === "del") {
      const deletions: ParsedLine[] = [];
      while (i < lines.length && lines[i]!.type === "del") {
        deletions.push(lines[i]!);
        i++;
      }
      const additions: ParsedLine[] = [];
      while (i < lines.length && lines[i]!.type === "add") {
        additions.push(lines[i]!);
        i++;
      }
      const maxLen = Math.max(deletions.length, additions.length);
      for (let j = 0; j < maxLen; j++) {
        pairs.push({
          left: deletions[j] ?? null,
          right: additions[j] ?? null,
        });
      }
    } else {
      pairs.push({ left: null, right: line });
      i++;
    }
  }
  return pairs;
}

const diffViewerVariants = cva(
  "aui-diff-viewer overflow-hidden rounded-lg font-mono text-sm",
  {
    variants: {
      variant: {
        default: "bg-background border",
        ghost: "bg-transparent",
        muted: "border-muted-foreground/20 bg-muted border",
      },
      size: {
        sm: "text-xs",
        default: "text-sm",
        lg: "text-base",
      },
    },
    defaultVariants: {
      variant: "default",
      size: "default",
    },
  },
);

const diffLineVariants = cva("flex", {
  variants: {
    type: {
      add: "bg-[var(--diff-add-bg,_rgba(46,160,67,0.15))]",
      del: "bg-[var(--diff-del-bg,_rgba(248,81,73,0.15))]",
      normal: "",
      empty: "",
    },
  },
  defaultVariants: {
    type: "normal",
  },
});

const diffLineTextVariants = cva("", {
  variants: {
    type: {
      add: "text-[var(--diff-add-text,_#1a7f37)] dark:text-[var(--diff-add-text-dark,_#3fb950)]",
      del: "text-[var(--diff-del-text,_#cf222e)] dark:text-[var(--diff-del-text-dark,_#f85149)]",
      normal: "",
      empty: "",
    },
  },
  defaultVariants: {
    type: "normal",
  },
});

function getFileExtension(filename?: string): string {
  const ext = filename?.split(".").pop()?.toLowerCase();
  if (!ext) return "";
  return ext.toUpperCase();
}

function DiffViewerFileBadge({ filename }: { filename?: string | undefined }) {
  const ext = getFileExtension(filename);
  if (!ext) return null;

  return (
    <span
      data-slot="diff-viewer-file-badge"
      className="bg-background inline-flex size-5 shrink-0 items-end justify-end rounded-sm border text-[8px] leading-none font-bold"
    >
      <span className="p-0.5">{ext}</span>
    </span>
  );
}

function DiffViewerStats({
  additions,
  deletions,
}: {
  additions: number;
  deletions: number;
}) {
  return (
    <span data-slot="diff-viewer-stats" className="flex gap-2 text-xs">
      <span className="text-green-600 dark:text-green-400">+{additions}</span>
      <span className="text-red-600 dark:text-red-400">-{deletions}</span>
    </span>
  );
}

function DiffViewerFile({ className, ...props }: ComponentProps<"div">) {
  return (
    <div data-slot="diff-viewer-file" className={cn(className)} {...props} />
  );
}

function DiffViewerContent({ className, ...props }: ComponentProps<"div">) {
  return (
    <div
      data-slot="diff-viewer-content"
      className={cn("overflow-x-auto", className)}
      {...props}
    />
  );
}

interface DiffViewerHeaderProps extends ComponentProps<"div"> {
  oldName?: string | undefined;
  newName?: string | undefined;
  additions?: number;
  deletions?: number;
  showIcon?: boolean;
  showStats?: boolean;
}

function DiffViewerHeader({
  oldName,
  newName,
  additions = 0,
  deletions = 0,
  showIcon = true,
  showStats = true,
  className,
  ...props
}: DiffViewerHeaderProps) {
  if (!oldName && !newName) return null;

  const displayName = newName || oldName;

  return (
    <div
      data-slot="diff-viewer-header"
      className={cn(
        "bg-muted text-muted-foreground flex items-center gap-2 border-b px-4 py-2",
        className,
      )}
      {...props}
    >
      {showIcon && <DiffViewerFileBadge filename={displayName} />}
      <span className="flex-1">
        {oldName && newName && oldName !== newName ? (
          <>
            <span className="text-red-600 dark:text-red-400">{oldName}</span>
            {" → "}
            <span className="text-green-600 dark:text-green-400">
              {newName}
            </span>
          </>
        ) : (
          displayName
        )}
      </span>
      {showStats && (additions > 0 || deletions > 0) && (
        <DiffViewerStats additions={additions} deletions={deletions} />
      )}
    </div>
  );
}

interface DiffViewerLineProps extends ComponentProps<"div"> {
  line: ParsedLine;
  showLineNumbers?: boolean;
}

function DiffViewerLine({
  line,
  showLineNumbers = true,
  className,
  ...props
}: DiffViewerLineProps) {
  const indicator = line.type === "add" ? "+" : line.type === "del" ? "-" : " ";

  return (
    <div
      data-slot="diff-viewer-line"
      data-type={line.type}
      className={cn(diffLineVariants({ type: line.type }), className)}
      {...props}
    >
      {showLineNumbers && (
        <span
          data-slot="diff-viewer-line-number"
          className="text-muted-foreground w-12 shrink-0 px-2 text-end select-none"
        >
          {line.type === "del"
            ? line.oldLineNumber
            : line.type === "add"
              ? line.newLineNumber
              : line.oldLineNumber}
        </span>
      )}
      <span
        data-slot="diff-viewer-indicator"
        className={cn(
          "w-4 shrink-0 text-center select-none",
          diffLineTextVariants({ type: line.type }),
        )}
      >
        {indicator}
      </span>
      <span
        data-slot="diff-viewer-content"
        className={cn(
          "flex-1 break-all whitespace-pre-wrap",
          diffLineTextVariants({ type: line.type }),
        )}
      >
        {line.content}
      </span>
    </div>
  );
}

interface DiffViewerSplitLineProps extends ComponentProps<"div"> {
  pair: SplitLinePair;
  showLineNumbers?: boolean;
}

function DiffViewerSplitLine({
  pair,
  showLineNumbers = true,
  className,
  ...props
}: DiffViewerSplitLineProps) {
  const { left, right } = pair;

  return (
    <div
      data-slot="diff-viewer-split-line"
      className={cn("flex", className)}
      {...props}
    >
      <div
        data-slot="diff-viewer-split-left"
        data-type={left?.type ?? "empty"}
        className={cn(
          "flex w-1/2 border-e",
          diffLineVariants({ type: left?.type ?? "empty" }),
        )}
      >
        {showLineNumbers && (
          <span className="text-muted-foreground w-12 shrink-0 px-2 text-end select-none">
            {left?.oldLineNumber ?? ""}
          </span>
        )}
        <span
          className={cn(
            "w-4 shrink-0 text-center select-none",
            diffLineTextVariants({ type: left?.type ?? "empty" }),
          )}
        >
          {left ? (left.type === "del" ? "-" : " ") : ""}
        </span>
        <span
          className={cn(
            "flex-1 break-all whitespace-pre-wrap",
            diffLineTextVariants({ type: left?.type ?? "empty" }),
          )}
        >
          {left?.content ?? ""}
        </span>
      </div>
      <div
        data-slot="diff-viewer-split-right"
        data-type={right?.type ?? "empty"}
        className={cn(
          "flex w-1/2",
          diffLineVariants({ type: right?.type ?? "empty" }),
        )}
      >
        {showLineNumbers && (
          <span className="text-muted-foreground w-12 shrink-0 px-2 text-end select-none">
            {right?.newLineNumber ?? ""}
          </span>
        )}
        <span
          className={cn(
            "w-4 shrink-0 text-center select-none",
            diffLineTextVariants({ type: right?.type ?? "empty" }),
          )}
        >
          {right ? (right.type === "add" ? "+" : " ") : ""}
        </span>
        <span
          className={cn(
            "flex-1 break-all whitespace-pre-wrap",
            diffLineTextVariants({ type: right?.type ?? "empty" }),
          )}
        >
          {right?.content ?? ""}
        </span>
      </div>
    </div>
  );
}

export type DiffViewerProps = Partial<SyntaxHighlighterProps> &
  VariantProps<typeof diffViewerVariants> & {
    patch?: string;
    oldFile?: { content: string; name?: string };
    newFile?: { content: string; name?: string };
    viewMode?: "split" | "unified";
    showLineNumbers?: boolean;
    showIcon?: boolean;
    showStats?: boolean;
    className?: string;
    startLine?: number;
    /** Plan 178: render the first 200 lines, the rest as they scroll into view. */
    progressive?: ProgressiveOptions;
    isRunning?: boolean;
  };

function DiffViewer({
  code,
  patch,
  oldFile,
  newFile,
  viewMode = "unified",
  showLineNumbers = true,
  showIcon = true,
  showStats = true,
  variant,
  size,
  className,
  startLine = 1,
  progressive,
  isRunning = false,
}: DiffViewerProps) {
  const diffPatch = patch ?? code;

  const parsedFiles = useMemo(() => {
    if (diffPatch) {
      return parseLooseDiff(diffPatch);
    }
    if (oldFile && newFile) {
      const { lines, additions, deletions } = computeDiff(
        oldFile.content,
        newFile.content,
        startLine,
      );
      return [
        {
          oldName: oldFile.name,
          newName: newFile.name,
          lines,
          additions,
          deletions,
        },
      ];
    }
    return [];
  }, [diffPatch, oldFile, newFile, startLine]);

  // Line numbers come from the complete diff; progressive mode only slices it.
  const totalLines = parsedFiles.reduce((sum, file) => sum + file.lines.length, 0);
  const eligible = viewMode === "unified" && parsedFiles.length === 1 &&
    progressiveEligible(progressive, totalLines, isRunning);
  const totalChunks = Math.max(1, Math.ceil(totalLines / PROGRESSIVE_CHUNK_LINES));
  const { isRendered, complete, placeholderRef, showAll } = useProgressiveChunks(
    totalChunks, eligible, progressive?.memoryKey,
  );
  const contentRef = useRef<HTMLDivElement>(null);
  const lineHeight = useMeasuredLineHeight(contentRef, eligible && !complete, isRendered);
  // Fixed at mount so the DOM structure never flips between layouts.
  const [chunked] = useState(eligible);

  if (parsedFiles.length === 0) {
    return (
      <pre
        data-slot="diff-viewer"
        className={cn("bg-muted rounded-lg p-4", className)}
      >
        No diff content provided
      </pre>
    );
  }

  return (
    <div
      data-slot="diff-viewer"
      data-view-mode={viewMode}
      data-variant={variant ?? "default"}
      data-size={size ?? "default"}
      data-progressive-total={chunked ? totalLines : undefined}
      className={cn(diffViewerVariants({ variant, size }), className)}
    >
      {parsedFiles.map((file, fileIndex) => (
        <div key={fileIndex} data-slot="diff-viewer-file">
          <DiffViewerHeader
            oldName={file.oldName}
            newName={file.newName}
            additions={file.additions}
            deletions={file.deletions}
            showIcon={showIcon}
            showStats={showStats}
          />
          <div
            ref={fileIndex === 0 ? contentRef : undefined}
            data-slot="diff-viewer-content"
            className="overflow-x-auto"
          >
            {viewMode === "split"
              ? pairLinesForSplit(file.lines).map((pair, pairIndex) => (
                  <DiffViewerSplitLine
                    key={pairIndex}
                    pair={pair}
                    showLineNumbers={showLineNumbers}
                  />
                ))
              : chunked
                ? Array.from({ length: totalChunks }, (_, chunkIndex) => {
                    const start = chunkIndex * PROGRESSIVE_CHUNK_LINES;
                    const slice = file.lines.slice(start, start + PROGRESSIVE_CHUNK_LINES);
                    return isRendered(chunkIndex) ? (
                      <div key={chunkIndex} data-progressive-chunk="true" data-progressive-lines={slice.length}>
                        {slice.map((line, lineIndex) => (
                          <DiffViewerLine
                            key={start + lineIndex}
                            line={line}
                            showLineNumbers={showLineNumbers}
                          />
                        ))}
                      </div>
                    ) : (
                      <ProgressivePlaceholder
                        key={chunkIndex}
                        placeholderRef={placeholderRef}
                        index={chunkIndex}
                        firstLine={start + 1}
                        lines={slice.length}
                        totalLines={totalLines}
                        lineHeight={lineHeight}
                        onShowAll={showAll}
                      />
                    );
                  })
                : file.lines.map((line, lineIndex) => (
                    <DiffViewerLine
                      key={lineIndex}
                      line={line}
                      showLineNumbers={showLineNumbers}
                    />
                  ))}
          </div>
        </div>
      ))}
    </div>
  );
}

DiffViewer.displayName = "DiffViewer";

// markdown ` ```diff `/` ```patch ` 代码块适配器：走 componentsByLanguage 替换默认高亮器。
// ghost 变体（无边框/底色）融入外层 pre.aui-md-pre，避免双层边框。
const DiffCodeBlock: FC<SyntaxHighlighterProps> = ({ code }) => (
  <DiffViewer patch={code} viewMode="unified" variant="ghost" showLineNumbers={false} />
);
DiffCodeBlock.displayName = "DiffCodeBlock";

export type { ParsedLine, ParsedFile, SplitLinePair };

export {
  DiffViewer,
  DiffCodeBlock,
  DiffViewerFile,
  DiffViewerHeader,
  DiffViewerContent,
  DiffViewerLine,
  DiffViewerSplitLine,
  DiffViewerFileBadge,
  DiffViewerStats,
  diffViewerVariants,
  diffLineVariants,
  diffLineTextVariants,
  computeDiff,
};
