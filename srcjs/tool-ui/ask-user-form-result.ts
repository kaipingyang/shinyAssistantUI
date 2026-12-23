// 0.5.9.9005: whether a finished AskUserForm call is one the A2UI summary below the
// card already shows (submitted, or cancelled by the user / Stop / timeout). Such a
// card hides its arguments and raw Result block. "unavailable" (the form was never
// shown) and any other shape keep the ordinary blocks.
const SHOWN_CANCEL_REASONS = new Set(["user", "stopped", "timeout", "cancelled"]);

const isRecord = (value: unknown): value is Record<string, unknown> =>
  Boolean(value) && typeof value === "object" && !Array.isArray(value);

function resultBody(result: unknown): unknown {
  let value = result;
  if (Array.isArray(value)) {
    if (value.length !== 1 || !isRecord(value[0]) || value[0].type !== "text") return undefined;
    value = value[0].text;
  }
  if (typeof value === "string") {
    const text = value.trim();
    if (!text.startsWith("{")) return undefined;
    try {
      return JSON.parse(text);
    } catch {
      return undefined;
    }
  }
  return value;
}

export function askUserFormSettled(result: unknown): boolean {
  const body = resultBody(result);
  if (!isRecord(body) || !isRecord(body.values)) return false;
  if (body.submitted === true) return true;
  return body.submitted === false && typeof body.reason === "string" &&
    SHOWN_CANCEL_REASONS.has(body.reason);
}
