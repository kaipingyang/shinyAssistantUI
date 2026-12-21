// 0.5.8.9034: a Bash tool result as command output. Pure, no React.
//
// Three shapes reach the card:
// - live: the CLI's structured `tool_use_result` ({stdout, stderr, interrupted,
//   isImage, ...}), slimmed by R (`.claude_bash_tool_result()`);
// - history: the ToolResultBlock text the transcript keeps (stdout and stderr
//   already merged by the CLI), or the same structured object when the
//   transcript record carries it;
// - a text-block array ([{type: "text", text}]) from other producers.
import { isPlainObject } from "./fields";

export interface BashResultView {
  stdout: string;
  stderr: string;
  interrupted: boolean;
  isImage: boolean;
  exitCode?: number;
  backgroundTaskId?: string;
}

const isBashObject = (v: unknown): v is Record<string, unknown> =>
  isPlainObject(v) && (typeof v.stdout === "string" || typeof v.stderr === "string");

function fromObject(o: Record<string, unknown>): BashResultView {
  const view: BashResultView = {
    stdout: typeof o.stdout === "string" ? o.stdout : "",
    stderr: typeof o.stderr === "string" ? o.stderr : "",
    interrupted: o.interrupted === true,
    isImage: o.isImage === true,
  };
  const code = o.exitCode ?? o.returnCode;
  if (typeof code === "number" && Number.isInteger(code)) view.exitCode = code;
  if (typeof o.backgroundTaskId === "string" && o.backgroundTaskId) view.backgroundTaskId = o.backgroundTaskId;
  return view;
}

function fromText(text: string, isError: boolean): BashResultView {
  const view: BashResultView = { stdout: text, stderr: "", interrupted: false, isImage: false };
  if (!isError) return view;
  if (text.trim() === "Interrupted") return { ...view, stdout: "", interrupted: true };
  // The CLI reports a non-zero exit as "Exit code N\n<output>" (structured
  // errors as "Error: Exit code N\n..."). Only read it on an error result.
  const m = /^(?:Error: )?Exit code (\d+)\r?\n?/.exec(text);
  if (m) {
    view.exitCode = Number(m[1]);
    view.stdout = text.slice(m[0].length);
  }
  return view;
}

/** The Bash result as output streams and tags, or null when it is not readable. */
export function parseBashResult(result: unknown, isError: boolean): BashResultView | null {
  if (isBashObject(result)) return fromObject(result);
  if (typeof result === "string") {
    const t = result.trim();
    if (t.startsWith("{") && t.endsWith("}")) {
      try {
        const parsed: unknown = JSON.parse(t);
        if (isBashObject(parsed)) return fromObject(parsed);
      } catch {
        // ordinary command output that looks like JSON
      }
    }
    return fromText(result, isError);
  }
  if (Array.isArray(result)) {
    const texts = result
      .map((b) => (isPlainObject(b) && typeof b.text === "string" ? b.text : null))
      .filter((t): t is string => t !== null);
    return texts.length ? fromText(texts.join("\n"), isError) : null;
  }
  return null;
}
