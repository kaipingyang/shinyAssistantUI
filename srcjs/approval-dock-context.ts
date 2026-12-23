// 0.5.9.9008: where a tool card is drawn. "list": in the thread's message list
// while the approval dock shows waiting requests (the card keeps a one-line row);
// "dock": the dock's own copy (Approve / Deny); "inline": anywhere else (as before).
import { createContext } from "react";

export type ApprovalDockRole = "inline" | "list" | "dock";

export const ApprovalDockRoleContext = createContext<ApprovalDockRole>("inline");
