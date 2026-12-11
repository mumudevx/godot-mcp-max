import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { ADDON_DIR } from "../helpers/paths.js";

/** Code of a GDScript file with comments and string literals removed. */
function codeOnly(source: string): string {
  return source
    .split("\n")
    .map((line) => line.replace(/"(?:[^"\\]|\\.)*"/g, '""').replace(/#.*$/, ""))
    .join("\n");
}

function scripts(dir: string): string[] {
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) return scripts(full);
    return entry.name.endsWith(".gd") ? [full] : [];
  });
}

describe("value parser safety", () => {
  it("no addon script calls anything that can construct objects or run code from text", () => {
    const forbidden = [/\bstr_to_var\s*\(/, /\bbytes_to_var(_with_objects)?\s*\(/, /\bExpression\b/, /\bJSON\.to_native\s*\(/, /\bdict_to_inst\s*\(/];
    const found: string[] = [];
    for (const file of scripts(ADDON_DIR)) {
      const code = codeOnly(fs.readFileSync(file, "utf8"));
      for (const pattern of forbidden) {
        if (pattern.test(code)) found.push(`${path.relative(ADDON_DIR, file)}: ${pattern}`);
      }
    }
    expect(found).toEqual([]);
  });

  it("the value parser creates no objects other than loading resources the caller named", () => {
    const code = codeOnly(fs.readFileSync(path.join(ADDON_DIR, "core", "value_parser.gd"), "utf8"));
    // RegEx.new() for its own patterns is the only .new() call.
    expect([...code.matchAll(/(\w+)\.new\(/g)].map((m) => m[1])).toEqual(["RegEx"]);
    expect([...code.matchAll(/\b(load|ResourceLoader\.load|instantiate|call|callv|set_script)\s*\(/g)].map((m) => m[0])).toEqual(["ResourceLoader.load("]);
  });
});
