# M4b spec: 3D scene helpers and particles

Thirteen new tools in a new `visual` toolset: eight 3D scene helpers and five particle tools. Before them, three follow-ups from M4a. Conventions as in the existing code and earlier specs; windowed runs are allowed for tests gated by `GODOT_MCP_MAX_WINDOWED_TESTS=1`.

These tools are shortcuts over what `add_node`, `add_resource`, `update_property`, `edit_resource` and the shader tools already do. Their value is good defaults, one undo step for a whole setup, and results that say what was built. Reuse the existing code paths (`PropertyAccess`, `ValueParser`, `ShaderParams.targets_of` and `resolve_target`, the file-material rules with the global history and the saver, `core/undo.gd`); do not write a second way of setting properties.

## 0. Follow-ups from M4a (do these first)

1. **Inline new resources in values.** There is no way to give a resource file a new built-in sub-resource: `edit_resource {"property": "gradient:colors"}` on a fresh `GradientTexture1D` fails because `gradient` is null, and the hint points to `add_resource`, which only works on nodes. Add one value form to the value parser, accepted wherever a resource-typed value is accepted (node properties, resource properties, shader sampler parameters, arrays of resources):
   `{"$new": "<Resource class>", "properties": {...}}`, nested up to 4 levels, for example
   `{"$new": "GradientTexture1D", "properties": {"gradient": {"$new": "Gradient", "properties": {"colors": ["red", "blue"]}}}}`.
   The class is checked against what the property accepts (suggestions on mismatch), unknown properties are refused with suggestions, and nothing is created when any part fails. In the running game (`set_game_node_property`, `game: true`) support it if it comes for free, otherwise refuse it with a clear message. Fix the hint of the null-intermediate error to show this form. Document it in the value section of the wiki.
2. **Out-of-range shader parameters.** `set_shader_param` accepts 5 for a `hint_range(0.0, 1.0)` uniform without a word. Keep accepting it (the engine does) and add `"warnings": [...]` to the result naming the range. The same for `assign_shader_material` `params`.
3. **Null shader parameters in saved files.** After `set_shader_param {"resource": ..., "param": "amount"}` on a fresh ShaderMaterial file, a headless editor wrote `shader_parameter/edge_color = null`, `shader_parameter/tiling = null` and so on for every uniform that was never set. Find out whether a windowed editor writes the same, and whether the editor's own inspector does. If the tool can avoid writing entries for parameters nobody set, do that; in any case add a gated windowed pixel test proving that such a file renders with the shader's defaults.

## 1. Things to find out first

Write the answers in the report.

1. **Renderer.** How to read the project's rendering method (Forward+, Mobile, Compatibility) and which environment and light features each one ignores (SDFGI, SSR, SSAO, SSIL, volumetric fog, glow details). The tools report `renderer` and list requested features that the renderer ignores in `warnings`, instead of failing.
2. **Editor preview light and environment.** How the 3D editor's preview sun and preview environment interact with a scene's own `DirectionalLight3D` and `WorldEnvironment`, so that screenshots before and after a lighting change compare like with like.
3. **Framing a node.** Whether a public API frames a node in the 2D or 3D editor view. If not, compute the node's bounds and reuse the `set_editor_camera` code; avoid a synthetic key press.
4. **GridMap.** Whether the class can be missing from a build (it is a module) and how the tools should refuse then; how cells, orientations and mesh library items are read and written with undo.
5. **Particles without a window.** What a headless editor and a headless game can tell about a particle system (configuration only, or also counts and bounds); what `get_configuration_warnings()` reports.
6. **Making particles visible.** The draw pass and material a new `GPUParticles3D` needs so that the colour ramp and alpha of the process material actually show (billboarding, vertex colour as albedo, transparency), and the equivalent for 2D and for the CPU particle nodes, whose settings live on the node instead of a process material.

## 2. 3D scene tools

All take `scene?` like the node tools and return the edit fields. Each call is one undo step.

### `add_mesh_instance`
Input: `parent?`, `name?`; one of `primitive` (`box`, `sphere`, `capsule`, `cylinder`, `plane`, `quad`, `prism`, `torus`, `text`) with `mesh_properties?` (for example `{"size": [2, 1, 2]}`), or `mesh` (a mesh resource file); `position?`, `rotation_degrees?`, `scale?`; `material?` (a material file, or `{"color": ..., "metallic"?, "roughness"?, "emission"?}` for a new StandardMaterial3D); `collision?` (`none` default, `box`, `sphere`, `convex`, `trimesh`: a StaticBody3D child with a matching CollisionShape3D).
Result: `{"path", "mesh": {"class", "path"?, "aabb"}, "material"?, "collision"?: {"body", "shape"}}`. A `.glb`, `.gltf` or `.tscn` in `mesh` is refused with a hint to `instantiate_scene`.

### `set_material_3d`
Input: `path` (a GeometryInstance3D), `target?` (`material_override` default, `surface_<n>`, `material_overlay`), and either `material` (a file) or `properties` for a StandardMaterial3D (friendly keys `color`, `texture`, `metallic`, `roughness`, `normal_map`, `emission`, `emission_energy`, `transparency`, `unshaded`, `cull`, `uv_scale`, plus any real property name); `create` (`auto` default: edit the material already there if it is built into the scene, otherwise create one; `always`; `never`); `save_as?` (write the material to a `.tres` and reference it).
Result: `{"path", "target", "material": {"class", "path"?}, "created": bool, "changes": [...]}`. A material that lives in another file is not edited in place: the error names the file and points to `edit_resource`, as the node tools do.

### `setup_lighting`
Input: `preset?` (`sunny_day`, `overcast`, `sunset`, `night`, `indoor_warm`, `studio_three_point`; design and test them) and overrides: `sun?` (`{"direction" or "rotation_degrees", "color", "energy", "shadows"}`), `lights?` (a list of `{"type": "omni" | "spot" | "directional", "name", "position", "color", "energy", "range", "shadows", ...}`); `parent?`; `replace` (default true: update the lights this tool made before, found by name under its `Lighting` node, instead of adding duplicates).
Result: `{"parent", "lights": [{"path", "type", "created" | "updated", ...}], "removed": [...], "renderer", "warnings"}`. Lights that the tool did not make are never touched; they are listed in `other_lights` so a doubled sun is visible to the caller.

### `setup_environment`
Input: `preset?` (`clear_day`, `sunset`, `night`, `overcast`, `space`, `indoor_neutral`) and grouped overrides: `sky` (`{"type": "procedural" | "physical" | "panorama" | "color", ...}`), `ambient`, `tonemap`, `glow`, `fog`, `volumetric_fog`, `ssao`, `ssil`, `ssr`, `sdfgi`, `adjustments`; `path?` (an existing WorldEnvironment; default: the scene's one, created if missing); `save_as?` (write the Environment to a `.tres`).
Result: `{"path", "created": bool, "environment": {"path"?}, "changes": [...], "renderer", "warnings"}`. A second WorldEnvironment is never added; a scene that already has two is reported.

### `setup_camera_3d`
Input: `path?` (an existing Camera3D; otherwise one is created under `parent?` with `name?`), `position?`, `look_at?`, `rotation_degrees?`, `fov?`, `projection?` (`perspective`, `orthogonal` with `size`), `near?`, `far?`, `current?`, `from_editor_view?` (copy the 3D editor view's transform and fov), `depth_of_field?` (`{"far_distance", "far_transition", "near_distance", "amount"}`), `auto_exposure?`.
Result: `{"path", "created": bool, "transform", "fov", "current", "other_current_cameras": [...]}`.

### `add_gridmap`
Input: `path?` (an existing GridMap; otherwise one is created under `parent?` with `name?`), `mesh_library?` (a file), `cell_size?`, `cells?` (a list of `{"position": [x, y, z], "item": <id or item name>, "orientation"?}`; `"item": null` clears a cell), `fill?` (a list of `{"from", "to", "item"}` boxes), `clear?` (default false).
Result: `{"path", "created": bool, "mesh_library", "cells_set", "cells_cleared", "used_cells"}`. An unknown item is refused with the library's item names; all or nothing.

### `get_gridmap_info`
Input: `path`, `region?` (`{"from", "to"}`), `limit` (cells to list, default 200, max 5000).
Result: `{"path", "mesh_library", "items": [{"id", "name", "count"}], "cell_size", "used_cells", "bounds", "cells": [...], "truncated"}`.

### `focus_node`
Input: `path`, `select` (default true), `distance_factor?`.
Result: `{"path", "view": "3d" | "2d", "selected", "camera": <as get_editor_camera>}`. Opens the 2D or 3D main screen that fits the node, selects it and frames it. A node with no extent (a plain Node3D, a script-only Node) is framed around its position, or refused if it has no position at all. Works headless as far as the camera state goes; say what does not.

## 3. Particle tools

They work on all four particle nodes (`GPUParticles3D`, `GPUParticles2D`, `CPUParticles3D`, `CPUParticles2D`). The same friendly keys map to the process material for GPU particles and to the node for CPU particles; results say which was written.

### `create_particles`
Input: `parent?`, `name?`, `dimension?` (`3d` or `2d`; default from the parent or the scene root), `kind` (`gpu` default, `cpu`), `preset?` (see `apply_particle_preset`), `amount?`, `lifetime?`, `one_shot?`, `explosiveness?`, `emitting?` (default true), `position?`, `texture?`, `local_coords?`.
Result: `{"path", "class", "process_material"?, "draw": {...}, "preset"?, "visibility_aabb"?, "warnings"}`. A new system is visible and coloured without further calls (see question 6), and its visibility bounds fit the motion the settings produce.

### `set_particle_material`
Input: `path`, friendly keys (`direction`, `spread`, `velocity` (`[min, max]` or a number), `gravity`, `emission_shape` (`point`, `sphere`, `box`, `ring`, with its sizes), `scale` (`[min, max]`), `scale_curve` (points), `angular_velocity`, `damping`, `radial_accel`, `tangential_accel`, `turbulence` (`{"strength", "scale", "speed"}`), `color`, `hue_variation`, `lifetime_randomness`), `properties?` (real property names), `draw?` (`{"texture", "blend": "mix" | "add", "billboard", "size", "unshaded"}`), or `shader?` (a `particles` shader file as the process material, with `params?`).
Result: `{"path", "written_to": "process_material" | "node", "changes": [...], "draw_changes": [...], "warnings"}`. A process material that lives in a file follows the file-material rules.

### `set_particle_color_gradient`
Input: `path`, `colors` (a list of colours spread evenly, or `[{"offset", "color"}]`), `target` (`over_lifetime` default, `initial`), `alpha_fade?` (`in`, `out`, `in_out`: shorthand that shapes the alpha of the stops).
Result: `{"path", "target", "stops": [...], "replaced": bool, "warnings"}`. Warns when the draw material would not show vertex colours.

### `apply_particle_preset`
Input: `path`, `preset` (`fire`, `smoke`, `sparks`, `explosion`, `rain`, `snow`, `magic`, `dust`, `embers`, `fountain`; your own designs, each for 3D and 2D), `scale?` (overall size factor), `color?` (tint), `keep_draw?` (default false).
Result: as `set_particle_material`, plus `"preset"`. An unknown preset lists the presets. A preset is plain data (one table), so adding one is adding an entry.

### `get_particle_info`
Input: `path`.
Result: `{"path", "class", "emitting", "amount", "lifetime", "one_shot", "explosiveness", "local_coords", "settings": {<the friendly keys, read back>}, "color_ramp": [...], "process_material": {"class", "path"?, "shader"?}, "draw": [...], "visibility_aabb", "estimated_max_particles", "warnings": [<the node's configuration warnings and the tool's own>]}`.

## 4. Tests

- Per tool: happy path, every refusal, edge cases, with the edit-cycle helper (undo, redo, save, fresh editor) for every edit; each call is exactly one undo step, and a failed call changes nothing.
- Presets: every lighting, environment and particle preset applies cleanly in 3D (and 2D where it has one), saves, and reloads in a fresh editor with no editor errors.
- Idempotence: `setup_lighting`, `setup_environment` and `setup_camera_3d` called twice give the same scene as called once.
- The friendly particle keys round-trip through `get_particle_info` for all four particle classes.
- The `$new` value form: nested creation, wrong class, unknown property, depth limit, in node properties, resource files and shader parameters.
- Windowed, gated (reuse `pixel-tools.ts` and the drawn-frame wait):
  - `add_mesh_instance` with a colour shows that colour in the 3D view; `set_material_3d` changes it.
  - `setup_lighting`: a lit white box is brighter on the side facing the sun, and `night` is darker than `sunny_day`.
  - `setup_environment`: the background pixels take the sky or colour that was set.
  - `focus_node` puts the node in the centre of the view.
  - Particles in a running game: frames differ over time in the emitter's region, the region shows the gradient's colours, and an `explosion` preset with `one_shot` ends.
- **M4 acceptance scenario** (windowed, gated, one test): starting from an empty project, with tools only: build a floor and three meshes, light the scene with a preset, set an environment, write a custom shader with `create_shader` and put it on one mesh, add a fire and a smoke particle system, then run the game. A screenshot after each step differs from the one before in the expected region, the final game screenshot shows the shader's colour and moving particles, and `get_editor_errors` is empty.
- e2e: every new tool once through the MCP client, and `--toolsets visual`.
- All default suites stay green in three consecutive runs, the gated windowed files too; no Godot process left; isolated home kept.

## 5. Docs

`docs/wiki/Visual.md` (3D helpers and particles, with the preset tables and one worked example that builds a small lit scene with an effect); update `docs/wiki/Home.md`, `docs/TOOLS.md`, the value section, README. A tool is `stable` only when its tests pass in this environment, including its gated windowed tests.

## 6. Ground rules

Same as the earlier specs: English, statically typed GDScript with no analyzer warnings, own code, no commits or pushes, no mention of AI tools, stop Godot processes by pid only, every Godot process through the isolated-home helpers, headless by default and windowed only in gated tests. Prefer public editor APIs; isolate internals in `core/editor_ui.gd` and list them. Report deviations and anything you could not verify.
