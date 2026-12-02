// OPT-028: the R <-> JS protocol manifest (inst/protocol/manifest.json) and the
// shared fixtures (inst/protocol/fixtures). The R side has the same checks in
// tests/testthat/test-protocol-manifest.R; tools/protocol.R updates the files.
import { readFileSync, readdirSync, statSync } from "node:fs";
import { join, relative } from "node:path";
import { describe, expect, it } from "vitest";
import { parseKiroCliState } from "./kiro-cli-addon";
import { parseClaudeKiroState } from "./claude-kiro-addon";
import { parseCopilotServiceAddon } from "./copilot-service-addon";

const root = join(__dirname, "..");
const srcjs = join(root, "srcjs");
const protocolDir = join(root, "inst", "protocol");

type Manifest = {
  messages: Record<string, { js: string[] }>;
  inputs: Record<string, { js: string[] }>;
  addons: Record<string, { js: string[]; messages: string[]; inputs: string[]; r_only?: boolean }>;
};
const manifest: Manifest = JSON.parse(readFileSync(join(protocolDir, "manifest.json"), "utf8"));

const walk = (dir: string): string[] =>
  readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    return statSync(path).isDirectory() ? walk(path) : [path];
  });

const sources = walk(srcjs)
  .filter((f) => /\.(ts|tsx)$/.test(f) && !/\.test\.|legacy/.test(f))
  .map((f) => ({ file: relative(srcjs, f), text: readFileSync(f, "utf8") }));

const collect = (pattern: RegExp) => {
  const names = new Set<string>();
  for (const { text } of sources) for (const m of text.matchAll(pattern)) names.add(m[1]);
  return [...names].sort();
};

describe("protocol manifest (JS side)", () => {
  it("lists exactly the message names the widget handles", () => {
    expect(collect(/\}:([a-z][a-z0-9-]+)`/g)).toEqual(Object.keys(manifest.messages).sort());
  });

  it("lists exactly the input names the widget sets", () => {
    const inputs = new Set([
      ...collect(/\}_([a-z][a-z0-9_]+)`/g),
      ...collect(/\bsend\("([a-z][a-z0-9_]+)"/g),
    ]);
    expect([...inputs].sort()).toEqual(Object.keys(manifest.inputs).sort());
  });

  it("names the files that use each message and input", () => {
    const files = new Set(sources.map((s) => s.file));
    for (const section of [manifest.messages, manifest.inputs]) {
      for (const [name, entry] of Object.entries(section)) {
        expect(entry.js.length, name).toBeGreaterThan(0);
        for (const f of entry.js) expect(files.has(f), `${name}: ${f}`).toBe(true);
      }
    }
  });

  it("every addon the widget reads is in the manifest", () => {
    const read = collect(/addons(?:\.| as Record<string, unknown>\)\.)([a-zA-Z]+)/g);
    for (const key of read) expect(Object.keys(manifest.addons), key).toContain(key);
  });
});

// Parsers per fixture folder (= addon key). A new fixture folder needs one here.
const parsers: Record<string, (value: unknown) => unknown> = {
  kiroCli: parseKiroCliState,
  claudeKiro: parseClaudeKiroState,
  copilotService: (value) =>
    parseCopilotServiceAddon({ addons: { copilotService: { version: 1, state: value } } })?.state,
};

describe("shared protocol fixtures (JS side)", () => {
  const dir = join(protocolDir, "fixtures");
  const folders = readdirSync(dir).filter((d) => statSync(join(dir, d)).isDirectory());

  it("has a parser for every fixture folder, and every folder is a manifest addon", () => {
    for (const folder of folders) {
      expect(Object.keys(parsers), folder).toContain(folder);
      expect(Object.keys(manifest.addons), folder).toContain(folder);
    }
  });

  for (const folder of folders) {
    for (const file of readdirSync(join(dir, folder)).filter((f) => f.endsWith(".json"))) {
      it(`${folder}/${file}: parsed without losing a field`, () => {
        const value = JSON.parse(readFileSync(join(dir, folder, file), "utf8"));
        const parsed = parsers[folder]?.(value);
        expect(parsed, `${folder}/${file} was rejected`).toBeDefined();
        expect(parsed).toEqual(value);
      });
    }
  }
});
