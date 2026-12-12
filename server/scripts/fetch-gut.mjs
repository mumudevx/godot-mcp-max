#!/usr/bin/env node
// Downloads the pinned GUT release (https://github.com/bitwes/Gut) into
// server/.cache/gut/<version>/gut, a git-ignored cache the run_gut_tests
// tests copy into their temp projects. GUT is not part of this repository.
// The archive's SHA-256 is checked before anything is unpacked.
import { execFileSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

export const GUT_VERSION = "9.7.1";
const URL = `https://codeload.github.com/bitwes/Gut/tar.gz/refs/tags/v${GUT_VERSION}`;
const SHA256 = "6da99c4e9228d9bec3fb4bd1730a487770a989f0f511dac82a2897a964613385";

const here = path.dirname(fileURLToPath(import.meta.url));
const target = path.resolve(here, "..", ".cache", "gut", GUT_VERSION, "gut");

if (fs.existsSync(path.join(target, "gut_cmdln.gd"))) {
  process.stdout.write(`GUT ${GUT_VERSION} is already in ${target}\n`);
  process.exit(0);
}

const response = await fetch(URL);
if (!response.ok) {
  process.stderr.write(`Download failed: ${response.status} ${response.statusText} (${URL})\n`);
  process.exit(1);
}
const archive = Buffer.from(await response.arrayBuffer());
const digest = crypto.createHash("sha256").update(archive).digest("hex");
if (digest !== SHA256) {
  process.stderr.write(`Checksum mismatch for ${URL}: expected ${SHA256}, got ${digest}. Nothing was unpacked.\n`);
  process.exit(1);
}

const work = fs.mkdtempSync(path.join(os.tmpdir(), "godot-mcp-max-gut-"));
try {
  const file = path.join(work, "gut.tar.gz");
  fs.writeFileSync(file, archive);
  const unpacked = path.join(work, "unpacked");
  fs.mkdirSync(unpacked);
  execFileSync("tar", ["-xzf", file, "-C", unpacked], { stdio: "inherit" });
  const top = fs.readdirSync(unpacked).find((name) => fs.existsSync(path.join(unpacked, name, "addons", "gut", "gut_cmdln.gd")));
  if (!top) throw new Error("The archive has no addons/gut/gut_cmdln.gd.");
  fs.rmSync(target, { recursive: true, force: true });
  fs.mkdirSync(path.dirname(target), { recursive: true });
  fs.cpSync(path.join(unpacked, top, "addons", "gut"), target, { recursive: true });
  process.stdout.write(`GUT ${GUT_VERSION} (sha256 ${digest}) is in ${target}\n`);
} finally {
  fs.rmSync(work, { recursive: true, force: true });
}
