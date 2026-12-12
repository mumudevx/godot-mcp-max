# Visual

3D scene helpers and particles: add meshes with materials and collision, light a scene, set its environment and camera, paint GridMaps, frame a node in the editor, and build particle systems that show up without more work. All are in the `visual` toolset and need Godot 4.5 or newer.

| Tool | Status | Purpose |
|---|---|---|
| [`add_mesh_instance`](#add_mesh_instance) | stable | A `MeshInstance3D` with a primitive or a mesh file, a material and static collision. |
| [`set_material_3d`](#set_material_3d) | stable | Edit or create the `StandardMaterial3D` of a mesh, or assign a material file. |
| [`setup_lighting`](#setup_lighting) | stable | A sun and lights from a preset and overrides; calling twice gives the same scene. |
| [`setup_environment`](#setup_environment) | stable | The scene's `WorldEnvironment`: sky, ambient light, tonemap and effects. |
| [`setup_camera_3d`](#setup_camera_3d) | stable | Create or update a `Camera3D`, aimed at a point or copied from the editor view. |
| [`add_gridmap`](#add_gridmap) | stable | Create a `GridMap` or paint cells and boxes of cells. |
| [`get_gridmap_info`](#get_gridmap_info) | stable | Items, bounds and cells of a `GridMap`. |
| [`focus_node`](#focus_node) | stable | Select a node and move the editor camera so it fills the view. |
| [`create_particles`](#create_particles) | stable | A visible particle system (GPU or CPU, 3D or 2D), optionally from a preset. |
| [`set_particle_material`](#set_particle_material) | stable | Change particle settings with friendly keys, draw settings, or a particles shader. |
| [`set_particle_color_gradient`](#set_particle_color_gradient) | stable | The colour ramp over lifetime (or the initial colour ramp). |
| [`apply_particle_preset`](#apply_particle_preset) | stable | Turn a particle system into a preset, scaled and tinted. |
| [`get_particle_info`](#get_particle_info) | stable | Settings, ramps, draw setup, bounds and warnings of a particle system. |

These tools are shortcuts over what [`add_node`](Node.md#add_node), [`update_property`](Node.md#update_property), [`add_resource`](Node.md#add_resource) and [`edit_resource`](Resource.md#edit_resource) do: every value goes through the same [value parser](Values.md#input), property paths and file rules. What they add is good defaults, one undo step for a whole setup, and results that say what was built.

All examples are real results from a headless Godot 4.7.2 editor on the visual test fixture (`test/fixtures/visual/`, copied to `res://visual/`), building the scene of the [worked example](#worked-example).

## Common rules

- **Scene and paths.** Every tool takes `scene` (a `res://` path; default the scene being edited) and node paths relative to the scene root, as the [node tools](Node.md) do.
- **One undo step.** Every editing call is one step in the scene's history ("Add mesh instance Floor", "Set up lighting (sunset)") and marks the scene unsaved. Undo restores every property the call changed, including properties the engine changed on the side (for example raising `damping_max` when `damping_min` goes above it). A call that fails changes nothing.
- **Edit fields.** Results carry `scene`, `unsaved` and `undo_action` (null when nothing changed). `changes` lists `[{property, old_value, value, unchanged?}]` for objects that were already there; for objects the call made, `old_value` is null. `setup_lighting`, which changes several lights, prefixes each property with the light's name (`Sun.light_energy`).
- **Values.** Colours (`"red"`, `"#ff8800"`, `[1, 0, 0]`), vectors (`[x, y, z]`), enum names, resources by `res://` path, and new resources with [`{"$new": "Class", "properties": {...}}`](Values.md#new-resources). Friendly keys stand for real properties (for a material: `color` is `albedo_color`, `emission` also turns `emission_enabled` on); real property names work too.
- **Rotations.** Inputs take `rotation_degrees`, `direction` or `look_at`. `changes` reports the stored property, `rotation`, in radians.
- **Files.** A material or environment saved in its own file is not edited by these tools (the error names the file and points to `edit_resource`), except the process material of particles, which `set_particle_material` edits and saves as [`set_shader_param`](Shader.md#set_shader_param) does.
- **Renderer.** `setup_lighting` and `setup_environment` report `renderer: {method, name}` from the project setting `rendering/renderer/rendering_method` (`forward_plus`, `mobile`, `gl_compatibility`). The Mobile and Compatibility renderers ignore SDFGI, SSR, SSAO, SSIL and volumetric fog; requesting them there is not an error, but `warnings` names them.
- **Editor preview light.** While a scene has no `DirectionalLight3D` and no `WorldEnvironment`, the 3D editor lights its view with a preview sun and sky that the game does not have. The editor removes them as soon as the scene has its own. `setup_lighting` warns when the scene ends up without a sun.

## Presets

### Lighting presets

Lights are made under a `Node3D` named `Lighting`. A sun points along −Z of its rotation; the first rotation angle is the elevation (negative points down).

| Preset | Lights | Colour and energy |
|---|---|---|
| `sunny_day` | `Sun` at −50°, −30°, shadows | `#fff3dc`, 1.2 |
| `overcast` | `Sun` at −70°, −20°, shadows, soft (angular distance 8°) | `#d6dde8`, 0.45 |
| `sunset` | `Sun` at −10°, −60°, shadows | `#ff9c5a`, 0.9 |
| `night` | `Sun` (moonlight) at −40°, 30°, shadows | `#8ca6ff`, 0.12 |
| `indoor_warm` | `Lamp` omni at (0, 2.5, 0), range 8, shadows; `Fill` omni at (−3, 1.5, 2), range 6 | `#ffc98c` 1.6; `#ffd9b3` 0.4 |
| `studio_three_point` | `Key`, `Fill`, `Rim` spots aimed at the origin (key at (3, 3, 3), 35°, shadows; fill at (−3.5, 2, 2.5), 45°; rim at (0, 3, −3.5), 35°) | `#fff1e0` 4; `#e0ecff` 1.2; white 3 |

### Environment presets

Each preset says which effect groups are on; the groups it does not list (glow, fog, volumetric fog, SSAO, SSIL, SSR, SDFGI, adjustments) are turned off, so one preset after another gives the second preset's look.

| Preset | Sky | Ambient | Tonemap | Effects on |
|---|---|---|---|---|
| `clear_day` | procedural, top `#2f6fce`, horizon `#a9c6e6` | sky, 1.0 | filmic, exposure 1 | SSAO (radius 1, intensity 1.5) |
| `sunset` | procedural, top `#3a4a8c`, horizon `#ff9a5c` | sky, 0.8 | filmic, 1.1 | glow (intensity 0.6, bloom 0.05) |
| `night` | procedural, top `#03050c`, horizon `#101a33`, energy 0.5 | colour `#1a2440`, 0.4 | filmic, 1 | glow (0.8, bloom 0.1) |
| `overcast` | procedural, grey `#8a929c` to `#b4b9bf` | sky, 1.1 | filmic, 1 | fog (`#b4b9bf`, density 0.01), SSAO (1.5, 2) |
| `space` | colour `#000000` | colour `#0a0a14`, 0.2 | ACES, 1 | glow (1.0, bloom 0.15) |
| `indoor_neutral` | colour `#2b2b2e` | colour `#8c8c8c`, 0.5 | filmic, 1 | SSAO (0.8, 1.5) |
| `filmic_day` | procedural, top `#3572c9`, horizon `#b4cbe4` | sky, 1.0 | filmic, 1, white 6 | glow (0.4, bloom 0.02), SSAO (1, 1.2), SSIL (0.6), SDFGI |
| `golden_hour` | procedural, top `#4a5a9c`, horizon `#ffb36b` | sky, 0.8 | filmic, 1.1 | glow (0.7, bloom 0.08), fog (`#f0b080`, 0.004), volumetric fog (0.01, `#ffd0a0`), SSAO (1, 1.2), adjustments (contrast 1.05, saturation 1.1) |
| `stylized_bright` | procedural, top `#2e8cff`, horizon `#bfe6ff` | colour `#dde8ff`, 0.9 | ACES, 1.1 | glow (0.8, bloom 0.1), adjustments (brightness 1.05, contrast 1.1, saturation 1.35) |
| `moody_interior` | colour `#0e0f13` | colour `#303848`, 0.3 | filmic, 0.9 | glow (0.6, bloom 0.03), volumetric fog (0.03), SSAO (1.2, 2), SSIL (0.8), adjustments (contrast 1.15, saturation 0.85) |
| `neutral_studio` | colour `#3a3a3e` | colour `#9a9a9a`, 0.6 | filmic, 1 | SSAO (0.8, 1) |

The last five are the environments of the [look presets](Lookdev.md#apply_look_preset), which pair each with a sun.

### Particle presets

Values are in metres and seconds for 3D. In 2D, lengths and speeds are multiplied by 40 pixels per metre, y points down, and the particle size becomes the scale of the 64-pixel shape texture. `scale` in `apply_particle_preset` multiplies sizes, distances and speeds; `color` tints the ramp.

| Preset | Amount, lifetime | Motion | Colours | Draw (size, shape, blend) |
|---|---|---|---|---|
| `fire` | 48, 1.0 s | up, spread 12°, speed 1 to 1.8, rises (gravity +1.5), sphere 0.25, grows then shrinks, damping | `#fff2a8` → `#ffa030` → `#e84a1c` → `#40181a`, fades out | 0.5, soft, additive |
| `smoke` | 24, 3.0 s | up, spread 15°, speed 0.5 to 0.9, sphere 0.3, grows ×4, turbulence | greys `#5c5c5c` → `#b8b8b8`, fades in and out | 1.0, soft, mix |
| `sparks` | 40, 0.6 s | up, spread 60°, speed 4 to 7, gravity −9.8, from a point | `#fffbe0` → `#ffc23a` → `#ff6a00`, fades out | 0.15, glow, additive |
| `explosion` | 80, 0.9 s, one shot, explosiveness 1 | all directions, speed 3 to 6, sphere 0.3, damping 2 to 3, shrinks | white → `#ffd060` → `#ff5a1f` → `#402020`, fades out | 0.8, soft, additive |
| `rain` | 200, 1.2 s | down, speed 12 to 15, box 12 × 12 m | `#a8c8ff`, fades in and out | 0.03 × 0.4 streaks (2D: 0.1), round, mix |
| `snow` | 150, 6.0 s | down, speed 0.4 to 0.8, box 12 × 12 m, turbulence | white, fades in and out | 0.15, soft, mix |
| `magic` | 60, 1.6 s | up from a ring (radius 0.8; 2D: circle outline 0.7), tangential acceleration, hue variation | `#8ef6ff` → `#b06bff` → `#ff6bd6`, fades in and out | 0.2, glow, additive |
| `dust` | 40, 4.0 s | drifts in all directions, speed 0.05 to 0.15, box 4 × 1 × 4 m, turbulence | `#d9c9a3` at half alpha, fades in and out | 0.1, soft, mix |
| `embers` | 30, 2.5 s | up, spread 30°, speed 0.6 to 1.2, rises, sphere 0.4, turbulence | `#ffd27a` → `#ff7a1a` → `#b3200d`, fades out | 0.12, glow, additive |
| `fountain` | 120, 2.0 s | up, spread 12°, speed 5 to 6.5, gravity −9.8 | `#e8f6ff` → `#8cc8ff`, fades out | 0.15, round, mix |

A one-shot system (`explosion`) emits once when `emitting` turns on. The editor plays the shot right away and turns `emitting` off when it ends, which would save the scene with `emitting = false`. The plugin keeps a one-shot system that emits saved with `emitting = true`, so the effect plays when the scene starts: it turns `emitting` on again when the editor's preview shot ends (the editor replays the preview) and right before a save. Turning `emitting` off on purpose stops that: `update_property` with `emitting: false` (also when the preview already turned it off), or the inspector's checkbox; undoing the change that turned it on does too. A system that is off plays only when code starts it (`restart()`). `create_particles` and `apply_particle_preset` report this in `one_shot`: `{"plays_on_start": true, "note": ...}`.

## `add_mesh_instance`

Adds a `MeshInstance3D` with a new primitive mesh (`primitive` and `mesh_properties`) or a mesh resource file (`mesh`: `.tres`, `.res`, `.mesh`, `.obj`). Model and scene files (`.glb`, `.gltf`, `.blend`, `.fbx`, `.tscn`) are refused with a hint to [`add_scene_instance`](Scene.md#add_scene_instance).

`material` is a material file, or an object of [material keys](#set_material_3d) for a new `StandardMaterial3D` on `material_override` (a colour with alpha below 1 turns transparency on). `collision` adds a `StaticBody3D` child with a `CollisionShape3D` made from the mesh: `box` and `sphere` fit its bounds, `convex` and `trimesh` use its faces.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `scene` | string | edited scene | Scene to work on. |
| `parent` | string | `.` | Parent node. |
| `name` | string | from the mesh | Node name, made unique. |
| `primitive` | `box`, `sphere`, `capsule`, `cylinder`, `plane`, `quad`, `prism`, `torus`, `text` | | Primitive mesh. Pass this or `mesh`. |
| `mesh_properties` | object | | Properties of the primitive, `{"size": [2, 1, 2]}`. |
| `mesh` | string | | Mesh file instead of a primitive. |
| `position`, `rotation_degrees`, `scale` | vector | | Transform. |
| `material` | string or object | | Material file, or material keys. |
| `collision` | `none`, `box`, `sphere`, `convex`, `trimesh` | `none` | Static collision. |

### Result

`{"path", "mesh": {"class", "path"?, "aabb"}, "material"?, "collision"?: {"body", "shape"}}` plus the edit fields.

### Example

`{"primitive": "box", "name": "Floor", "mesh_properties": {"size": [12, 0.2, 12]}, "position": [0, -0.1, 0], "material": {"color": "#7a7a7a"}, "collision": "box"}`:

```json
{
  "path": "Floor",
  "mesh": {"class": "BoxMesh", "aabb": "AABB(-6, -0.1, -6, 12, 0.2, 12)"},
  "material": {"class": "StandardMaterial3D"},
  "collision": {"body": "Floor/StaticBody3D", "shape": "BoxShape3D"},
  "scene": "res://visual/level.tscn",
  "unsaved": true,
  "undo_action": "Add mesh instance Floor"
}
```

### Errors

`invalid_params` for both or neither of `primitive` and `mesh`, `mesh_properties` with `mesh`, a model or scene file, a file that is not a mesh, an unknown mesh or material property (with close names), a bad value, or `convex`/`trimesh` collision for a mesh without faces; `not_found` for a missing parent or file.

## `set_material_3d`

Changes the material of a `GeometryInstance3D` at `target`: `material_override` (default), `material_overlay`, or `surface_<n>` (the node's surface override for surface n). `material` assigns a file; `properties` edits or creates a `StandardMaterial3D`.

Material keys: `color` (albedo), `texture` (albedo texture), `metallic`, `roughness`, `normal_map` (also enables normal mapping), `emission` (also enables emission), `emission_energy`, `transparency` (`disabled`, `alpha`, `alpha_scissor`, `alpha_hash`, `depth_pre_pass`, or true/false), `unshaded` (true/false), `cull` (`back`, `front`, `disabled`), `uv_scale`; any real `StandardMaterial3D` property name works too. Keys are applied in order, so a key that makes another property visible (for example `unshaded: false` before `roughness`) must come first.

`create`: `auto` (default) edits the material there when it is built into the scene and creates one otherwise; `always` replaces it with a new one; `never` refuses when there is nothing to edit. `save_as` writes a new material to a `.tres` file and references it.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `scene` | string | edited scene | Scene to work on. |
| `path` | string | | The `GeometryInstance3D`. |
| `target` | string | `material_override` | `material_override`, `material_overlay` or `surface_<n>`. |
| `material` | string | | Material file to assign. |
| `properties` | object | | Material keys and values. |
| `create` | `auto`, `always`, `never` | `auto` | When to make a new material. |
| `save_as` | string | | `.tres` to save a new material to. |

### Result

`{"path", "target", "material": {"class", "path"?}, "created", "changes"}` plus the edit fields.

### Example

`{"path": "Orb", "properties": {"emission": "#103050", "emission_energy": 2}}`:

```json
{
  "path": "Orb",
  "target": "material_override",
  "material": {"class": "StandardMaterial3D"},
  "created": false,
  "changes": [
    {"property": "emission_enabled", "old_value": false, "value": true},
    {"property": "emission", "old_value": "Color(0, 0, 0, 1)", "value": "Color(0.0627451, 0.1882353, 0.3137255, 1)"},
    {"property": "emission_energy_multiplier", "old_value": 1, "value": 2}
  ],
  "scene": "res://visual/level.tscn",
  "unsaved": true,
  "undo_action": "Set material of Orb"
}
```

### Errors

`invalid_params` for a material saved in its own file (the message names it; use `edit_resource`, or `create: "always"` to give the node its own new material), both or neither of `material` and `properties`, `create: "never"` with no built-in `StandardMaterial3D` to edit, an unknown target or key (with close names), or a node that is not a `GeometryInstance3D`. A `ShaderMaterial` or other material there is replaced by a new `StandardMaterial3D` when `properties` is given (`created: true`).

## `setup_lighting`

Lights a 3D scene from a [preset](#lighting-presets) and overrides. `sun` changes the `DirectionalLight3D` named `Sun` (one of `rotation_degrees`, `direction` or `look_at`, and `color`, `energy`, `shadows`, or real `DirectionalLight3D` property names). Lights take `position`, one of `rotation_degrees`, `direction` or `look_at`, `color`, `energy`, `range` (omni and spot), `angle` (spot), `shadows`, or real property names. `lights` adds or changes omni, spot and directional lights; a light named like a preset light changes that light. Two lights of the same name in one call are refused.

The lights live under a `Node3D` named `Lighting` under `parent`. With `replace` (default true) a second call updates the lights found there by name and removes the other lights there, so calling twice gives the same scene as calling once. Lights elsewhere in the scene are never touched; they are listed in `other_lights`.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `scene` | string | edited scene | Scene to work on. |
| `preset` | see [presets](#lighting-presets) | | Starting point. |
| `sun` | object | | Sun overrides. |
| `lights` | array of objects (up to 32) | | `{"type": "omni" \| "spot" \| "directional", "name"?, "position"?, ...}`. |
| `parent` | string | `.` | Where the `Lighting` node goes. |
| `replace` | boolean | true | Update and prune the lights made before. |

### Result

`{"parent", "lights": [{"path", "type", "status": "created" | "updated", "changed"}], "removed", "other_lights", "renderer", "warnings", "changes"}` plus the edit fields. `warnings` names a second sun elsewhere in the scene, a scene without a sun, and renderer limits.

### Example

`{"preset": "sunset"}` in a scene without lights:

```json
{
  "parent": "Lighting",
  "lights": [{"path": "Lighting/Sun", "type": "directional", "status": "created", "changed": true}],
  "removed": [],
  "other_lights": [],
  "renderer": {"method": "forward_plus", "name": "Forward+"},
  "warnings": [],
  "changes": [
    {"property": "Sun.rotation", "old_value": null, "value": "Vector3(-0.17453292, -1.0471976, 0)"},
    {"property": "Sun.light_color", "old_value": null, "value": "Color(1, 0.6117647, 0.3529412, 1)"},
    {"property": "Sun.light_energy", "old_value": null, "value": 0.8999999761581421},
    {"property": "Sun.shadow_enabled", "old_value": null, "value": true}
  ],
  "scene": "res://visual/level.tscn",
  "unsaved": true,
  "undo_action": "Set up lighting (sunset)"
}
```

The same call again: `"status": "updated", "changed": false`, every change `"unchanged": true`, and `"undo_action": null`.

### Errors

`invalid_params` for a call with no preset, sun or lights, an unknown light type or key, duplicate names, more than one of `rotation_degrees`, `direction` and `look_at`, a `range` on a directional light or an `angle` on a light that is not a spot, a `Lighting` child that is not a `Node3D`, or a bad value; nothing changes then.

## `setup_environment`

Sets the `Environment` of the scene's `WorldEnvironment`, which is created when the scene has none. A scene with two is refused unless `path` picks one. Start from a [preset](#environment-presets) and override by group:

| Group | Keys |
|---|---|
| `sky` | `type`: `procedural`, `physical`, `panorama` or `color`; `energy`; the sky material's properties (`sky_top_color`, `ground_bottom_color`, `panorama`, ...). `color` takes `color` and `energy` (a plain background colour). |
| `ambient` | `source` (`background`, `disabled`, `color`, `sky`), `color`, `energy`, `sky_contribution` |
| `tonemap` | `mode` (`linear`, `reinhardt`, `filmic`, `aces`, `agx`), `exposure`, `white` |
| `glow`, `fog`, `volumetric_fog`, `ssao`, `ssil`, `ssr`, `sdfgi`, `adjustments` | `Environment` properties without the group prefix (`glow` `intensity` is `glow_intensity`; `adjustments` `brightness` is `adjustment_brightness`) |

A group with values is enabled unless it says `"enabled": false`, also over a preset that turns it off. `save_as` writes the `Environment` to a new `.tres` and references it; an `Environment` already saved in its own file is refused (use `edit_resource`, or `save_as` to give the scene its own copy). A `Sky` already there is reused when its material is of the requested type.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `scene` | string | edited scene | Scene to work on. |
| `preset` | see [presets](#environment-presets) | | Starting point. |
| `path` | string | the scene's one | An existing `WorldEnvironment`. |
| `save_as` | string | | `.tres` to save the `Environment` to. |
| `sky`, `ambient`, `tonemap`, `glow`, `fog`, `volumetric_fog`, `ssao`, `ssil`, `ssr`, `sdfgi`, `adjustments` | object | | Group overrides. |

### Result

`{"path", "created", "environment": {"class", "path"?}, "changes", "renderer", "warnings", "preset"?}` plus the edit fields.

### Example

`{"preset": "clear_day", "fog": {"density": 0.01}}` (fog is not part of the preset; giving a value turns it on). Abridged:

```json
{
  "path": "WorldEnvironment",
  "created": true,
  "environment": {"class": "Environment"},
  "changes": [
    {"property": "background_mode", "old_value": null, "value": 2},
    {"property": "sky", "old_value": null, "value": {"$resource": null, "class": "Sky"}},
    {"property": "ambient_light_source", "old_value": null, "value": 3},
    {"property": "tonemap_mode", "old_value": null, "value": 2},
    {"property": "glow_enabled", "old_value": null, "value": false},
    {"property": "fog_enabled", "old_value": null, "value": true},
    {"property": "fog_density", "old_value": null, "value": 0.009999999776482582},
    {"property": "ssao_enabled", "old_value": null, "value": true},
    {"property": "sdfgi_enabled", "old_value": null, "value": false}
  ],
  "renderer": {"method": "forward_plus", "name": "Forward+"},
  "warnings": [],
  "preset": "clear_day",
  "scene": "res://visual/level.tscn",
  "unsaved": true,
  "undo_action": "Set up environment (clear_day)"
}
```

With the Mobile renderer, `{"ssao": {"intensity": 2}}` sets the values and warns that the renderer ignores SSAO.

### Errors

`invalid_params` for a call with no preset and no group, two `WorldEnvironment` nodes without `path` (`data.world_environments` lists them), an environment saved in its own file, a `path` that is not a `WorldEnvironment`, an unknown group key (with close names), an unknown sky type, or a bad value.

## `setup_camera_3d`

Sets up a `Camera3D`. `path` picks an existing camera; otherwise the camera named `name` (default `Camera3D`) under `parent` is reused or created, so calling twice gives the same scene. Aim it with `look_at` (a point) or `rotation_degrees`, or copy the 3D editor view with `from_editor_view` (position, rotation and field of view). `depth_of_field` and `auto_exposure` set a `CameraAttributesPractical` on the camera.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `scene` | string | edited scene | Scene to work on. |
| `path` | string | | An existing camera. |
| `parent`, `name` | string | `.`, `Camera3D` | Where to find or make the camera. |
| `position`, `look_at`, `rotation_degrees` | vector | | Placement. |
| `fov` | number | | Vertical field of view in degrees. |
| `projection` | `perspective`, `orthogonal` | | With `size` (view height in metres) for orthogonal. |
| `near`, `far` | number | | Clip distances. |
| `current` | boolean | | Make it the current camera. |
| `from_editor_view` | boolean | false | Copy the editor view. |
| `depth_of_field` | object or false | | `{far_distance, far_transition, near_distance, near_transition, amount}`. |
| `auto_exposure` | object or boolean | | `{scale, speed, min_sensitivity, max_sensitivity}`. |

### Result

`{"path", "created", "transform", "position", "rotation_degrees", "fov", "projection", "current", "other_current_cameras", "changes"}` plus the edit fields.

### Example

`{"position": [0, 3, 9], "look_at": [0, 0.5, 0], "fov": 50, "current": true}`:

```json
{
  "path": "Camera3D",
  "created": true,
  "transform": "Transform3D(1, 0, 0, 0, 0.9635179, 0.26764387, 0, -0.26764387, 0.9635179, 0, 3, 9)",
  "position": "Vector3(0, 3, 9)",
  "rotation_degrees": "Vector3(-15.524111, 0, 0)",
  "fov": 50,
  "projection": "perspective",
  "current": true,
  "other_current_cameras": [],
  "changes": [
    {"property": "position", "old_value": null, "value": "Vector3(0, 3, 9)"},
    {"property": "rotation", "old_value": null, "value": "Vector3(-0.27094686, 0, 0)"},
    {"property": "fov", "old_value": null, "value": 50},
    {"property": "current", "old_value": null, "value": true}
  ],
  "scene": "res://visual/level.tscn",
  "unsaved": true,
  "undo_action": "Add camera Camera3D"
}
```

### Errors

`invalid_params` for both `look_at` and `rotation_degrees`, `from_editor_view` with a placement, a `look_at` point at the camera's own position, `path` on a node that is not a `Camera3D` (or a child of that name that is not one), camera attributes saved in their own file or of another class, unknown `depth_of_field` or `auto_exposure` keys, or bad values.

## `add_gridmap`

Creates a `GridMap` under `parent` (or edits the one at `path`) and sets cells. `mesh_library` is a `MeshLibrary` file. `cells` is a list of `{position: [x, y, z], item, orientation?}`: `item` is an item id or name (null clears the cell), `orientation` an index from 0 to 23 or rotation degrees `[x, y, z]` in steps of 90. `fill` is a list of boxes `{from, to, item, orientation?}` (both corners included); `cells` are applied after `fill`. `clear` empties the map first. At most 20000 cells per call.

GridMap is an engine module; on a build without it the tool is refused with a message saying so.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `scene` | string | edited scene | Scene to work on. |
| `path` | string | | An existing `GridMap`. |
| `parent`, `name` | string | `.`, `GridMap` | Where to make a new one. |
| `mesh_library` | string | | `MeshLibrary` file. |
| `cell_size` | vector | | Cell size. |
| `cells` | array | | Cells to set. |
| `fill` | array | | Boxes to fill. |
| `clear` | boolean | false | Clear every cell first. |

### Result

`{"path", "created", "mesh_library", "cell_size", "cells_set", "cells_cleared", "used_cells", "changes"}` plus the edit fields.

### Example

`{"mesh_library": "res://visual/tiles.tres", "fill": [{"from": [-2, 0, -4], "to": [2, 0, -4], "item": "Block"}], "cells": [{"position": [0, 1, -4], "item": "Ramp", "orientation": [0, 90, 0]}]}`:

```json
{
  "path": "GridMap",
  "created": true,
  "mesh_library": {"class": "MeshLibrary", "path": "res://visual/tiles.tres"},
  "cell_size": "Vector3(2, 2, 2)",
  "cells_set": 6,
  "cells_cleared": 0,
  "used_cells": 6,
  "changes": [{"property": "mesh_library", "old_value": null, "value": {"$resource": "res://visual/tiles.tres", "class": "MeshLibrary"}}],
  "scene": "res://visual/level.tscn",
  "unsaved": true,
  "undo_action": "Add GridMap GridMap"
}
```

### Errors

`invalid_params` for an unknown item (the library's items are in `data.items`), an orientation that is not a multiple of 90 degrees, a file that is not a `MeshLibrary`, cells without a library, or more than 20000 cells; nothing changes then.

## `get_gridmap_info`

Reads a `GridMap`: its library's items with how often each is used, the cell size, the used cell count, the bounds, and the cells sorted by y, z, x. `region` limits the listed cells to a box; `limit` caps them (default 200, at most 5000).

### Result

`{"path", "mesh_library", "items": [{"id", "name", "count"}], "cell_size", "used_cells", "bounds": {"from", "to"} | null, "cells": [{"position", "item", "name"?, "orientation"}], "matching_cells", "truncated"}`.

### Example

`{"path": "GridMap", "limit": 3}` after the example above:

```json
{
  "path": "GridMap",
  "mesh_library": {"class": "MeshLibrary", "path": "res://visual/tiles.tres"},
  "items": [{"id": 0, "name": "Block", "count": 5}, {"id": 1, "name": "Pillar", "count": 0}, {"id": 2, "name": "Ramp", "count": 1}],
  "cell_size": "Vector3(2, 2, 2)",
  "used_cells": 6,
  "bounds": {"from": [-2, 0, -4], "to": [2, 1, -4]},
  "cells": [
    {"position": [-2, 0, -4], "item": 0, "orientation": 0, "name": "Block"},
    {"position": [-1, 0, -4], "item": 0, "orientation": 0, "name": "Block"},
    {"position": [0, 0, -4], "item": 0, "orientation": 0, "name": "Block"}
  ],
  "matching_cells": 6,
  "truncated": true
}
```

### Errors

`invalid_params` for a node that is not a `GridMap` or a bad region; `not_found` for the node.

## `focus_node`

Opens the 2D or 3D main screen that fits the node, selects it (`select`, default true) and moves the editor camera so the node fills the view. In 3D the camera keeps its angle and backs off until the node's bounds (meshes, lights, particles and other visual children) fit; in 2D the view centres on the node and zooms to its rectangle. `distance_factor` above 1 leaves more room. A node without size is framed around its position; a plain `Node` is refused. Godot has no public framing call, so this reuses the [`set_editor_camera`](Editor.md#set_editor_camera) code; it works in a headless editor as far as the camera state goes.

### Result

`{"path", "view": "3d" | "2d", "selected", "camera": <as get_editor_camera>, "bounds"?}`.

### Example

`{"path": "Orb"}`:

```json
{
  "path": "Orb",
  "view": "3d",
  "camera": {
    "position": "Vector3(0.63482094, 1.6233242, 1.1617315)",
    "rotation_degrees": "Vector3(-28.647888, 28.647863, 0)",
    "fov": 70.01000213623047,
    "projection": "perspective",
    "near": 0.05000000074505806,
    "far": 4000.010009765625,
    "distance": 1.5085411901295613,
    "pivot": "Vector3(0.00012457371, 0.90009093, -7.367134e-05)"
  },
  "bounds": {"center": "Vector3(0, 0.8999999, 0)", "radius": 0.865371584892273, "extent": true},
  "selected": true
}
```

### Errors

`invalid_params` for a node with no position (neither `Node3D` nor `CanvasItem`) or a `distance_factor` out of range; `not_found` for the node.

## Particles

The particle tools work on `GPUParticles3D`, `GPUParticles2D`, `CPUParticles3D` and `CPUParticles2D`. GPU particles keep their settings in a `ParticleProcessMaterial` on `process_material`; CPU particles keep them on the node. The tools take the same friendly keys for all four and say where they wrote in `written_to` (`process_material` or `node`).

| Key | Value | Notes |
|---|---|---|
| `direction` | `[x, y, z]` (3D), `[x, y]` (2D) | |
| `spread` | degrees | |
| `flatness` | 0 to 1 | not on `CPUParticles2D` |
| `velocity`, `angular_velocity`, `damping`, `radial_accel`, `tangential_accel`, `scale`, `hue_variation` | a number or `[min, max]` | `angular_velocity` in degrees per second |
| `gravity` | `[x, y, z]` or `[x, y]` | |
| `emission_shape` | `point`, `sphere`, `box`, `ring`, or `{shape, radius?, extents?, inner_radius?, height?, axis?, surface?}` | `ring` is 3D only; `surface: true` emits from the outline |
| `scale_curve` | `[[offset, value], ...]` or values spread evenly; null clears | |
| `turbulence` | `{strength, scale, speed, influence?}` or true/false | GPU only |
| `color`, `lifetime_randomness` | colour, 0 to 1 | |

A key a class does not have is not an error: it is skipped and named in `warnings`.

**Visible and soft from the start.** A new system shows soft, round, coloured particles with no more calls. 3D systems draw a `QuadMesh` with a billboarded `StandardMaterial3D` that takes its albedo from the vertex colour (so the colour ramp and its alpha show), is transparent and unshaded, and has a round shape texture as albedo texture; `blend: "add"` makes it additive. 2D systems draw the same shape texture, with a `CanvasItemMaterial` for additive blending.

**Shapes.** `draw.shape` picks the particle's look without a texture file; each preset picks one (table above), and a system made without a preset is `soft`:

| Shape | Look | Alpha from the centre to the edge |
|---|---|---|
| `soft` | a soft blob (smoke, fire, dust) | 1 → 0.4 at half the radius → 0 |
| `glow` | a bright core with a faint halo (sparks, magic, embers) | 1 → 0.35 at a fifth of the radius → 0 |
| `round` | a round dot with a thin soft rim (rain, droplets) | 1 up to 80 % of the radius → 0 |
| `square` | the plain quad (3D: no texture; 2D: a solid texture) | 1 everywhere |

A shape texture is a white `GradientTexture2D` of 64 × 64 pixels with a radial fill. It is generated when the scene loads, so a scene stores only the gradient's few numbers (two small sub-resources, about ten lines), and particle systems of one scene that use the same shape share one texture. `draw.texture` sets a texture file of your own instead (not together with `shape`). `get_particle_info` reports `shape` per draw pass: a shape name, `custom` for any other texture, and in 2D `none` for no texture. GPU systems get visibility bounds sized to how far the particles travel (`visibility_aabb` or `visibility_rect`), so they do not vanish when the emitter leaves the view.

**Configuration warnings.** `get_particle_info` reports the warnings the Scene dock shows next to the node (for example a GPU system without a process material, or a material that ignores the colour ramp). Godot has no call that returns them for a node in the editor, so the tool reads them from the Scene dock's tooltip; `configuration_warnings` is null if the dock cannot be read.

**What a headless editor knows.** Settings, ramps and draw setup, not live counts or bounds: a headless editor or game does not simulate particles (`capture_aabb()` returns an empty box), so `estimated_max_particles` comes from amount and lifetime. Pictures need a windowed game.

## `create_particles`

Adds a particle node: `kind` `gpu` (default) or `cpu`, `dimension` `3d` or `2d` (default from the parent, else the scene root), optionally from a [preset](#particle-presets). Without a preset it makes a small white fountain.

### Parameters

| Name | Type | Default | Description |
|---|---|---|---|
| `scene` | string | edited scene | Scene to work on. |
| `parent`, `name` | string | `.`, from the preset or class | Where and what. |
| `dimension` | `3d`, `2d` | from the parent | |
| `kind` | `gpu`, `cpu` | `gpu` | |
| `preset` | see [presets](#particle-presets) | | |
| `amount`, `lifetime`, `one_shot`, `explosiveness` | | from the preset | Node settings. |
| `emitting` | boolean | true | |
| `position` | vector | | |
| `texture` | string | | Texture file to draw with. |
| `local_coords` | boolean | | Particles move with the node. |

### Result

`{"path", "class", "process_material"? (GPU), "draw", "preset"?, "visibility_aabb" | "visibility_rect" (GPU), "warnings"}` plus the edit fields.

### Example

`{"preset": "fire", "name": "Fire", "position": [-2.5, 1.5, 0]}`:

```json
{
  "path": "Fire",
  "class": "GPUParticles3D",
  "draw": [
    {
      "pass": "draw_pass_1",
      "mesh": {"class": "QuadMesh"},
      "size": "Vector2(0.5, 0.5)",
      "material": {"class": "StandardMaterial3D"},
      "billboard": true,
      "vertex_color": true,
      "transparency": true,
      "unshaded": true,
      "blend": "add",
      "texture": {"class": "GradientTexture2D"},
      "shape": "soft"
    }
  ],
  "warnings": [],
  "process_material": {"class": "ParticleProcessMaterial"},
  "visibility_aabb": "AABB(-4.57, -4.57, -4.57, 9.14, 9.14, 9.14)",
  "preset": "fire",
  "scene": "res://visual/level.tscn",
  "unsaved": true,
  "undo_action": "Add particles Fire"
}
```

`{"preset": "explosion", "name": "Boom"}` adds `"one_shot": {"plays_on_start": true, "note": "Boom plays its shot once when the scene starts. The editor replays the shot while the scene is open and the scene is saved with emitting = true. To fire it from code instead, set emitting to false and call restart() on the node when it should play."}`.

### Errors

`invalid_params` for an unknown preset (`data.presets` lists them), a texture file that cannot be used, or bad values; `not_found` for the parent.

## `set_particle_material`

Changes the settings of a particle system with the [friendly keys](#particles), `properties` (real property names: on the process material first for GPU particles, else on the node), and `draw` (`shape`: [a shape](#particles), `texture`, `blend`: `mix` or `add`, `billboard`, `size` (3D quad size), `unshaded`). `shader` puts a `ShaderMaterial` with a `particles` shader on `process_material` instead; `params` sets its uniforms.

When the new settings carry GPU particles beyond the visibility bounds, the bounds grow to hold them in the same undo step (`fit_bounds`, default true): the new `visibility_aabb` (or `visibility_rect`) is the old one merged with a box around the emitter sized like `create_particles` sizes it, so the bounds never shrink. `changes` then lists the new bounds and `bounds_fitted` is true. With `fit_bounds: false`, or when `properties` sets the bounds itself, they are left alone and `warnings` says the particles may leave them. CPU particles have no visibility bounds. `set_particle_color_gradient` does not change how far particles travel, so it never touches the bounds.

A process material saved in its own file is edited and saved there, as one step in the global history (like `set_shader_param` on a material file); `draw` then needs a separate call, because the draw setup lives in the scene. The node's bounds cannot change in that step either, so then only the warning is given.

### Result

`{"path", "written_to", "changes", "draw_changes", "bounds_fitted", "warnings"}` plus the edit fields (or `resource`, `saved` for a process material file).

### Example

`{"path": "Fire", "velocity": [1.2, 2], "emission_shape": {"shape": "sphere", "radius": 0.3}}`:

```json
{
  "path": "Fire",
  "written_to": "process_material",
  "changes": [
    {"property": "initial_velocity", "old_value": "Vector2(1, 1.8)", "value": "Vector2(1.2, 2)"},
    {"property": "emission_shape", "old_value": 1, "value": 1, "unchanged": true},
    {"property": "emission_sphere_radius", "old_value": 0.25, "value": 0.30000001192092896}
  ],
  "draw_changes": [],
  "bounds_fitted": false,
  "warnings": [],
  "scene": "res://visual/level.tscn",
  "unsaved": true,
  "undo_action": "Set particle material of Fire"
}
```

Faster particles after the preset below, `{"path": "Fire", "velocity": [6, 8]}`, grow the bounds in the same step:

```json
{
  "path": "Fire",
  "written_to": "process_material",
  "changes": [
    {"property": "initial_velocity", "old_value": "Vector2(1.2, 2.4)", "value": "Vector2(6, 8)"},
    {"property": "visibility_aabb", "old_value": "AABB(-15.37, -15.37, -15.37, 30.74, 30.74, 30.74)", "value": "AABB(-30.77, -30.77, -30.77, 61.54, 61.54, 61.54)"}
  ],
  "draw_changes": [],
  "bounds_fitted": true,
  "warnings": [],
  "scene": "res://visual/level.tscn",
  "unsaved": true,
  "undo_action": "Set particle material of Fire"
}
```

### Errors

`invalid_params` for a call with nothing to change, an unknown key (with the list of friendly keys), an unknown `draw.shape` (`data.allowed`), `draw.shape` together with `draw.texture`, `shader` together with friendly keys, a shader that is not a `particles` shader, `shader` on CPU particles, `params` without `shader`, a `ShaderMaterial` process material with friendly keys (use `set_shader_param`, or `apply_particle_preset` to put a `ParticleProcessMaterial` back), a process material file together with `draw` or node properties (make two calls), a draw mesh or material saved in its own file, or a node that is not a particle system.

## `set_particle_color_gradient`

Sets the colour ramp: `colors` is a list of colours spread evenly, or of `{offset, color}`. `target` `over_lifetime` (default, `color_ramp`) or `initial` (`color_initial_ramp`, a random start colour). `alpha_fade` `in`, `out` or `in_out` makes the first and/or last stop transparent. A ramp already built into the scene is edited in place (`replaced: false`).

### Result

`{"path", "target", "written_to", "stops": [{"offset", "color"}], "replaced", "warnings", "changes"}` plus the edit fields. `warnings` say when the draw material would not show the colours (no vertex colour, or not transparent while the ramp fades).

### Example

`{"path": "Fire", "colors": ["#fff2a8", "#ff8020", "#40181a"], "alpha_fade": "out"}` over the fire preset's four-stop ramp:

```json
{
  "path": "Fire",
  "target": "over_lifetime",
  "written_to": "process_material",
  "stops": [
    {"offset": 0, "color": "Color(1, 0.9490196, 0.65882355, 1)"},
    {"offset": 0.5, "color": "Color(1, 0.5019608, 0.1254902, 1)"},
    {"offset": 1, "color": "Color(0.2509804, 0.09411765, 0.101960786, 0)"}
  ],
  "replaced": true,
  "changes": [
    {"property": "color_ramp:gradient:offsets", "old_value": [0, 0.3333333432674408, 0.6666666865348816, 1], "value": [0, 0.5, 1]},
    {"property": "color_ramp:gradient:colors", "old_value": ["Color(1, 0.9490196, 0.65882355, 1)", "Color(1, 0.627451, 0.1882353, 1)", "Color(0.9098039, 0.2901961, 0.10980392, 1)"], "value": ["Color(1, 0.9490196, 0.65882355, 1)", "Color(1, 0.5019608, 0.1254902, 1)", "Color(0.2509804, 0.09411765, 0.101960786, 0)"]}
  ],
  "warnings": [],
  "scene": "res://visual/level.tscn",
  "unsaved": true,
  "undo_action": "Set color_ramp of Fire"
}
```

(`old_value` of the colours shows the first three of the four old stops: a `Gradient` reports its colour list in the order of its points.)

### Errors

`invalid_params` for an empty list or more than 64 stops, offsets outside 0 to 1, a mix of plain colours and `{offset, color}`, `alpha_fade` with one colour, or bad colours.

## `apply_particle_preset`

Applies a [preset](#particle-presets) to an existing system of any of the four classes: node settings, friendly settings (settings the preset does not use are reset, so the result does not depend on what was there), colour ramp, draw setup (unless `keep_draw`) and visibility bounds. `scale` multiplies sizes, distances and speeds; `color` tints the ramp. A `ShaderMaterial` process material is replaced by a `ParticleProcessMaterial` (with a warning).

### Result

`{"path", "preset", "written_to", "changes", "draw_changes", "warnings"}` plus the edit fields.

### Example

`{"path": "Fire", "preset": "embers", "scale": 2}` on the fire system above. Abridged:

```json
{
  "path": "Fire",
  "preset": "embers",
  "written_to": "process_material",
  "changes": [
    {"property": "amount", "old_value": 48, "value": 30},
    {"property": "lifetime", "old_value": 1, "value": 2.5},
    {"property": "spread", "old_value": 12, "value": 30},
    {"property": "initial_velocity", "old_value": "Vector2(1.2, 2)", "value": "Vector2(1.2, 2.4)"},
    {"property": "gravity", "old_value": "Vector3(0, 1.5, 0)", "value": "Vector3(0, 1.6, 0)"},
    {"property": "emission_sphere_radius", "old_value": 0.30000001192092896, "value": 0.800000011920929},
    {"property": "scale_curve", "old_value": {"$resource": null, "class": "CurveTexture"}, "value": null},
    {"property": "angular_velocity", "old_value": "Vector2(-40, 40)", "value": "Vector2(0, 0)"},
    {"property": "damping", "old_value": "Vector2(0.5, 1)", "value": "Vector2(0, 0)"},
    {"property": "turbulence_enabled", "old_value": false, "value": true},
    {"property": "color_ramp:gradient:colors", "old_value": ["Color(1, 0.9490196, 0.65882355, 1)", "Color(1, 0.5019608, 0.1254902, 1)", "Color(0.2509804, 0.09411765, 0.101960786, 0)"], "value": ["Color(1, 0.8235294, 0.47843137, 1)", "Color(1, 0.47843137, 0.101960786, 1)", "Color(0.7019608, 0.1254902, 0.050980393, 0)"]},
    {"property": "visibility_aabb", "old_value": "AABB(-4.57, -4.57, -4.57, 9.14, 9.14, 9.14)", "value": "AABB(-15.37, -15.37, -15.37, 30.74, 30.74, 30.74)"}
  ],
  "draw_changes": [
    {"property": "draw_pass_1:size", "old_value": "Vector2(0.5, 0.5)", "value": "Vector2(0.24, 0.24)"},
    {"property": "draw_pass_1:material:blend_mode", "old_value": 1, "value": 1, "unchanged": true},
    {"property": "draw_pass_1:material:albedo_texture", "old_value": {"$resource": null, "class": "GradientTexture2D"}, "value": {"$resource": null, "class": "GradientTexture2D"}}
  ],
  "warnings": [],
  "scene": "res://visual/level.tscn",
  "unsaved": true,
  "undo_action": "Apply particle preset embers to Fire"
}
```

### Errors

`invalid_params` for an unknown preset (`data.presets`), `scale` out of range, a bad `color`, or a process material saved in its own file (a preset also changes the node and its draw setup, which live in the scene).

## `get_particle_info`

Describes a particle system: `emitting`, `amount`, `lifetime`, `one_shot`, `explosiveness`, `local_coords`, `settings` (the friendly keys, read back), `color_ramp` and `color_initial_ramp` (`[{offset, color}]` or null), `process_material` (`{class, path?, shader?}`), `draw` (per draw pass: mesh, size, material, billboard, vertex colour, transparency, blend; in 2D the texture and material), `visibility_aabb` or `visibility_rect` (GPU), `estimated_max_particles`, `configuration_warnings` and `warnings` (those plus colours that would not show and particles that may leave the visibility bounds).

### Example

`{"path": "Fire"}` after the preset above (`settings` abridged):

```json
{
  "path": "Fire",
  "class": "GPUParticles3D",
  "emitting": true,
  "amount": 30,
  "lifetime": 2.5,
  "one_shot": false,
  "explosiveness": 0,
  "local_coords": false,
  "settings": {
    "direction": [0, 1, 0],
    "spread": 30,
    "velocity": [1.2000000476837158, 2.4000000953674316],
    "gravity": [0, 1.600000023841858, 0],
    "emission_shape": {"shape": "sphere", "radius": 0.800000011920929},
    "scale": [0.5, 1],
    "scale_curve": null,
    "angular_velocity": [0, 0],
    "damping": [0, 0],
    "turbulence": {"enabled": true, "strength": 0.800000011920929, "scale": 1.2000000476837158, "speed": 0.6000000238418579, "influence": [0.10000000149011612, 0.10000000149011612]},
    "color": "Color(1, 1, 1, 1)"
  },
  "color_ramp": [
    {"offset": 0, "color": "Color(1, 0.8235294, 0.47843137, 1)"},
    {"offset": 0.5, "color": "Color(1, 0.47843137, 0.101960786, 1)"},
    {"offset": 1, "color": "Color(0.7019608, 0.1254902, 0.050980393, 0)"}
  ],
  "color_initial_ramp": null,
  "process_material": {"class": "ParticleProcessMaterial"},
  "draw": [{"pass": "draw_pass_1", "mesh": {"class": "QuadMesh"}, "size": "Vector2(0.24, 0.24)", "material": {"class": "StandardMaterial3D"}, "billboard": true, "vertex_color": true, "transparency": true, "unshaded": true, "blend": "add", "texture": {"class": "GradientTexture2D"}, "shape": "glow"}],
  "estimated_max_particles": 30,
  "visibility_aabb": "AABB(-15.37, -15.37, -15.37, 30.74, 30.74, 30.74)",
  "configuration_warnings": [],
  "warnings": []
}
```

A bare `GPUParticles3D` reports the Scene dock's warning that nothing is drawn without a process material, in both `configuration_warnings` and `warnings`.

### Errors

`invalid_params` for a node that is not one of the four particle classes; `not_found` for the node.

## Worked example

A small lit scene built with tools only, from an empty `Node3D` scene (the M4 acceptance test does the same in a windowed editor and checks the pixels after each step):

1. `add_mesh_instance {"primitive": "box", "name": "Floor", "mesh_properties": {"size": [12, 0.2, 12]}, "position": [0, -0.1, 0], "material": {"color": "#7a7a7a"}, "collision": "box"}`
2. `add_mesh_instance {"primitive": "sphere", "name": "Orb", "position": [0, 0.9, 0], "material": {"color": "#30a0ff", "metallic": 0.6, "roughness": 0.3}}`
3. `setup_lighting {"preset": "sunset"}`: a warm low sun under `Lighting`.
4. `setup_environment {"preset": "clear_day"}`: a procedural sky, filmic tonemap and SSAO.
5. `create_shader {"path": "res://m4/cyan.gdshader", "content": "..."}` and `assign_shader_material {"path": "Orb", "shader": "res://m4/cyan.gdshader"}`: a custom look for one mesh (see [Shader](Shader.md)).
6. `create_particles {"preset": "fire", "name": "Fire", "position": [-2.5, 1.5, 0]}` and `create_particles {"preset": "smoke", "name": "Smoke", "position": [2.5, 2, 0]}`.
7. `setup_camera_3d {"position": [0, 3, 9], "look_at": [0, 0.5, 0], "fov": 50, "current": true}`, then `save_scene` and `play_scene`.

Each step is one undo step. Running steps 3 and 4 again changes nothing (`undo_action: null`). `get_particle_info` on both systems reports no warnings, and the running game shows the shaded orb and moving fire and smoke.

## Tested with pixels

With `npm run test:windowed` the suite runs these tools in a windowed editor and game and checks the pixels (`windowed/visual-pixels.test.ts`, `windowed/m4-acceptance.test.ts`):

- a green box from `add_mesh_instance` is green in the centre of the 3D view and turns magenta after `set_material_3d`;
- `focus_node` on a sphere far from the view puts it in the centre;
- with a sun from +X, the box face toward the sun is clearly brighter than the other face; the `night` lighting preset is darker than `sunny_day`;
- `setup_environment` with a colour sky fills the background with that colour, and `clear_day` gives a blue sky;
- a material file whose shader parameters are all saved as `null` renders with the shader's defaults;
- in a running game, a fountain's frames differ over time and show its ramp colour, and a one-shot explosion is bright at first and gone after its lifetime;
- in a running game, a still white particle with the default shape fades from its centre (about nine in ten of its lit pixels are in between dark and full white), while one with `shape: "square"` has none in between;
- the worked example: every step changes the expected part of the view, the game shows the shader's colour and moving particles, and `get_editor_errors` stays empty.
