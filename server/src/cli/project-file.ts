/**
 * Small text edits to project.godot. The editor rewrites the whole file when
 * it saves its settings; these functions change only the lines they must and
 * keep every other byte (comments, order, line endings) as it was.
 */

export const PLUGIN_CFG_RES = "res://addons/godot_mcp_max/plugin.cfg";
export const BRIDGE_AUTOLOAD = "GodotMcpMaxBridge";
export const BRIDGE_VALUE = "*res://addons/godot_mcp_max/runtime/game_bridge.gd";

export class ProjectFileError extends Error {
  override name = "ProjectFileError";
}

interface Section {
  name: string;
  /** Index of the "[name]" line. */
  header: number;
  /** Index after the section's last line (the next header, or the line count). */
  end: number;
}

interface Lines {
  lines: string[];
  eol: string;
  /** The text ended with a line break. */
  trailing: boolean;
}

const HEADER = /^\[([^\[\]"=]+)\]\s*$/;

function split(text: string): Lines {
  const eol = text.includes("\r\n") ? "\r\n" : "\n";
  const trailing = text.endsWith(eol);
  const body = trailing ? text.slice(0, -eol.length) : text;
  return { lines: body === "" ? [] : body.split(eol), eol, trailing };
}

function join(l: Lines): string {
  return l.lines.join(l.eol) + (l.trailing ? l.eol : "");
}

/**
 * Section headers. A line inside a multi-line value (dictionaries in [input])
 * never has the "[name]" form on its own, so a plain line scan is enough.
 */
function sections(lines: string[]): Section[] {
  const out: Section[] = [];
  lines.forEach((line, i) => {
    const m = HEADER.exec(line);
    if (!m) return;
    const last = out[out.length - 1];
    if (last) last.end = i;
    out.push({ name: (m[1] as string).trim(), header: i, end: lines.length });
  });
  return out;
}

function keyLine(lines: string[], section: Section, key: string): number {
  for (let i = section.header + 1; i < section.end; i++) {
    if ((lines[i] as string).startsWith(`${key}=`)) return i;
  }
  return -1;
}

/** Adds "key=value" at the end of a section's lines, or a new section in name order. */
function addKey(l: Lines, name: string, key: string, value: string): void {
  const all = sections(l.lines);
  const section = all.find((s) => s.name === name);
  const entry = `${key}=${value}`;
  if (section) {
    let at = section.end;
    while (at > section.header + 1 && (l.lines[at - 1] as string).trim() === "") at--;
    l.lines.splice(at, 0, entry);
    return;
  }
  const next = all.find((s) => s.name > name);
  if (next) {
    l.lines.splice(next.header, 0, `[${name}]`, "", entry, "");
    return;
  }
  if (l.lines.length > 0 && (l.lines[l.lines.length - 1] as string).trim() !== "") l.lines.push("");
  l.lines.push(`[${name}]`, "", entry);
}

export interface EnableResult {
  text: string;
  /** What was changed, one entry per edit; empty when nothing was needed. */
  changes: string[];
  /** Whether each part was already there before the call. */
  plugin_was_enabled: boolean;
  bridge_was_registered: boolean;
}

/** True when [editor_plugins] enabled lists the plugin. */
export function pluginEnabled(text: string): boolean {
  const l = split(text);
  const section = sections(l.lines).find((s) => s.name === "editor_plugins");
  if (!section) return false;
  const i = keyLine(l.lines, section, "enabled");
  return i !== -1 && (l.lines[i] as string).includes(`"${PLUGIN_CFG_RES}"`);
}

/** The [autoload] value of the game bridge, or null. */
export function bridgeAutoload(text: string): string | null {
  const l = split(text);
  const section = sections(l.lines).find((s) => s.name === "autoload");
  if (!section) return null;
  const i = keyLine(l.lines, section, BRIDGE_AUTOLOAD);
  return i === -1 ? null : (l.lines[i] as string).slice(BRIDGE_AUTOLOAD.length + 1);
}

/**
 * Enables the plugin in project.godot text: adds the plugin to
 * [editor_plugins] enabled and registers the game bridge autoload, as the
 * editor does when the plugin is turned on in Project Settings > Plugins.
 */
export function enablePlugin(text: string): EnableResult {
  if (!/^config_version=5\s*$/m.test(text)) {
    throw new ProjectFileError("project.godot has no config_version=5 line: not a Godot 4 project file.");
  }
  const l = split(text);
  const changes: string[] = [];
  const plugin_was_enabled = pluginEnabled(text);
  const bridge_was_registered = bridgeAutoload(text) !== null;

  if (!plugin_was_enabled) {
    const section = sections(l.lines).find((s) => s.name === "editor_plugins");
    const i = section ? keyLine(l.lines, section, "enabled") : -1;
    if (i === -1) {
      addKey(l, "editor_plugins", "enabled", `PackedStringArray("${PLUGIN_CFG_RES}")`);
    } else {
      const line = l.lines[i] as string;
      const m = /^enabled=PackedStringArray\((.*)\)\s*$/.exec(line);
      if (!m) {
        throw new ProjectFileError(
          `Cannot read the [editor_plugins] line "${line}". Enable the plugin in the editor instead (Project > Project Settings > Plugins).`,
        );
      }
      const inner = (m[1] as string).trim();
      l.lines[i] = `enabled=PackedStringArray(${inner === "" ? "" : `${inner}, `}"${PLUGIN_CFG_RES}")`;
    }
    changes.push(`[editor_plugins] enabled: added "${PLUGIN_CFG_RES}"`);
  }
  if (!bridge_was_registered) {
    addKey(l, "autoload", BRIDGE_AUTOLOAD, `"${BRIDGE_VALUE}"`);
    changes.push(`[autoload] ${BRIDGE_AUTOLOAD}="${BRIDGE_VALUE}"`);
  }
  return { text: changes.length > 0 ? join(l) : text, changes, plugin_was_enabled, bridge_was_registered };
}
