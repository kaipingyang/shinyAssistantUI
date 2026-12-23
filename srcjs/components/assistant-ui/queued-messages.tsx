// 0.5.9.9011: messages waiting for the current reply to end, shown above the
// composer (below the approval dock: the request to answer now comes first, then
// what will be sent next, then the composer). Only the current thread's queue is
// shown; each thread keeps its own. Edit moves the text back into the composer;
// a recovery continuation can only be removed.
import type { FC } from "react";
import { PencilIcon, XIcon } from "lucide-react";
import { useShinyConfig } from "@/shiny-config-context";
import { useQueuedMessages } from "@/message-queue";

export const QueuedMessages: FC = () => {
  const {
    messageQueue, currentThreadId, removeQueuedMessage, editQueuedMessage, clearQueuedMessages,
  } = useShinyConfig();
  const items = useQueuedMessages(messageQueue, currentThreadId);
  if (!messageQueue || items.length === 0) return null;
  return (
    <section
      data-slot="aui_queued_messages"
      aria-label="Queued messages"
      data-queued-count={items.length}
      className="aui-queued-messages bg-background border-border flex max-h-[30vh] flex-col gap-1 overflow-auto rounded-lg border px-3 py-2"
    >
      <div className="text-muted-foreground flex items-center gap-2 text-xs font-medium">
        <span data-slot="aui_queued_messages_header">
          Queued · sent after the current reply
        </span>
        {items.length >= 2 && clearQueuedMessages ? (
          <button
            type="button"
            data-slot="aui_queued_cancel_all"
            className="hover:text-foreground ml-auto underline-offset-2 hover:underline"
            onClick={() => clearQueuedMessages()}
          >
            Cancel all
          </button>
        ) : null}
      </div>
      <ol className="flex flex-col gap-1">
        {items.map((item) => {
          const continuation = item.continuationKind !== undefined;
          const label = continuation ? "Continue…" : item.text;
          return (
            <li
              key={item.id}
              data-slot="aui_queued_message"
              data-queued-id={item.id}
              data-queued-continuation={continuation ? "true" : undefined}
              className="bg-muted/50 flex items-start gap-2 rounded-md px-2 py-1 text-sm"
            >
              <span
                data-slot="aui_queued_message_text"
                title={item.text}
                className={continuation
                  ? "text-muted-foreground min-w-0 flex-1 italic"
                  : "min-w-0 flex-1 line-clamp-2 break-words whitespace-pre-wrap"}
              >
                {label}
              </span>
              {!continuation && editQueuedMessage ? (
                <button
                  type="button"
                  data-slot="aui_queued_edit"
                  aria-label="Edit queued message"
                  title="Edit (move back to the input box)"
                  className="text-muted-foreground hover:text-foreground shrink-0 rounded p-0.5"
                  onClick={() => editQueuedMessage(item.id)}
                >
                  <PencilIcon className="size-3.5" />
                </button>
              ) : null}
              {removeQueuedMessage ? (
                <button
                  type="button"
                  data-slot="aui_queued_remove"
                  aria-label="Remove queued message"
                  title="Remove from queue"
                  className="text-muted-foreground hover:text-foreground shrink-0 rounded p-0.5"
                  onClick={() => removeQueuedMessage(item.id)}
                >
                  <XIcon className="size-3.5" />
                </button>
              ) : null}
            </li>
          );
        })}
      </ol>
    </section>
  );
};
