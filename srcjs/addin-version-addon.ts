// LOCAL-011 (0.5.7.9055): which shinyAssistantUI the addin runs.
// R declares config.addons.addinVersion {version: 1, package, mode, library}; the
// library is a label ("Home library", "Dev shared", …), never a path.

export type AddinVersionInfo = { package: string; mode: string; library: string };

export function parseAddinVersionAddon(config: Record<string, unknown> | undefined): AddinVersionInfo | undefined {
  const addons = config?.addons;
  if (!addons || typeof addons !== "object") return undefined;
  const raw = (addons as Record<string, unknown>).addinVersion as Record<string, unknown> | undefined;
  if (!raw || raw.version !== 1) return undefined;
  const str = (value: unknown) => (typeof value === "string" ? value : "");
  const pkg = str(raw.package);
  if (!pkg) return undefined;
  return { package: pkg, mode: str(raw.mode), library: str(raw.library) || "other library" };
}

export function addinVersionText(info: AddinVersionInfo): string {
  return ["shinyAssistantUI " + info.package, info.mode, info.library].filter(Boolean).join(" · ");
}
