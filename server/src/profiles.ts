/**
 * Toolsets and profiles. A toolset is the group a tool belongs to; a profile
 * is a named set of toolsets a client starts with. Kept free of tool imports
 * so the command line parser can validate names without loading the tools.
 */

/** One line per toolset, as list_toolsets reports it. Order is the display order. */
export const TOOLSET_PURPOSES: Readonly<Record<string, string>> = {
  core: "Connection, project info and settings, files, autoloads, the input map, and these toolset switches.",
  scene: "Scenes and nodes: read, create, open, save, play and stop scenes; add, edit, move and wire nodes.",
  script: "GDScript files: read, write, edit, attach, check and lint; the class reference; script editor tabs.",
  editor: "The editor itself: logs and errors, editor scripts, saving, reloading, dialogs, docks, camera, screenshots.",
  runtime: "The running game: its node tree and properties, game scripts, performance, pictures, UI and world helpers.",
  resource: "Resource files: read, create, edit, preview and wait for imports.",
  shader: "Shader files and shader materials: create, read, edit, assign, set and get parameters.",
  visual: "3D scene helpers (meshes, materials, lights, environment, camera, GridMap) and particles.",
  input: "Simulated keys, mouse and actions in the running game; recording and replaying input.",
  testing: "Assertions, scripted playtests, stress tests and test reports against the running game.",
  animation: "AnimationPlayer animations and tracks, AnimationTree state machines and blend trees, skeleton IK.",
  physics: "Collision shapes, physics layers, ray casts, body types and contacts.",
  navigation: "Navigation regions, baking, agents, layers and paths.",
  audio: "The audio bus layout, bus effects and audio players.",
  tilemap: "TileMapLayer cells and TileSets made from a PNG.",
  ui: "Themes, control layout and an on-screen joystick.",
  batch: "Finding and changing many nodes, references and dependencies, edits across scene files.",
  analysis: "Read-only project analysis: unused files, signal flow, complexity, references, cycles, statistics.",
  headless: "Scenes, GDScript and GUT tests in a headless Godot the server starts; no editor needed.",
  export: "Export presets, release, debug, pack and patch exports; no editor needed.",
  lookdev: "Look development: view sets, turntables, effects over time, comparisons, image measurements, light rigs.",
  vfx: "The shader and effect library: shader templates, post effects and ready effects built as scenes.",
};

/** Tools that are listed whatever toolsets are on, so a client can always ask for more. */
export const ALWAYS_ON_TOOLS: readonly string[] = ["list_toolsets", "enable_toolsets"];

const MINIMAL = ["core", "scene", "script", "editor"];

/**
 * Profiles: the toolsets a session starts with. "full" (the default) is every
 * toolset. The always-on tools are present in every profile.
 */
export const PROFILES: Readonly<Record<string, { toolsets: readonly string[] | "all"; purpose: string }>> = {
  minimal: {
    toolsets: MINIMAL,
    purpose: "Connect, read and change the project, scenes, nodes and scripts, play scenes, read the editor's logs and screenshots.",
  },
  "2d": {
    toolsets: [...MINIMAL, "runtime", "input", "animation", "physics", "tilemap", "ui", "vfx"],
    purpose: "A 2D game: minimal plus the running game, input, animation, physics, tilemaps, UI and effects.",
  },
  "3d": {
    toolsets: [...MINIMAL, "runtime", "input", "animation", "physics", "visual", "shader", "lookdev", "vfx"],
    purpose: "A 3D game: minimal plus the running game, input, animation, physics, 3D helpers, shaders, look development and effects.",
  },
  ci: {
    toolsets: ["headless", "export", "testing", "analysis"],
    purpose: "Continuous integration: headless runs, GUT tests and exports with no editor; analysis and testing when a headless editor is running.",
  },
  full: { toolsets: "all", purpose: "Every toolset (the default)." },
};

export const DEFAULT_PROFILE = "full";

export function profileNames(): string[] {
  return Object.keys(PROFILES);
}

/**
 * The toolsets a session starts with. A profile alone gives its toolsets;
 * --toolsets alone gives exactly those (as before profiles existed); both
 * together give the profile's toolsets plus the listed ones. Undefined means
 * every toolset.
 */
export function resolveToolsets(profile: string | undefined, toolsets: readonly string[] | undefined): string[] | undefined {
  if (profile === undefined) return toolsets ? [...toolsets] : undefined;
  const entry = PROFILES[profile];
  if (!entry) throw new Error(`unknown profile ${profile}`);
  if (entry.toolsets === "all") return undefined;
  const out = [...entry.toolsets];
  for (const name of toolsets ?? []) if (!out.includes(name)) out.push(name);
  return out;
}
