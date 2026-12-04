/** @vitest-environment jsdom */
import { act, cleanup, render } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const mocked = vi.hoisted(() => ({ config: {} as Record<string, unknown> }));
vi.mock("@/shiny-config-context", () => ({
  useShinyConfig: () => mocked.config,
}));

import {
  hasAppendedUserMessage,
  hasNewUserMessage,
  resolveStreamingFollow,
  isAwayFromNativeBottom,
} from "./thread";
import { ShinyBackgroundActivity } from "./background-activity";
import { createTaskMonitorState, reduceTaskMonitorEvent, selectBackgroundActivity } from "@/task-monitor";

const startedAt = Date.parse("2026-01-01T00:00:05.000Z");

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-01-01T00:00:10.000Z"));
  let state = createTaskMonitorState();
  state = reduceTaskMonitorEvent(state, {
    threadId: "thread-1", taskId: "agent-1", kind: "started",
    description: "Explore code", status: "running", taskType: "local_agent",
  }, startedAt);
  mocked.config = {
    backgroundActivity: (now: number) => selectBackgroundActivity(state, "thread-1", now),
  };
});

afterEach(() => {
  cleanup();
  vi.useRealTimers();
});

describe("background activity heartbeat (Plan 191)", () => {
  it("advances elapsed time without TaskProgress and stops its timer when inactive", async () => {
    const view = render(<ShinyBackgroundActivity />);
    const bar = () => view.container.querySelector('[data-slot="aui_background_activity"]');
    expect(bar()?.textContent).toContain("1 agent running");
    act(() => { (bar() as HTMLButtonElement).click(); });
    const task = () => view.container.querySelector('[data-slot="aui_task_card"]');
    expect(task()?.textContent).toContain("5s");
    expect(task()?.getAttribute("data-task-active")).toBe("true");

    await act(async () => {
      await vi.advanceTimersByTimeAsync(2000);
    });
    expect(task()?.textContent).toContain("7s");

    mocked.config = {
      backgroundActivity: (now: number) => selectBackgroundActivity(createTaskMonitorState(), "thread-1", now),
    };
    view.rerender(<ShinyBackgroundActivity />);
    expect(view.container.querySelector('[data-slot="aui_task_card"]')).toBeNull();
    expect(bar()).toBeNull();
    expect(vi.getTimerCount()).toBe(0);
  });
});

describe("app-owned scroll-to-bottom visibility", () => {
  it("uses the native bottom and the same tolerance as follow, ignoring the footer inset", () => {
    expect(isAwayFromNativeBottom({ scrollTop: 600, scrollHeight: 1000, clientHeight: 400 })).toBe(false);
    expect(isAwayFromNativeBottom({ scrollTop: 593, scrollHeight: 1000, clientHeight: 400 })).toBe(false);
    // 120 px above native bottom is still "away", even if a 200 px sticky footer covers it.
    expect(isAwayFromNativeBottom({ scrollTop: 480, scrollHeight: 1000, clientHeight: 400 })).toBe(true);
    expect(resolveStreamingFollow(
      { scrollTop: 480, scrollHeight: 1000, clientHeight: 400 },
      { scrollTop: 480, scrollHeight: 1000, clientHeight: 400 }, false,
    )).toBe(false);
    expect(isAwayFromNativeBottom({ scrollTop: 0, scrollHeight: 300, clientHeight: 400 })).toBe(false);
  });
});

describe("streaming viewport follow intent", () => {
  const bottom = { scrollTop: 600, scrollHeight: 1000, clientHeight: 400 };

  it("keeps following through content growth and reattaches at bottom", () => {
    expect(resolveStreamingFollow(
      bottom,
      { scrollTop: 600, scrollHeight: 1200, clientHeight: 400 },
      true,
    )).toBe(true);
    expect(resolveStreamingFollow(
      { scrollTop: 300, scrollHeight: 1200, clientHeight: 400 },
      { scrollTop: 800, scrollHeight: 1200, clientHeight: 400 },
      false,
    )).toBe(true);
  });

  it("detaches for upward scroll intent but not layout growth alone", () => {
    expect(resolveStreamingFollow(
      bottom,
      { scrollTop: 420, scrollHeight: 1000, clientHeight: 400 },
      true,
    )).toBe(false);
    expect(resolveStreamingFollow(
      bottom,
      { scrollTop: 600, scrollHeight: 1200, clientHeight: 400 },
      true,
      true,
    )).toBe(false);
  });

  it("honors explicit upward intent inside the bottom tolerance", () => {
    expect(resolveStreamingFollow(
      bottom,
      { scrollTop: 596, scrollHeight: 1000, clientHeight: 400 },
      true,
      true,
    )).toBe(false);
  });
});


describe("new-turn follow activation", () => {
  it("activates only for a real user message appended after the prior tail", () => {
    const priorTail = { id: "assistant-old", role: "assistant" };
    expect(hasAppendedUserMessage("assistant-old", [
      priorTail,
      { id: "user-new", role: "user" },
      { id: "assistant-stream", role: "assistant" },
    ])).toBe(true);
    expect(hasAppendedUserMessage("assistant-old", [
      { id: "user-history", role: "user" },
      priorTail,
    ])).toBe(false);
    expect(hasNewUserMessage(new Set(["user-history"]), [
      { id: "user-history", role: "user" },
      { id: "user-new", role: "user" },
    ])).toBe(true);
    expect(hasNewUserMessage(new Set(["user-history", "user-new"]), [
      { id: "user-history", role: "user" },
      { id: "user-new", role: "user" },
    ])).toBe(false);
  });
});
