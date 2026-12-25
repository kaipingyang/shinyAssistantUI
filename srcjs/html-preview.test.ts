import { describe, expect, it, vi } from "vitest";
import {
  bridgeReply, checkBridgeMessage, createHtmlTrustClient, htmlFrameSandbox, htmlMountHref, HTML_BRIDGE_MAX_TEXT,
  insertIntoDraft, isProjectRelativePath, parseHtmlMount, parseHtmlPreviewConfig, parseTrustReply,
} from "./html-preview";

const URL_OK = "aui-html-i0123456789-abcdef12/index.html";

describe("parseHtmlMount", () => {
  it("accepts R's mount and rejects anything else", () => {
    expect(parseHtmlMount({ ok: true, mode: "isolated", url: URL_OK, folder: "/p/site", mountId: "h1" }))
      .toEqual({ ok: true, mode: "isolated", url: URL_OK, folder: "/p/site", mountId: "h1" });
    expect(parseHtmlMount({ ok: false, reason: "home" })).toEqual({ ok: false, reason: "home" });
    expect(parseHtmlMount(null)).toBeNull();
    // Another origin, an unknown prefix, .. or a missing mode is never used.
    for (const url of ["https://evil.example/x.html", "//evil.example/x.html", "aui-html-x0123456789-ab/x.html",
      "aui-html-i0123456789-ab/../x.html", "aui-html-i0123456789-ab/"]) {
      expect(parseHtmlMount({ ok: true, mode: "isolated", url, folder: "/p", mountId: "h1" })).toBeNull();
    }
    expect(parseHtmlMount({ ok: true, mode: "full", url: URL_OK, folder: "/p", mountId: "h1" })).toBeNull();
  });
  it("sandbox only isolated pages, never allow-same-origin", () => {
    expect(htmlFrameSandbox("isolated")).toBe("allow-scripts allow-forms allow-popups");
    expect(htmlFrameSandbox("isolated")).not.toContain("allow-same-origin");
    expect(htmlFrameSandbox("trusted")).toBeUndefined();
  });
  it("resolves the mount against the page (path proxy)", () => {
    expect(htmlMountHref(URL_OK, "https://host/s/abc/p/1234/")).toBe(`https://host/s/abc/p/1234/${URL_OK}`);
    expect(htmlMountHref(URL_OK, "https://host/s/abc/p/1234/?x=1")).toBe(`https://host/s/abc/p/1234/${URL_OK}`);
  });
  it("reads the config flag", () => {
    expect(parseHtmlPreviewConfig({ html_preview: { protocol: 1 } })).toBe(true);
    expect(parseHtmlPreviewConfig({})).toBe(false);
    expect(parseHtmlPreviewConfig({ html_preview: { protocol: 2 } })).toBe(false);
  });
});

describe("checkBridgeMessage", () => {
  const frame = {};
  it("reads only messages from the preview frame", () => {
    expect(checkBridgeMessage({}, { type: "aui:insert", id: "1", text: "x" }, frame)).toEqual({ ok: false, error: "not_frame" });
    expect(checkBridgeMessage(frame, { type: "aui:insert", id: "1", text: "x" }, null)).toEqual({ ok: false, error: "not_frame" });
    expect(checkBridgeMessage(globalThis, { type: "aui:insert", id: "1", text: "x" }, frame).ok).toBe(false);
  });
  it("whitelists insert, send and open-file", () => {
    expect(checkBridgeMessage(frame, { type: "aui:insert", id: "1", text: "hi" }, frame))
      .toEqual({ ok: true, action: { type: "aui:insert", id: "1", text: "hi" } });
    expect(checkBridgeMessage(frame, { type: "aui:send", id: 7, text: "go" }, frame))
      .toEqual({ ok: true, action: { type: "aui:send", id: "7", text: "go" } });
    expect(checkBridgeMessage(frame, { type: "aui:open-file", id: "2", path: "R/app.R" }, frame))
      .toEqual({ ok: true, action: { type: "aui:open-file", id: "2", path: "R/app.R" } });
    expect(checkBridgeMessage(frame, { type: "aui:write-file", id: "3", path: "x" }, frame))
      .toEqual({ ok: false, id: "3", error: "unknown_action" });
    expect(checkBridgeMessage(frame, { type: "other", id: "3" }, frame)).toEqual({ ok: false, error: "invalid" });
    expect(checkBridgeMessage(frame, "aui:insert", frame)).toEqual({ ok: false, error: "invalid" });
    expect(checkBridgeMessage(frame, { type: "aui:insert", text: "x" }, frame)).toEqual({ ok: false, error: "invalid" });
    expect(checkBridgeMessage(frame, { type: "aui:send", id: "4", text: "  " }, frame).ok).toBe(false);
  });
  it("limits size", () => {
    const long = "x".repeat(HTML_BRIDGE_MAX_TEXT + 1);
    expect(checkBridgeMessage(frame, { type: "aui:insert", id: "1", text: long }, frame)).toEqual({ ok: false, id: "1", error: "too_large" });
    expect(checkBridgeMessage(frame, { type: "aui:insert", id: "1", text: "x", pad: "y".repeat(20000) }, frame))
      .toEqual({ ok: false, id: "1", error: "too_large" });
  });
  it("opens project-relative paths only", () => {
    for (const p of ["/etc/passwd", "~/.ssh/id_rsa", "../x", "a/../../b", "C:/x", "a\\b", "file:///x", "a\u0000b", ""]) {
      expect(isProjectRelativePath(p)).toBe(false);
      if (p) expect(checkBridgeMessage(frame, { type: "aui:open-file", id: "1", path: p }, frame).ok).toBe(false);
    }
    expect(isProjectRelativePath("docs/a b.md")).toBe(true);
  });
  it("builds replies and drafts", () => {
    expect(bridgeReply("1", false, { error: "declined" })).toEqual({ type: "aui:reply", id: "1", ok: false, error: "declined" });
    expect(insertIntoDraft("", "a")).toBe("a");
    expect(insertIntoDraft("draft  ", "a")).toBe("draft\na");
  });
});

describe("createHtmlTrustClient", () => {
  it("matches replies by requestId and times out", async () => {
    vi.useFakeTimers();
    const sent: Record<string, unknown>[] = [];
    const client = createHtmlTrustClient((r) => sent.push(r), 1000);
    const p = client.request("trust", { mountId: "h1" });
    expect(sent[0]).toMatchObject({ version: 1, op: "trust", mountId: "h1" });
    client.accept({ requestId: "other", ok: true });
    client.accept({ requestId: sent[0].requestId, ok: true, trusted: "/p/site",
      mount: { ok: true, mode: "trusted", url: "aui-html-t0123456789-abcdef12/index.html", folder: "/p/site", mountId: "h2" } });
    const reply = await p;
    expect(reply.ok).toBe(true);
    expect(reply.trusted).toEqual(["/p/site"]);
    expect(reply.mount).toMatchObject({ ok: true, mode: "trusted" });
    const late = client.request("list");
    vi.advanceTimersByTime(1001);
    expect(await late).toEqual({ ok: false, trusted: [], error: "timeout" });
    vi.useRealTimers();
  });
  it("parses list replies", () => {
    expect(parseTrustReply({ ok: true, trusted: ["/a", 3, "/b"] })).toEqual({ ok: true, trusted: ["/a", "/b"] });
  });
});
