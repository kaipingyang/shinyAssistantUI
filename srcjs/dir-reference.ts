// 0.5.8.9046: where a click on a confirmed inline folder reference goes. A folder in
// the project opens the inspector's Project tab at it; the Project tab only covers the
// project, so any other folder (or every folder when there is no Project tab) goes to
// RStudio's Files pane. Null: nothing can show it, so the reference stays plain.
// 0.5.8.9050: InlineDirRef sends a "files-pane" name click to the Files tab instead
// when the Files tab can list the folder; the hover card keeps "Show in Files pane".
import type { DirReference } from "./file-reference";

export type DirReferenceAction =
  | { kind: "project"; projectPath: string }
  | { kind: "files-pane"; path: string };

export function dirReferenceAction(
  dir: DirReference | null | undefined,
  available: { projectTab: boolean; filesPane: boolean },
): DirReferenceAction | null {
  if (!dir) return null;
  if (available.projectTab && dir.projectPath !== undefined) return { kind: "project", projectPath: dir.projectPath };
  if (available.filesPane) return { kind: "files-pane", path: dir.path };
  return null;
}
