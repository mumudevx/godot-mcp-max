import { z } from "zod";
import { GodotError } from "../bridge/errors.js";
import { defineTool, type ToolContext, type ToolDefinition } from "./manifest.js";

/** One toolset as list_toolsets reports it. */
export interface ToolsetInfo {
  name: string;
  purpose: string;
  tools: number;
  enabled: boolean;
}

export interface ToolsetChange {
  enabled: string[];
  disabled: string[];
  /** Tools listed before and after the change. */
  tools_before: number;
  tools_after: number;
}

/** The session's switchable toolsets, implemented by the server. */
export interface ToolsetSwitch {
  profile: string | undefined;
  list(): ToolsetInfo[];
  profiles(): Record<string, { toolsets: string[]; purpose: string }>;
  /** Turns toolsets on and off; throws GodotError invalid_params on unknown names. */
  apply(change: { enable: string[]; disable: string[]; profile?: string }): ToolsetChange;
  /** Every tool registered in this session, whatever its toolset's state, in manifest order. */
  catalogue(): readonly ToolDefinition[];
  /** Whether a registered tool is listed (its toolset is on, or it is always on). */
  listed(name: string): boolean;
}

export function switchOf(ctx: ToolContext): ToolsetSwitch {
  if (!ctx.toolsets) throw new GodotError("internal", "This server was built without toolset switching.");
  return ctx.toolsets;
}

export const listToolsets = defineTool({
  name: "list_toolsets",
  toolset: "core",
  status: "stable",
  title: "List the toolsets",
  description:
    "Lists every toolset with its tool count, a one-line purpose and whether it is on in this session, plus the " +
    "profiles (named sets of toolsets). Tools of a toolset that is off are not listed; turn it on with " +
    "enable_toolsets. Runs in the server; needs no editor. Result: {profile, toolsets: [{name, purpose, tools, " +
    "enabled}], profiles: {name: {toolsets, purpose}}, enabled_tools, total_tools}.",
  input: z.object({}),
  handler: async (_args, ctx) => {
    const sw = switchOf(ctx);
    const toolsets = sw.list();
    return {
      profile: sw.profile ?? null,
      toolsets,
      profiles: sw.profiles(),
      enabled_tools: toolsets.filter((t) => t.enabled).reduce((n, t) => n + t.tools, 0),
      total_tools: toolsets.reduce((n, t) => n + t.tools, 0),
    };
  },
});

const names = z.array(z.string().min(1)).max(64);

export const enableToolsets = defineTool({
  name: "enable_toolsets",
  toolset: "core",
  status: "stable",
  title: "Turn toolsets on or off",
  description:
    "Turns toolsets on or off for this session; the server then sends notifications/tools/list_changed and the " +
    "tool list shows the change. profile first replaces the current set with a profile's toolsets (minimal, 2d, " +
    "3d, ci, full); enable and disable then apply. list_toolsets, enable_toolsets, find_tools and call_tool stay on. Unknown names are " +
    "refused (invalid_params) and nothing changes. find_tools finds which toolset holds a tool. Runs in the server; needs no editor. Result: {enabled, " +
    "disabled (the toolsets this call changed), active_toolsets, tools_before, tools_after}.",
  input: z.object({
    enable: names.optional().describe("Toolsets to turn on, e.g. [\"visual\", \"lookdev\"]."),
    disable: names.optional().describe("Toolsets to turn off."),
    profile: z.string().min(1).optional().describe("Start from this profile's toolsets: minimal, 2d, 3d, ci or full."),
  }),
  handler: async (args, ctx) => {
    const sw = switchOf(ctx);
    const enable = args.enable ?? [];
    const disable = args.disable ?? [];
    if (enable.length === 0 && disable.length === 0 && args.profile === undefined) {
      throw new GodotError("invalid_params", "Nothing to change.", "Pass enable, disable or profile.");
    }
    const change = sw.apply({ enable, disable, ...(args.profile !== undefined ? { profile: args.profile } : {}) });
    return {
      ...change,
      active_toolsets: sw.list().filter((t) => t.enabled).map((t) => t.name),
    };
  },
});

export const TOOLSET_TOOLS = [listToolsets, enableToolsets];
