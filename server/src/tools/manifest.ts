import { z } from "zod";
import type { EditorClient } from "../bridge/editor-client.js";
import type { ServerConfig } from "../config.js";
import type { PassThroughResult, RichResult } from "./results.js";
import type { ToolsetSwitch } from "./toolsets.js";

export type ToolStatus = "wip" | "stable" | "deferred";

export interface ToolContext {
  editor: EditorClient;
  config: ServerConfig;
  /** Aborted when the client cancels the call. */
  signal?: AbortSignal;
  /** The session's toolset switch (list_toolsets, enable_toolsets, find_tools). */
  toolsets?: ToolsetSwitch;
  /**
   * Calls a registered tool by name through the MCP server's own tools/call
   * handler (schema validation included) and returns its result unchanged.
   * The tool's toolset must be on. Used by call_tool.
   */
  callTool?: (name: string, args: unknown) => Promise<PassThroughResult["result"]>;
}

export type ToolInputSchema = z.ZodObject<z.ZodRawShape>;

export interface ToolDefinition<S extends ToolInputSchema = ToolInputSchema> {
  name: string;
  /** Group used by --toolsets, for example "core". */
  toolset: string;
  /** Only "stable" tools are registered by default. */
  status: ToolStatus;
  title: string;
  /** Written for a model: what the tool returns and when to use it. */
  description: string;
  input: S;
  /** Extra words find_tools matches this tool by (never shown to clients), e.g. the names of a library's entries. */
  keywords?: () => readonly string[];
  /** Lowest Godot version the tool works with, for example "4.5". */
  minGodot?: string;
  /** Set for tools that talk to the editor; the server checks minGodot first. */
  usesEditor?: boolean;
  /** Returns the JSON result, a RichResult to add images, or a PassThroughResult (call_tool). */
  handler: (args: z.infer<S>, ctx: ToolContext) => Promise<Record<string, unknown> | RichResult | PassThroughResult>;
}

/** Declares a tool. Keeps the handler's argument type tied to its schema. */
export function defineTool<S extends ToolInputSchema>(definition: ToolDefinition<S>): ToolDefinition {
  return definition as unknown as ToolDefinition;
}

export interface SelectOptions {
  includeWip: boolean;
  /** Toolsets to keep; undefined keeps all. */
  toolsets?: readonly string[] | undefined;
}

export class ManifestError extends Error {
  override name = "ManifestError";
}

/** Throws if two tools share a name. */
export function assertUniqueNames(tools: readonly ToolDefinition[]): void {
  const seen = new Set<string>();
  for (const tool of tools) {
    if (seen.has(tool.name)) {
      throw new ManifestError(`Duplicate tool name in the manifest: ${tool.name}`);
    }
    seen.add(tool.name);
  }
}

/**
 * Returns the tools to register: stable ones (plus wip ones when
 * includeWip is set), limited to the given toolsets. Deferred tools are never
 * registered.
 */
export function selectTools(tools: readonly ToolDefinition[], options: SelectOptions): ToolDefinition[] {
  assertUniqueNames(tools);
  const wanted = options.toolsets ? new Set(options.toolsets) : null;
  return tools.filter((tool) => {
    if (tool.status === "deferred") return false;
    if (tool.status === "wip" && !options.includeWip) return false;
    if (wanted && !wanted.has(tool.toolset)) return false;
    return true;
  });
}

/** All toolset names used in a list of tools. */
export function toolsetNames(tools: readonly ToolDefinition[]): string[] {
  return [...new Set(tools.map((t) => t.toolset))].sort();
}

/** Compares dotted versions such as "4.7.2-stable" and "4.5". */
export function compareVersions(a: string, b: string): number {
  const parse = (v: string): number[] =>
    v
      .split("-")[0]!
      .split(".")
      .map((part) => Number.parseInt(part, 10) || 0);
  const pa = parse(a);
  const pb = parse(b);
  for (let i = 0; i < Math.max(pa.length, pb.length); i++) {
    const diff = (pa[i] ?? 0) - (pb[i] ?? 0);
    if (diff !== 0) return diff < 0 ? -1 : 1;
  }
  return 0;
}
