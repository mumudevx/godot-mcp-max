import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { afterAll, describe, expect, it } from "vitest";
import { CappedText } from "../../src/headless/capped-text.js";
import { parseConfigFile } from "../../src/headless/config-file.js";
import { parseEngineOutput, stripAnsi } from "../../src/headless/engine-output.js";
import {
  candidates,
  findGodot,
  parseVersion,
  shortVersion,
  templatesDir,
  templatesVersionName,
  type GodotExecutable,
  type SearchDeps,
} from "../../src/headless/executable.js";
import {
  findPreset,
  maskedOptions,
  maskedPresetValues,
  missingTemplates,
  presetsForAnalysis,
  readCredentials,
  readExportPresets,
  requiredTemplates,
} from "../../src/headless/export-presets.js";
import { parseJUnit, splitSuiteName } from "../../src/headless/junit.js";
import { maskArgs, maskEnv, maskText } from "../../src/headless/mask.js";
import { listPackFiles } from "../../src/headless/pack-files.js";
import { GodotError } from "../../src/bridge/errors.js";

/** Pure parts of the headless and export toolsets, without Godot. */

const scratch = fs.mkdtempSync(path.join(os.tmpdir(), "godot-mcp-max-unit-"));
afterAll(() => fs.rmSync(scratch, { recursive: true, force: true }));

function fakeDeps(opts: { env?: NodeJS.ProcessEnv; platform?: NodeJS.Platform; executables: Record<string, string | null>; dirs?: Record<string, string[]>; links?: Record<string, string> }): SearchDeps & { probed: string[] } {
  const probed: string[] = [];
  return {
    env: opts.env ?? {},
    platform: opts.platform ?? "darwin",
    isExecutable: (p) => p in opts.executables,
    listDir: (p) => opts.dirs?.[p] ?? [],
    probeVersion: async (p) => {
      probed.push(p);
      return opts.executables[p] ?? null;
    },
    canonical: (p) => opts.links?.[p] ?? p,
    probed,
  };
}

const V472 = "4.7.2.stable.official.ed1daf0bf";

describe("finding Godot", () => {
  it("parses --version output, .NET builds and versions without a patch number", () => {
    expect(parseVersion(V472)).toEqual({ major: 4, minor: 7, patch: 2, status: "stable", build: "official", hash: "ed1daf0bf", dotnet: false });
    const mono = parseVersion("4.5.stable.mono.official.876b29033");
    expect(mono).toMatchObject({ major: 4, minor: 5, patch: 0, status: "stable", dotnet: true });
    expect(shortVersion(mono!)).toBe("4.5-stable");
    expect(templatesVersionName(mono!)).toBe("4.5.stable.mono");
    expect(templatesVersionName(parseVersion(V472)!)).toBe("4.7.2.stable");
    expect(parseVersion("4.6.beta2.custom_build.abc")).toMatchObject({ status: "beta2", build: "custom_build" });
    expect(parseVersion("usage: something")).toBeNull();
    expect(parseVersion("")).toBeNull();
  });

  it("searches in order: --godot, GODOT_BIN, GODOT, editor, endpoint, PATH, default locations; duplicates by real path are dropped", () => {
    const deps = fakeDeps({
      env: { GODOT_BIN: "/env/bin", GODOT: "/env/godot", PATH: "/usr/local/bin:/opt/homebrew/bin" },
      executables: {
        "/arg/godot": V472,
        "/env/bin": V472,
        "/env/godot": V472,
        "/editor/Godot": V472,
        "/endpoint/Godot": V472,
        "/opt/homebrew/bin/godot": V472,
        "/opt/homebrew/bin/Godot": V472,
        "/Applications/Godot.app/Contents/MacOS/Godot": V472,
        "/Applications/Godot_v4.6.app/Contents/MacOS/Godot": V472,
      },
      dirs: { "/Applications": ["Godot_v4.6.app", "Godot.app", "Other.app"] },
      links: {
        "/opt/homebrew/bin/godot": "/Applications/Godot.app/Contents/MacOS/Godot",
        "/opt/homebrew/bin/Godot": "/Applications/Godot.app/Contents/MacOS/Godot",
      },
    });
    const list = candidates({ godotArg: "/arg/godot", editorExecutable: "/editor/Godot", endpointExecutable: "/endpoint/Godot" }, deps);
    expect(list).toEqual([
      { path: "/arg/godot", source: "argument" },
      { path: "/env/bin", source: "environment", variable: "GODOT_BIN" },
      { path: "/env/godot", source: "environment", variable: "GODOT" },
      { path: "/editor/Godot", source: "editor" },
      { path: "/endpoint/Godot", source: "endpoint" },
      { path: "/opt/homebrew/bin/godot", source: "path" },
      { path: "/Applications/Godot_v4.6.app/Contents/MacOS/Godot", source: "default_location" },
    ]);
  });

  it("the first candidate that answers --version wins; the rest are listed without being run", async () => {
    const deps = fakeDeps({
      env: { PATH: "/a:/b" },
      executables: { "/a/godot": null, "/b/godot4": V472, "/Applications/Godot.app/Contents/MacOS/Godot": V472 },
      dirs: { "/Applications": ["Godot.app"] },
    });
    const result = await findGodot({}, deps);
    expect(result.found).toMatchObject({ path: "/b/godot4", version: "4.7.2-stable", source: "path", dotnet: false });
    expect(deps.probed).toEqual(["/a/godot", "/b/godot4"]);
    expect(result.candidates).toEqual([
      { path: "/a/godot", source: "path", problem: "did not print a Godot version for --version" },
      { path: "/Applications/Godot.app/Contents/MacOS/Godot", source: "default_location" },
    ]);
  });

  it("an explicit --godot or GODOT_BIN that is not Godot is an error, not a fall-through", async () => {
    const deps = fakeDeps({ env: { GODOT_BIN: "/not/there", PATH: "/b" }, executables: { "/b/godot": V472, "/fake": "Python 3.12" } });
    await expect(findGodot({}, deps)).rejects.toMatchObject({ code: "godot_not_found", message: expect.stringContaining("GODOT_BIN names /not/there") });
    const error = await findGodot({ godotArg: "/fake" }, deps).catch((e: unknown) => e);
    expect(error).toBeInstanceOf(GodotError);
    expect(error).toMatchObject({ code: "godot_not_found", message: expect.stringContaining("--godot names /fake") });
  });

  it("nothing found: found is null and searched names every place", async () => {
    const result = await findGodot({}, fakeDeps({ platform: "linux", env: { HOME: "/home/u", PATH: "/x" }, executables: {} }));
    expect(result.found).toBeNull();
    expect(result.searched).toEqual(expect.arrayContaining(["--godot (not given)", "GODOT_BIN (not set)", "PATH: godot, godot4, Godot", "default location: /usr/local/bin/godot"]));
  });

  it("templates folder per platform, and next to the executable in self-contained mode", () => {
    const exe = (p: string, full = V472): GodotExecutable => {
      const parts = parseVersion(full)!;
      return { path: p, version: shortVersion(parts), version_full: full, version_parts: parts, source: "path", dotnet: parts.dotnet };
    };
    const none = (): boolean => false;
    expect(templatesDir(exe("/Applications/Godot.app/Contents/MacOS/Godot"), { env: { HOME: "/Users/u" }, platform: "darwin" }, none)).toBe(
      "/Users/u/Library/Application Support/Godot/export_templates/4.7.2.stable",
    );
    expect(templatesDir(exe("/usr/bin/godot"), { env: { HOME: "/home/u" }, platform: "linux" }, none)).toBe("/home/u/.local/share/godot/export_templates/4.7.2.stable");
    expect(templatesDir(exe("/usr/bin/godot"), { env: { HOME: "/home/u", XDG_DATA_HOME: "/data" }, platform: "linux" }, none)).toBe("/data/godot/export_templates/4.7.2.stable");
    expect(templatesDir(exe("C:\\Godot\\godot.exe", "4.5.stable.mono.official.x"), { env: { APPDATA: "C:\\Users\\u\\AppData\\Roaming" }, platform: "win32" }, none)).toBe(
      "C:\\Users\\u\\AppData\\Roaming\\Godot\\export_templates\\4.5.stable.mono",
    );
    expect(templatesDir(exe("/opt/godot/godot"), { env: { HOME: "/home/u" }, platform: "linux" }, (p) => p === "/opt/godot/._sc_")).toBe(
      "/opt/godot/editor_data/export_templates/4.7.2.stable",
    );
  });
});

describe("CappedText", () => {
  it("keeps everything below the cap", () => {
    const t = new CappedText(10, 10);
    t.append("hello ");
    t.append("world");
    expect(t.truncated).toBe(false);
    expect(t.toString()).toBe("hello world");
  });

  it("keeps the head and the tail and says how much was cut", () => {
    const t = new CappedText(5, 5);
    for (let i = 0; i < 1000; i++) t.append(String(i % 10));
    expect(t.length).toBe(1000);
    expect(t.truncated).toBe(true);
    expect(t.toString()).toBe("01234\n[... 990 characters cut ...]\n56789");
  });
});

describe("engine output parser (Godot 4.7 samples)", () => {
  const ESC = "\u001b";
  it("removes colours", () => {
    expect(stripAnsi(`${ESC}[1;31mERROR:${ESC}[0;91m boom${ESC}[0m`)).toBe("ERROR: boom");
  });

  it("push_error with a GDScript backtrace takes the script frame and keeps the C++ location", () => {
    const text = [
      `${ESC}[1;31mERROR:${ESC}[0;91m errors: pushed${ESC}[0m`,
      `${ESC}[0;90m   at: push_error (core/variant/variant_utility.cpp:1024)${ESC}[0m`,
      `${ESC}[0;36m   GDScript backtrace (most recent call first):${ESC}[0m`,
      `${ESC}[0;90m       [0] _ready (res://headless/errors.gd:4)${ESC}[0m`,
      `${ESC}[0;90m       [1] helper (res://headless/other.gd:9)${ESC}[0m`,
      "plain output after",
    ].join("\n");
    expect(parseEngineOutput(text)).toEqual([
      {
        severity: "error",
        message: "errors: pushed",
        file: "res://headless/errors.gd",
        line: 4,
        function: "_ready",
        source: "core/variant/variant_utility.cpp:1024",
        backtrace: [
          { function: "_ready", file: "res://headless/errors.gd", line: 4 },
          { function: "helper", file: "res://headless/other.gd", line: 9 },
        ],
      },
    ]);
  });

  it("SCRIPT ERROR uses its at: line; a multi-line message and an engine error without backtrace", () => {
    const text = [
      'SCRIPT ERROR: Parse Error: Identifier "missing_name" not declared in the current scope.',
      "          at: GDScript::reload (res://.godot/mcp_max/headless/snippet.gd:7)",
      "ERROR: Cannot export project with preset \"Linux\" due to configuration errors:",
      "No export template found at the expected path:",
      "/x/export_templates/4.7.2.stable/linux_release.x86_64",
      "",
      "   at: _fs_changed (editor/editor_node.cpp:1157)",
      "WARNING: something odd",
      "   at: f (scene/main/node.cpp:10)",
    ].join("\n");
    const entries = parseEngineOutput(text);
    expect(entries[0]).toEqual({
      severity: "error",
      message: 'Parse Error: Identifier "missing_name" not declared in the current scope.',
      file: "res://.godot/mcp_max/headless/snippet.gd",
      line: 7,
      function: "GDScript::reload",
    });
    expect(entries[1]).toMatchObject({ severity: "error", file: "editor/editor_node.cpp", line: 1157 });
    expect(entries[1]?.message).toBe('Cannot export project with preset "Linux" due to configuration errors:\nNo export template found at the expected path:\n/x/export_templates/4.7.2.stable/linux_release.x86_64');
    expect(entries[2]).toMatchObject({ severity: "warning", message: "something odd" });
  });

  it("keeps at most maxEntries", () => {
    expect(parseEngineOutput(Array.from({ length: 10 }, (_, i) => `ERROR: e${i}`).join("\n"), 3)).toHaveLength(3);
  });
});

describe("masking", () => {
  it("masks credential-looking arguments and every env value", () => {
    expect(maskArgs(["--password=x", "--token", "abc", "--keystore-pass", "p", "API_KEY=k", "plain", "--level", "3"])).toEqual([
      "--password=***",
      "--token",
      "***",
      "--keystore-pass",
      "***",
      "API_KEY=***",
      "plain",
      "--level",
      "3",
    ]);
    expect(maskEnv({ A: "1", B: "2" })).toEqual({ A: "***", B: "***" });
    expect(maskText("value s3cret here s3cret", ["s3cret", "x"])).toBe("value *** here ***");
  });
});

describe("export presets and credentials", () => {
  const dir = path.join(scratch, "presets");
  fs.mkdirSync(path.join(dir, ".godot"), { recursive: true });
  fs.writeFileSync(
    path.join(dir, "export_presets.cfg"),
    `[preset.1]

name="Web"
platform="Web"
runnable=true
custom_features="a, \\"b\\""
export_filter="resources"
include_filter="*.json, data/*"
export_path="build/web/index.html"
export_files=PackedStringArray("res://main.tscn", "res://data/x.tres")
patches=PackedStringArray()
script_export_mode=2

[preset.1.options]

variant/thread_support=false
variant/extensions_support=false
html/head_include="<script>
var a = 1;
</script>"
progressive_web_app/icon_144x144=""

[preset.0]

name="Android"
platform="Android"
export_path=""

[preset.0.options]

gradle_build/use_gradle_build=false
keystore/debug="res://debug.keystore"
keystore/release_password=""
package/unique_name="org.example.\\$genname"
version/code=3
`,
  );
  fs.writeFileSync(path.join(dir, ".godot", "export_credentials.cfg"), `[preset.0.options]\n\nkeystore/release_password="topsecret"\nkeystore/release_user=""\n\n[preset.1]\n\nscript_encryption_key="abc"\n`);

  it("reads every preset in index order, with multi-line values and quotes", () => {
    const file = readExportPresets(dir);
    expect(file.exists).toBe(true);
    expect(file.presets.map((p) => [p.index, p.name, p.platform])).toEqual([
      [0, "Android", "Android"],
      [1, "Web", "Web"],
    ]);
    const web = file.presets[1]!;
    expect(web).toMatchObject({ runnable: true, custom_features: 'a, "b"', export_filter: "resources", include_filter: "*.json, data/*", export_files: ["res://main.tscn", "res://data/x.tres"], patches: [] });
    expect(web.options.get("html/head_include")).toBe("<script>\nvar a = 1;\n</script>");
    expect(file.presets[0]!.options.get("version/code")).toBe(3);
    expect(findPreset(file, "Web")).toBe(web);
    expect(findPreset(file, 1)).toBe(web);
    expect(findPreset(file, "0").name).toBe("Android");
    expect(() => findPreset(file, "iOS")).toThrow(/No export preset "iOS"/);
    expect(presetsForAnalysis(dir)).toEqual([
      { name: "Android", export_files: [], include_filter: "" },
      { name: "Web", export_files: ["res://main.tscn", "res://data/x.tres"], include_filter: "*.json, data/*" },
    ]);
  });

  it("a project without the file has no presets", () => {
    expect(readExportPresets(scratch)).toMatchObject({ exists: false, presets: [] });
    expect(() => findPreset(readExportPresets(scratch), 0)).toThrow(/has no export_presets.cfg/);
    expect(presetsForAnalysis(scratch)).toEqual([]);
  });

  it("never returns a credential value: credentials and secret-looking options become {set}", () => {
    const file = readExportPresets(dir);
    const credentials = readCredentials(dir);
    const android = maskedOptions(file.presets[0]!, credentials);
    expect(android).toEqual({
      "gradle_build/use_gradle_build": false,
      "keystore/debug": { set: true },
      "package/unique_name": "org.example.$genname",
      "version/code": 3,
      "keystore/release_password": { set: true },
      "keystore/release_user": { set: false },
    });
    const web = maskedPresetValues(file.presets[1]!, credentials);
    expect(web.script_encryption_key).toEqual({ set: true });
    expect(JSON.stringify([android, web])).not.toMatch(/topsecret|"abc"/);
  });

  it("template file names per platform and mode", () => {
    const [android, web] = readExportPresets(dir).presets;
    expect(requiredTemplates(android!, "release")).toEqual({ files: ["android_release.apk"] });
    expect(requiredTemplates(web!, "debug")).toEqual({ files: ["web_nothreads_debug.zip"] });
    const mk = (platform: string, options: Record<string, unknown> = {}) =>
      ({ ...android!, platform, options: new Map(Object.entries(options)) }) as typeof android & object;
    expect(requiredTemplates(mk("Linux"), "release")).toEqual({ files: ["linux_release.x86_64"] });
    expect(requiredTemplates(mk("Windows Desktop", { "binary_format/architecture": "arm64" }), "debug")).toEqual({ files: ["windows_debug_arm64.exe"] });
    expect(requiredTemplates(mk("macOS"), "debug")).toEqual({ files: ["macos.zip"] });
    expect(requiredTemplates(mk("Linux", { "custom_template/release": "res://t/linux" }), "release")).toEqual({ files: [], custom: "res://t/linux" });
    expect(requiredTemplates(mk("SomeConsole"), "release")).toBeNull();
    const templates = path.join(scratch, "templates");
    fs.mkdirSync(templates, { recursive: true });
    fs.writeFileSync(path.join(templates, "linux_debug.x86_64"), "");
    expect(missingTemplates(mk("Linux"), "debug", templates, dir)).toEqual({ missing: [], known: true });
    expect(missingTemplates(mk("Linux"), "release", templates, dir)).toEqual({ missing: [path.join(templates, "linux_release.x86_64")], known: true });
  });

  it("the config reader turns arrays into arrays and keeps other constructors as text", () => {
    const sections = parseConfigFile(`a=1\n[s]\nx=PackedStringArray("a", "b")\ny=Vector2(1, 2)\nz=[1, "two", true]\nw=null\nf=1.5\nn=-3\n; comment\n`);
    expect(Object.fromEntries(sections.get("s")!)).toEqual({ x: ["a", "b"], y: "Vector2(1, 2)", z: [1, "two", true], w: null, f: 1.5, n: -3 });
    expect(sections.get("")?.get("a")).toBe(1);
  });
});

describe("JUnit reader", () => {
  it("reads GUT's report: statuses, inner classes, failure and pending text", () => {
    const xml = `<?xml version="1.0" encoding="UTF-8"?>
<testsuites name="GutTests" failures="1" tests="4">
      <testsuite name="test/unit/test_math.gd" tests="3" failures="1" skipped="1" time="0.01">
            <testcase name="test_adds" assertions="1" status="pass" classname="test/unit/test_math.gd" time="0.001">
            </testcase>
            <testcase name="test_fails" assertions="1" status="fail" classname="test/unit/test_math.gd" time="0.001">
                  <failure message="failed"><![CDATA[[4] expected to equal [5]:  two &amp; two
    at line 7]]></failure>
            </testcase>
            <testcase name="test_pending" assertions="0" status="pending" classname="test/unit/test_math.gd" time="0.0">
                  <skipped message="pending"><![CDATA[not written yet]]></skipped>
            </testcase>
      </testsuite>
      <testsuite name="test/unit/test_math.gd.TestInner" tests="1" failures="0" skipped="0" time="0.0">
            <testcase name="test_inner" assertions="0" status="no asserts" classname="test/unit/test_math.gd.TestInner" time="0.0"/>
      </testsuite>
      <testsuite name="test/empty.gd" tests="0"/>
</testsuites>`;
    const report = parseJUnit(xml);
    expect(report.suites).toBe(3);
    expect(report.cases.map((c) => [c.script, c.inner_class, c.test, c.status])).toEqual([
      ["res://test/unit/test_math.gd", undefined, "test_adds", "pass"],
      ["res://test/unit/test_math.gd", undefined, "test_fails", "fail"],
      ["res://test/unit/test_math.gd", undefined, "test_pending", "pending"],
      ["res://test/unit/test_math.gd", "TestInner", "test_inner", "no asserts"],
    ]);
    expect(report.cases[1]?.failure).toBe("[4] expected to equal [5]:  two &amp; two\n    at line 7");
    expect(report.cases[2]?.skipped).toBe("not written yet");
    expect(splitSuiteName("res://a/test_b.gd")).toEqual({ script: "res://a/test_b.gd" });
  });
});

describe("pack listing", () => {
  function pck(version: number, names: string[]): Buffer {
    const entries = names.map((n) => {
      const name = Buffer.from(n, "utf8");
      const padded = Buffer.alloc(Math.ceil(name.length / 4) * 4);
      name.copy(padded);
      const head = Buffer.alloc(4);
      head.writeUInt32LE(padded.length);
      return Buffer.concat([head, padded, Buffer.alloc(8 + 8 + 16 + 4)]);
    });
    const count = Buffer.alloc(4);
    count.writeUInt32LE(names.length);
    const header = Buffer.alloc(version >= 3 ? 40 + 64 : 24 + 8 + 64);
    header.writeUInt32LE(0x43504447, 0);
    header.writeUInt32LE(version, 4);
    header.writeUInt32LE(4, 8);
    header.writeUInt32LE(7, 12);
    header.writeUInt32LE(2, 16);
    header.writeUInt32LE(0, 20);
    if (version >= 3) header.writeBigUInt64LE(BigInt(header.length), 32);
    return Buffer.concat([header, count, ...entries]);
  }

  function zip(names: string[]): Buffer {
    const central = names.map((n) => {
      const name = Buffer.from(n);
      const h = Buffer.alloc(46);
      h.writeUInt32LE(0x02014b50, 0);
      h.writeUInt16LE(name.length, 28);
      return Buffer.concat([h, name]);
    });
    const dir = Buffer.concat(central);
    const local = Buffer.alloc(4);
    local.writeUInt32LE(0x04034b50);
    const eocd = Buffer.alloc(22);
    eocd.writeUInt32LE(0x06054b50, 0);
    eocd.writeUInt16LE(names.length, 8);
    eocd.writeUInt16LE(names.length, 10);
    eocd.writeUInt32LE(dir.length, 12);
    eocd.writeUInt32LE(local.length, 16);
    return Buffer.concat([local, dir, eocd]);
  }

  it("lists .pck format 2 and 3+ and .zip packs as res:// paths", () => {
    const v3 = path.join(scratch, "a.pck");
    fs.writeFileSync(v3, pck(3, ["res://project.binary", "res://main.tscn.remap"]));
    expect(listPackFiles(v3)).toEqual({ format: "pck", version: 3, godot: "4.7.2", files: ["res://project.binary", "res://main.tscn.remap"] });
    const v2 = path.join(scratch, "b.pck");
    fs.writeFileSync(v2, pck(2, ["icon.svg"]));
    expect(listPackFiles(v2).files).toEqual(["res://icon.svg"]);
    const z = path.join(scratch, "c.zip");
    fs.writeFileSync(z, zip(["project.binary", "folder/", "folder/x.gdc"]));
    expect(listPackFiles(z)).toEqual({ format: "zip", files: ["res://project.binary", "res://folder/x.gdc"] });
    const other = path.join(scratch, "d.bin");
    fs.writeFileSync(other, "nothing");
    expect(() => listPackFiles(other)).toThrow(/neither/);
  });
});
