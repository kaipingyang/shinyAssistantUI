// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from "vitest";
import { act as rtlAct, cleanup, fireEvent, render, renderHook } from "@testing-library/react";
import {
  createKiroCliBridge,
  parseKiroCliAddon,
  parseKiroCliState,
  useKiroCli,
} from "./kiro-cli-addon";
import { KiroCliNotice } from "./components/assistant-ui/kiro-cli-notice";

afterEach(() => cleanup());

const mockShiny = () => {
  const handlers = new Map<string, (d: unknown) => void>();
  const inputs: Array<{ id: string; value: any }> = [];
  (globalThis as any).Shiny = {
    addCustomMessageHandler: (t: string, h: (d: unknown) => void) => handlers.set(t, h),
    setInputValue: (id: string, value: unknown) => inputs.push({ id, value }),
  };
  return { handlers, inputs };
};

const slot = (c: HTMLElement, name: string) =>
  c.querySelector(`[data-slot="${name}"]`) as HTMLElement | null;

describe("kiro-cli addon parsing", () => {
  it("accepts only version 1 and known states", () => {
    expect(parseKiroCliAddon({})).toBeUndefined();
    expect(parseKiroCliAddon({ addons: { kiroCli: { version: 2, state: { status: "update" } } } }))
      .toBeUndefined();
    expect(parseKiroCliAddon({
      addons: { kiroCli: { version: 1, state: { status: "update", current: "3.7.1", latest: "3.8.0" } } },
    })).toEqual({ status: "update", current: "3.7.1", latest: "3.8.0" });
    expect(parseKiroCliState({ status: "bogus" })).toBeUndefined();
    expect(parseKiroCliState({ status: "failed", message: 3, command: "kiro-cli update" }))
      .toEqual({ status: "failed", command: "kiro-cli update" });
  });

  it("buffers a status until subscribed and sends actions as events", () => {
    const { handlers, inputs } = mockShiny();
    const bridge = createKiroCliBridge("chat");
    handlers.get("chat:kiro-cli-status")!({ status: "unsupported", current: "2.9.0" });
    const seen: unknown[] = [];
    bridge.onStatus((s) => seen.push(s));
    expect(seen).toEqual([{ status: "unsupported", current: "2.9.0" }]);
    bridge.act("later");
    expect(inputs[0].id).toBe("chat_kiro_cli_action");
    expect(inputs[0].value.action).toBe("later");
  });

  it("useKiroCli is inert without the addon and sends ready with it", () => {
    const { handlers, inputs } = mockShiny();
    const none = renderHook(() => useKiroCli("chat", {}));
    expect(none.result.current).toBeUndefined();
    expect(inputs).toHaveLength(0);
    const config = { addons: { kiroCli: { version: 1, state: { status: "hidden" } } } };
    const hook = renderHook(() => useKiroCli("chat", config));
    expect(hook.result.current?.state).toEqual({ status: "hidden" });
    expect(inputs.map((i) => i.value.action)).toEqual(["ready"]);
    rtlAct(() => handlers.get("chat:kiro-cli-status")!({ status: "update", current: "3.7.1", latest: "3.8.0" }));
    expect(hook.result.current?.state?.status).toBe("update");
  });
});

describe("KiroCliNotice", () => {
  it("renders nothing when hidden", () => {
    const { container } = render(<KiroCliNotice state={{ status: "hidden" }} act={vi.fn()} />);
    expect(container.innerHTML).toBe("");
  });

  it("unsupported: explains the v3 requirement; upgrade needs confirmation", () => {
    const act = vi.fn();
    const { container } = render(
      <KiroCliNotice state={{ status: "unsupported", current: "2.9.0", command: "kiro-cli update" }} act={act} />,
    );
    expect(container.textContent).toContain("needs a kiro-cli with the v3 engine (current 2.9.0)");
    fireEvent.click(slot(container, "aui_kiro_cli_upgrade")!);
    expect(act).not.toHaveBeenCalled();
    expect(slot(container, "aui_kiro_cli_notice")!.dataset.confirming).toBe("true");
    expect(container.textContent).toContain("replaces your kiro-cli");
    fireEvent.click(slot(container, "aui_kiro_cli_cancel")!);
    expect(act).not.toHaveBeenCalled();
    fireEvent.click(slot(container, "aui_kiro_cli_upgrade")!);
    fireEvent.click(slot(container, "aui_kiro_cli_confirm")!);
    expect(act).toHaveBeenCalledWith("upgrade");
    fireEvent.click(slot(container, "aui_kiro_cli_recheck")!);
    expect(act).toHaveBeenLastCalledWith("recheck");
  });

  it("unknown current version reads 'unknown'", () => {
    const { container } = render(<KiroCliNotice state={{ status: "unsupported" }} act={vi.fn()} />);
    expect(container.textContent).toContain("(current unknown)");
  });

  it("update: offers Upgrade and Later", () => {
    const act = vi.fn();
    const { container } = render(
      <KiroCliNotice state={{ status: "update", current: "3.7.1", latest: "3.8.0" }} act={act} />,
    );
    expect(container.textContent).toContain("kiro-cli 3.8.0 is available (current 3.7.1). Upgrade?");
    fireEvent.click(slot(container, "aui_kiro_cli_later")!);
    expect(act).toHaveBeenCalledWith("later");
    expect(slot(container, "aui_kiro_cli_upgrade")!.textContent).toBe("Upgrade");
  });

  it("upgrading shows progress without buttons; upgraded can be closed", () => {
    const act = vi.fn();
    const { container, rerender } = render(
      <KiroCliNotice state={{ status: "upgrading", current: "3.7.1" }} act={act} />,
    );
    expect(container.textContent).toContain("Upgrading kiro-cli");
    expect(container.querySelectorAll("button")).toHaveLength(0);
    rerender(<KiroCliNotice state={{ status: "upgraded", current: "3.8.0" }} act={act} />);
    expect(container.textContent).toContain("upgraded to 3.8.0");
    fireEvent.click(slot(container, "aui_kiro_cli_dismiss")!);
    expect(act).toHaveBeenCalledWith("dismiss");
  });

  it("failed: shows the error and the terminal command", () => {
    const act = vi.fn();
    const { container } = render(
      <KiroCliNotice
        state={{ status: "failed", message: "permission denied", command: "kiro-cli update" }}
        act={act}
      />,
    );
    expect(slot(container, "aui_kiro_cli_error")!.textContent).toBe("permission denied");
    expect(slot(container, "aui_kiro_cli_command")!.textContent).toBe("kiro-cli update");
    expect(slot(container, "aui_kiro_cli_upgrade")!.textContent).toBe("Try again");
  });
});

// Plan 189: install kiro-cli and set the Kiro API key from the notice.
describe("kiro-cli onboarding notice", () => {
  const CMD = "curl -fsSL https://cli.kiro.dev/install | bash";

  it("parses the new states and keeps only http(s) setup URLs", () => {
    expect(parseKiroCliState({ status: "missing", command: CMD })).toEqual({ status: "missing", command: CMD });
    expect(parseKiroCliState({ status: "auth", url: "https://x.test/p/1/", starting: true }))
      .toEqual({ status: "auth", url: "https://x.test/p/1/", starting: true });
    expect(parseKiroCliState({ status: "auth", url: "javascript:alert(1)" })).toEqual({ status: "auth" });
    expect(parseKiroCliState({ status: "failed", kind: "install" })?.kind).toBe("install");
  });

  it("missing: confirm shows the command and the ~/.bashrc / ~/.local/bin warning, then installs", () => {
    const act = vi.fn();
    const { container } = render(<KiroCliNotice state={{ status: "missing", command: CMD }} act={act} />);
    expect(container.textContent).toContain("Kiro CLI (kiro-cli) is not installed.");
    fireEvent.click(slot(container, "aui_kiro_cli_install")!);
    expect(act).not.toHaveBeenCalled();
    expect(slot(container, "aui_kiro_cli_install_command")!.textContent).toBe(CMD);
    expect(slot(container, "aui_kiro_cli_install_warning")!.textContent)
      .toBe("The installer may change ~/.bashrc and add files to ~/.local/bin.");
    expect(slot(container, "aui_kiro_cli_confirm")!.textContent).toBe("Install now");
    fireEvent.click(slot(container, "aui_kiro_cli_confirm")!);
    expect(act).toHaveBeenCalledWith("install");
  });

  it("missing without a command: instructions and Check again only", () => {
    const act = vi.fn();
    const { container } = render(<KiroCliNotice state={{ status: "missing" }} act={act} />);
    expect(slot(container, "aui_kiro_cli_install")).toBeNull();
    expect(container.textContent).toContain("Install it from a terminal");
    fireEvent.click(slot(container, "aui_kiro_cli_recheck")!);
    expect(act).toHaveBeenCalledWith("recheck");
  });

  it("install failure shows the output and the command; Try again re-confirms", () => {
    const act = vi.fn();
    const { container } = render(
      <KiroCliNotice state={{ status: "failed", kind: "install", message: "curl: (6)", command: CMD }} act={act} />,
    );
    expect(container.textContent).toContain("Could not install kiro-cli.");
    expect(slot(container, "aui_kiro_cli_command")!.textContent).toBe(CMD);
    expect(slot(container, "aui_kiro_cli_upgrade")).toBeNull();
    fireEvent.click(slot(container, "aui_kiro_cli_install")!);
    expect(slot(container, "aui_kiro_cli_notice")!.dataset.confirming).toBe("true");
  });

  it("auth: Set Kiro API key, then a link to the setup page", () => {
    const act = vi.fn();
    const { container, rerender } = render(<KiroCliNotice state={{ status: "auth" }} act={act} />);
    expect(container.textContent).toContain("Kiro needs an API key");
    fireEvent.click(slot(container, "aui_kiro_cli_set_key")!);
    expect(act).toHaveBeenCalledWith("set_key");
    rerender(<KiroCliNotice state={{ status: "auth", starting: true }} act={act} />);
    expect(slot(container, "aui_kiro_cli_set_key")).toBeNull();
    expect(container.textContent).toContain("Opening the setup page");
    rerender(<KiroCliNotice state={{ status: "auth", url: "https://x.test/p/1/" }} act={act} />);
    const link = slot(container, "aui_kiro_cli_setup_link") as HTMLAnchorElement;
    expect(link.href).toBe("https://x.test/p/1/");
    expect(link.target).toBe("_blank");
    rerender(<KiroCliNotice state={{ status: "key_saved" }} act={act} />);
    expect(container.textContent).toContain("Send your message again");
    fireEvent.click(slot(container, "aui_kiro_cli_dismiss")!);
    expect(act).toHaveBeenLastCalledWith("dismiss");
  });
});
