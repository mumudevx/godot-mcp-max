import { McpServer, type RegisteredTool } from "@modelcontextprotocol/sdk/server/mcp.js";
import { CallToolRequestSchema, ListToolsRequestSchema, type CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { EditorClient } from "./bridge/editor-client.js";
import { findProject } from "./bridge/discovery.js";
import { PassThroughResult, RichResult } from "./tools/results.js";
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
import { TOOLSET_TOOLS, type ToolsetChange, type ToolsetInfo, type ToolsetSwitch } from "./tools/toolsets.js";
import { TOOL_SEARCH_TOOLS } from "./tools/tool-search.js";
import { ALWAYS_ON_TOOLS, PROFILES, TOOLSET_PURPOSES, resolveToolsets } from "./profiles.js";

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
  ...TOOLSET_TOOLS,
  ...TOOL_SEARCH_TOOLS,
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
  /** The tools listed at the start of the session (the active toolsets plus the always-on tools). */
  tools: ToolDefinition[];
  /** Turns toolsets on and off during the session. */
  toolsets: ToolsetSwitch;
}

function logToStderr(message: string): void {
  process.stderr.write(`[${SERVER_NAME}] ${message}\n`);
}

/**
 * Text block plus structuredContent carrying the same JSON. A RichResult
 * adds its images as image blocks after the text.
 */
export function successResult(result: Record<string, unknown> | RichResult | PassThroughResult): CallToolResult {
  if (result instanceof PassThroughResult) return result.result as CallToolResult;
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

/**
 * The session's toolsets. Every tool the configuration allows (stable, plus
 * wip with the flag) is registered with the MCP server; tools of toolsets that
 * are off are registered disabled, so they are not listed, and a call to one
 * is refused with a hint to turn its toolset on.
 */
class SessionToolsets implements ToolsetSwitch {
  readonly profile: string | undefined;
  private readonly active: Set<string>;
  private readonly byToolset = new Map<string, ToolDefinition[]>();
  private readonly registered = new Map<string, RegisteredTool>();
  private readonly all: readonly ToolDefinition[];

  constructor(
    private readonly server: McpServer,
    tools: readonly ToolDefinition[],
    initial: readonly string[] | undefined,
    profile: string | undefined,
  ) {
    this.profile = profile;
    this.all = [...tools];
    for (const tool of tools) {
      const list = this.byToolset.get(tool.toolset) ?? [];
      list.push(tool);
      this.byToolset.set(tool.toolset, list);
    }
    this.active = new Set(initial ?? this.byToolset.keys());
  }

  register(tool: ToolDefinition, registered: RegisteredTool): void {
    this.registered.set(tool.name, registered);
    registered.enabled = this.isListed(tool);
  }

  isListed(tool: ToolDefinition): boolean {
    return ALWAYS_ON_TOOLS.includes(tool.name) || this.active.has(tool.toolset);
  }

  catalogue(): readonly ToolDefinition[] {
    return this.all;
  }

  listed(name: string): boolean {
    const tool = this.all.find((t) => t.name === name);
    return tool !== undefined && this.isListed(tool);
  }

  /** The toolset of a registered tool that is off, or null. */
  disabledToolset(name: string): string | null {
    for (const [toolset, list] of this.byToolset) {
      const tool = list.find((t) => t.name === name);
      if (tool) return this.isListed(tool) ? null : toolset;
    }
    return null;
  }

  private names(): string[] {
    const ordered = Object.keys(TOOLSET_PURPOSES).filter((n) => this.byToolset.has(n));
    for (const n of [...this.byToolset.keys()].sort()) if (!ordered.includes(n)) ordered.push(n);
    return ordered;
  }

  list(): ToolsetInfo[] {
    return this.names().map((name) => ({
      name,
      purpose: TOOLSET_PURPOSES[name] ?? "",
      tools: this.byToolset.get(name)?.length ?? 0,
      enabled: this.active.has(name),
    }));
  }

  profiles(): Record<string, { toolsets: string[]; purpose: string }> {
    const out: Record<string, { toolsets: string[]; purpose: string }> = {};
    for (const [name, profile] of Object.entries(PROFILES)) {
      out[name] = { toolsets: profile.toolsets === "all" ? this.names() : [...profile.toolsets], purpose: profile.purpose };
    }
    return out;
  }

  listedCount(): number {
    let n = 0;
    for (const list of this.byToolset.values()) for (const tool of list) if (this.isListed(tool)) n++;
    return n;
  }

  apply(change: { enable: string[]; disable: string[]; profile?: string }): ToolsetChange {
    const known = this.names();
    const unknown = [...change.enable, ...change.disable].filter((n) => !this.byToolset.has(n));
    if (unknown.length > 0) {
      throw new GodotError("invalid_params", `Unknown toolset(s): ${unknown.join(", ")}.`, `Known toolsets: ${known.join(", ")}.`, {
        unknown,
        known,
      });
    }
    if (change.profile !== undefined && !PROFILES[change.profile]) {
      throw new GodotError(
        "invalid_params",
        `Unknown profile "${change.profile}".`,
        `Known profiles: ${Object.keys(PROFILES).join(", ")}.`,
      );
    }
    const before = new Set(this.active);
    const toolsBefore = this.listedCount();
    if (change.profile !== undefined) {
      const fromProfile = resolveToolsets(change.profile, undefined) ?? known;
      this.active.clear();
      for (const n of fromProfile) if (this.byToolset.has(n)) this.active.add(n);
    }
    for (const n of change.enable) this.active.add(n);
    for (const n of change.disable) this.active.delete(n);
    for (const list of this.byToolset.values()) {
      for (const tool of list) {
        const registered = this.registered.get(tool.name);
        if (registered) registered.enabled = this.isListed(tool);
      }
    }
    const enabled = known.filter((n) => this.active.has(n) && !before.has(n));
    const disabled = known.filter((n) => !this.active.has(n) && before.has(n));
    if (enabled.length > 0 || disabled.length > 0) this.server.sendToolListChanged();
    return { enabled, disabled, tools_before: toolsBefore, tools_after: this.listedCount() };
  }
}

/** A tools/list entry with the fields that carry no information for a client dropped. */
function compactListing(tool: Record<string, unknown>): Record<string, unknown> {
  const out = { ...tool };
  const schema = out.inputSchema as Record<string, unknown> | undefined;
  if (schema && "$schema" in schema) {
    const { $schema: _dropped, ...rest } = schema;
    out.inputSchema = rest;
  }
  const execution = out.execution as { taskSupport?: string } | undefined;
  if (execution && Object.keys(execution).length === 1 && execution.taskSupport === "forbidden") delete out.execution;
  return out;
}

/**
 * Wraps the tools/list and tools/call handlers the MCP SDK installs (through
 * the public setRequestHandler): the listing drops the JSON Schema dialect
 * URL and the default "no task support" marker from every tool (about 18 KB
 * of 210 tools), and a call to a tool whose toolset is off is refused with
 * the server's own error and a hint to turn the toolset on, before the SDK
 * answers "disabled". The SDK's tools/call handler is kept in sdkCall for
 * call_tool.
 */
type CallHandler = (request: { method: "tools/call"; params: { name: string; arguments?: unknown } }, extra: unknown) => Promise<CallToolResult>;

function wrapToolHandlers(server: McpServer, session: () => SessionToolsets, sdkCall: { handler?: CallHandler }): void {
  const inner = server.server;
  const original = inner.setRequestHandler.bind(inner) as (schema: unknown, handler: unknown) => void;
  type Handler = (request: never, extra: never) => unknown;
  inner.setRequestHandler = ((schema: unknown, handler: Handler) => {
    if (schema === ListToolsRequestSchema) {
      return original(schema, async (request: never, extra: never) => {
        const result = (await handler(request, extra)) as { tools: Array<Record<string, unknown>> };
        return { ...result, tools: result.tools.map(compactListing) };
      });
    }
    if (schema === CallToolRequestSchema) {
      // call_tool runs tools through the SDK's own handler: same lookup,
      // validation and errors as a direct call, and no second copy of any
      // tool's handler.
      sdkCall.handler = handler as unknown as CallHandler;
      return original(schema, (request: { params: { name: string } }, extra: never) => {
        const toolset = session().disabledToolset(request.params.name);
        if (toolset !== null) {
          return errorResult(
            new GodotError(
              "toolset_disabled",
              `${request.params.name} belongs to the "${toolset}" toolset, which is off in this session.`,
              `Call enable_toolsets with {"enable": ["${toolset}"]} first, then call ${request.params.name} again; or call it ` +
                `at once through call_tool {"name": "${request.params.name}", "arguments": {...}}. find_tools finds tools by what they do.`,
              { toolset },
            ),
          );
        }
        return handler(request as never, extra);
      });
    }
    return original(schema, handler);
  }) as typeof inner.setRequestHandler;
}

/**
 * The server's instructions, sent at initialize: how many tools there are,
 * how many this session lists, and how to find and load the rest.
 */
export function serverInstructions(tools: readonly ToolDefinition[], listed: number, config: Pick<ServerConfig, "profile" | "toolsets">): string {
  const toolsets = new Set(tools.map((t) => t.toolset)).size;
  const start = config.profile !== undefined ? `the ${config.profile} profile` : "the toolsets given at start";
  const lines = [`godot-mcp-max drives a Godot 4 editor and project. It has ${tools.length} tools in ${toolsets} toolsets.`];
  if (listed < tools.length) {
    lines.push(
      `This session lists ${listed} of them (${start}). For anything the listed tools do not cover, call find_tools with ` +
        'words about the task, e.g. {"query": "outline shader"}: it searches every tool, listed or not.',
      'Load what it finds with enable_toolsets {"enable": ["<toolset>"]} or find_tools with "enable": true. If the tool ' +
        'list does not refresh, run any tool through call_tool {"name", "arguments"}.',
    );
  } else {
    lines.push('All of them are listed. find_tools finds a tool by what it does, e.g. {"query": "outline shader"}.');
  }
  return lines.join("\n");
}

/** Builds the MCP server and registers the selected tools. */
export function createServer(config: ServerConfig, options: CreateServerOptions = {}): CreatedServer {
  const log = options.log ?? logToStderr;
  const allTools = options.tools ?? ALL_TOOLS;
  const registrable = selectTools(allTools, { includeWip: config.includeWip });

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

  // No tools capability in the options: the SDK then installs its tools/list
  // and tools/call handlers at the first registerTool, after wrapToolHandlers,
  // and declares tools {listChanged: true} itself.
  const listedAtStart = (tool: ToolDefinition): boolean =>
    ALWAYS_ON_TOOLS.includes(tool.name) || config.toolsets === undefined || config.toolsets.includes(tool.toolset);
  const instructions = serverInstructions(registrable, registrable.filter(listedAtStart).length, config);
  const server = new McpServer({ name: SERVER_NAME, version: SERVER_VERSION }, { instructions });
  const session = new SessionToolsets(server, registrable, config.toolsets, config.profile);
  const sdkCall: { handler?: CallHandler } = {};
  wrapToolHandlers(server, () => session, sdkCall);
  const ctx: ToolContext = { editor, config, toolsets: session };

  for (const tool of registrable) {
    const registered = server.registerTool(
      tool.name,
      {
        title: tool.title,
        description: tool.description,
        inputSchema: tool.input,
      },
      async (args: unknown, extra: { signal?: AbortSignal }): Promise<CallToolResult> => {
        try {
          await checkMinGodot(tool, ctx);
          const callCtx: ToolContext = {
            ...ctx,
            ...(extra?.signal ? { signal: extra.signal } : {}),
            callTool: async (name, callArgs) => {
              if (!sdkCall.handler) throw new GodotError("internal", "The tools/call handler is not installed.");
              return sdkCall.handler({ method: "tools/call", params: { name, arguments: callArgs } }, extra);
            },
          };
          const result = await tool.handler(args as never, callCtx);
          return successResult(result);
        } catch (error) {
          return errorResult(error);
        }
      },
    );
    session.register(tool, registered);
  }

  if (registrable.length === 0) {
    // Nothing registered (a test list with no stable tools): answer tools/list with an empty list.
    server.server.registerCapabilities({ tools: { listChanged: true } });
    server.server.setRequestHandler(ListToolsRequestSchema, () => ({ tools: [] }));
    server.server.setRequestHandler(CallToolRequestSchema, (request) =>
      errorResult(new GodotError("invalid_params", `Tool ${request.params.name} not found.`)),
    );
  }

  const tools = registrable.filter((tool) => session.isListed(tool));
  return { server, editor, tools, toolsets: session };
}
