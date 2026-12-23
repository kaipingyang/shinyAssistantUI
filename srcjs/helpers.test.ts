import { describe, it, expect } from "vitest";
import type { ThreadMessageLike } from "@assistant-ui/core";
import {
  countPendingApprovals,
  storageKey, makeThreadId, markStaleToolCalls, stripAttachmentData,
  mergePendingApprovals, mergePendingUiMessages, markToolApprovalSubmitted, MAX_KEPT_BACKGROUND_APPROVALS,
  extractAttachments, expandSlashCommands, safeUrl, parseFileRef, parseDirRef, isPreviewImagePath,
  preprocessStreamingMarkdown, detectSlashTrigger, applyEdit,
  computeToolDepth, themeToCssVars, formatMessageTime, detectMentionTrigger,
  matchSlashAction, mergeSlashCommands, rankMentionItems, mentionInsertText,
  toolHistoryDefaultOpen, toolCallSummary, resolveToolFileReference, reuseUnchangedMessages,
} from "./helpers";

describe("storageKey", () => {
  it("拼接前缀", () => {
    expect(storageKey("chat", "threads")).toBe("shinyAssistantUI:chat:threads");
    expect(storageKey("c2", "msgs:t1")).toBe("shinyAssistantUI:c2:msgs:t1");
  });
});

describe("makeThreadId", () => {
  it("格式 t_<ts>_<rand>", () => {
    expect(makeThreadId()).toMatch(/^t_\d+_[a-z0-9]{1,5}$/);
  });
  it("连续两次不相等", () => {
    expect(makeThreadId()).not.toBe(makeThreadId());
  });
});

describe("expandSlashCommands", () => {
  const cmds = [
    { name: "test", prompt: "RUN TEST" },
    { name: "test2", prompt: "RUN TEST2" },
    { name: "deploy", prompt: "DO DEPLOY" },
  ];
  it("/test2 不被 /test 命中（前缀冲突 + 长度降序）", () => {
    expect(expandSlashCommands("/test2", cmds)).toBe("RUN TEST2");
  });
  it("/test 精确展开", () => {
    expect(expandSlashCommands("/test", cmds)).toBe("RUN TEST");
  });
  it("词边界：/testing 不展开", () => {
    expect(expandSlashCommands("/testing", cmds)).toBe("/testing");
  });
  it("/test 后接空格展开", () => {
    expect(expandSlashCommands("hi /test now", cmds)).toBe("hi RUN TEST now");
  });
  it("prompt 含 $1 不被替换模式解释", () => {
    expect(expandSlashCommands("/x", [{ name: "x", prompt: "cost $1.00" }])).toBe("cost $1.00");
  });
  it("空 commands 原样返回", () => {
    expect(expandSlashCommands("/test", [])).toBe("/test");
  });
  it("无匹配原样返回", () => {
    expect(expandSlashCommands("plain text", cmds)).toBe("plain text");
  });
});

describe("safeUrl", () => {
  it("拒绝 javascript:", () => {
    expect(safeUrl("javascript:alert(1)")).toBeNull();
    expect(safeUrl("  JavaScript:alert(1)")).toBeNull();
  });
  it("拒绝 data:", () => {
    expect(safeUrl("data:text/html,<script>")).toBeNull();
  });
  it("拒绝 vbscript:", () => {
    expect(safeUrl("vbscript:msgbox")).toBeNull();
  });
  it("接受 http/https", () => {
    expect(safeUrl("https://example.com")).toBe("https://example.com");
    expect(safeUrl("http://x.io")).toBe("http://x.io");
  });
  it("接受 mailto/tel", () => {
    expect(safeUrl("mailto:a@b.com")).toBe("mailto:a@b.com");
    expect(safeUrl("tel:+123")).toBe("tel:+123");
  });
  it("接受相对路径/锚点", () => {
    expect(safeUrl("/path")).toBe("/path");
    expect(safeUrl("./rel")).toBe("./rel");
    expect(safeUrl("#anchor")).toBe("#anchor");
  });
});

describe("parseFileRef", () => {
  it("recognizes relative paths and bare filenames with known extensions", () => {
    expect(parseFileRef("R/app.R")).toEqual({ path: "R/app.R" });
    expect(parseFileRef("config.R")).toEqual({ path: "config.R" });
    expect(parseFileRef("src/foo.tsx")).toEqual({ path: "src/foo.tsx" });
  });
  it("captures an optional :line suffix", () => {
    expect(parseFileRef("download_all.R:14")).toEqual({ path: "download_all.R", line: 14 });
  });
  it("rejects non-file tokens (no known extension)", () => {
    expect(parseFileRef("modules_metadata")).toBeNull();
    expect(parseFileRef("run_module_select()")).toBeNull();
    expect(parseFileRef("plyr::rbind.fill")).toBeNull();
    expect(parseFileRef("1.5")).toBeNull();
    expect(parseFileRef("e.g")).toBeNull();
  });
  it("rejects tokens with spaces/quotes/parens or over-long input", () => {
    expect(parseFileRef("a file.R")).toBeNull();
    expect(parseFileRef("'foo.R'")).toBeNull();
    expect(parseFileRef("x".repeat(201) + ".R")).toBeNull();
  });
  it("recognizes images the Files tab can preview (0.5.8.9040)", () => {
    expect(parseFileRef("docs/report/20261215_filter_right/2_right_collapsed.png"))
      .toEqual({ path: "docs/report/20261215_filter_right/2_right_collapsed.png" });
    for (const name of ["a.jpg", "a.JPEG", "a.gif", "a.webp", "a.svg"]) expect(parseFileRef(name)).toEqual({ path: name });
    expect(parseFileRef("report.pdf")).toBeNull();
    expect(isPreviewImagePath("plots/a.PNG")).toBe(true);
    expect(isPreviewImagePath("R/app.R")).toBe(false);
  });
});

describe("parseDirRef (0.5.8.9046)", () => {
  it("takes a path ending in / as a folder candidate", () => {
    expect(parseDirRef("~/pwb_runs/home_swap/old_20261215T104442Z/"))
      .toEqual({ path: "~/pwb_runs/home_swap/old_20261215T104442Z/" });
    expect(parseDirRef("R/")).toEqual({ path: "R/" });
    expect(parseDirRef("tests/testthat/")).toEqual({ path: "tests/testthat/" });
    expect(parseDirRef("/usr/lib/R/")).toEqual({ path: "/usr/lib/R/" });
    expect(parseDirRef("docs/v1.2/")).toEqual({ path: "docs/v1.2/" });
  });
  it("takes an absolute or ~/ path without an extension as a folder candidate", () => {
    expect(parseDirRef("/tmp/build")).toEqual({ path: "/tmp/build" });
    expect(parseDirRef("~/pwb_runs")).toEqual({ path: "~/pwb_runs" });
    expect(parseDirRef("~/.config")).toEqual({ path: "~/.config" });
    expect(parseDirRef("~/")).toEqual({ path: "~/" });
  });
  it("rejects numbers, abbreviations, prose and code", () => {
    for (const text of ["1.5", "e.g", "e.g.", "i.e.", "and/or", "yes/no", "input/output", "R", "foo",
      "a/b/c", "plyr::rbind.fill", "run()", "x <- 1", "a b/", "'dir/'", "\"dir/\"", "(dir/)", "<dir>/"]) {
      expect(parseDirRef(text), text).toBeNull();
    }
  });
  it("rejects files, URLs, globs, variables, bare roots and over-long input", () => {
    for (const text of ["/tmp/a.R", "~/notes.txt", "R/app.R", "R/app.R:12", "/x/y.tar.gz", "https://example.com/",
      "//server/share/", "src/*/", "~/{a,b}/", "$HOME/dir/", "/", "./", "../", "...", "//",
      "~", "/a//b/", `/${"x".repeat(200)}/`, "", "  "]) {
      expect(parseDirRef(text), text).toBeNull();
    }
  });
  it("trims surrounding space like parseFileRef", () => {
    expect(parseDirRef(" R/ ")).toEqual({ path: "R/" });
  });
});

describe("markStaleToolCalls", () => {
  it("标记 result===undefined 的 tool-call", () => {
    const msgs = [{ id: "m1", role: "assistant", content: [{ type: "tool-call", toolCallId: "t1" }] }] as any;
    const { messages, changed } = markStaleToolCalls(msgs, "Interrupted");
    expect(changed).toBe(true);
    expect(messages[0].content[0].result).toBe("Interrupted");
    expect(messages[0].content[0].isError).toBe(true);
  });
  it("清理被中断工具的argsStreaming标记", () => {
    const msgs = [{ id: "m1", role: "assistant", content: [{
      type: "tool-call",
      toolCallId: "t1",
      artifact: { parentToolCallId: null, argsStreaming: true },
    }] }] as any;
    const { messages } = markStaleToolCalls(msgs, "Interrupted");
    expect(messages[0].content[0].artifact).toEqual({
      parentToolCallId: null,
      argsStreaming: false,
    });
  });
  it("已有 result 的不动，changed=false", () => {
    const msgs = [{ id: "m1", role: "assistant", content: [{ type: "tool-call", toolCallId: "t1", result: "done" }] }] as any;
    const { changed } = markStaleToolCalls(msgs, "Interrupted");
    expect(changed).toBe(false);
  });
  it("非 tool-call part 不动", () => {
    const msgs = [{ id: "m1", role: "assistant", content: [{ type: "text", text: "hi" }] }] as any;
    const { changed } = markStaleToolCalls(msgs, "X");
    expect(changed).toBe(false);
  });
  it("多 part：只标记 tool-call", () => {
    const msgs = [{ id: "m1", role: "assistant", content: [
      { type: "text", text: "x" },
      { type: "tool-call", toolCallId: "t1" },
    ] }] as any;
    const { messages, changed } = markStaleToolCalls(msgs, "Interrupted");
    expect(changed).toBe(true);
    expect(messages[0].content[0].type).toBe("text");
    expect(messages[0].content[1].result).toBe("Interrupted");
  });
  it("content 非数组不崩", () => {
    const msgs = [{ id: "m1", role: "assistant", content: "raw" }] as any;
    expect(() => markStaleToolCalls(msgs, "X")).not.toThrow();
  });
});

describe("pending approval history merge", () => {
  const part = {
    type: "tool-call" as const, toolCallId: "pending", toolName: "Bash",
    args: {}, argsText: "{}", artifact: { requiresApproval: true },
  };
  const live: ThreadMessageLike = {
    id: "live-tool", role: "assistant",
    content: [{ type: "text", text: "obsolete live text" }, part],
  };

  it("preserves only the unanswered tool rather than replaying obsolete text", () => {
    expect(mergePendingApprovals([], [live])).toEqual([
      { ...live, content: [part] },
    ]);
  });

  it("matches the exact tool id across different canonical message ids without duplicates", () => {
    const historical: ThreadMessageLike = {
      id: "canonical-tool", role: "assistant",
      content: [{ ...part, artifact: {}, result: "Session ended" }],
    };
    expect(mergePendingApprovals([historical], [live])).toEqual([
      { ...historical, content: [part] },
    ]);
  });

  it("merges a missing pending part into an existing message id", () => {
    expect(mergePendingApprovals([
      { id: "live-tool", role: "assistant", content: "Canonical text" },
    ], [live])).toEqual([
      { id: "live-tool", role: "assistant",
        content: [{ type: "text", text: "Canonical text" }, part] },
    ]);
  });

  it("does not preserve submitted or settled approvals and leaves unknown ids untouched", () => {
    const current = [live];
    expect(markToolApprovalSubmitted(current, "other", true)).toBe(current);
    const approved = markToolApprovalSubmitted(current, "pending", true);
    expect(JSON.stringify(approved)).toContain('"approvalResult":"approved"');
    expect(JSON.stringify(current)).not.toContain("approvalResult");
    expect(mergePendingApprovals([], approved)).toEqual([]);
    expect(mergePendingApprovals([], [{
      ...live, content: [{ ...part, result: "Actual result" }],
    }])).toEqual([]);
  });
});

describe("background approval cards across snapshots (0.5.9.9008)", () => {
  const card = (id: string, extra: Record<string, unknown> = {}, result?: unknown) => ({
    id: `tool-${id}`, role: "assistant" as const,
    content: [{
      type: "tool-call" as const, toolCallId: id, toolName: "Bash", args: {}, argsText: "{}",
      artifact: { requiresApproval: true, backgroundApproval: true, parentToolCallId: "agent-1", ...extra },
      ...(result === undefined ? {} : { result }),
    }],
  }) as ThreadMessageLike;
  const text = (id: string) => ({ id, role: "assistant" as const, content: [{ type: "text" as const, text: id }] }) as ThreadMessageLike;

  it("keeps answered and finished background cards the snapshot lacks, in place", () => {
    const answered = card("a", { approvalResult: "approved" });
    const finished = card("b", {}, "done");
    const current = [text("m1"), answered, text("m2"), finished, card("c")];
    const merged = mergePendingApprovals([text("m1"), text("m2"), text("m3")], current);
    expect(merged.map((m) => m.id)).toEqual(["m1", "tool-a", "m2", "tool-b", "tool-c", "m3"]);
    // Unchanged kept rows are the same objects (no re-render).
    expect(merged[1]).toBe(answered);
    expect(merged[3]).toBe(finished);
  });

  it("drops them when the snapshot has the call or the agent ended", () => {
    const current = [text("m1"), card("a", { approvalResult: "approved" })];
    const historical = { ...card("a", {}, "ok"), id: "uuid-a" } as ThreadMessageLike;
    expect(mergePendingApprovals([text("m1"), historical], current).map((m) => m.id))
      .toEqual(["m1", "uuid-a"]);
    expect(mergePendingApprovals([text("m1")], current, { endedAgentCalls: new Set(["agent-1"]) })
      .map((m) => m.id)).toEqual(["m1"]);
    // An unanswered card stays even when its agent is reported ended.
    expect(mergePendingApprovals([text("m1")], [text("m1"), card("p")], { endedAgentCalls: new Set(["agent-1"]) })
      .map((m) => m.id)).toEqual(["m1", "tool-p"]);
  });

  it("keeps at most the newest answered cards", () => {
    const current = Array.from({ length: MAX_KEPT_BACKGROUND_APPROVALS + 5 }, (_, i) =>
      card(`x${i}`, { approvalResult: "denied" }));
    const merged = mergePendingApprovals([], current);
    expect(merged).toHaveLength(MAX_KEPT_BACKGROUND_APPROVALS);
    expect(merged[merged.length - 1].id).toBe(`tool-x${MAX_KEPT_BACKGROUND_APPROVALS + 4}`);
  });

  it("never keeps an answered foreground card", () => {
    const foreground = { ...card("f", { approvalResult: "approved" }) } as ThreadMessageLike;
    (foreground.content as { artifact: Record<string, unknown> }[])[0].artifact.backgroundApproval = undefined;
    expect(mergePendingApprovals([text("m1")], [text("m1"), foreground])).toEqual([text("m1")]);
  });
});

describe("pending UI history merge", () => {
  const acknowledgement: ThreadMessageLike = {
    id: "ack-active", role: "assistant",
    content: [{ type: "data", name: "action-progress", data: { kind: "compact", phase: "starting" } }],
    metadata: { custom: { shinyActionAck: true } },
  };
  const canonical: ThreadMessageLike = {
    id: "canonical", role: "assistant", content: [{ type: "text", text: "Canonical summary" }],
  };
  const pendingIds = new Set(["ack-active"]);

  it("retains only pending acknowledgement IDs without duplicating local action prompts", () => {
    const command: ThreadMessageLike = {
      id: "user-active", role: "user", content: [{ type: "text", text: "/compact" }],
    };
    const finished = { ...acknowledgement, id: "ack-finished" };
    expect(mergePendingUiMessages(
      [canonical], [command, acknowledgement, acknowledgement, finished], pendingIds,
    )).toEqual([canonical, acknowledgement]);
  });

  it("uses an existing canonical acknowledgement instead of duplicating or overwriting it", () => {
    const authoritative: ThreadMessageLike = {
      ...acknowledgement, content: [{ type: "text", text: "Canonical acknowledgement" }],
    };
    const incoming = [canonical, authoritative];
    expect(mergePendingUiMessages(incoming, [acknowledgement], pendingIds)).toBe(incoming);
  });

  it("does not retain unknown or already-settled acknowledgements", () => {
    const incoming = [canonical];
    expect(mergePendingUiMessages(incoming, [acknowledgement], new Set())).toBe(incoming);
    expect(mergePendingUiMessages(incoming, [acknowledgement], new Set(["ack-other"]))).toBe(incoming);
  });

  it("preserves unanswered approvals alongside pending action acknowledgements", () => {
    const approval: ThreadMessageLike = {
      id: "live-permission", role: "assistant",
      content: [{
        type: "tool-call", toolCallId: "pending", toolName: "Bash",
        args: {}, argsText: "{}", artifact: { requiresApproval: true },
      }],
    };
    expect(mergePendingUiMessages([], [approval, acknowledgement], pendingIds))
      .toEqual([approval, acknowledgement]);
  });
});

describe("stripAttachmentData", () => {
  it("清空 image.image 和 file.data，保留元信息", () => {
    const msgs = [{ id: "u1", role: "user", content: [], attachments: [
      { name: "a.png", content: [{ type: "image", image: "BIGBASE64" }] },
      { name: "b.pdf", content: [{ type: "file", data: "BIGDATA" }] },
    ] }] as any;
    const out = stripAttachmentData(msgs);
    expect(out[0].attachments[0].content[0].image).toBe("");
    expect(out[0].attachments[0].name).toBe("a.png");
    expect(out[0].attachments[1].content[0].data).toBe("");
  });
  it("无附件消息不动", () => {
    const msgs = [{ id: "m1", role: "assistant", content: [{ type: "text", text: "x" }] }] as any;
    const out = stripAttachmentData(msgs);
    expect(out[0]).toBe(msgs[0]); // 同引用
  });
  it("strip File 对象", () => {
    const msgs = [{ id: "u1", role: "user", content: [], attachments: [
      { name: "a.txt", file: { fake: true }, content: [{ type: "text", text: "keep" }] },
    ] }] as any;
    const out = stripAttachmentData(msgs);
    expect(out[0].attachments[0].file).toBeUndefined();
    expect(out[0].attachments[0].content[0].text).toBe("keep"); // text 不剥离
  });
});

describe("extractAttachments", () => {
  it("image 类提取 image 字段", () => {
    const { attachmentData } = extractAttachments({ attachments: [
      { name: "a.png", contentType: "image/png", content: [{ type: "image", image: "URL" }] },
    ] });
    expect(attachmentData[0]).toEqual({ type: "image", name: "a.png", data: "URL", contentType: "image/png" });
  });
  it("text 类提取 text 字段", () => {
    const { attachmentData } = extractAttachments({ attachments: [
      { name: "a.txt", contentType: "text/plain", content: [{ type: "text", text: "TXT" }] },
    ] });
    expect(attachmentData[0]).toEqual({ type: "text", name: "a.txt", data: "TXT", contentType: "text/plain" });
  });
  it("file 类提取 data + mimeType fallback", () => {
    const { attachmentData } = extractAttachments({ attachments: [
      { name: "a.bin", content: [{ type: "file", data: "B64", mimeType: "application/octet-stream" }] },
    ] });
    expect(attachmentData[0].type).toBe("file");
    expect(attachmentData[0].data).toBe("B64");
    expect(attachmentData[0].contentType).toBe("application/octet-stream");
  });
  it("无 attachments 返回空", () => {
    const { attachmentData, storedAttachments } = extractAttachments({});
    expect(attachmentData).toEqual([]);
    expect(storedAttachments).toEqual([]);
  });
  it("storedAttachments strip file 对象", () => {
    const { storedAttachments } = extractAttachments({ attachments: [
      { name: "a", file: { x: 1 }, content: [] },
    ] });
    expect((storedAttachments[0] as any).file).toBeUndefined();
  });
});

describe("preprocessStreamingMarkdown", () => {
  it("无 | 短路原样返回", () => {
    const t = "plain text\nno table";
    expect(preprocessStreamingMarkdown(t)).toBe(t);
  });
  it("补全缺 separator 的表格", () => {
    const out = preprocessStreamingMarkdown("| a | b |\n| 1 | 2 |");
    const lines = out.split("\n");
    expect(lines[1]).toMatch(/^\|.*---.*\|$/);
  });
  it("已有 separator 不重复补", () => {
    const t = "| a | b |\n| --- | --- |\n| 1 | 2 |";
    expect(preprocessStreamingMarkdown(t)).toBe(t);
  });
  it("单 | 不误判为表格", () => {
    const t = "value |\nmore";
    expect(preprocessStreamingMarkdown(t)).toBe(t);
  });
  it("|| 不误判", () => {
    const t = "||\nx";
    expect(preprocessStreamingMarkdown(t)).toBe(t);
  });
});

describe("detectSlashTrigger", () => {
  it("行首 /cmd 命中", () => {
    expect(detectSlashTrigger("/dep", 4)).toEqual({ query: "dep", offset: 0 });
  });
  it("空格后 /cmd 命中", () => {
    expect(detectSlashTrigger("hi /dep", 7)).toEqual({ query: "dep", offset: 3 });
  });
  it("光标前遇空白返回 null", () => {
    expect(detectSlashTrigger("/dep now", 8)).toBeNull();
  });
  it("无 / 返回 null", () => {
    expect(detectSlashTrigger("hello", 5)).toBeNull();
  });
  it("/ 前非空白（如 a/b）不命中", () => {
    expect(detectSlashTrigger("a/b", 3)).toBeNull();
  });
});

describe("applyEdit", () => {
  const mk = (id: string, role = "user") => ({ id, role, content: [] }) as any;
  const newMsg = mk("new-user");

  it("parentId=null 从头截断后追加（编辑首条）", () => {
    const msgs = [mk("u1"), mk("a1", "assistant"), mk("u2")];
    const result = applyEdit(msgs, null, newMsg);
    expect(result.applied).toBe(true);
    expect(result.messages).toEqual([newMsg]);
  });

  it("parentId 命中：截断到其后再追加", () => {
    const msgs = [mk("u1"), mk("a1", "assistant"), mk("u2"), mk("a2", "assistant")];
    const result = applyEdit(msgs, "a1", newMsg);
    expect(result.applied).toBe(true);
    expect(result.messages.map((m: any) => m.id)).toEqual(["u1", "a1", "new-user"]);
  });

  it("parentId 找不到时保持原消息并显式中止", () => {
    const msgs = [mk("u1"), mk("a1", "assistant")];
    const result = applyEdit(msgs, "ghost", newMsg);
    expect(result.applied).toBe(false);
    expect(result.messages).toBe(msgs);
  });

  it("空 thread + parentId=null：仅追加新消息", () => {
    const result = applyEdit([], null, newMsg);
    expect(result.applied).toBe(true);
    expect(result.messages).toEqual([newMsg]);
  });
});

describe("computeToolDepth", () => {
  it("顶层工具（无 parent）深度为 0", () => {
    const m = new Map<string, string | null | undefined>([["a", undefined]]);
    expect(computeToolDepth("a", m)).toBe(0);
  });

  it("parent 为 null 视为顶层", () => {
    const m = new Map<string, string | null | undefined>([["a", null]]);
    expect(computeToolDepth("a", m)).toBe(0);
  });

  it("单层嵌套深度为 1", () => {
    const m = new Map<string, string | null | undefined>([
      ["parent", undefined],
      ["child", "parent"],
    ]);
    expect(computeToolDepth("child", m)).toBe(1);
    expect(computeToolDepth("parent", m)).toBe(0);
  });

  it("多层嵌套逐级递增", () => {
    const m = new Map<string, string | null | undefined>([
      ["a", undefined],
      ["b", "a"],
      ["c", "b"],
      ["d", "c"],
    ]);
    expect(computeToolDepth("d", m)).toBe(3);
    expect(computeToolDepth("c", m)).toBe(2);
    expect(computeToolDepth("b", m)).toBe(1);
  });

  it("环引用不死循环（封顶返回）", () => {
    const m = new Map<string, string | null | undefined>([
      ["x", "y"],
      ["y", "x"],
    ]);
    // x→y→x 成环，seen 命中即停止，深度有限
    expect(computeToolDepth("x", m)).toBeLessThanOrEqual(2);
  });

  it("未知 parent（尚未注册）按当前累计深度返回", () => {
    const m = new Map<string, string | null | undefined>([
      ["child", "notyet"], // parent 尚未注册
    ]);
    // child→notyet(未知，get 返回 undefined 停止) → 深度 1
    expect(computeToolDepth("child", m)).toBe(1);
  });

  it("maxDepth 封顶防御超深链", () => {
    const m = new Map<string, string | null | undefined>();
    for (let i = 0; i < 100; i++) {
      m.set(`n${i}`, i === 0 ? undefined : `n${i - 1}`);
    }
    expect(computeToolDepth("n99", m, 16)).toBe(16);
  });
});

describe("themeToCssVars", () => {
  it("null/undefined/非对象返回空数组", () => {
    expect(themeToCssVars(null)).toEqual([]);
    expect(themeToCssVars(undefined)).toEqual([]);
  });

  it("token 加 --aui- 前缀,下划线转连字符", () => {
    const out = themeToCssVars({ primary: "217 91% 60%", primary_foreground: "0 0% 100%" });
    expect(out).toContainEqual(["--primary", "217 91% 60%"]);
    expect(out).toContainEqual(["--primary-foreground", "0 0% 100%"]);
  });

  it("radius 也走前缀映射", () => {
    expect(themeToCssVars({ radius: "0.75rem" })).toEqual([["--radius", "0.75rem"]]);
  });

  it("跳过 null/空字符串值", () => {
    const out = themeToCssVars({ primary: "1 2% 3%", accent: null, muted: "" } as Record<string, unknown>);
    expect(out).toEqual([["--primary", "1 2% 3%"]]);
  });

  it("数值转字符串", () => {
    expect(themeToCssVars({ foo: 42 } as Record<string, unknown>)).toEqual([["--foo", "42"]]);
  });
});

describe("formatMessageTime", () => {
  it("从 user-<ms> 解析出 HH:MM", () => {
    const ms = new Date(2024, 0, 1, 9, 5).getTime();
    expect(formatMessageTime(`user-${ms}`)).toBe("09:05");
  });
  it("从 assistant-<ms> 解析", () => {
    const ms = new Date(2024, 5, 1, 23, 59).getTime();
    expect(formatMessageTime(`assistant-${ms}`)).toBe("23:59");
  });
  it("无时间戳的 id 返回 null", () => {
    expect(formatMessageTime("tool-abc123")).toBeNull();
    expect(formatMessageTime("some-session-uuid")).toBeNull();
  });
  it("null/undefined 返回 null", () => {
    expect(formatMessageTime(null)).toBeNull();
    expect(formatMessageTime(undefined)).toBeNull();
  });
});

describe("detectMentionTrigger", () => {
  it("检测 @ 触发词", () => {
    expect(detectMentionTrigger("@calc", 5)).toEqual({ query: "calc", offset: 0 });
    expect(detectMentionTrigger("use @get", 8)).toEqual({ query: "get", offset: 4 });
  });
  it("无 @ 或 @ 前非空白返回 null", () => {
    expect(detectMentionTrigger("hello", 5)).toBeNull();
    expect(detectMentionTrigger("a@b", 3)).toBeNull();
  });
});


describe("matchSlashAction", () => {
  const actions = [
    { id: "compact", command: "compact", label: "Compact conversation" },
    { id: "context", command: "context", label: "Context usage" },
  ];

  it("matches only an exact standalone slash action", () => {
    expect(matchSlashAction("/compact", actions)?.id).toBe("compact");
    expect(matchSlashAction("/compact ", actions)?.id).toBe("compact");
    expect(matchSlashAction("  /context  ", actions)?.id).toBe("context");
    expect(matchSlashAction("/compact focus on tests", actions)).toBeUndefined();
    expect(matchSlashAction("prefix /compact", actions)).toBeUndefined();
    expect(matchSlashAction("/unknown", actions)).toBeUndefined();
  });
});

describe("mergeSlashCommands", () => {
  it("keeps configured skill metadata, deduplicates server entries, and lets actions win", () => {
    const merged = mergeSlashCommands(
      [
        { name: "github", description: "Personal skill", prompt: "/github", category: "Personal Skills" },
        { name: "compact", description: "Conflicting skill", prompt: "/compact", category: "Personal Skills" },
        { name: "GitHub", description: "Case duplicate", prompt: "/GitHub", category: "Project Skills" },
      ],
      [
        { name: "github", description: "Duplicate" },
        { name: "compact", description: "CLI compact" },
        { name: "doctor", description: "Bundled skill" },
      ],
      [{ id: "compact", command: "compact", label: "Compact conversation" }],
    );

    expect(merged).toEqual([
      { name: "github", description: "Personal skill", prompt: "/github", category: "Personal Skills" },
      { name: "doctor", description: "Bundled skill", prompt: "/doctor", category: "Claude Code" },
    ]);
  });
});


describe("workspace mention ranking and literals", () => {
  const items = [
    { kind: "file" as const, path: "src/components/AssistantUI.tsx" },
    { kind: "file" as const, path: "R/assistant_utils.R" },
    { kind: "folder" as const, path: "src/components/" },
  ];

  it("uses deterministic fuzzy ranking", () => {
    expect(rankMentionItems(items, "aui").map((x) => x.path)).toEqual([
      "R/assistant_utils.R", "src/components/AssistantUI.tsx",
    ]);
    expect(rankMentionItems(items, "components")[0].kind).toBe("folder");
  });

  it("inserts literal file/folder and active selection line ranges", () => {
    expect(mentionInsertText({ kind: "file", path: "R/app.R" })).toBe("@R/app.R");
    expect(mentionInsertText({ kind: "folder", path: "R/" })).toBe("@R/");
    expect(mentionInsertText({ kind: "file", path: "R/app.R" }, { startLine: 5, endLine: 10 }))
      .toBe("@R/app.R#L5-L10");
    expect(mentionInsertText({ kind: "file", path: "dir/my file.R" })).toBe('@"dir/my file.R"');
  });
});


describe("toolHistoryDefaultOpen", () => {
  it("keeps ordinary and large restored tool payloads collapsed by default", () => {
    expect(toolHistoryDefaultOpen(undefined, false)).toBe(false);
    expect(toolHistoryDefaultOpen({}, false)).toBe(false);
  });

  it("honors explicit overrides and keeps pending approvals visible", () => {
    expect(toolHistoryDefaultOpen({ defaultOpen: true }, false)).toBe(true);
    expect(toolHistoryDefaultOpen({ defaultOpen: false }, true)).toBe(false);
    expect(toolHistoryDefaultOpen(undefined, true)).toBe(true);
  });
});


describe("toolCallSummary", () => {
  it("uses file_path basename for Edit (not a leading boolean like replace_all)", () => {
    const args = { replace_all: false, file_path: "/data/x/R_dev/download_all.R",
                    old_string: "a", new_string: "b" };
    expect(toolCallSummary("Edit", args)).toBe("download_all.R");
  });
  it("uses command for Bash", () => {
    expect(toolCallSummary("Bash", { command: "ls -la" })).toBe("ls -la");
  });
  it("uses path basename for Read", () => {
    expect(toolCallSummary("Read", { path: "/a/b/config.yml" })).toBe("config.yml");
  });
  it("uses pattern/query/url when present", () => {
    expect(toolCallSummary("Grep", { pattern: "TODO", path: "src" })).toBe("src"); // path wins (file field)
    expect(toolCallSummary("WebSearch", { query: "shiny" })).toBe("shiny");
    expect(toolCallSummary("WebFetch", { url: "https://x.com" })).toBe("https://x.com");
  });
  it("falls back to first non-empty string, skipping booleans/numbers", () => {
    expect(toolCallSummary("X", { flag: false, n: 3, name: "hello" })).toBe("hello");
  });
  it("returns undefined when no string arg (only booleans)", () => {
    expect(toolCallSummary("X", { a: false, b: 1 })).toBeUndefined();
  });
  it("clips long values to 50 chars with ellipsis", () => {
    const long = "x".repeat(80);
    const out = toolCallSummary("Bash", { command: long })!;
    expect(out.length).toBe(51);
    expect(out.endsWith("\u2026")).toBe(true);
  });
});

describe("mergeSlashCommands argumentHint", () => {
  it("normalizes R's argument_hint to argumentHint on configured commands", () => {
    const merged = mergeSlashCommands(
      [{ name: "review", prompt: "/review", argument_hint: "[file]" } as never],
      [],
      [],
    );
    expect(merged[0]!.argumentHint).toBe("[file]");
  });

  it("keeps an already-camelCase argumentHint and populates it for live commands", () => {
    const merged = mergeSlashCommands(
      [{ name: "skillx", prompt: "/skillx", argumentHint: "<arg>" }],
      [{ name: "deploy", description: "d", argument_hint: "[env]" } as never],
      [],
    );
    const byName = Object.fromEntries(merged.map((c) => [c.name, c.argumentHint]));
    expect(byName["skillx"]).toBe("<arg>");
    expect(byName["deploy"]).toBe("[env]");
  });
});


describe("resolveToolFileReference", () => {
  const messages = [
    {
      role: "assistant",
      content: [
        { type: "tool-call", args: { file_path: "/project/old/dm.R" } },
        { type: "tool-call", args: { path: "C:\\project\\ae\\ae.R" } },
      ],
    },
    {
      role: "assistant",
      content: [
        { type: "tool-call", args: { file_path: "/project/latest/dm.R" } },
      ],
    },
  ];

  it("maps a bare filename to the most recent matching tool path", () => {
    expect(resolveToolFileReference("dm.R", messages)).toBe("/project/latest/dm.R");
    expect(resolveToolFileReference("ae.R", messages)).toBe("C:\\project\\ae\\ae.R");
  });

  it("does not rewrite explicit paths and falls back silently when unmatched", () => {
    expect(resolveToolFileReference("subfolder/dm.R", messages)).toBe("subfolder/dm.R");
    expect(resolveToolFileReference("vs.R", messages)).toBe("vs.R");
  });

  it("does not guess a bare filename from Bash command text", () => {
    const history = [
      { role: "assistant", content: [{ type: "text", text: "Now update `settings.json`." }] },
      { role: "assistant", content: [{
        type: "tool-call", toolName: "Bash",
        args: { command: "ls -l ~/.config/example/settings.json" },
      }] },
    ];
    expect(resolveToolFileReference("settings.json", history)).toBe("settings.json");
    expect(resolveToolFileReference("~/.config/other/settings.json", history))
      .toBe("~/.config/other/settings.json");
    expect(resolveToolFileReference("other.json", history)).toBe("other.json");
  });

  it("keeps structured tool paths authoritative and ignores non-Bash text", () => {
    const command = "cat /tmp/example/dm.R";
    const bash = { content: [{ type: "tool-call", toolName: "Bash", args: { command } }] };
    expect(resolveToolFileReference("dm.R", [...messages, bash])).toBe("/project/latest/dm.R");
    expect(resolveToolFileReference("dm.R", [bash, ...messages])).toBe("/project/latest/dm.R");
    expect(resolveToolFileReference("dm.R", [{
      content: [{ type: "tool-call", toolName: "Read",
        args: { file_path: "/project/explicit/dm.R", command } }],
    }])).toBe("/project/explicit/dm.R");
    expect(resolveToolFileReference("dm.R", [{
      content: [{ type: "text", text: command },
        { type: "tool-call", toolName: "Other", args: { command } }],
    }])).toBe("dm.R");
  });
});

// OPT-021 (Plan 184): identical history replacements keep message identity.
describe("reuseUnchangedMessages", () => {
  const msg = (id: string, text: string, role: "user" | "assistant" = "assistant") =>
    ({ id, role, content: [{ type: "text" as const, text }] });

  it("returns the current object for an identical incoming message", () => {
    const current = [msg("a", "one"), msg("b", "two")];
    const incoming = [msg("a", "one"), msg("b", "changed")];
    const result = reuseUnchangedMessages(incoming, current);
    expect(result[0]).toBe(current[0]);
    expect(result[1]).toBe(incoming[1]);
  });

  it("keeps incoming order and ids absent from the current thread", () => {
    const current = [msg("b", "two")];
    const incoming = [msg("a", "one"), msg("b", "two")];
    const result = reuseUnchangedMessages(incoming, current);
    expect(result.map((m) => m.id)).toEqual(["a", "b"]);
    expect(result[0]).toBe(incoming[0]);
    expect(result[1]).toBe(current[0]);
  });

  it("does not reuse across a role change or a tool result change", () => {
    const tool = (result?: string) => ({ id: "t", role: "assistant" as const, content: [
      { type: "tool-call" as const, toolCallId: "c", toolName: "Bash", args: {}, result },
    ] });
    expect(reuseUnchangedMessages([msg("a", "x", "user")], [msg("a", "x")])[0]?.role).toBe("user");
    const current = [tool(undefined)];
    const incoming = [tool("done")];
    expect(reuseUnchangedMessages(incoming, current)[0]).toBe(incoming[0]);
  });

  it("returns the incoming array itself when nothing is reused", () => {
    const incoming = [msg("a", "one")];
    expect(reuseUnchangedMessages(incoming, [])).toBe(incoming);
    expect(reuseUnchangedMessages(incoming, [msg("a", "two")])).toBe(incoming);
  });
});

describe("countPendingApprovals (Plan 202)", () => {
  it("counts unanswered approvals in the last messages only", () => {
    const tool = (id: string, extra: Record<string, unknown>) => ({ type: "tool-call", toolCallId: id, toolName: "Bash", args: {}, ...extra });
    const msgs = [
      { role: "assistant", content: [tool("old", { artifact: { requiresApproval: true } })] },
      ...Array.from({ length: 30 }, () => ({ role: "user", content: [{ type: "text", text: "x" }] })),
      { role: "assistant", content: [tool("a", { artifact: { requiresApproval: true } }),
        tool("b", { artifact: { requiresApproval: true, approvalResult: "approved" } }),
        tool("c", { artifact: { requiresApproval: true }, result: "done" })] },
    ];
    expect(countPendingApprovals(msgs as never, 30)).toBe(1);
    expect(countPendingApprovals(msgs as never, 100)).toBe(2);
  });
});
