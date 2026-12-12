#!/usr/bin/env node
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { ConfigError, parseArgs, SERVER_NAME, SERVER_VERSION, USAGE } from "./config.js";
import { createServer } from "./server.js";
import { stopAllRuns } from "./headless/process.js";
import { install, InstallError } from "./cli/install.js";
import { formatChecks, runDoctor } from "./cli/doctor.js";

// stdout carries MCP frames only. Everything else goes to stderr.
function fail(message: string): never {
  process.stderr.write(`[${SERVER_NAME}] ${message}\n`);
  process.exit(2);
}

async function main(): Promise<void> {
  let parsed;
  try {
    parsed = parseArgs(process.argv.slice(2));
  } catch (err) {
    if (err instanceof ConfigError) fail(`${err.message}\n\n${USAGE}`);
    throw err;
  }
  if (parsed.kind === "help") {
    process.stdout.write(USAGE);
    return;
  }
  if (parsed.kind === "version") {
    process.stdout.write(`${SERVER_VERSION}\n`);
    return;
  }
  if (parsed.kind === "install") {
    try {
      const report = install(parsed.args);
      process.stdout.write(report.lines.join("\n") + "\n");
    } catch (err) {
      if (!(err instanceof InstallError)) throw err;
      process.stderr.write(`[${SERVER_NAME}] install refused: ${err.message}\n`);
      process.exitCode = 1;
    }
    return;
  }
  if (parsed.kind === "doctor") {
    const { checks, exitCode } = await runDoctor(parsed.args);
    process.stdout.write(formatChecks(checks));
    process.exitCode = exitCode;
    return;
  }

  const { server, editor, tools } = createServer(parsed.config);
  const transport = new StdioServerTransport();

  let shuttingDown = false;
  const shutdown = (): void => {
    if (shuttingDown) return;
    shuttingDown = true;
    // Godot processes started by headless and export tools end with the server.
    stopAllRuns();
    editor.close();
    void server.close().finally(() => process.exit(0));
  };
  process.on("SIGINT", shutdown);
  process.on("SIGTERM", shutdown);
  process.stdin.on("end", shutdown);
  process.stdin.on("close", shutdown);

  await server.connect(transport);
  process.stderr.write(
    `[${SERVER_NAME}] ${SERVER_VERSION} ready on stdio with ${tools.length} tool(s): ${tools.map((t) => t.name).join(", ")}\n`,
  );
}

main().catch((err: unknown) => {
  fail(`fatal: ${err instanceof Error ? (err.stack ?? err.message) : String(err)}`);
});
