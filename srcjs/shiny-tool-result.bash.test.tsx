// @vitest-environment jsdom
import { render } from "@testing-library/react";
import { describe, expect, it } from "vitest";
import { ShinyToolResult } from "./shiny-tool-result";

const renderBash = (result: unknown, isError = false, toolName = "Bash") => render(
  <ShinyToolResult result={result} resultType="auto" resultLang="text" isError={isError} toolName={toolName} />,
);

describe("Bash tool result view", () => {
  it("live structured result: stdout and stderr in separate monospace blocks, no JSON", () => {
    const { container, unmount } = renderBash({
      stdout: "line 1\nline 2", stderr: "warn: slow", interrupted: false, isImage: false,
      noOutputExpected: false,
    });
    const root = container.querySelector('[data-result-view="bash"]')!;
    expect(root).not.toBeNull();
    expect(container.querySelector('[data-result-view="json"]')).toBeNull();
    const out = root.querySelector('[data-stream="stdout"]')!;
    const err = root.querySelector('[data-stream="stderr"]')!;
    expect(out.textContent).toBe("line 1\nline 2");
    expect(out.className).toContain("font-mono");
    expect(err.textContent).toContain("warn: slow");
    expect(err.className).toContain("text-muted-foreground");
    expect(root.textContent).not.toContain('"stdout"');
    unmount();
  });

  it("history string result renders as command output", () => {
    const { container, unmount } = renderBash("total 0\nfile.txt");
    expect(container.querySelector('[data-stream="stdout"]')?.textContent).toBe("total 0\nfile.txt");
    expect(container.querySelector('[data-stream="stderr"]')).toBeNull();
    unmount();
  });

  it("text-block array renders as command output", () => {
    const { container, unmount } = renderBash([{ type: "text", text: "abc" }]);
    expect(container.querySelector('[data-stream="stdout"]')?.textContent).toBe("abc");
    unmount();
  });

  it("empty output shows (no output)", () => {
    const { container, unmount } = renderBash({ stdout: "", stderr: "", interrupted: false });
    expect(container.querySelector('[data-slot="aui_bash_no_output"]')?.textContent).toBe("(no output)");
    unmount();
  });

  it("exit code and interrupted show as small tags", () => {
    const failed = renderBash("Exit code 1\nboom", true);
    const tag = failed.container.querySelector('[data-slot="aui_bash_tag"][data-tag="exit"]')!;
    expect(tag.textContent).toBe("exit 1");
    expect(failed.container.querySelector('[data-stream="stdout"]')?.textContent).toBe("boom");
    failed.unmount();

    const stopped = renderBash({ stdout: "partial", stderr: "", interrupted: true });
    expect(stopped.container.querySelector('[data-tag="interrupted"]')?.textContent).toBe("interrupted");
    stopped.unmount();
  });

  it("live failure (part.isError only) still reads the exit code", () => {
    const { container, unmount } = render(
      <ShinyToolResult result={"Error: Exit code 2\nls: nope"} resultType="auto" resultLang="text"
        isError={false} failed toolName="Bash" />,
    );
    expect(container.querySelector('[data-tag="exit"]')?.textContent).toBe("exit 2");
    expect(container.querySelector('[data-stream="stdout"]')?.textContent).toBe("ls: nope");
    unmount();
  });

  it("output blocks are not <pre> (host Bootstrap would override their colour)", () => {
    const { container, unmount } = renderBash({ stdout: "a", stderr: "b" });
    expect(container.querySelector('[data-stream="stderr"]')?.tagName).toBe("DIV");
    unmount();
  });

  it("other tools keep the existing rendering", () => {
    const { container, unmount } = renderBash({ query: "x" }, false, "WebSearch");
    expect(container.querySelector('[data-result-view="bash"]')).toBeNull();
    expect(container.querySelector('[data-result-view="json"]')).not.toBeNull();
    unmount();
  });
});
