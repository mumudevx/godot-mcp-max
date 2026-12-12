import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { EditorClient } from "./bridge/editor-client.js";
import { findProject } from "./bridge/discovery.js";
import { RichResult } from "./tools/results.js";
import { GodotError } from "./bridge/errors.js";
import { SERVER_NAME, SERVER_VERSION, type ServerConfig } from "./config.js";
import { waitForEditor } from "./tools/connection.js";
import { compareVersions, selectTools, toolsetNames, type ToolContext, type ToolDefinition } from "./tools/manifest.js";
import { getFilesystemTree, searchFiles, searchInFiles } from "./tools/files.js";
import {
  addAutoload,
  getProjectInfo,
  getInputActions,
  getProjectSettings,
  projectPathToUid,
  removeAutoload,
  setInputAction,
  setProjectSetting,
  uidToProjectPath,
} from "./tools/project.js";
import { SCENE_TOOLS } from "./tools/scene.js";
import { NODE_TOOLS } from "./tools/node.js";
import { SCRIPT_TOOLS } from "./tools/script.js";
import { EDITOR_TOOLS } from "./tools/editor.js";
import { RUNTIME_TOOLS } from "./tools/runtime.js";
import { RESOURCE_TOOLS } from "./tools/resource.js";
import { SHADER_TOOLS } from "./tools/shader.js";
import { VISUAL_TOOLS } from "./tools/visual.js";
import { INPUT_TOOLS } from "./tools/input.js";
import { TESTING_TOOLS } from "./tools/testing.js";
import { ANIMATION_TOOLS } from "./tools/animation.js";
import { PHYSICS_TOOLS } from "./tools/physics.js";
import { NAVIGATION_TOOLS } from "./tools/navigation.js";
import { AUDIO_TOOLS } from "./tools/audio.js";
import { TILEMAP_TOOLS } from "./tools/tilemap.js";
import { UI_TOOLS } from "./tools/ui.js";
import { BATCH_TOOLS } from "./tools/batch.js";
import { ANALYSIS_TOOLS } from "./tools/analysis.js";
import { HEADLESS_TOOLS } from "./tools/headless.js";
import { EXPORT_TOOLS } from "./tools/export.js";
import { LOOKDEV_TOOLS } from "./tools/lookdev.js";
import { VFX_TOOLS } from "./tools/vfx.js";

/** Every tool the server knows, in registration order. */
export const ALL_TOOLS: readonly ToolDefinition[] = [
  waitForEditor,
  getProjectInfo,
  getFilesystemTree,
  searchFiles,
  searchInFiles,
  getProjectSettings,
  uidToProjectPath,
  projectPathToUid,
  setProjectSetting,
  addAutoload,
  removeAutoload,
  getInputActions,
  setInputAction,
  ...SCENE_TOOLS,
  ...NODE_TOOLS,
  ...SCRIPT_TOOLS,
  ...EDITOR_TOOLS,
  ...RUNTIME_TOOLS,
  ...RESOURCE_TOOLS,
  ...SHADER_TOOLS,
  ...VISUAL_TOOLS,
  ...INPUT_TOOLS,
  ...TESTING_TOOLS,
  ...ANIMATION_TOOLS,
  ...PHYSICS_TOOLS,
  ...NAVIGATION_TOOLS,
  ...AUDIO_TOOLS,
  ...TILEMAP_TOOLS,
  ...UI_TOOLS,
  ...BATCH_TOOLS,
  ...ANALYSIS_TOOLS,
  ...HEADLESS_TOOLS,
  ...EXPORT_TOOLS,
  ...LOOKDEV_TOOLS,
  ...VFX_TOOLS,
];

export interface CreateServerOptions {
  /** Defaults to ALL_TOOLS. Tests pass their own lists. */
  tools?: readonly ToolDefinition[];
  /** Defaults to a client that discovers the project from the config. */
  editor?: EditorClient;
  /** Diagnostics sink; defaults to stderr. */
  log?: (message: string) => void;
}

export interface CreatedServer {
  server: McpServer;
  editor: EditorClient;
  /** The tools that were registered. */
  tools: ToolDefinition[];
}

function logToStderr(message: string): void {
  process.stderr.write(`[${SERVER_NAME}] ${message}\n`);
}

/**
 * Text block plus structuredContent carrying the same JSON. A RichResult
 * adds its images as image blocks after the text.
 */
export function successResult(result: Record<string, unknown> | RichResult): CallToolResult {
  const structured = result instanceof RichResult ? result.structured : result;
  const images = result instanceof RichResult ? result.images : [];
  return {
    content: [
      { type: "text", text: JSON.stringify(structured, null, 2) },
      ...images.map((image) => ({ type: "image" as const, data: image.data, mimeType: image.mimeType })),
    ],
    structuredContent: structured,
  };
}

/** isError result with code, message and hint in the text. */
export function errorResult(error: unknown): CallToolResult {
  const godotError =
    error instanceof GodotError
      ? error
      : new GodotError("internal", error instanceof Error ? error.message : String(error));
  const info = godotError.toJSON();
  return {
    isError: true,
    content: [{ type: "text", text: JSON.stringify({ error: info }, null, 2) }],
    structuredContent: { error: info },
  };
}

async function checkMinGodot(tool: ToolDefinition, ctx: ToolContext): Promise<void> {
  if (!tool.usesEditor || !tool.minGodot) return;
  const hello = await ctx.editor.connect();
  if (compareVersions(hello.godot_version, tool.minGodot) < 0) {
    throw new GodotError(
      "unsupported_version",
      `${tool.name} needs Godot ${tool.minGodot} or newer; the editor is ${hello.godot_version}.`,
      `Open the project in Godot ${tool.minGodot} or newer.`,
    );
  }
}

/** Builds the MCP server and registers the selected tools. */
export function createServer(config: ServerConfig, options: CreateServerOptions = {}): CreatedServer {
  const log = options.log ?? logToStderr;
  const allTools = options.tools ?? ALL_TOOLS;
  const tools = selectTools(allTools, { includeWip: config.includeWip, toolsets: config.toolsets });

  if (config.toolsets) {
    const known = new Set(toolsetNames(allTools));
    for (const name of config.toolsets) {
      if (!known.has(name)) log(`unknown toolset "${name}" ignored; known toolsets: ${[...known].join(", ")}`);
    }
  }

  const editor =
    options.editor ??
    new EditorClient({
      locateProject: () => findProject({ projectArg: config.projectArg, env: config.env, cwd: config.cwd }),
      requestTimeoutMs: config.requestTimeoutMs,
      log,
    });
  const ctx: ToolContext = { editor, config };

  const server = new McpServer(
    { name: SERVER_NAME, version: SERVER_VERSION },
    { capabilities: { tools: {} } },
  );

  for (const tool of tools) {
    server.registerTool(
      tool.name,
      {
        title: tool.title,
        description: tool.description,
        inputSchema: tool.input,
      },
      async (args: unknown, extra: { signal?: AbortSignal }): Promise<CallToolResult> => {
        try {
          await checkMinGodot(tool, ctx);
          const callCtx: ToolContext = extra?.signal ? { ...ctx, signal: extra.signal } : ctx;
          const result = await tool.handler(args as never, callCtx);
          return successResult(result);
        } catch (error) {
          return errorResult(error);
        }
      },
    );
  }

  return { server, editor, tools };
}
