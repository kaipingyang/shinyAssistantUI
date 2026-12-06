"use client";

import type { FC } from "react";
import { PackageIcon } from "lucide-react";
import { packageWatchText, type PackageWatchStatus } from "../../package-watch-addon";
import type { AddinQuitView } from "../../addin-quit-addon";
import { QuitAddinButton } from "./quit-addin-button";

/**
 * Plan 210: the package was reinstalled while this addin runs. Shown at the top
 * with the Quit button (Background Job); never restarts by itself.
 */
export const PackageChangedBanner: FC<{
  status: PackageWatchStatus | undefined;
  quit: AddinQuitView | undefined;
  activeReplies: number;
  backgroundTasks: number;
}> = ({ status, quit, activeReplies, backgroundTasks }) => {
  const message = packageWatchText(status, !!quit);
  if (!message || !status) return null;
  return (
    <div
      role="status"
      data-slot="aui_package_changed"
      data-state={status.state}
      className="fixed inset-x-0 top-12 z-[100000] mx-auto flex w-fit max-w-[calc(100%-1rem)] flex-wrap items-center gap-2 rounded-lg border border-amber-300 bg-amber-50 px-3 py-2 text-sm text-amber-900 shadow-lg"
    >
      <PackageIcon className="size-4 shrink-0" aria-hidden />
      <span className="aui-notice-text" data-slot="aui_package_changed_text">{message}</span>
      {quit && (
        <QuitAddinButton view={quit} activeReplies={activeReplies} backgroundTasks={backgroundTasks}
          label="Quit" className="border border-amber-400 bg-white text-amber-900 hover:bg-amber-100 hover:text-amber-900" />
      )}
    </div>
  );
};
