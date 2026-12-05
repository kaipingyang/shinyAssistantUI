"use client";

// Plan 200 (OPT-038 step 6): artifacts live in the inspector drawer (tab
// "artifacts") instead of a separate 45 % side panel; a status-line entry
// "Artifacts n" opens it.
import type { FC } from "react";
import { FileTextIcon } from "lucide-react";
import { cn } from "@/lib/utils";
import { ArtifactPanel, type Artifact } from "../../artifact-panel";

export const ArtifactsTab: FC<{
  artifacts: Artifact[];
  activeId: string | null;
  onOpen: (id: string) => void;
  onClose: () => void;
}> = ({ artifacts, activeId, onOpen, onClose }) => {
  const active = artifacts.find((artifact) => artifact.id === activeId) ?? null;
  return (
    <div className="flex h-full min-h-0 flex-col" data-slot="aui_artifacts_tab">
      {(artifacts.length > 1 || !active) && (
        <div className="flex shrink-0 flex-wrap gap-1 border-b border-border p-2" role="list" data-slot="aui_artifact_list">
          {artifacts.map((artifact) => (
            <button key={artifact.id} type="button" role="listitem" data-slot="aui_artifact_item"
              data-artifact-id={artifact.id} aria-current={artifact.id === activeId}
              onClick={() => onOpen(artifact.id)}
              className={cn("flex max-w-full items-center gap-1 rounded-md border px-2 py-0.5 !text-xs",
                artifact.id === activeId ? "border-primary/40 bg-muted text-foreground" : "border-border text-muted-foreground hover:bg-muted/60")}>
              <FileTextIcon className="size-3 shrink-0" aria-hidden />
              <span className="truncate">{artifact.title}</span>
            </button>
          ))}
        </div>
      )}
      <div className="min-h-0 flex-1">
        {active
          ? <ArtifactPanel artifact={active} onClose={onClose} />
          : <p className="!mb-0 p-3 text-xs text-muted-foreground">Choose an artifact to view it.</p>}
      </div>
    </div>
  );
};

/** Status-line entry for artifacts; opens the inspector tab directly. */
export const ArtifactsStatusEntry: FC<{ count: number; onOpen: () => void }> = ({ count, onOpen }) => {
  if (count <= 0) return null;
  return (
    <button type="button" data-slot="aui_artifacts_status" onClick={onOpen} title="Artifacts"
      className="aui-status-entry flex shrink-0 items-center gap-1 rounded-md px-1 py-0.5 text-xs text-muted-foreground hover:bg-muted/60">
      <FileTextIcon className="size-3" aria-hidden />
      <span>{count === 1 ? "1 artifact" : `${count} artifacts`}</span>
    </button>
  );
};
