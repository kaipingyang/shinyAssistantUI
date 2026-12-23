// 0.5.9.9006: the questions and answers of a settled AskUserForm, shown in the card
// body (live and from history), in the AskUserQuestion card's read-only style.
import {
  askUserFormCancelledText,
  askUserFormRows,
  askUserFormTitle,
  type AskUserFormOutcome,
} from "./ask-user-form-result";

export function AskUserFormAnswers({ args, outcome }: { args: unknown; outcome: AskUserFormOutcome }) {
  const title = askUserFormTitle(args);
  if (outcome.kind === "cancelled") {
    return (
      <p data-form-cancelled className="text-muted-foreground mt-1 text-xs">
        {askUserFormCancelledText(outcome.reason)}
      </p>
    );
  }
  const rows = askUserFormRows(args, outcome.values);
  return (
    <div
      data-arg-view="form-answers"
      className="aui-tool-questions bg-muted/50 mt-1 flex flex-col gap-2 rounded-md p-2.5 text-xs"
    >
      {title && <p data-form-title className="text-foreground font-semibold">{title}</p>}
      {rows.map((row) => (
        <div key={row.name} data-form-answer={row.name} className="flex flex-col gap-1">
          <p className="text-foreground font-medium">{row.label}</p>
          {row.answer.kind === "options" ? (
            <ul className="flex flex-col gap-0.5 ps-1">
              {row.answer.items.map((item, i) => (
                <li key={i} data-form-option={item} className="flex items-start gap-1.5 font-medium">
                  <span data-question-check aria-label="Selected" className="text-green-600 dark:text-green-400">{"\u2713"}</span>
                  <span className="text-foreground/90 whitespace-pre-wrap">{item}</span>
                </li>
              ))}
            </ul>
          ) : (
            <div className="bg-background/70 rounded px-2 py-1">
              {row.answer.kind === "text" ? (
                <span data-form-answer-text className="text-foreground whitespace-pre-wrap break-words">{row.answer.text}</span>
              ) : (
                <span data-form-answer-none className="text-muted-foreground">{"\u2014"}</span>
              )}
            </div>
          )}
        </div>
      ))}
    </div>
  );
}
