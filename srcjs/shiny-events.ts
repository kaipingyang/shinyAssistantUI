// Shiny announces connection changes with jQuery (`$(document).trigger(...)`),
// which native addEventListener never receives. Listen through jQuery when the
// page has it, natively otherwise (tests, pages without jQuery). Plan 194.
type JQueryLike = (target: unknown) => {
  on: (event: string, handler: () => void) => void;
  off: (event: string, handler: () => void) => void;
};

export function onShinyEvent(name: string, handler: () => void, target: Document = document): () => void {
  const jq = (globalThis as { jQuery?: JQueryLike }).jQuery;
  if (typeof jq === "function") {
    jq(target).on(name, handler);
    return () => jq(target).off(name, handler);
  }
  target.addEventListener(name, handler);
  return () => target.removeEventListener(name, handler);
}
