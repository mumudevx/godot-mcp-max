import { z } from "zod";
import { defineTool, type ToolContext } from "./manifest.js";

/**
 * Visual tools: 3D scene helpers (meshes, materials, lights, environment,
 * cameras, GridMaps, framing) and particles. They are shortcuts over the node
 * and resource tools: every value goes through the same value parser, and
 * each call is one undo step.
 */

const handler =
  (method: string, timeoutMs?: number) =>
  async (args: Record<string, unknown>, ctx: ToolContext): Promise<Record<string, unknown>> =>
    ctx.editor.call<Record<string, unknown>>(method, args, timeoutMs ? { timeoutMs } : undefined);

const sceneTarget = z
  .string()
  .min(1)
  .optional()
  .describe("Scene to work on (res:// path). Default: the scene currently edited; another scene is switched to or opened.");

const nodePath = (what: string): z.ZodString =>
  z.string().min(1).describe(`${what}, relative to the scene root ("." is the root).`);

const parentPath = z.string().min(1).optional().describe('Parent of the new node, relative to the scene root. Default "." (the root).');
const newName = z.string().min(1).optional().describe("Name of the new node. Default from its type; made unique among its siblings.");
const vector3 = (what: string): z.ZodType =>
  z.unknown().optional().describe(`${what}: [x, y, z] or "Vector3(x, y, z)".`);
const value = (what: string): z.ZodType => z.unknown().optional().describe(what);

const EDIT_RESULT =
  "Every call is one undo step in the scene's history and marks the scene unsaved; the result carries scene, " +
  "unsaved and undo_action (null when nothing changed). A call that fails changes nothing. changes lists " +
  "[{property, old_value, value, unchanged?}] for properties of objects that were already there (old_value " +
  "null for objects the call made).";

const VALUES =
  "Values are parsed like update_property values (colours \"red\", \"#ff8800\", [1, 0, 0]; vectors [x, y, z]; " +
  'enum names; resources by res:// path or created with {"$new": "Class", "properties": {...}}).';

// --- 3D helpers -------------------------------------------------------------------

export const addMeshInstance = defineTool({
  name: "add_mesh_instance",
  toolset: "visual",
  status: "stable",
  title: "Add a 3D mesh",
  description:
    "Adds a MeshInstance3D with a primitive mesh (box, sphere, capsule, cylinder, plane, quad, prism, torus, " +
    "text; mesh_properties sets its properties, such as {\"size\": [2, 1, 2]}) or a mesh resource file. A model " +
    "or scene file (.glb, .gltf, .blend, .fbx, .tscn) is refused: add it with add_scene_instance. material is a " +
    "material file or an object of StandardMaterial3D keys (color, texture, metallic, roughness, normal_map, " +
    "emission, emission_energy, transparency, unshaded, cull, uv_scale, or real property names) for a new " +
    "material on material_override; a colour with alpha below 1 turns transparency on. collision adds a " +
    "StaticBody3D child with a CollisionShape3D of the mesh (box, sphere, convex, trimesh). Result: {path, " +
    "mesh: {class, path?, aabb}, material?, collision?: {body, shape}}. " +
    VALUES +
    " " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    parent: parentPath,
    name: newName,
    primitive: z
      .enum(["box", "sphere", "capsule", "cylinder", "plane", "quad", "prism", "torus", "text"])
      .optional()
      .describe("Primitive mesh to create. Pass this or mesh."),
    mesh_properties: z.record(z.string(), z.unknown()).optional().describe('Properties of the primitive mesh, for example {"size": [2, 1, 2]}.'),
    mesh: z.string().min(1).optional().describe("A mesh resource file (.tres, .res, .mesh, .obj) instead of a primitive."),
    position: vector3("Position"),
    rotation_degrees: vector3("Rotation in degrees"),
    scale: vector3("Scale"),
    material: z
      .union([z.string().min(1), z.record(z.string(), z.unknown())])
      .optional()
      .describe('A material file, or StandardMaterial3D keys for a new material, for example {"color": "orange", "roughness": 0.4}.'),
    collision: z.enum(["none", "box", "sphere", "convex", "trimesh"]).default("none").describe("Static collision to add. Default none."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("add_mesh_instance"),
});

export const setMaterial3d = defineTool({
  name: "set_material_3d",
  toolset: "visual",
  status: "stable",
  title: "Set a 3D material",
  description:
    "Sets the material of a GeometryInstance3D at target (material_override default, material_overlay, " +
    "surface_<n> for a mesh surface override): material assigns a material file; properties edits or creates a " +
    "StandardMaterial3D with friendly keys (color, texture, metallic, roughness, normal_map, emission, " +
    "emission_energy, transparency, unshaded, cull, uv_scale) or real property names. create: auto (default) " +
    "edits the material there when it is built into the scene and creates one otherwise; always replaces it with " +
    "a new one; never refuses when there is nothing to edit. save_as writes the new material to a .tres file and " +
    "references it. A material saved in its own file is not edited here (the error names the file; use " +
    "edit_resource). Result: {path, target, material: {class, path?}, created, changes}. " +
    VALUES +
    " " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    path: nodePath("GeometryInstance3D to change"),
    target: z.string().min(1).optional().describe("material_override (default), material_overlay or surface_<n>."),
    material: z.string().min(1).optional().describe("A material file to assign."),
    properties: z.record(z.string(), z.unknown()).optional().describe('StandardMaterial3D values, for example {"color": "#3080ff", "metallic": 0.8}.'),
    create: z.enum(["auto", "always", "never"]).default("auto").describe("When to create a new material. Default auto."),
    save_as: z.string().min(1).optional().describe("Write the new material to this .tres file and reference it."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("set_material_3d"),
});

const lightInput = z
  .record(z.string(), z.unknown())
  .describe(
    'A light: {"type": "omni" | "spot" | "directional", "name"?, "position"?, "rotation_degrees" | "direction" | ' +
      '"look_at"?, "color"?, "energy"?, "range"?, "angle"? (spot), "shadows"?, ...real Light3D property names}.',
  );

export const setupLighting = defineTool({
  name: "setup_lighting",
  toolset: "visual",
  status: "stable",
  title: "Set up scene lighting",
  description:
    "Lights a 3D scene from a preset (sunny_day, overcast, sunset, night, indoor_warm, studio_three_point) and " +
    "overrides: sun (the DirectionalLight3D named Sun: direction, rotation_degrees, color, energy, shadows, ...) " +
    "and lights (a list of omni, spot or directional lights; one with the name of a preset light changes that " +
    "light). The lights live under a Node3D named Lighting under parent; with replace (default true) a second " +
    "call updates the lights found there by name and removes the other lights there, so calling twice gives " +
    "the same scene as calling once. Lights elsewhere are never touched and are listed in other_lights. Result: " +
    "{parent, lights: [{path, type, status: created | updated, changed}], removed, other_lights, renderer: " +
    "{method, name}, warnings, changes}. warnings name a doubled sun, a scene without a sun (the editor then " +
    "lights its view with a preview sun the game does not have) and renderer limits. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    preset: z.enum(["sunny_day", "overcast", "sunset", "night", "indoor_warm", "studio_three_point"]).optional().describe("Lighting preset."),
    sun: z.record(z.string(), z.unknown()).optional().describe('Sun overrides, for example {"rotation_degrees": [-50, 30, 0], "energy": 1.2}.'),
    lights: z.array(lightInput).max(32).optional().describe("Lights to add or change."),
    parent: parentPath,
    replace: z.boolean().default(true).describe("Update the lights this tool made before instead of adding more. Default true."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("setup_lighting"),
});

const envGroup = (what: string): z.ZodType => z.record(z.string(), z.unknown()).optional().describe(what);

export const setupEnvironment = defineTool({
  name: "setup_environment",
  toolset: "visual",
  status: "stable",
  title: "Set up the world environment",
  description:
    "Sets the Environment of the scene's WorldEnvironment (created when the scene has none; a scene with two is " +
    "refused unless path picks one) from a preset (clear_day, sunset, night, overcast, space, indoor_neutral, and the " +
    "looks of apply_look_preset: filmic_day, golden_hour, stylized_bright, moody_interior, neutral_studio) and " +
    "grouped overrides. sky: {type: procedural | physical | panorama | color, energy?, ...sky material " +
    "properties} (color takes color and energy). Each other group sets Environment properties by their name " +
    "without the group prefix: ambient {source, color, energy, sky_contribution}, tonemap {mode, exposure, " +
    "white}, glow {intensity, strength, bloom, ...}, fog {density, color, energy, sky_affect, ...}, " +
    "volumetric_fog, ssao, ssil, ssr, sdfgi, adjustments {brightness, contrast, saturation}; a group with values " +
    "is enabled unless it says enabled: false. A preset turns off the groups it does not use, so calling twice " +
    "gives the same environment. An Environment saved in its own file is not edited (use edit_resource, or " +
    "save_as to give the scene its own copy); save_as writes the Environment to a new .tres file. Result: {path, " +
    "created, environment: {class, path?}, changes, renderer: {method, name}, warnings, preset?}; warnings name " +
    "groups the project's renderer ignores (Mobile and Compatibility: sdfgi, ssr, ssao, ssil, volumetric_fog). " +
    VALUES +
    " " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    preset: z
      .enum(["clear_day", "sunset", "night", "overcast", "space", "indoor_neutral", "filmic_day", "golden_hour", "stylized_bright", "moody_interior", "neutral_studio"])
      .optional()
      .describe("Environment preset."),
    path: z.string().min(1).optional().describe("An existing WorldEnvironment. Default: the scene's one, created if missing."),
    save_as: z.string().min(1).optional().describe("Write the Environment to this new .tres file."),
    sky: envGroup('Sky, for example {"type": "procedural", "sky_top_color": "#3a6fd8"} or {"type": "color", "color": "#101020"}.'),
    ambient: envGroup('Ambient light, for example {"source": "color", "color": "white", "energy": 0.4}.'),
    tonemap: envGroup('Tonemapping, for example {"mode": "filmic", "exposure": 1.0}.'),
    glow: envGroup('Glow, for example {"intensity": 0.8, "bloom": 0.1}.'),
    fog: envGroup('Fog, for example {"density": 0.02, "color": "#c0d0e0"}.'),
    volumetric_fog: envGroup("Volumetric fog values (Forward+ only)."),
    ssao: envGroup("Screen-space ambient occlusion values (Forward+ only)."),
    ssil: envGroup("Screen-space indirect lighting values (Forward+ only)."),
    ssr: envGroup("Screen-space reflection values (Forward+ only)."),
    sdfgi: envGroup("SDFGI values (Forward+ only)."),
    adjustments: envGroup('Colour adjustments, for example {"brightness": 1.1, "saturation": 1.2}.'),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("setup_environment"),
});

export const setupCamera3d = defineTool({
  name: "setup_camera_3d",
  toolset: "visual",
  status: "stable",
  title: "Set up a 3D camera",
  description:
    "Sets up a Camera3D: path picks an existing one; otherwise the camera named name (default Camera3D) under " +
    "parent is reused, or created, so calling twice gives the same scene. position, look_at (a point to face) or " +
    "rotation_degrees, fov, projection (perspective, orthogonal with size), near, far, current. " +
    "from_editor_view copies the 3D editor view's position, rotation and fov. depth_of_field {far_distance, " +
    "far_transition, near_distance, near_transition, amount} and auto_exposure {scale, speed, min_sensitivity, " +
    "max_sensitivity} (or true/false) set CameraAttributesPractical. Result: {path, created, transform, fov, " +
    "current, other_current_cameras, changes}. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    path: z.string().min(1).optional().describe("An existing Camera3D."),
    parent: parentPath,
    name: newName,
    position: vector3("Position"),
    look_at: vector3("Point the camera faces"),
    rotation_degrees: vector3("Rotation in degrees"),
    fov: z.number().optional().describe("Vertical field of view in degrees (perspective)."),
    projection: z.enum(["perspective", "orthogonal"]).optional().describe("Projection."),
    size: z.number().optional().describe("View height in metres (orthogonal)."),
    near: z.number().optional().describe("Near clip distance."),
    far: z.number().optional().describe("Far clip distance."),
    current: z.boolean().optional().describe("Make it the current camera."),
    from_editor_view: z.boolean().default(false).describe("Copy the 3D editor view's transform and fov. Default false."),
    depth_of_field: value("Depth of field: {far_distance, far_transition, near_distance, near_transition, amount}, or false to turn it off."),
    auto_exposure: value("Auto exposure: {scale, speed, min_sensitivity, max_sensitivity}, or true/false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("setup_camera_3d"),
});

export const addGridmap = defineTool({
  name: "add_gridmap",
  toolset: "visual",
  status: "stable",
  title: "Add or paint a GridMap",
  description:
    "Creates a GridMap under parent (or edits the one at path) and sets cells. mesh_library is a MeshLibrary " +
    "file; cells is a list of {position: [x, y, z], item: <id or item name, null clears>, orientation?: 0-23 or " +
    "rotation degrees [x, y, z] in steps of 90}; fill is a list of {from, to, item, orientation?} boxes (cells " +
    "after fill win); clear empties the map first. At most 20000 cells per call. An unknown item is refused with " +
    "the library's items in data.items; nothing is changed then. Result: {path, created, mesh_library, " +
    "cell_size, cells_set, cells_cleared, used_cells, changes}. Refused when the engine was built without the " +
    "GridMap module. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    path: z.string().min(1).optional().describe("An existing GridMap. Leave out to create one."),
    parent: parentPath,
    name: newName,
    mesh_library: z.string().min(1).optional().describe("MeshLibrary file (res:// path)."),
    cell_size: vector3("Cell size"),
    cells: z
      .array(z.object({ position: z.unknown(), item: z.unknown(), orientation: z.unknown().optional() }))
      .optional()
      .describe("Cells to set."),
    fill: z
      .array(z.object({ from: z.unknown(), to: z.unknown(), item: z.unknown(), orientation: z.unknown().optional() }))
      .optional()
      .describe("Boxes of cells to set (from and to included)."),
    clear: z.boolean().default(false).describe("Clear every cell first. Default false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("add_gridmap", 60_000),
});

export const getGridmapInfo = defineTool({
  name: "get_gridmap_info",
  toolset: "visual",
  status: "stable",
  title: "Read a GridMap",
  description:
    "Describes a GridMap: its mesh library items with how often each is used, cell size, used cell count, " +
    "bounds and the cells themselves (sorted by y, z, x; region limits them to a box). Result: {path, " +
    "mesh_library, items: [{id, name, count}], cell_size, used_cells, bounds: {from, to} | null, cells: " +
    "[{position, item, name?, orientation}], matching_cells, truncated}.",
  input: z.object({
    scene: sceneTarget,
    path: nodePath("GridMap to read"),
    region: z.object({ from: z.unknown(), to: z.unknown() }).optional().describe("Only list cells in this box."),
    limit: z.number().int().min(0).max(5000).default(200).describe("Cells to list. Default 200, max 5000."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_gridmap_info"),
});

export const focusNode = defineTool({
  name: "focus_node",
  toolset: "visual",
  status: "stable",
  title: "Frame a node in the editor",
  description:
    "Opens the 2D or 3D main screen that fits a node, selects it (select, default true) and moves the editor " +
    "camera so the node fills the view; distance_factor above 1 leaves more room. A node with no size is framed " +
    "around its position; a node with no position (a plain Node) is refused. Works in headless editors as far as " +
    "the camera state goes. Result: {path, view: 3d | 2d, selected, camera: <as get_editor_camera>}.",
  input: z.object({
    scene: sceneTarget,
    path: nodePath("Node to frame"),
    select: z.boolean().default(true).describe("Select the node. Default true."),
    distance_factor: z.number().min(0.1).max(100).optional().describe("Room around the node: 1 frames it edge to edge. Default 1."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("focus_node", 30_000),
});

// --- particles -------------------------------------------------------------------

const PARTICLE_CLASSES =
  "They work on GPUParticles3D, GPUParticles2D, CPUParticles3D and CPUParticles2D: settings go to the " +
  "ParticleProcessMaterial of GPU particles and to the node of CPU particles (written_to says which).";

const PRESETS = ["fire", "smoke", "sparks", "explosion", "rain", "snow", "magic", "dust", "embers", "fountain"] as const;

const FRIENDLY =
  "Friendly keys: direction ([x, y, z]; [x, y] in 2D), spread (degrees), velocity, angular_velocity, damping, " +
  "radial_accel, tangential_accel, scale and hue_variation (each a number or [min, max]), gravity, " +
  "emission_shape (point, sphere, box, ring, or {shape, radius?, extents?, inner_radius?, height?, axis?, " +
  "surface?}), scale_curve (points: [[offset, value], ...] or values spread evenly; null clears), turbulence " +
  "(GPU only: {strength, scale, speed, influence?} or true/false), color, lifetime_randomness, flatness.";

const friendlyInput = {
  direction: value("Emission direction: [x, y, z] (3D) or [x, y] (2D)."),
  spread: value("Spread angle in degrees."),
  flatness: value("Flatness (3D)."),
  velocity: value("Initial speed: a number or [min, max]."),
  gravity: value("Gravity: [x, y, z] or [x, y]."),
  emission_shape: value('Emission shape: "point", "sphere", "box", "ring", or {"shape": "sphere", "radius": 0.5}.'),
  scale: value("Particle scale: a number or [min, max]."),
  scale_curve: value("Scale over lifetime: points [[offset, value], ...] or values spread evenly; null clears."),
  angular_velocity: value("Rotation speed in degrees per second: a number or [min, max]."),
  damping: value("Damping: a number or [min, max]."),
  radial_accel: value("Radial acceleration: a number or [min, max]."),
  tangential_accel: value("Tangential acceleration: a number or [min, max]."),
  turbulence: value('Turbulence (GPU only): {"strength", "scale", "speed", "influence"?} or true/false.'),
  color: value("Base colour (multiplied with the colour ramp)."),
  hue_variation: value("Hue variation: a number or [min, max]."),
  lifetime_randomness: value("Lifetime randomness (0 to 1)."),
};

export const createParticles = defineTool({
  name: "create_particles",
  toolset: "visual",
  status: "stable",
  title: "Add a particle system",
  description:
    "Adds a particle node: kind gpu (default) or cpu, dimension 3d or 2d (default from the parent, else the " +
    "scene root), optionally from a preset (" +
    PRESETS.join(", ") +
    "). A new system shows soft coloured particles without more calls: 3D ones draw a QuadMesh with a " +
    "billboarded, vertex-coloured, transparent, unshaded StandardMaterial3D with a soft round texture, 2D ones " +
    "the same texture (the preset picks the shape: soft, glow, round or square); GPU " +
    "visibility bounds are sized to the motion. Result: {path, class, process_material? (GPU), draw, preset?, " +
    "visibility_aabb | visibility_rect (GPU), warnings, one_shot? {plays_on_start, note}} (warnings include the " +
    "node's configuration warnings). A one-shot system that emits is saved with emitting = true, so it plays when " +
    "the scene starts: the editor turns emitting off when its preview shot ends, and the plugin turns it on again " +
    "(update_property emitting false turns that off). " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    parent: parentPath,
    name: newName,
    dimension: z.enum(["3d", "2d"]).optional().describe("3d or 2d. Default from the parent or the scene root."),
    kind: z.enum(["gpu", "cpu"]).default("gpu").describe("GPU or CPU particles. Default gpu."),
    preset: z.enum(PRESETS).optional().describe("Preset to start from."),
    amount: z.number().int().min(1).optional().describe("Particle count."),
    lifetime: z.number().positive().optional().describe("Lifetime in seconds."),
    one_shot: z.boolean().optional().describe("Emit once."),
    explosiveness: z.number().min(0).max(1).optional().describe("0 emits evenly, 1 all at once."),
    emitting: z.boolean().default(true).describe("Start emitting. Default true."),
    position: value("Position: [x, y, z] (3D) or [x, y] (2D)."),
    texture: z.string().min(1).optional().describe("Texture file to draw the particles with."),
    local_coords: z.boolean().optional().describe("Particles move with the node."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("create_particles", 30_000),
});

export const setParticleMaterial = defineTool({
  name: "set_particle_material",
  toolset: "visual",
  status: "stable",
  title: "Change particle settings",
  description:
    "Changes the settings of a particle system. " +
    PARTICLE_CLASSES +
    " " +
    FRIENDLY +
    " properties sets real property names (on the process material first for GPU particles, else on the node). " +
    "draw {shape: soft | glow | round | square, texture, blend: mix | add, billboard, size (3D quad size), unshaded} " +
    "changes how particles are drawn (shape is a small round texture made for you; texture is your own). " +
    "shader puts a ShaderMaterial with a particles shader on process_material instead (params sets its " +
    "uniforms). A process material saved in its own file is edited and saved there, in the editor's global " +
    "history, as set_shader_param does (draw then needs another call). When the new settings carry GPU particles " +
    "beyond the visibility bounds, the bounds grow in the same undo step (fit_bounds, default true; false leaves " +
    "a warning instead). Result: {path, written_to: process_material | node, changes (with visibility_aabb or " +
    "visibility_rect when they grew), draw_changes, bounds_fitted, warnings}. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    path: nodePath("Particle node"),
    ...friendlyInput,
    properties: z.record(z.string(), z.unknown()).optional().describe("Real property names and values."),
    draw: z.record(z.string(), z.unknown()).optional().describe('Draw settings, for example {"shape": "glow", "blend": "add", "size": 0.4}.'),
    fit_bounds: z.boolean().default(true).describe("Grow the visibility bounds to hold the particles' motion. Default true."),
    shader: z.string().min(1).optional().describe("A particles shader file to use as the process material."),
    params: z.record(z.string(), z.unknown()).optional().describe("Uniform values for shader."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("set_particle_material", 30_000),
});

export const setParticleColorGradient = defineTool({
  name: "set_particle_color_gradient",
  toolset: "visual",
  status: "stable",
  title: "Set particle colours",
  description:
    "Sets the colour ramp of a particle system: colors is a list of colours spread evenly, or of {offset, " +
    "color}; target over_lifetime (default, color_ramp) or initial (color_initial_ramp, a random start colour). " +
    "alpha_fade (in, out, in_out) makes the first and/or last stop transparent. An existing ramp built into the " +
    "scene is edited in place. " +
    PARTICLE_CLASSES +
    " Result: {path, target, written_to, stops: [{offset, color}], replaced, warnings}; warnings say when the " +
    "draw material would not show the colours (no vertex colour, not transparent). " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    path: nodePath("Particle node"),
    colors: z.array(z.unknown()).min(1).max(64).describe('Colours, for example ["#fff2a8", "#ff8020", "#40181a"] or [{"offset": 0, "color": "white"}].'),
    target: z.enum(["over_lifetime", "initial"]).default("over_lifetime").describe("Which ramp. Default over_lifetime."),
    alpha_fade: z.enum(["in", "out", "in_out"]).optional().describe("Fade the alpha in, out or both."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("set_particle_color_gradient", 30_000),
});

export const applyParticlePreset = defineTool({
  name: "apply_particle_preset",
  toolset: "visual",
  status: "stable",
  title: "Apply a particle preset",
  description:
    "Applies a preset (" +
    PRESETS.join(", ") +
    ") to a particle system in 3D or 2D: amount, lifetime, one_shot, explosiveness, the friendly settings " +
    "(settings the preset does not use are reset), the colour ramp, the draw setup (unless keep_draw) and the " +
    "visibility bounds. scale multiplies sizes, distances and speeds; color tints the ramp. A ShaderMaterial " +
    "process material is replaced by a ParticleProcessMaterial. Result: {path, preset, written_to, changes, " +
    "draw_changes, warnings, one_shot? {plays_on_start, note} (see create_particles)}. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    path: nodePath("Particle node"),
    preset: z.enum(PRESETS).describe("Preset to apply."),
    scale: z.number().positive().max(100).optional().describe("Overall size factor. Default 1."),
    color: value("Tint multiplied into the preset's colours."),
    keep_draw: z.boolean().default(false).describe("Keep the node's draw mesh, texture and material. Default false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("apply_particle_preset", 30_000),
});

export const getParticleInfo = defineTool({
  name: "get_particle_info",
  toolset: "visual",
  status: "stable",
  title: "Read a particle system",
  description:
    "Describes a particle system: emitting, amount, lifetime, one_shot, explosiveness, local_coords, settings " +
    "(the friendly keys of set_particle_material, read back), color_ramp and color_initial_ramp ([{offset, " +
    "color}] or null), process_material {class, path?, shader?}, draw (per draw pass: mesh, material, shape, billboard, " +
    "vertex_color, transparency, blend; in 2D: texture and material), visibility_aabb | visibility_rect (GPU), " +
    "estimated_max_particles, configuration_warnings (the warnings the Scene dock shows; null when they could " +
    "not be read) and warnings (those plus the tool's own: colours that would not show, particles that may " +
    "leave the visibility bounds).",
  input: z.object({
    scene: sceneTarget,
    path: nodePath("Particle node"),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_particle_info", 30_000),
});

export const VISUAL_TOOLS = [
  addMeshInstance,
  setMaterial3d,
  setupLighting,
  setupEnvironment,
  setupCamera3d,
  addGridmap,
  getGridmapInfo,
  focusNode,
  createParticles,
  setParticleMaterial,
  setParticleColorGradient,
  applyParticlePreset,
  getParticleInfo,
];
