import { describe, expect, it } from "vitest";
import { markdownBody, splitFrontMatter } from "./markdown-front-matter";

describe("splitFrontMatter", () => {
  it("splits a YAML block closed by ---", () => {
    const text = "---\nname: x\nmetadata:\n  type: project\n---\nbody\n";
    expect(splitFrontMatter(text)).toEqual({ frontMatter: "name: x\nmetadata:\n  type: project", body: "body\n" });
  });

  it("accepts CRLF line endings", () => {
    const text = "---\r\nname: x\r\ntype: project\r\n---\r\n# Title\r\n";
    expect(splitFrontMatter(text)).toEqual({ frontMatter: "name: x\ntype: project", body: "# Title\r\n" });
  });

  it("accepts ... as the closer", () => {
    expect(splitFrontMatter("---\ntitle: a\n...\nbody")).toEqual({ frontMatter: "title: a", body: "body" });
  });

  it("leaves text without front matter unchanged", () => {
    const text = "# Title\n\nbody\n";
    expect(splitFrontMatter(text)).toEqual({ frontMatter: null, body: text });
    expect(markdownBody(text)).toBe(text);
  });

  it("renders an unclosed block as before", () => {
    const text = "---\nname: x\nbody without closer\n";
    expect(splitFrontMatter(text)).toEqual({ frontMatter: null, body: text });
  });

  it("ignores --- that is not on the first line", () => {
    const text = "intro\n---\nname: x\n---\nmore\n";
    expect(splitFrontMatter(text).frontMatter).toBeNull();
  });

  it("only takes the first block when --- appears later in the body", () => {
    const text = "---\na: 1\n---\nbody\n\n---\n\nafter rule\n";
    expect(splitFrontMatter(text)).toEqual({ frontMatter: "a: 1", body: "body\n\n---\n\nafter rule\n" });
  });

  it("handles an empty block", () => {
    expect(splitFrontMatter("---\n---\nbody")).toEqual({ frontMatter: "", body: "body" });
  });

  it("treats --- followed by a blank line as a thematic break", () => {
    const text = "---\n\ntext\n---\n";
    expect(splitFrontMatter(text).frontMatter).toBeNull();
  });

  it("requires the first line to be exactly ---", () => {
    expect(splitFrontMatter("----\na: 1\n---\n").frontMatter).toBeNull();
    expect(splitFrontMatter("--- x\na: 1\n---\n").frontMatter).toBeNull();
  });

  it("accepts a block at the end of the text with no body", () => {
    expect(splitFrontMatter("---\na: 1\n---")).toEqual({ frontMatter: "a: 1", body: "" });
  });

  it("returns the same object for the same text (memoised)", () => {
    const text = "---\na: 1\n---\nb";
    expect(splitFrontMatter(text)).toBe(splitFrontMatter(text));
  });
});
