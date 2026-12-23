/** @vitest-environment jsdom */
import { afterEach, describe, expect, it, vi } from "vitest";
import { parseViewerRestoreBeacon, sendPageBeacon, watchPageBeacon } from "./viewer-restore";

const beacon = { url: "session/0a1b/dataobj/aui_page_beacon?w=&nonce=ff00", token: "feedc0de12345678" };
const withBeacon = (b: unknown) => ({ addons: { viewerRestore: { version: 1, beacon: b } } });
const hide = (persisted = false) => {
  const event = new Event("pagehide") as Event & { persisted: boolean };
  Object.defineProperty(event, "persisted", { value: persisted });
  return event;
};

afterEach(() => { vi.unstubAllGlobals(); vi.restoreAllMocks(); });

describe("unload beacon (0.5.9.9010)", () => {
  it("reads only a session-scoped relative URL and a hex token", () => {
    expect(parseViewerRestoreBeacon(withBeacon(beacon))).toEqual(beacon);
    expect(parseViewerRestoreBeacon(withBeacon({ ...beacon, url: "https://evil.example/x" }))).toBeNull();
    expect(parseViewerRestoreBeacon(withBeacon({ ...beacon, url: "//evil.example/session/1/dataobj/x" }))).toBeNull();
    expect(parseViewerRestoreBeacon(withBeacon({ ...beacon, token: "not hex!" }))).toBeNull();
    expect(parseViewerRestoreBeacon(withBeacon(undefined))).toBeNull();
    expect(parseViewerRestoreBeacon({ addons: { viewerRestore: { version: 2, beacon } } })).toBeNull();
  });

  it("posts once on this page's pagehide with the token and reason", () => {
    const self = new EventTarget() as unknown as Window;
    const send = vi.fn();
    const stop = watchPageBeacon({ self, parent: self, beacon, send });
    self.dispatchEvent(hide());
    self.dispatchEvent(hide());
    expect(send).toHaveBeenCalledTimes(1);
    expect(send.mock.calls[0][0]).toBe(beacon.url);
    expect(JSON.parse(send.mock.calls[0][1])).toEqual({ token: beacon.token, reason: "page_hide" });
    stop();
  });

  it("says ide_unload when the IDE parent goes first", () => {
    const self = new EventTarget() as unknown as Window;
    const parent = new EventTarget() as unknown as Window;
    const send = vi.fn();
    watchPageBeacon({ self, parent, beacon, send });
    parent.dispatchEvent(hide());
    self.dispatchEvent(hide());
    expect(send).toHaveBeenCalledTimes(1);
    expect(JSON.parse(send.mock.calls[0][1]).reason).toBe("ide_unload");
  });

  it("skips a pagehide into the back/forward cache", () => {
    const self = new EventTarget() as unknown as Window;
    const send = vi.fn();
    watchPageBeacon({ self, parent: self, beacon, send });
    self.dispatchEvent(hide(true));
    expect(send).not.toHaveBeenCalled();
    self.dispatchEvent(hide(false));
    expect(send).toHaveBeenCalledTimes(1);
  });

  it("stops listening on cleanup and survives a cross-origin parent", () => {
    const self = new EventTarget() as unknown as Window;
    const parent = { addEventListener: () => { throw new DOMException("Blocked", "SecurityError"); } } as unknown as Window;
    const send = vi.fn();
    const stop = watchPageBeacon({ self, parent, beacon, send });
    stop();
    self.dispatchEvent(hide());
    expect(send).not.toHaveBeenCalled();
  });

  it("uses navigator.sendBeacon, falling back to a keepalive fetch", () => {
    const sendBeacon = vi.fn(() => true);
    vi.stubGlobal("navigator", { sendBeacon });
    const fetchMock = vi.fn(() => Promise.resolve(new Response(null)));
    vi.stubGlobal("fetch", fetchMock);
    sendPageBeacon("u", "b");
    expect(sendBeacon).toHaveBeenCalledWith("u", "b");
    expect(fetchMock).not.toHaveBeenCalled();
    sendBeacon.mockReturnValue(false);
    sendPageBeacon("u", "b");
    expect(fetchMock).toHaveBeenCalledWith("u", expect.objectContaining({ method: "POST", keepalive: true, body: "b" }));
  });
});
