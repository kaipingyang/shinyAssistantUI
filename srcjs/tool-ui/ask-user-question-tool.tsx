// AskUserQuestion 的 per-tool 交互组件(官方 generative-ui 落地的第一个迁移项)。
// 复用共享 ToolCardFrame 外壳 + useToolCard 审批派发;交互体 = AskQuestionCard。
// 答案经现有审批传输回传(approve_tool(updated_input=answers)),transport 不变。
// 0.5.8.9059: answered cards stay open (live and history) and show the answers in
// the question view; the raw result block is replaced by a one-line note that only
// appears when the call was declined/failed or the recorded answers differ.
import type { ReactNode } from "react";
import type { ToolCallMessagePartComponent } from "@assistant-ui/react";
import { useToolCard, ToolCardFrame } from "./tool-card-frame";
import { AskQuestionCard } from "@/ask-question-card";
import { Button } from "@/components/ui/button";
import { parseAskUserQuestionInput } from "@/tool-views/ask-user-question-args";
import { askUserQuestionCardResult, type AskAnnotation } from "./ask-user-question-result";

const isRecord = (value: unknown): value is Record<string, unknown> =>
  Boolean(value) && typeof value === "object" && !Array.isArray(value);

export const AskUserQuestionToolUI: ToolCallMessagePartComponent = (props) => {
  const card = useToolCard(props, {
    openOnSettle: true,
    completedDefaultOpen: true,
    pendingDefaultOpen: false,
  });
  const input = parseAskUserQuestionInput(props.args);
  const questions = input?.items ?? null;

  let shownCard = card;
  let resultBody: ReactNode | undefined;
  const shownInput = parseAskUserQuestionInput(card.displayArgs);
  if (!card.pending && shownInput && isRecord(card.displayArgs)) {
    const shownAnswers: Record<string, string | string[]> = {};
    const shownAnnotations: Record<string, AskAnnotation> = {};
    for (const item of shownInput.items) {
      if (item.answer !== undefined) shownAnswers[item.question] = item.answer;
      if (item.notes || item.selectedPreview) {
        shownAnnotations[item.question] = {
          ...(item.notes ? { notes: item.notes } : {}),
          ...(item.selectedPreview ? { preview: item.selectedPreview } : {}),
        };
      }
    }
    const view = askUserQuestionCardResult({
      questions: shownInput.items,
      shownAnswers,
      shownAnnotations,
      result: card.result,
      isError: card.failed,
      denied: card.decision === "denied",
    });
    if (!view.fallback) {
      shownCard = {
        ...card,
        displayArgs: { ...card.displayArgs, answers: view.answers, annotations: view.annotations },
      };
      resultBody = view.note ? (
        <p
          data-ask-result-note={view.noteKind ?? undefined}
          title={view.note}
          className={(view.noteKind === "differs" ? "text-muted-foreground" : "text-destructive") +
            " mt-1 truncate text-xs"}
        >
          {view.note}
        </p>
      ) : null;
    }
  }

  const approvalBody = questions ? (
    <AskQuestionCard
      title={input?.title}
      questions={questions}
      onSubmit={(answers) => card.decide(true, { answers })}
      onSkip={() => card.decide(false, { customMessage: "Skipped" })}
    />
  ) : (
    <div
      data-ask-questions-invalid
      role="alert"
      className="border-destructive/30 bg-destructive/5 flex flex-col gap-2 rounded-md border p-3"
    >
      <p className="text-destructive text-sm">
        Unable to display these questions. Review the raw arguments above or skip this request.
      </p>
      <Button
        type="button"
        variant="outline"
        onClick={() => card.decide(false, { customMessage: "Skipped invalid AskUserQuestion payload" })}
      >
        Skip
      </Button>
    </div>
  );
  return (
    <ToolCardFrame
      card={shownCard}
      approvalBody={approvalBody}
      resultBody={resultBody}
      hideDecision={resultBody !== undefined || (!!shownInput && card.decision === "approved")}
    />
  );
};
