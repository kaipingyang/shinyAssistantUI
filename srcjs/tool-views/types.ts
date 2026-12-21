// Tool-card 参数区的富渲染模型(解耦:解析 = 纯数据,渲染 = dumb 组件)。
// 内建结构化参数视图；未知工具仍回落 json。
import type { PatchHunk } from "./edit-diff";

export type TodoItem = { content: string; status: string; activeForm?: string };
export type QueryField = { label: string; value: string; href?: string };
export type QuestionOptionSummary = { label: string; description?: string; preview?: string };
export type QuestionKind = "choice" | "text" | "number";
export type QuestionSummary = {
  question: string;
  header?: string;
  /** Claude Code ≥ 2.1.3xx; "choice" when omitted. */
  kind: QuestionKind;
  description?: string;
  multiSelect: boolean;
  options: QuestionOptionSummary[];
  placeholder?: string;
  min?: number;
  max?: number;
  step?: number;
  defaultValue?: number;
  unit?: string;
  answer?: string | string[];
  /** 0.5.8.9059: the user's notes and the preview they picked (input/result annotations). */
  notes?: string;
  selectedPreview?: string;
};

/** One field of the generic view: a short scalar, a long string (Markdown) or nested JSON. */
export type FieldEntry =
  | { key: string; type: "scalar"; value: string }
  | { key: string; type: "text"; value: string }
  | { key: string; type: "json"; value: string; size: string };

export type ToolView =
  | {
      kind: "diff"; oldContent: string; newContent: string; fileName?: string; startLine?: number;
      /** Claude Code's structuredPatch: real file line numbers for every hunk. */
      hunks?: PatchHunk[];
    }
  | { kind: "code"; code: string; lang: string; fileName?: string }
  | {
      kind: "table";
      text: string;
      rows: string[][];
      delimiter: "comma" | "tab";
      truncatedRows: boolean;
      truncatedColumns: boolean;
      truncatedCells: boolean;
      fileName?: string;
    }
  | {
      kind: "markdown";
      text: string;
      defaultMode: "preview" | "source";
      sourceControl: "prominent" | "subtle";
      sourceLanguage?: string;
      fileName?: string;
    }
  | { kind: "todos"; items: TodoItem[] }
  | { kind: "query"; fields: QueryField[] }
  | { kind: "questions"; title?: string; items: QuestionSummary[] }
  // 0.5.8.9012: tools without a dedicated view show their object args as fields;
  // `raw` is the pretty JSON behind the Raw toggle.
  | { kind: "fields"; entries: FieldEntry[]; raw: string }
  // SendMessage: recipient, the message as Markdown, the summary as subtitle.
  | { kind: "message"; to?: string; text?: string; subtitle?: string; entries: FieldEntry[]; raw: string }
  // TaskStop / TaskOutput / BashOutput / KillShell / Monitor: the target task.
  | { kind: "task"; taskId?: string; description?: string; command?: string; entries: FieldEntry[]; raw: string }
  // json 兜底保留原 raw/json 双态:object/array → 缩进 JSON;标量/非 JSON → 原样 pre。
  | { kind: "json"; text: string; raw: boolean };

// R / 任意 MCP 工具可经 on_tool_call 的 annotations 声明富渲染(扩展点)。
// 例:annotations$argsView = list(kind = "code", field = "code", lang = "r")
export type ArgsViewHint =
  | { kind: "code"; field?: string; lang?: string }
  | { kind: "diff"; oldField?: string; newField?: string; fileField?: string }
  | {
      kind: "markdown";
      field?: string;
      defaultMode?: "preview" | "source";
      sourceControl?: "prominent" | "subtle";
    };
