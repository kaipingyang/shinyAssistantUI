// Pure scroll-follow helpers for ThreadRoot (moved from thread.tsx, 0.5.9.9029).
import { nativeBottomDistance, STREAMING_BOTTOM_TOLERANCE } from "@/viewport-bottom";
import { scrollViewportInstant } from "@/components/assistant-ui/virtualized-messages";

export type StreamingViewportMetrics = {
  scrollTop: number;
  scrollHeight: number;
  clientHeight: number;
};

type FollowMessage = {
  id: string;
  role: string;
};

export function resolveStreamingFollow(
  previous: StreamingViewportMetrics,
  current: StreamingViewportMetrics,
  wasFollowing: boolean,
  explicitUpwardIntent = false,
): boolean {
  const bottomDistance = nativeBottomDistance(current);
  if (explicitUpwardIntent) return false;
  if (bottomDistance <= STREAMING_BOTTOM_TOLERANCE) return true;
  const stableHeight = Math.abs(current.scrollHeight - previous.scrollHeight) <= 1;
  const movedUp = current.scrollTop < previous.scrollTop - 1;
  if (stableHeight && movedUp) return false;
  return wasFollowing;
}

export function hasAppendedUserMessage(
  previousTailId: string | null,
  messages: readonly FollowMessage[],
): boolean {
  if (!previousTailId) return false;
  const priorTailIndex = messages.findIndex((message) => message.id === previousTailId);
  if (priorTailIndex < 0 || priorTailIndex === messages.length - 1) return false;
  return messages.slice(priorTailIndex + 1).some((message) => message.role === "user");
}

export function hasNewUserMessage(
  previousUserIds: ReadonlySet<string>,
  messages: readonly FollowMessage[],
): boolean {
  return messages.some(
    (message) => message.role === "user" && !previousUserIds.has(message.id),
  );
}

export const readViewportMetrics = (viewport: HTMLDivElement): StreamingViewportMetrics => ({
  scrollTop: viewport.scrollTop,
  scrollHeight: viewport.scrollHeight,
  clientHeight: viewport.clientHeight,
});

/**
 * scroll-spy 的选择逻辑:给定每条用户提问是否已越过顶部阈值线,选出"当前这一轮"。
 *
 * 与原实现语义一致 —— 原实现在 forEach 里不断覆盖 idx,取的是最后一个越线的。
 * 抽成纯函数是为了让 IntersectionObserver 版本能只依赖最终状态,
 * 不依赖回调到达顺序(观察者回调可能乱序/批量到达)。
 */
export const selectActiveQuestionIndex = (
  crossed: readonly boolean[],
): number => {
  let index = -1;
  for (let i = 0; i < crossed.length; i++) if (crossed[i]) index = i;
  return index;
};

export const scrollViewportToBottomInstant = (viewport: HTMLDivElement): void => {
  scrollViewportInstant(viewport, viewport.scrollHeight);
};
