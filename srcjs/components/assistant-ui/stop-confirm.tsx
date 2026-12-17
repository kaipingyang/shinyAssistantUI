// 0.5.8.9057: Stop interrupts the reply, and Claude Code then also ends every
// background sub-agent of the conversation. When some run, Stop (button or Esc in
// the composer) first asks; with none it stops at once as before. The count comes
// from the background activity the page already has; no R message, no timer.
import { createContext, useCallback, useMemo, useState, type FC, type PropsWithChildren } from "react";
import { Button } from "@/components/ui/button";
import { Dialog, DialogClose, DialogContent, DialogDescription, DialogTitle } from "@/components/ui/dialog";
import { countInterruptEndedAgents, type BackgroundActivity } from "@/task-monitor";

export function stopConfirmMessage(count: number): string {
  return `Stopping will also end ${count} background agent${count === 1 ? "" : "s"}. Stop anyway?`;
}

export type StopConfirmGate = {
  /** True when the confirm dialog opened (the caller must not stop now). */
  confirmStop: () => boolean;
  /** Stop, asking first when background agents run. */
  requestStop: () => void;
};

export const StopConfirmContext = createContext<StopConfirmGate | null>(null);

export const StopConfirmProvider: FC<PropsWithChildren<{
  cancel: () => void;
  getActivity?: (now: number) => BackgroundActivity;
}>> = ({ cancel, getActivity, children }) => {
  const [pending, setPending] = useState(0);
  const confirmStop = useCallback(() => {
    const count = countInterruptEndedAgents(getActivity?.(Date.now()));
    if (count <= 0) return false;
    setPending(count);
    return true;
  }, [getActivity]);
  const requestStop = useCallback(() => {
    if (!confirmStop()) cancel();
  }, [confirmStop, cancel]);
  const gate = useMemo<StopConfirmGate>(() => ({ confirmStop, requestStop }), [confirmStop, requestStop]);
  return (
    <StopConfirmContext.Provider value={gate}>
      {children}
      <Dialog open={pending > 0} onOpenChange={(open) => { if (!open) setPending(0); }}>
        <DialogContent
          data-slot="aui_stop_confirm"
          data-agent-count={String(pending)}
          showCloseButton={false}
          className="w-[min(24rem,90vw)] gap-0"
        >
          <DialogTitle className="text-base font-semibold">Stop this reply?</DialogTitle>
          <DialogDescription className="text-muted-foreground mt-1.5 text-sm">
            {stopConfirmMessage(pending)}
          </DialogDescription>
          <div className="mt-4 flex justify-end gap-2">
            <DialogClose render={<Button variant="outline" size="sm" data-stop-cancel>Cancel</Button>} />
            <Button
              variant="destructive"
              size="sm"
              data-stop-confirm
              onClick={() => {
                setPending(0);
                cancel();
              }}
            >
              Stop
            </Button>
          </div>
        </DialogContent>
      </Dialog>
    </StopConfirmContext.Provider>
  );
};
