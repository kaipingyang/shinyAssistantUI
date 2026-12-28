import type { FC } from "react";
import {
  ActionBarPrimitive,
  BranchPickerPrimitive,
  ComposerPrimitive,
  MessagePrimitive,
  useAuiState,
} from "@assistant-ui/react";
import { ChevronLeftIcon, ChevronRightIcon, PencilIcon } from "lucide-react";
import { useShinyConfig } from "@/shiny-config-context";
import {
  USER_BUBBLE_PREVIEW_LINES, useUserBubbleExpanded, userBubbleCollapsible, userMessageText,
} from "@/user-bubble";
import { UserMessageAttachments } from "@/components/assistant-ui/attachment";
import { QuoteBlock } from "@/components/assistant-ui/quote";
import { TooltipIconButton } from "@/components/assistant-ui/tooltip-icon-button";
import { Button } from "@/components/ui/button";
import { cn } from "@/lib/utils";
import { ShinyTimestamp } from "./composer-footer";

// 0.5.8.9012: a long prompt shows its first lines with a fade and Show more.
// Decided from the text (never measured), so the row height is stable until a click.
const UserMessageBody: FC = () => {
  const messageId = useAuiState((s) => s.message.id);
  const collapsible = useAuiState((s) => userBubbleCollapsible(userMessageText(s.message.content)));
  const [expanded, setExpanded] = useUserBubbleExpanded(messageId);
  if (!collapsible) return <MessagePrimitive.Parts />;
  const collapsed = !expanded;
  return (
    <div data-slot="aui_user-message-collapsible" data-collapsed={collapsed ? "true" : "false"}>
      <div
        data-slot="aui_user-message-clip"
        className={collapsed ? "aui-user-message-clip overflow-hidden" : undefined}
        style={collapsed ? { maxHeight: `${USER_BUBBLE_PREVIEW_LINES}lh` } : undefined}
      >
        <MessagePrimitive.Parts />
      </div>
      <button
        type="button"
        data-slot="aui_user-message-toggle"
        aria-expanded={expanded}
        onClick={() => setExpanded(!expanded)}
        className="text-muted-foreground hover:text-foreground mt-1 rounded text-xs font-medium"
      >
        {expanded ? "Show less" : "Show more"}
      </button>
    </div>
  );
};

export const UserMessage: FC = () => {
  const { assistantTextSize = "medium" } = useShinyConfig();
  return (
    <MessagePrimitive.Root
      data-slot="aui_user-message-root"
      className="fade-in slide-in-from-bottom-1 animate-in grid auto-rows-auto grid-cols-[minmax(72px,1fr)_auto] content-start gap-y-2 px-2 duration-150 [&>*]:col-start-2"
      data-role="user"
    >
      <UserMessageAttachments />

      <div className="aui-user-message-content-wrapper relative col-start-2 min-w-0">
        <div
          data-slot="aui_user-message-content"
          data-assistant-text-size={assistantTextSize}
          className="aui-user-message-content peer bg-muted text-foreground rounded-xl px-4 py-2 wrap-break-word empty:hidden"
        >
          <MessagePrimitive.Quote>
            {(quote) => <QuoteBlock {...quote} />}
          </MessagePrimitive.Quote>
          <UserMessageBody />
        </div>
        <div className="aui-user-action-bar-wrapper absolute start-0 top-1/2 -translate-x-full -translate-y-1/2 pe-2 peer-empty:hidden rtl:translate-x-full">
          <UserActionBar />
        </div>
        <ShinyTimestamp />
      </div>

      <BranchPicker
        data-slot="aui_user-branch-picker"
        className="col-span-full col-start-1 row-start-3 -me-1 justify-end"
      />
    </MessagePrimitive.Root>
  );
};

const UserActionBar: FC = () => {
  return (
    <ActionBarPrimitive.Root
      hideWhenRunning
      autohide="not-last"
      className="aui-user-action-bar-root flex flex-col items-end"
    >
      <ActionBarPrimitive.Edit asChild>
        <TooltipIconButton tooltip="Edit" className="aui-user-action-edit">
          <PencilIcon />
        </TooltipIconButton>
      </ActionBarPrimitive.Edit>
    </ActionBarPrimitive.Root>
  );
};

export const EditComposer: FC = () => {
  return (
    <MessagePrimitive.Root
      data-slot="aui_edit-composer-wrapper"
      className="flex flex-col px-2"
    >
      <ComposerPrimitive.Root className="aui-edit-composer-root border-border/60 dark:border-muted-foreground/15 ms-auto flex w-full max-w-[85%] flex-col rounded-(--composer-radius) border bg-(--composer-bg) shadow-[0_4px_16px_-8px_rgba(0,0,0,0.08),0_1px_2px_rgba(0,0,0,0.04)] dark:shadow-none">
        <ComposerPrimitive.Input
          className="aui-edit-composer-input text-foreground min-h-14 w-full resize-none bg-transparent px-4 pt-3 pb-1 text-base outline-none"
          autoFocus
        />
        <div className="aui-edit-composer-footer mx-2.5 mb-2.5 flex items-center gap-1.5 self-end">
          <ComposerPrimitive.Cancel asChild>
            <Button
              variant="ghost"
              size="sm"
              className="h-8 rounded-full px-3.5"
            >
              Cancel
            </Button>
          </ComposerPrimitive.Cancel>
          <ComposerPrimitive.Send asChild>
            <Button size="sm" className="h-8 rounded-full px-3.5">
              Update
            </Button>
          </ComposerPrimitive.Send>
        </div>
      </ComposerPrimitive.Root>
    </MessagePrimitive.Root>
  );
};

export const BranchPicker: FC<BranchPickerPrimitive.Root.Props> = ({
  className,
  ...rest
}) => {
  return (
    <BranchPickerPrimitive.Root
      hideWhenSingleBranch
      className={cn(
        "aui-branch-picker-root text-muted-foreground -ms-2 me-2 inline-flex items-center text-xs",
        className,
      )}
      {...rest}
    >
      <BranchPickerPrimitive.Previous asChild>
        <TooltipIconButton tooltip="Previous">
          <ChevronLeftIcon />
        </TooltipIconButton>
      </BranchPickerPrimitive.Previous>
      <span className="aui-branch-picker-state font-medium">
        <BranchPickerPrimitive.Number /> / <BranchPickerPrimitive.Count />
      </span>
      <BranchPickerPrimitive.Next asChild>
        <TooltipIconButton tooltip="Next">
          <ChevronRightIcon />
        </TooltipIconButton>
      </BranchPickerPrimitive.Next>
    </BranchPickerPrimitive.Root>
  );
};
