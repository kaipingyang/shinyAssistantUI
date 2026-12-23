// 纯函数 helper（无 React / DOM / localStorage 依赖），从 runtime.ts 和 AssistantUI.tsx
// 抽出以便单元测试。仅做数据变换 / 字符串处理。
import type { ThreadMessageLike } from "@assistant-ui/core";
import type { AttachmentData } from "./bridge";

// localStorage key 前缀生成
export function storageKey(inputId: string, suffix: string): string {
  return `shinyAssistantUI:${inputId}:${suffix}`;
}

export function makeThreadId(): string {
  return `t_${Date.now()}_${Math.random().toString(36).slice(2, 7)}`;
}

// 把所有未完成（result === undefined）的 tool-call part 标记为中断。
// 用于：① localStorage 历史恢复（session 已结束）；② 运行中取消/完成时清理半截卡片。
// 不假设 tool-call 一定在 content[0]——按 type 定位，兼容未来多 part 消息。
export function markStaleToolCalls(
  msgs: ThreadMessageLike[],
  resultText: string,
): { messages: ThreadMessageLike[]; changed: boolean } {
  let changed = false;
  const messages = msgs.map((m): ThreadMessageLike => {
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const content = m.content as any[];
    if (!Array.isArray(content)) return m;
    let touched = false;
    const newContent = content.map((part) => {
      if (part?.type !== "tool-call" || part.result !== undefined) return part;
      touched = true;
      const artifact = part.artifact && typeof part.artifact === "object" &&
        part.artifact.argsStreaming === true
        ? { ...part.artifact, argsStreaming: false }
        : part.artifact;
      return { ...part, artifact, result: resultText, isError: true };
    });
    if (!touched) return m;
    changed = true;
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    return { ...m, content: newContent } as any;
  });
  return { messages, changed };
}

type MessagePartLike = Exclude<ThreadMessageLike["content"], string | undefined>[number];
type ToolCallPartLike = Extract<MessagePartLike, { type: "tool-call" }> & { toolCallId: string };

function isPendingApproval(part: MessagePartLike): part is ToolCallPartLike {
  if (part.type !== "tool-call" || typeof part.toolCallId !== "string" ||
      !part.toolCallId || part.result !== undefined) return false;
  const artifact = part.artifact;
  return artifact !== null && typeof artifact === "object" &&
    "requiresApproval" in artifact && artifact.requiresApproval === true &&
    !("approvalResult" in artifact && artifact.approvalResult);
}

/**
 * Plan 202: unanswered approval requests among the last `window` messages (the
 * activity bar turns amber). Only the tail is scanned: a new request is always
 * near the end, and long histories stay cheap.
 */
export function countPendingApprovals(messages: readonly ThreadMessageLike[], window = 30): number {
  let count = 0;
  for (let i = Math.max(0, messages.length - window); i < messages.length; i++) {
    const message = messages[i];
    if (message.role !== "assistant" || !Array.isArray(message.content)) continue;
    for (const part of message.content) if (isPendingApproval(part as MessagePartLike)) count++;
  }
  return count;
}

// 0.5.9.9008: a background sub-agent's approval card (R marks it
// `backgroundApproval`). Its call lives in the sub-agent's sidechain transcript,
// which history snapshots never include, so the page keeps the card itself.
function isBackgroundApproval(part: MessagePartLike): part is ToolCallPartLike {
  if (part.type !== "tool-call" || typeof part.toolCallId !== "string" || !part.toolCallId) return false;
  const artifact = part.artifact as Record<string, unknown> | null | undefined;
  return !!artifact && typeof artifact === "object" &&
    artifact.requiresApproval === true && artifact.backgroundApproval === true;
}

/** Answered background approval cards kept per thread across snapshots (newest first). */
export const MAX_KEPT_BACKGROUND_APPROVALS = 64;

export type PendingMergeOptions = {
  /** Agent tool call ids whose background task ended: their answered cards may go. */
  endedAgentCalls?: ReadonlySet<string>;
};

export function mergePendingApprovals(
  incoming: ThreadMessageLike[],
  current: ThreadMessageLike[],
  options: PendingMergeOptions = {},
): ThreadMessageLike[] {
  let inIncoming: Set<string> | null = null;
  const incomingIds = () => {
    if (inIncoming) return inIncoming;
    inIncoming = new Set<string>();
    for (const message of incoming) {
      if (message.role !== "assistant" || !Array.isArray(message.content)) continue;
      for (const part of message.content) {
        if (part.type === "tool-call" && typeof part.toolCallId === "string") inIncoming.add(part.toolCallId);
      }
    }
    return inIncoming;
  };
  // Unanswered cards always stay; answered background cards stay until the
  // snapshot has them, their agent ended, or the newest-first cap is reached.
  const pending = new Map<string, ToolCallPartLike>();
  let background = 0;
  for (let i = current.length - 1; i >= 0; i--) {
    const message = current[i];
    if (message.role !== "assistant" || !Array.isArray(message.content)) continue;
    for (const part of message.content) {
      if (isPendingApproval(part)) {
        pending.set(part.toolCallId, part);
      } else if (isBackgroundApproval(part) && !incomingIds().has(part.toolCallId)) {
        const parent = (part.artifact as Record<string, unknown>).parentToolCallId;
        if (typeof parent === "string" && options.endedAgentCalls?.has(parent)) continue;
        if (background >= MAX_KEPT_BACKGROUND_APPROVALS) continue;
        background++;
        pending.set(part.toolCallId, part);
      }
    }
  }
  if (!pending.size) return incoming;
  const merged = incoming.map((message): ThreadMessageLike => {
    if (message.role !== "assistant" || !Array.isArray(message.content)) return message;
    let changed = false;
    const content = message.content.map((part) => {
      if (part.type !== "tool-call" || typeof part.toolCallId !== "string") return part;
      const approval = pending.get(part.toolCallId);
      if (!approval) return part;
      pending.delete(part.toolCallId);
      changed = true;
      return approval;
    });
    return changed ? { ...message, content } : message;
  });
  if (!pending.size) return merged;
  // Kept cards the snapshot lacks go back where they were: after the nearest
  // earlier message the result still has (0.5.9.9008; they used to move to the
  // end on every snapshot, so the list jumped). No such message: at the end.
  const position = new Map<string, number>();
  merged.forEach((message, index) => { if (typeof message.id === "string") position.set(message.id, index); });
  const after = new Map<number, ThreadMessageLike[]>();
  let anchor = -1;
  for (const message of current) {
    if (typeof message.id === "string" && position.has(message.id)) {
      anchor = position.get(message.id)!;
    }
    if (message.role !== "assistant" || !Array.isArray(message.content)) continue;
    const content = message.content.filter((part): part is ToolCallPartLike =>
      part.type === "tool-call" && typeof part.toolCallId === "string" && pending.has(part.toolCallId));
    if (!content.length) continue;
    for (const part of content) pending.delete(part.toolCallId);
    const index = message.id ? position.get(message.id) ?? -1 : -1;
    if (index >= 0 && merged[index].role === "assistant") {
      const target = merged[index];
      const previous = typeof target.content === "string"
        ? [{ type: "text" as const, text: target.content }] : target.content;
      merged[index] = { ...target, role: "assistant", content: [...previous, ...content] };
      continue;
    }
    // The same object when nothing changed: the row does not re-render.
    const kept: ThreadMessageLike = content.length === message.content.length && message.id
      ? message
      : { ...message, id: message.id ?? `tool-${content[0].toolCallId}`, content };
    const slot = anchor >= 0 ? anchor : merged.length;
    const group = after.get(slot);
    if (group) group.push(kept); else after.set(slot, [kept]);
  }
  if (!after.size) return merged;
  const result: ThreadMessageLike[] = [];
  for (let i = 0; i < merged.length; i++) {
    result.push(merged[i]);
    const group = after.get(i);
    if (group) result.push(...group);
  }
  const tail = after.get(merged.length);
  if (tail) result.push(...tail);
  return result;
}

// OPT-021 (Plan 184): an authoritative history replacement often repeats messages the
// browser already shows (reload restore, reopening a session). Reusing the existing
// object for a message whose serialized form is identical keeps the runtime's converted
// message, so mounted rows do not re-render (markdown parse + Prism for every row).
// Any difference (content, result, role, key order) keeps the incoming object.
export function reuseUnchangedMessages(
  incoming: ThreadMessageLike[],
  current: ThreadMessageLike[],
): ThreadMessageLike[] {
  if (!incoming.length || !current.length) return incoming;
  const byId = new Map<string, ThreadMessageLike>();
  for (const message of current) if (typeof message.id === "string") byId.set(message.id, message);
  let reused = false;
  const result = incoming.map((message) => {
    const previous = typeof message.id === "string" ? byId.get(message.id) : undefined;
    if (!previous || previous === message || previous.role !== message.role) return message;
    try {
      if (JSON.stringify(previous) !== JSON.stringify(message)) return message;
    } catch {
      return message;
    }
    reused = true;
    return previous;
  });
  return reused ? result : incoming;
}

export function mergePendingUiMessages(
  incoming: ThreadMessageLike[],
  current: ThreadMessageLike[],
  pendingActionAckIds: ReadonlySet<string>,
  options: PendingMergeOptions = {},
): ThreadMessageLike[] {
  const merged = mergePendingApprovals(incoming, current, options);
  if (!pendingActionAckIds.size) return merged;
  const seen = new Set(merged.map((message) => message.id));
  const acknowledgements = current.filter((message) => {
    if (message.role !== "assistant" || !message.id ||
        !pendingActionAckIds.has(message.id) || seen.has(message.id)) return false;
    seen.add(message.id);
    return true;
  });
  return acknowledgements.length ? [...merged, ...acknowledgements] : merged;
}

export function markToolApprovalSubmitted(
  messages: ThreadMessageLike[],
  toolCallId: string,
  approved: boolean,
): ThreadMessageLike[] {
  let changed = false;
  const updated = messages.map((message): ThreadMessageLike => {
    if (message.role !== "assistant" || !Array.isArray(message.content)) return message;
    let touched = false;
    const content = message.content.map((part) => {
      if (part.type !== "tool-call" || part.toolCallId !== toolCallId ||
          !isPendingApproval(part)) return part;
      touched = changed = true;
      const artifact = part.artifact && typeof part.artifact === "object" ? part.artifact : {};
      return { ...part, artifact: { ...artifact, approvalResult: approved ? "approved" : "denied" } };
    });
    return touched ? { ...message, content } : message;
  });
  return changed ? updated : messages;
}

// 落盘前剥离附件里的大体积 base64 data（image/file），只保留元信息。
// 原因：一张几 MB 的图片 base64 会撑爆 localStorage 配额（通常 5-10MB），
// 触发 QuotaExceededError → 整个 thread 历史无法落盘 → 刷新丢失。
// 内存态（当前会话显示 + 发往 R 的 attachmentData）仍持完整 data，仅持久化精简。
export function stripAttachmentData(msgs: ThreadMessageLike[]): ThreadMessageLike[] {
  return msgs.map((m) => {
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const att = (m as any).attachments;
    if (!Array.isArray(att) || att.length === 0) return m;
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const slimmed = att.map((a: any) => {
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
      const content = Array.isArray(a.content)
        // eslint-disable-next-line @typescript-eslint/no-explicit-any
        ? a.content.map((p: any) =>
            p?.type === "image" ? { ...p, image: "" }
            : p?.type === "file" ? { ...p, data: "" }
            : p,
          )
        : a.content;
      return { ...a, file: undefined, content };
    });
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    return { ...m, attachments: slimmed } as any;
  });
}

// 从 AppendMessage 提取附件：返回发往 R 的结构化 attachmentData + 存入消息的 storedAttachments
// （strip 掉无法 JSON 序列化的 File 对象）。onNew / onEdit 共用，避免逻辑重复。
export function extractAttachments(msg: unknown): {
  attachmentData: AttachmentData[];
  storedAttachments: unknown[];
} {
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  const rawAttachments: any[] = (msg as any)?.attachments ?? [];
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  const attachmentData: AttachmentData[] = rawAttachments.map((att: any) => {
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const content: any[] = att.content ?? [];
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const imgPart  = content.find((p: any) => p.type === "image");
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const textPart = content.find((p: any) => p.type === "text");
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const filePart = content.find((p: any) => p.type === "file");
    if (imgPart)  return { type: "image", name: att.name, data: imgPart.image, contentType: att.contentType };
    if (textPart) return { type: "text",  name: att.name, data: textPart.text, contentType: att.contentType };
    if (filePart) return { type: "file",  name: att.name, data: filePart.data, contentType: att.contentType ?? filePart.mimeType };
    return { type: att.type ?? "file", name: att.name, data: "", contentType: att.contentType };
  });
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  const storedAttachments = rawAttachments.map((att: any) => ({ ...att, file: undefined }));
  return { attachmentData, storedAttachments };
}

// 把 /commandName 展开为 cmd.prompt（chip directiveText 是 "/name"，R 需要实际 prompt）。
// 按 name 长度降序处理 + 词边界匹配，避免 "/test2" 被 "/test" 命中（前缀冲突）。
export function expandSlashCommands(
  text: string,
  commands: { name: string; prompt: string }[],
): string {
  let out = text;
  const sorted = [...commands].sort((a, b) => b.name.length - a.name.length);
  for (const cmd of sorted) {
    // 词边界：/name 后必须是字符串末尾或非单词字符（空格/标点），不匹配 /name2
    const escaped = cmd.name.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    const re = new RegExp(`/${escaped}(?![\\w-])`, "g");
    out = out.replace(re, () => cmd.prompt);
  }
  return out;
}

// 仅允许安全 scheme 的 URL，阻断 javascript:/data:/vbscript: 等 XSS 向量。
// 工具结果 markdown 可能来自不可信源（如抓取的网页内容），必须过滤。


export interface SlashActionLike {
  id: string;
  command?: string;
  label?: string;
  section?: string;
  description?: string;
}

export interface SlashCommandLike {
  name: string;
  description?: string;
  prompt: string;
  category?: string;
  source?: string;
  kind?: string;
  argumentHint?: string;
}

// Local actions are deterministic controls, not prompts. Only intercept an exact,
// standalone command so `/compact focus on tests` can still reach Claude Code,
// which owns argument parsing for built-in commands.
export function matchSlashAction(
  text: string,
  actions: SlashActionLike[],
): SlashActionLike | undefined {
  const match = text.trim().match(/^\/([^\s]+)$/);
  if (!match) return undefined;
  const command = match[1].toLowerCase();
  return actions.find((action) =>
    (action.command ?? action.id).toLowerCase() === command,
  );
}

// Configured commands (including locally discovered skills) retain their source
// metadata. Live Agent SDK commands fill the remaining names, while deterministic
// local actions win collisions such as /compact and /context.
export function mergeSlashCommands(
  configured: SlashCommandLike[],
  serverCommands: Array<{ name: string; description?: string }>,
  actions: SlashActionLike[],
): SlashCommandLike[] {
  const blocked = new Set(actions.map((action) =>
    (action.command ?? action.id).toLowerCase(),
  ));
  const dedupedConfigured: SlashCommandLike[] = [];
  const seen = new Set<string>();
  for (const command of configured) {
    const name = command.name.toLowerCase();
    if (!name || blocked.has(name) || seen.has(name)) continue;
    seen.add(name);
    // R sends the frontmatter hint as `argument_hint`; normalize to argumentHint.
    dedupedConfigured.push({
      ...command,
      argumentHint:
        command.argumentHint ?? (command as { argument_hint?: string }).argument_hint,
    });
  }
  const live = serverCommands
    .filter((command) => {
      const name = command.name.toLowerCase();
      if (!name || seen.has(name) || blocked.has(name)) return false;
      seen.add(name);
      return true;
    })
    .map((command) => ({
      name: command.name,
      description: command.description,
      prompt: `/${command.name}`,
      category: "Claude Code",
      argumentHint:
        (command as { argumentHint?: string }).argumentHint ??
        (command as { argument_hint?: string }).argument_hint,
    }));
  return [...dedupedConfigured, ...live];
}
export function safeUrl(url: string): string | null {
  const trimmed = url.trim();
  // 相对路径 / 锚点 / 协议相对：安全
  if (/^(\/|\.{0,2}\/|#|\?)/.test(trimmed)) return trimmed;
  // 绝对 URL：仅白名单 scheme
  if (/^(https?:|mailto:|tel:)/i.test(trimmed)) return trimmed;
  return null;
}

// 行内 `code` 是否长得像"可打开的文件引用"（addin 里点击可在 RStudio 打开）。
// 最稳妥策略：必须有已知代码/文本扩展名（避免把 1.5 / e.g / modules_metadata 之类误判），
// 允许可选 :行号；含空格/引号/括号一律不算。返回 {path,line} 或 null。
// 0.5.8.9040: images the Files tab previews (R `.file_preview_image_types`) count too;
// pdf does not (the preview has no PDF view, it would only say "binary").
const IMAGE_REF_EXT = /\.(png|jpe?g|gif|webp|svg)$/i;
export const isPreviewImagePath = (path: string): boolean => IMAGE_REF_EXT.test(path);
const FILE_REF_EXT =
  /\.(png|jpe?g|gif|webp|svg|R|r|Rmd|rmd|qmd|Rnw|py|pyi|js|jsx|ts|tsx|mjs|cjs|json|ya?ml|toml|ini|cfg|xml|csv|tsv|sql|sh|bash|zsh|md|markdown|txt|c|h|cc|cpp|hpp|hxx|java|kt|go|rs|rb|php|cs|swift|css|scss|sass|less|html?|vue|svelte|lua|pl|jl|dart|scala|clj)$/i;
export function parseFileRef(raw: string): { path: string; line?: number } | null {
  if (!raw) return null;
  const text = raw.trim();
  if (text.length === 0 || text.length > 200) return null;
  const m = text.match(/^([^\s`'"()<>]+?)(?::(\d+))?$/);
  if (!m) return null;
  const path = m[1]!;
  if (!FILE_REF_EXT.test(path)) return null;   // 必须有已知扩展名
  const line = m[2] ? Number(m[2]) : undefined;
  return line !== undefined ? { path, line } : { path };
}

// 0.5.8.9046: a folder candidate in inline code. Either it ends with "/" (`R/`,
// `~/runs/old/`), or it is absolute / `~/` and its last segment has no extension
// (`/tmp/build`, `~/.config`). Relative paths need the trailing "/" so prose such as
// `and/or` stays plain. Globs, variables, URLs, `//` and bare roots are refused;
// only R confirms the folder exists.
export function parseDirRef(raw: string): { path: string } | null {
  if (!raw) return null;
  const path = raw.trim();
  if (path.length < 2 || path.length > 200) return null;
  if (/[\s`'"()<>*?[\]{}$|;&,=:\\]/.test(path) || path.includes("//")) return null;
  if (!path.includes("/") || /^\.{1,2}\/$/.test(path)) return null;
  if (path.split("/").some((part) => part === "..")) return null;
  if (path.endsWith("/")) return { path };
  if (!path.startsWith("/") && !path.startsWith("~/")) return null;
  const base = path.slice(path.lastIndexOf("/") + 1);
  // A dot past the first character is an extension (`a.R`, `x.tar.gz`); `.config` is a name.
  if (!base || base.slice(1).includes(".")) return null;
  return { path };
}


// 裸文件名优先解析到当前线程里最近一次工具调用的完整路径。
// Claude 的 Read/Edit/Write 等 tool-call 会携带 args.file_path/path；倒序查找能把
// prose 中的 `dm.R` 精确映射到它刚操作的 subfolder/dm.R，而无需扫描文件系统。
export function resolveToolFileReference(
  path: string,
  messages: readonly unknown[],
): string {
  if (!path || /[\\/]/.test(path) || /^[A-Za-z]:/.test(path)) return path;

  for (let mi = messages.length - 1; mi >= 0; mi -= 1) {
    const message = messages[mi] as { content?: unknown } | undefined;
    if (!Array.isArray(message?.content)) continue;
    for (let pi = message.content.length - 1; pi >= 0; pi -= 1) {
      const part = message.content[pi] as { type?: unknown; args?: unknown } | undefined;
      if (part?.type !== "tool-call" || !part.args || typeof part.args !== "object") continue;
      const args = part.args as Record<string, unknown>;
      const candidate =
        typeof args.file_path === "string" && args.file_path
          ? args.file_path
          : typeof args.path === "string" && args.path
            ? args.path
            : undefined;
      if (!candidate) continue;
      const candidateBase = candidate.replace(/[\\/]+$/, "").split(/[\\/]/).pop();
      if (candidateBase === path) return candidate;
    }
  }
  return path;
}


// 流式 markdown 表格补全：补上缺失的 separator 行，使流式中途的表格也能渲染。
export function preprocessStreamingMarkdown(text: string): string {
  // 快速短路：每个流式 token 都会调用本函数，绝大多数 markdown 不含表格。
  // 无 "|" 时直接返回（O(n) 单次扫描），避免对长回复每 token 做 split+遍历的 O(n²)。
  if (text.indexOf("|") === -1) return text;

  const lines = text.split("\n");
  let tableStart = -1;
  let hasSep = false;
  for (let i = 0; i <= lines.length; i++) {
    const line = i < lines.length ? lines[i].trim() : "";
    // 至少 "|x|" 形态（长度 > 2）才算表格行，排除单字符 "|" 或 "||" 误判
    const isTableRow = line.length > 2 && line.startsWith("|") && line.endsWith("|");
    const isSep = isTableRow && /^\|[\s|:_-]+\|$/.test(line);
    if (isTableRow) {
      if (tableStart === -1) { tableStart = i; hasSep = false; }
      if (isSep) hasSep = true;
    } else {
      if (tableStart !== -1 && !hasSep) {
        const cols = lines[tableStart].split("|").filter(s => s.trim()).length;
        if (cols > 0) {
          lines.splice(tableStart + 1, 0, "|" + Array(cols).fill(" --- ").join("|") + "|");
          i++;
        }
      }
      tableStart = -1; hasSep = false;
    }
  }
  return lines.join("\n");
}

// 从光标位置向后扫描，遇到空白停止，找到 "/" 即返回触发位置（与库内 detectTrigger 逻辑一致）
export function detectSlashTrigger(text: string, cursorPos: number): { query: string; offset: number } | null {
  const upToCursor = text.slice(0, cursorPos);
  for (let i = upToCursor.length - 1; i >= 0; i--) {
    const ch = upToCursor[i];
    if (/\s/.test(ch)) return null;
    if (ch === "/" && (i === 0 || /\s/.test(upToCursor[i - 1]))) {
      return { query: upToCursor.slice(i + 1), offset: i };
    }
  }
  return null;
}

// 与 detectSlashTrigger 同理,检测光标前的 @mention 触发词(行首或空白后的 @)。
export function detectMentionTrigger(text: string, cursorPos: number): { query: string; offset: number } | null {
  const upToCursor = text.slice(0, cursorPos);
  for (let i = upToCursor.length - 1; i >= 0; i--) {
    const ch = upToCursor[i];
    if (/\s/.test(ch)) return null;
    if (ch === "@" && (i === 0 || /\s/.test(upToCursor[i - 1]))) {
      return { query: upToCursor.slice(i + 1), offset: i };
    }
  }
  return null;
}

// 监听 el 从 DOM 被移除（modal 反复开关、renderUI/removeUI、navset 切换），触发 onRemove。
// 监听 el.parentNode 的 childList（非 body 全子树）——只关心 el 是否被移除，避免 widget
// 自身流式渲染的高频 DOM 变动持续自触发回调。返回 disconnect 函数。
// el 无父节点或环境无 MutationObserver 时返回 no-op disconnect。
export function createRemovalWatcher(el: Element, onRemove: () => void): () => void {
  if (typeof MutationObserver === "undefined") return () => {};
  const parent = el.parentNode;
  if (!parent) return () => {};
  const observer = new MutationObserver(() => {
    if (!el.isConnected) onRemove();
  });
  observer.observe(parent, { childList: true });
  return () => observer.disconnect();
}

// 计算编辑消息后的新消息数组：截断到 parentId（含）之后，再追加编辑后的 user 消息。
// - parentId === null：从头截断（编辑首条消息）
// 编辑必须是原子性的：parentId 找不到（陈旧 id / 切线程竞态）时返回
// applied=false，调用方必须放弃本次后端 run，避免把编辑静默变成尾部新消息。
export function applyEdit(
  threadMsgs: ThreadMessageLike[],
  parentId: string | null,
  newUserMessage: ThreadMessageLike,
): { messages: ThreadMessageLike[]; applied: boolean } {
  let cutIdx: number;
  if (parentId === null) {
    cutIdx = 0;
  } else {
    const idx = threadMsgs.findIndex((m) => m.id === parentId);
    if (idx < 0) return { messages: threadMsgs, applied: false };
    cutIdx = idx + 1;
  }
  return {
    messages: [...threadMsgs.slice(0, cutIdx), newUserMessage],
    applied: true,
  };
}


// ── Sub-agent 层级：从 parentToolCallId 链计算嵌套深度（D2）──────────────────
// parentMap: toolCallId → parentToolCallId（undefined/null 表示顶层）。
// 返回该 toolCallId 的嵌套深度（顶层 = 0）。
// - 带环检测（parent 链意外成环时封顶，不死循环）。
// - 链上出现未知 parent（尚未注册，如子卡片先于父渲染）时按当前累计深度返回，
//   后续父卡片注册 + 重渲染会自动修正。
export function computeToolDepth(
  toolCallId: string,
  parentMap: Map<string, string | null | undefined>,
  maxDepth = 16,
): number {
  let depth = 0;
  let current: string | null | undefined = parentMap.get(toolCallId);
  const seen = new Set<string>([toolCallId]);
  while (current != null && depth < maxDepth) {
    if (seen.has(current)) break; // 环：停止
    seen.add(current);
    depth += 1;
    current = parentMap.get(current);
  }
  return depth;
}

// ── 工具参数美化：合法 JSON → 缩进后交语法高亮；流式半截/非 JSON → 原样(raw) ──────
export function formatToolArgs(
  argsText: string | undefined,
): { kind: "json"; text: string } | { kind: "raw"; text: string } | null {
  if (!argsText) return null;
  try {
    const parsed = JSON.parse(argsText);
    // 仅对象/数组值得 pretty；标量(如 "abc"/42)直接 raw，避免徒增引号缩进。
    if (parsed !== null && typeof parsed === "object")
      return { kind: "json", text: JSON.stringify(parsed, null, 2) };
    return { kind: "raw", text: argsText };
  } catch {
    return { kind: "raw", text: argsText };
  }
}

// ── Edit/MultiEdit 工具 → 改前/改后内容（供工具卡渲染 git 式 diff）──────────────
// Claude Code：Edit tool_input = {file_path, old_string, new_string}；
// MultiEdit = {file_path, edits:[{old_string,new_string}]}。Write 只有新内容（无旧内容）→ null，
// 不臆造 diff。缺字段（流式中 args 不全）→ null，调用方回退显示原始参数。
export function getEditDiff(
  toolName: string | undefined,
  args: unknown,
): { oldContent: string; newContent: string; fileName?: string } | null {
  const a = (args ?? {}) as Record<string, unknown>;
  const fileName =
    typeof a.file_path === "string" && a.file_path ? a.file_path
    : typeof a.path === "string" && a.path ? a.path
    : undefined;
  if (toolName === "Edit") {
    const o = a.old_string, n = a.new_string;
    if (typeof o === "string" && typeof n === "string")
      return { oldContent: o, newContent: n, fileName };
    return null;
  }
  if (toolName === "MultiEdit") {
    const edits = Array.isArray(a.edits) ? a.edits : null;
    if (!edits || edits.length === 0) return null;
    const olds: string[] = [];
    const news: string[] = [];
    for (const e of edits) {
      const eo = (e as Record<string, unknown>)?.old_string;
      const en = (e as Record<string, unknown>)?.new_string;
      if (typeof eo !== "string" || typeof en !== "string") return null;
      olds.push(eo);
      news.push(en);
    }
    return { oldContent: olds.join("\n"), newContent: news.join("\n"), fileName };
  }
  return null;
}

// ── Theme customization（Tailwind v4 token 注入）─────────────────────────────
// 把 R 端 theme 对象（token → 任意 CSS 颜色）转成 [cssVar, value] 对,注入到 widget
// 根元素 inline style,覆盖 globals.css 的 :root token。token 名下划线转连字符,加
// `--` 前缀(primary_foreground → --primary-foreground;radius → --radius),对应
// globals.css 里 @theme inline 映射的 --primary/--background/... 变量。
export function themeToCssVars(
  theme: Record<string, unknown> | null | undefined,
): Array<[string, string]> {
  if (!theme || typeof theme !== "object") return [];
  const out: Array<[string, string]> = [];
  for (const [key, value] of Object.entries(theme)) {
    if (value == null || value === "") continue;
    const cssVar = `--${String(key).replace(/_/g, "-")}`;
    out.push([cssVar, String(value)]);
  }
  return out;
}

// ── Colour scheme (OPT-018, Plan 186) ─────────────────────────────────────────
// The built-in dark palette is incomplete (composer and tool results become
// unreadable), so dark is temporarily disabled: every `dark_mode` value — FALSE,
// TRUE and "auto" — and every system preference renders the light scheme. Keep
// the signature so a proper dark theme can be re-enabled here in one place.
export type WidgetColorScheme = "light" | "dark";
export function resolveColorScheme(
  _darkMode: unknown,
  _systemPrefersDark: boolean,
): WidgetColorScheme {
  return "light";
}

// ── Agent label (OPT-019, Plan 186) ───────────────────────────────────────────
// User-facing strings name the agent through the backend's
// `ui_capabilities.agent_label` ("Claude", "Kiro"). Widgets whose handler does not
// name itself keep the historical "Claude" wording.
export function resolveAgentLabel(config: Record<string, unknown> | null | undefined): string {
  const caps = config?.ui_capabilities as Record<string, unknown> | undefined;
  const label = caps?.agent_label;
  if (typeof label === "string" && label.trim()) return label.trim();
  return "Claude";
}

// ── 消息时间戳:从消息 id 尾部的 epoch ms 解析并格式化为 HH:MM ────────────────
// 用户/assistant 消息 id 形如 `user-<ms>` / `assistant-<ms>`(含 Date.now())。
// 解析不到(如 R 提供的历史 session id 不含时间戳)返回 null,不显示。
export function formatMessageTime(id: string | null | undefined): string | null {
  if (!id) return null;
  const m = /-(\d{10,})$/.exec(id);
  if (!m) return null;
  const ms = Number(m[1]);
  if (!Number.isFinite(ms)) return null;
  const d = new Date(ms);
  if (isNaN(d.getTime())) return null;
  const hh = String(d.getHours()).padStart(2, "0");
  const mm = String(d.getMinutes()).padStart(2, "0");
  return `${hh}:${mm}`;
}


export type WorkspaceMentionItem = {
  kind: "file" | "folder";
  path: string;
  label?: string;
  insertText?: string;
};

function isSubsequence(needle: string, haystack: string): boolean {
  if (!needle) return true;
  let at = 0;
  for (const char of haystack) {
    if (char === needle[at]) at += 1;
    if (at === needle.length) return true;
  }
  return false;
}

/** Deterministic file/folder fuzzy ranking shared by tests and mention UI. */
export function rankMentionItems(
  items: WorkspaceMentionItem[],
  query: string,
  limit = 50,
): WorkspaceMentionItem[] {
  const q = query.trim().toLowerCase().replace(/#l\d+(?:-l?\d*)?$/i, "");
  return items
    .map((item) => {
      const path = item.path.toLowerCase();
      const base = item.path.replace(/\/$/, "").split("/").pop()?.toLowerCase() ?? path;
      const score = !q ? 0
        : base.startsWith(q) ? 0
        : base.includes(q) ? 1
        : path.startsWith(q) ? 2
        : path.includes(q) ? 3
        : isSubsequence(q, base) ? 4
        : isSubsequence(q, path) ? 5
        : Number.POSITIVE_INFINITY;
      return { item, score, depth: (item.path.match(/\//g) ?? []).length };
    })
    .filter((entry) => Number.isFinite(entry.score))
    .sort((a, b) =>
      a.score - b.score ||
      a.depth - b.depth ||
      Number(a.item.kind === "file") - Number(b.item.kind === "file") ||
      a.item.path.length - b.item.path.length ||
      a.item.path.localeCompare(b.item.path),
    )
    .slice(0, Math.max(1, limit))
    .map((entry) => entry.item);
}

/** Format a literal Claude Code file/folder mention without reading file content. */
export function mentionInsertText(
  item: WorkspaceMentionItem,
  lines?: { startLine?: number; endLine?: number },
): string {
  const escaped = item.path.replace(/"/g, '\\"');
  const base = /\s/.test(item.path) ? `@"${escaped}"` : `@${item.path}`;
  if (item.kind === "folder" || !lines?.startLine) return base;
  const start = Math.max(1, Math.trunc(lines.startLine));
  const end = lines.endLine ? Math.max(start, Math.trunc(lines.endLine)) : start;
  return `${base}#L${start}${end === start ? "" : `-L${end}`}`;
}

export function toolHistoryDefaultOpen(
  options: { defaultOpen?: boolean } | undefined,
  requiresAction: boolean,
): boolean {
  if (typeof options?.defaultOpen === "boolean") return options.defaultOpen;
  return requiresAction;
}


// 工具卡标题里的参数摘要:优先取有意义的主字段(文件名走 basename),跳过布尔/数字,
// 回退到第一个非空字符串值。修复 `Edit(false)`(旧逻辑盲取 Object.values()[0])。
function clipSummary(s: string): string {
  const t = s.replace(/\s+/g, " ").trim();
  return t.length > 50 ? t.slice(0, 50) + "\u2026" : t;
}
export function toolCallSummary(
  toolName: string | undefined,
  args: unknown,
): string | undefined {
  if (args == null || typeof args !== "object") return undefined;
  const a = args as Record<string, unknown>;
  const str = (v: unknown): string | undefined =>
    typeof v === "string" && v.trim() ? v : undefined;
  // 0.5.8.9012: SendMessage names its recipient, not the message text.
  if (toolName === "SendMessage") {
    const to = str(a.to) ?? str(a.recipient);
    if (to) return clipSummary(`→ ${to}`);
  }
  const basename = (p: string) => p.replace(/[\\/]+$/, "").split(/[\\/]/).pop() || p;

  const file = str(a.file_path) ?? str(a.notebook_path) ?? str(a.path);
  if (file) return clipSummary(basename(file));

  const primary =
    str(a.command) ?? str(a.pattern) ?? str(a.query) ?? str(a.url) ?? str(a.code);
  if (primary) return clipSummary(primary);

  for (const v of Object.values(a)) {
    const s = str(v);
    if (s) return clipSummary(s);
  }
  return undefined;
}
