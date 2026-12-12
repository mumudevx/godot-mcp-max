# VFX

A library of shaders and ready effects: plain, commented shader templates for surfaces, stylized looks, effects, water and 2D sprites; full-screen post effects; and effect recipes (explosions, fire, magic, weather, ambience, 2D) built from particles, lights, meshes with library shaders and an animation. All six tools are in the `vfx` toolset and need Godot 4.5 or newer.

| Tool | Status | Purpose |
|---|---|---|
| [`list_shader_templates`](#list_shader_templates) | stable | Lists the shader templates with their parameters, renderers and what they work on. No editor needed. |
| [`create_shader_from_template`](#create_shader_from_template) | stable | Writes a template into the project as a plain `.gdshader`, optionally with a material saved or put on a node (override, overlay, next pass, a surface, a 2D node); one undo step. |
| [`add_post_process`](#add_post_process) | stable | Adds a full-screen effect (vignette, color grade, pixelate, CRT, ...) to one ordered stack; one undo step. |
| [`list_vfx_recipes`](#list_vfx_recipes) | stable | Lists the effect recipes with their parts and parameters. No editor needed. |
| [`create_vfx`](#create_vfx) | stable | Builds a recipe as its own scene (or into the scene) with a small controller script, and places it; one undo step. |
| [`set_vfx_params`](#set_vfx_params) | stable | Tunes an effect as a whole (size, colour, brightness, duration, amount) across all its layers, keeping values changed by hand. |

All examples are real results from Godot 4.7.2 (Forward+ unless a renderer is named). The [worked examples](#worked-examples) put the tools together.

## What ends up in the project

Everything the tools write is plain Godot content that needs nothing from the addon when the game runs; it keeps working after the addon is removed.

| Path | What | Written by |
|---|---|---|
| `res://shaders/<template>.gdshader` | A template as a commented shader (the path is a parameter). | `create_shader_from_template` |
| `res://shaders/<template>_<uniform>.tres` | A texture the template needs (noise, gradient, ramp, curve or matcap), made by code. | `create_shader_from_template` |
| `res://vfx/<effect>.tscn` | An effect scene, with an instance placed in the edited scene. | `create_vfx` |
| `res://vfx/vfx_effect.gd` | The effect controller: `play()`, `stop()`, the `finished` signal, `autoplay`, `auto_free`, `one_shot`, `duration`. Copied once; a copy you changed is kept. | `create_vfx` |
| `res://vfx/shaders/*.gdshader`, `*_<uniform>.tres` | The library shaders and textures the effects use. | `create_vfx` |
| `res://vfx/post/<effect>.gdshader` | The post effect shaders. | `add_post_process` |
| `res://vfx/post_process.gd` | Shows the post effect layers when the game runs. Copied once. | `add_post_process` |

A shader file that already exists is used as it is when its text equals the template, and kept (with a note) when someone changed it; `create_shader_from_template` refuses an existing file unless `overwrite`.

### Effects as scenes

An effect is a `Node3D` (or `Node2D`) with the controller script, its layers as children (particle systems, lights, meshes, a decal, a fog volume, sprites) and, for most, an `AnimationPlayer` with an animation `play` (light energy, sizes and shader values over the effect's life) and `RESET`.

- **One-shot effects** (explosions, hits, pickups) are saved still: their particle systems are off and their lights dark, so they show nothing in the editor and in a scene until `play()` runs. A copy spawned from the effect scene plays at once and frees itself when it ends (`autoplay` and `auto_free` are on in the effect scene):

  ```gdscript
  var effect := preload("res://vfx/explosion.tscn").instantiate()
  add_child(effect)
  effect.global_position = hit_position
  ```

  The instance `create_vfx` places waits for `play()` (its `autoplay` and `auto_free` are off) unless `autoplay: true`; the result's `play` field says how to start it. `finished` is emitted `duration` seconds after `play()` (worked out from the particle lifetimes and the animation); a second `play()` restarts the effect and the timer.
- **Looping effects** (fire, rain, auras) play when the scene starts and run until `stop()`.
- **Looking at an effect in the editor.** [`capture_time_sequence`](Lookdev.md#capture_time_sequence) on the effect's node puts every particle system and the animation at the times asked for, inside instanced effect scenes too, and puts everything back afterwards.
- **Spawned copies are independent.** Every value lives in the effect scene's own resources; `set_vfx_params` on an instance changes the effect scene file, so every copy changes.

### Post effects

`add_post_process` keeps one node, `PostProcess` (with `res://vfx/post_process.gd`), under the scene root (or `parent`). Each screen effect is a `CanvasLayer` holding a full-screen `ColorRect` named `Effect` whose shader reads the screen (`hint_screen_texture`); the layers draw in the order of their layer numbers, each over what the lower layers left, so the effects chain without a `BackBufferCopy` (checked by experiment). A `CanvasLayer` also draws in the editor's 2D view and would cover it, so the layers are saved hidden and `post_process.gd` shows them when the game starts: judge post effects in the running game (`get_game_screenshot`). To turn an effect off, hide its `Effect`; to change it, use [`set_shader_param`](Shader.md) on the `material_node` of the result.

`edge_outline` is different: it needs the depth buffer (and the normal buffer on Forward+), which a 2D layer cannot read, so it is a full-screen quad in 3D (`MeshInstance3D` with a `QuadMesh` whose vertex shader covers the screen, method `screen_quad`). It shows in the editor's 3D view too; hide the node to turn it off. A `CompositorEffect` was not used: it needs compute shaders (`RenderingDevice`), which the Compatibility renderer does not have.

## Renderers

What each part of the library needs, found on Godot 4.7.2 by compiling and rendering small probes under each renderer, then every template and recipe:

| Feature | Forward+ | Mobile | Compatibility | Used by |
|---|---|---|---|---|
| Screen texture (`hint_screen_texture`), spatial and canvas_item | yes | yes | yes | `distortion`, `water_stylized`, every screen post effect |
| Depth texture (`hint_depth_texture`) | yes | yes | yes (with the NDC formula for its depth range, chosen with `#if CURRENT_RENDERER`) | `force_field`, `soft_particle_additive`, `water_stylized`, `edge_outline` |
| Normal buffer (`hint_normal_roughness_texture`) | yes | no (compile error) | no (compile error) | `edge_outline` (crease lines, under `#if CURRENT_RENDERER == RENDERER_FORWARD_PLUS`) |
| `FogVolume` and volumetric fog | yes | not drawn | logs "shader type fog not supported in OpenGL renderer" | `fog_bank` |
| `Decal` | yes | yes | no | `explosion` scorch mark |
| Particle trails | yes | yes | no (plain quads) | not used |
| Particle sub-emitters and attractors | seem to work | seem to work | seem to work | not used |
| Stacked canvas layers reading the screen | yes | yes | yes | post effects |
| Additive particles near a shadow-casting light | yes | yes | drawn as hard squares | `campfire` light |

What the tools do about it:

- Every template compiles and renders on all three renderers. `edge_outline` is `partial` on Mobile and Compatibility (silhouette lines only); its result says so in `notes`.
- `fog_bank` is built from large soft particles instead of a `FogVolume` on Mobile and Compatibility; the result's `fallback` says so: `[{"layer": "Fog", "renderer": "mobile", "change": "built as fog_particles", "reason": "FogVolume needs Forward+ volumetric fog."}]`.
- `explosion` leaves its scorch decal out on Compatibility (`fallback`: `"change": "left out"`).
- `campfire` builds its light without shadows on Compatibility, where a shadow-casting light draws the additive flame particles as hard squares (seen on Godot 4.7.2).
- A template that cannot work on the project's renderer would be replaced by its fallback template or refused with the reason; none of the current templates needs that.

## Parameters

Template parameters are the shader's uniforms, by their names in the shader (lower snake case, for example `edge_color`, `rim_power`); the `/** ... */` comment above each uniform is its description. The uniforms the engine fills (the screen, depth and normal buffers) are not parameters. Values are given as in [`set_shader_param`](Shader.md): numbers, booleans, colours (`"#ff8800"`, `"orange"`, `[1, 0.5, 0]`), vectors as arrays. A name the template does not have is refused with the list of its parameters:

```json
{"code": "invalid_params", "message": "The template dissolve has no parameter amount.", "hint": "Its parameters: tint, albedo_texture, progress, edge_color, intensity, edge_width, scale, noise_texture.", "data": {"param": "amount", "params": ["tint", "albedo_texture", "progress", "edge_color", "intensity", "edge_width", "scale", "noise_texture"]}}
```

Effect parameters are the same for every recipe, plus a few of a recipe's own (`area` for weather and ambience, `scorch` for the explosion):

| Name | Default | Effect |
|---|---|---|
| `scale` | 1 (2 for `hit_spark_2d`, `sparkle_2d`, `dust_2d`, `confetti_2d` and `explosion_2d`) | Size factor: particle sizes, speeds, gravity and emission shapes, light ranges, mesh and decal sizes. The 2D effects measure 40 pixels to the metre; those five are sized for a 1280 x 720 game by their own default (`default_scale` in the recipe file), which `list_vfx_recipes` shows as the parameter's default. The 2D weather (`rain_2d`, `snow_2d`) keeps 1: `area` sets its width. |
| `color` | the recipe's main colour | A new main colour: every layer turns by the same hue step, so the effect keeps its own spread of colours; greys and whites (smoke, white-hot cores) stay. |
| `colors` | the recipe's palette | The palette in order instead (`list_vfx_recipes` shows it); `color` and `colors` together are refused. |
| `intensity` | 1 | Brightness factor: light energy, glow and emission, additive particles. |
| `duration` | the recipe's | Seconds the effect lasts (one-shot) or its particles live (looping): lifetimes and the animation are retimed, and speeds follow so the effect keeps its size. |
| `amount` | 1 | Particle count factor. |

## `list_shader_templates`

Lists the shader templates. Works without an editor: it reads the template files of the addon.

| Input | Default | Meaning |
|---|---|---|
| `category` | all | `surface`, `stylized`, `fx`, `water`, `canvas_2d` or `post`. |
| `for` | all | `3d` (meshes), `2d` (CanvasItem nodes) or `post` (the full screen). |
| `query` | none | Words that must all appear in the name, title or description. |

### Example

```json
{"query": "dissolve", "for": "3d"}
```

### Result

```json
{"templates": [{"name": "dissolve", "title": "Dissolve", "category": "fx", "shader_type": "spatial", "for": "3d",
  "description": "Burns the surface away along a noise pattern as progress goes from 0 to 1, with a glowing edge where it burns.",
  "params": [
    {"name": "tint", "type": "vec4", "default": "#ccccccff", "description": "Base colour of the surface.", "hint": "source_color"},
    {"name": "progress", "type": "float", "default": 0.35, "description": "How far the surface has burnt away: 0 whole, 1 gone.", "hint": "hint_range(0.0, 1.0)", "range": [0, 1]},
    {"name": "noise_texture", "type": "sampler2D", "default": null, "description": "Noise that decides where the surface burns first.", "hint": "hint_default_white, filter_linear_mipmap, repeat_enable",
     "texture": {"type": "noise", "noise": "simplex_smooth", "frequency": 0.035, "octaves": 4, "seamless": true}},
    "... albedo_texture, edge_color, intensity, edge_width, scale"],
  "needs": ["a noise texture (made for you)"],
  "renderers": {"forward_plus": "yes", "mobile": "yes", "compatibility": "yes"},
  "works_with": ["MeshInstance3D", "CSGShape3D", "MultiMeshInstance3D"]}],
 "total": 1, "library": ".../addons/godot_mcp_max/vfx"}
```

`{templates: [{name, title, category, shader_type, for, description, params: [{name, type, hint?, default, range?, description, texture?}], needs, renderers, renderer_notes?, fallback?, works_with, slot?, post_method?}], total, library}`. A parameter with `texture` gets a texture made by code when the template is written.

## `create_shader_from_template`

Writes a template into the project as a commented `.gdshader`, and optionally makes a material: saved as a `.tres`, put on a node, or both. One undo step.

| Input | Default | Meaning |
|---|---|---|
| `template` | required | The template name. |
| `path` | `res://shaders/<template>.gdshader` | Where to write the shader. |
| `params` | none | Initial values. With a material they go on the material; without one they become the shader's defaults in the written file. |
| `material_path` | none | Also save a `ShaderMaterial` here. |
| `assign_to` | none | A node path or `{node, surface?, slot?}`. `slot`: `override` (default: `material_override`, the surface override with `surface`, or `material` on a 2D node), `overlay` (`material_overlay`) or `next_pass` (added as the next pass of the node's own material; the default for `outline`). |
| `overwrite` | false | Replace existing shader and material files. |
| `scene` | the edited scene | As in every edit tool. |

A template for 3D refuses a 2D node and the reverse. Post templates are meant for `add_post_process`, which also builds the layer that shows them.

### Example

```json
{"template": "fresnel_rim", "assign_to": "Coin",
 "params": {"tint": "#8a6a20", "rim_color": "#ffd870", "intensity": 3, "rim_power": 2.5}}
```

### Result

```json
{"template": "fresnel_rim", "shader": "res://shaders/fresnel_rim.gdshader",
 "renderer": {"method": "forward_plus", "name": "Forward+"},
 "assigned": {"node": "Coin", "slot": "override", "target": "material_override"},
 "params": {"tint": "#8a6a20ff", "rim_color": "#ffd870ff", "intensity": 3, "rim_power": 2.5, "body_alpha": 1, "roughness": 0.6000000238418579},
 "created": ["res://shaders/fresnel_rim.gdshader"],
 "notes": ["body_alpha below 1 makes the inside see-through (a ghost); the rim stays."],
 "warnings": [], "scene": "res://levels/arena.tscn", "unsaved": true,
 "undo_action": "Apply shader template fresnel_rim to Coin"}
```

On a 2D node (Mobile project):

```json
{"template": "outline_2d", "assign_to": "Hero", "params": {"edge_color": "#ffe14a", "edge_width": 2}}
```

```json
{"template": "outline_2d", "shader": "res://shaders/outline_2d.gdshader",
 "renderer": {"method": "mobile", "name": "Mobile"},
 "assigned": {"node": "Hero", "slot": "override", "target": "material"},
 "params": {"edge_color": "#ffe14aff", "edge_width": 2, "alpha_threshold": 0.3},
 "created": ["res://shaders/outline_2d.gdshader"],
 "notes": ["The quad grows by edge_width pixels on each side so the line has room; a sprite using a region or an atlas texture gets the line at the region's edges instead."],
 "warnings": [], "scene": "res://fx/w2.tscn", "unsaved": true,
 "undo_action": "Apply shader template outline_2d to Hero"}
```

Change values afterwards with [`set_shader_param`](Shader.md) on the node.

## `add_post_process`

Adds a full-screen effect to the scene's post stack (see [Post effects](#post-effects)). One undo step.

| Input | Default | Meaning |
|---|---|---|
| `effect` | required | `vignette`, `chromatic_aberration`, `film_grain`, `pixelate`, `color_grade`, `crt`, `blur`, `edge_outline` or `underwater`. |
| `params` | none | Parameter values. |
| `name` | the effect in PascalCase | Node name. |
| `parent` | `"."` | The node that holds `PostProcess`. |
| `order` | 100 + the effect's place | `CanvasLayer` layer number. The default order is edge_outline, underwater, blur, pixelate, chromatic_aberration, color_grade, crt, vignette, film_grain: distortions first, grading after them, the screen frame and grain last. |
| `enabled` | true | Add it turned off (its `Effect` hidden). |
| `replace` | false | Replace an effect the stack already has; without it a second copy is refused. |

### Example

After a `color_grade`:

```json
{"effect": "vignette", "params": {"strength": 0.5}}
```

### Result

```json
{"effect": "vignette", "path": "PostProcess/Vignette", "material_node": "PostProcess/Vignette/Effect",
 "method": "canvas_layer", "shader": "res://vfx/post/vignette.gdshader",
 "params": {"strength": 0.5, "radius": 0.550000011920929, "softness": 0.6000000238418579, "tint": "#000000ff", "roundness": 1},
 "enabled": true,
 "stack": [
   {"name": "ColorGrade", "path": "PostProcess/ColorGrade", "effect": "color_grade", "method": "canvas_layer", "layer": 105, "enabled": true},
   {"name": "Vignette", "path": "PostProcess/Vignette", "effect": "vignette", "method": "canvas_layer", "layer": 107, "enabled": true}],
 "created": ["res://vfx/post/vignette.gdshader"],
 "renderer": {"method": "forward_plus", "name": "Forward+"},
 "notes": ["The effect's CanvasLayer is saved hidden so it does not cover the editor's 2D view; res://vfx/post_process.gd on PostProcess shows it when the game runs. Hide its ColorRect to turn the effect off."],
 "warnings": [], "scene": "res://levels/arena.tscn", "unsaved": true, "undo_action": "Add post effect vignette"}
```

`edge_outline` on a Mobile project:

```json
{"effect": "edge_outline", "path": "PostProcess/EdgeOutline", "material_node": "PostProcess/EdgeOutline",
 "method": "screen_quad", "shader": "res://vfx/post/edge_outline.gdshader",
 "params": {"edge_color": "#0d0d12ff", "edge_width": 1, "depth_threshold": 0.06, "normal_threshold": 0.4, "fade_distance": 80},
 "enabled": true,
 "stack": [{"name": "EdgeOutline", "path": "PostProcess/EdgeOutline", "effect": "edge_outline", "method": "screen_quad", "enabled": true}],
 "created": ["res://vfx/post/edge_outline.gdshader", "res://vfx/post_process.gd"],
 "renderer": {"method": "mobile", "name": "Mobile"},
 "notes": ["The effect is a full-screen quad in 3D that reads the depth buffer; it also shows in the editor's 3D view. Hide the node to turn it off.",
           "The quad covers the screen of whichever camera looks at it, including the editor's 3D view, and does not affect 2D.",
           "Mobile renderer: Forward+ draws silhouettes and creases; Mobile and Compatibility have no normal buffer, so only silhouettes (depth edges) are drawn."],
 "warnings": [], "scene": "res://fx/w3.tscn", "unsaved": true, "undo_action": "Add post effect edge_outline"}
```

## `list_vfx_recipes`

Lists the effect recipes. Works without an editor.

| Input | Default | Meaning |
|---|---|---|
| `category` | all | `impact`, `fire`, `magic`, `weather`, `ambient` or `2d`. |
| `for` | all | `3d` or `2d`. |
| `query` | none | Words that must all appear in the name, title or description. |

### Example

```json
{"category": "weather"}
```

### Result

The first of three:

```json
{"recipes": [{"name": "fog_bank", "title": "Fog bank", "category": "weather", "dimension": "3d",
  "description": "A low bank of fog lying over the ground, thick at the bottom and thinning upwards, with slow drifting patches: swamps, graveyards, valleys at dawn. On Forward+ a FogVolume (needs volumetric fog in the WorldEnvironment); elsewhere large soft particles.",
  "one_shot": false, "duration": 12,
  "parts": [{"name": "Fog", "kind": "fog_volume", "role": "core"}],
  "params": [
    {"name": "scale", "type": "float", "default": 1, "description": "Size factor of the whole effect: sizes, distances, speeds, light ranges."},
    {"name": "color", "type": "color", "default": "#c8d0d8", "description": "Main colour; every layer turns by the same hue step (greys and whites stay)."},
    {"name": "colors", "type": "color[]", "default": ["#c8d0d8"], "description": "Palette colours in order; each layer follows its palette entry."},
    {"name": "intensity", "type": "float", "default": 1, "description": "Brightness factor: light energy, glow and additive particles."},
    {"name": "duration", "type": "float", "default": 12, "description": "Seconds the effect lasts (one-shot) or its particles live (looping)."},
    {"name": "amount", "type": "float", "default": 1, "description": "Factor on the particle counts."},
    {"name": "area", "type": "float", "default": 10, "description": "Width of the fog bank in metres."}],
  "renderers": {"forward_plus": "yes", "mobile": "partial", "compatibility": "partial"},
  "palette": ["#c8d0d8"],
  "renderer_notes": "FogVolume is Forward+ only. Mobile and Compatibility get drifting soft particles instead (alternative fog_particles)."},
  "... rain, snow"],
 "total": 3, "library": ".../addons/godot_mcp_max/vfx"}
```

## `create_vfx`

Builds a recipe into the edited scene. One undo step; the files it writes stay when the step is undone.

| Input | Default | Meaning |
|---|---|---|
| `recipe` | required | The recipe name. |
| `name` | the recipe in PascalCase | Node name. |
| `parent` | `"."` | Parent node. A 2D recipe needs a 2D parent and a 3D recipe a 3D one. |
| `position` | origin | `[x, y, z]` in metres or `[x, y]` in pixels. |
| `params` | none | [Effect parameters](#parameters). |
| `as_scene` | true | Save the effect as its own scene and place an instance. With false the nodes are added to the scene itself. |
| `scene_path` | `res://vfx/<name>.tscn` | The effect scene file. |
| `autoplay` | true for looping, false for one-shot | Play the placed copy when the scene starts. |
| `overwrite` | false | Replace an existing effect scene file. |

### Example

```json
{"recipe": "pickup_sparkle", "position": [-2, 0.8, 0]}
```

### Result

```json
{"recipe": "pickup_sparkle", "path": "PickupSparkle",
 "nodes": [
   {"path": "PickupSparkle", "type": "Node3D", "role": "controller"},
   {"path": "PickupSparkle/Flash", "type": "MeshInstance3D", "role": "core"},
   {"path": "PickupSparkle/Ring", "type": "MeshInstance3D", "role": "ring"},
   {"path": "PickupSparkle/Stars", "type": "GPUParticles3D", "role": "secondary"},
   {"path": "PickupSparkle/Light", "type": "OmniLight3D", "role": "light"},
   {"path": "PickupSparkle/AnimationPlayer", "type": "AnimationPlayer", "role": "animation"}],
 "created": ["res://vfx/vfx_effect.gd", "res://vfx/shaders/soft_glow.gdshader", "res://vfx/shaders/shockwave.gdshader",
             "res://vfx/shaders/shockwave_noise_texture.tres", "res://vfx/pickup_sparkle.tscn"],
 "params": {"scale": 1, "color": "#ffd84aff", "colors": ["#ffd84aff"], "intensity": 1, "duration": 0.9, "amount": 1},
 "duration": 0.8, "one_shot": true, "autoplay": false,
 "play": "get_node(\"PickupSparkle\").play()  # or spawn a copy that plays and frees itself: add_child(preload(\"res://vfx/pickup_sparkle.tscn\").instantiate())",
 "renderer": {"method": "forward_plus", "name": "Forward+"},
 "notes": ["The effect waits for play() (autoplay is off on this copy). The saved effect scene plays by itself when it enters the tree, so spawned copies need no call.",
           "One-shot particle systems are saved off and its lights dark; play() starts them. capture_time_sequence on PickupSparkle shows its frames in the editor."],
 "warnings": [], "effect_scene": "res://vfx/pickup_sparkle.tscn",
 "scene": "res://levels/arena.tscn", "unsaved": true, "undo_action": "Add VFX PickupSparkle"}
```

`duration` is the time from `play()` to `finished`, worked out from the built layers (here 0.8 s for a recipe nominally 0.9 s long). `fog_bank` on a Mobile project shows a fallback:

```json
{"recipe": "fog_bank", "path": "FogBank",
 "nodes": [{"path": "FogBank", "type": "Node3D", "role": "controller"}, {"path": "FogBank/Fog", "type": "GPUParticles3D", "role": "core"}],
 "...": "...",
 "fallback": [{"layer": "Fog", "renderer": "mobile", "change": "built as fog_particles", "reason": "FogVolume needs Forward+ volumetric fog."}]}
```

A parameter the recipe does not have is refused with the list:

```json
{"code": "invalid_params", "message": "The recipe sparkle_2d has no parameter size.",
 "hint": "Its parameters: scale, color, colors, intensity, duration, amount.",
 "data": {"param": "size", "params": ["scale", "color", "colors", "intensity", "duration", "amount"]}}
```

## `set_vfx_params`

Tunes an effect `create_vfx` made, across all its layers. The effect is built again in memory with the old and with the new parameters, and only the values that differ between the two change. A value someone changed by hand (it no longer matches the old build) is kept; when the new parameters would change it, it is reported in `conflicts` instead. A parameter set to `null` goes back to its default.

- An effect saved as its own scene (the default) is changed in that file: the editor opens the effect scene, makes the change as one step of that scene's history, saves it and switches back. Every instance changes. To undo, switch to the effect scene's tab, undo there and save.
- An effect built into the scene (`as_scene: false`) is one step of the scene's own history.

| Input | Default | Meaning |
|---|---|---|
| `path` | required | The effect's root node. |
| `params` | required | [Effect parameters](#parameters). |
| `dry_run` | false | Only report what would change. |

### Example

`rain` placed with `{"area": 20, "amount": 0.5}`, made twice as big:

```json
{"path": "Rain", "params": {"scale": 2}, "dry_run": true}
```

### Result

```json
{"path": "Rain", "recipe": "rain",
 "changed": [
   {"node": "Drops", "property": "draw_pass_1:size", "old_value": "Vector2(0.025, 0.6)", "value": "Vector2(0.05, 1.2)"},
   {"node": "Drops", "property": "process_material:emission_box_extents", "old_value": "Vector3(10, 0.2, 10)", "value": "Vector3(10, 0.4, 10)"},
   {"node": "Drops", "property": "process_material:gravity", "old_value": "Vector3(0, -4, 0)", "value": "Vector3(0, -8, 0)"},
   {"node": "Drops", "property": "process_material:initial_velocity_max", "old_value": 13, "value": 26},
   {"node": "Drops", "property": "process_material:initial_velocity_min", "old_value": 11, "value": 22},
   {"node": "Drops", "property": "transform", "old_value": "Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 10, 0)", "value": "Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 20, 0)"},
   {"node": "Drops", "property": "visibility_aabb", "old_value": "AABB(-31.54, -31.54, -31.54, 63.08, 63.08, 63.08)", "value": "AABB(-46.52, -46.52, -46.52, 93.04, 93.04, 93.04)"},
   {"node": "Splashes", "property": "draw_pass_1:size", "old_value": "Vector2(0.07, 0.07)", "value": "Vector2(0.14, 0.14)"},
   "..."],
 "conflicts": [], "added": [], "removed": [], "dry_run": true, "...": "..."}
```

`area` sets the width (20 m here: the box stays 10 m to each side), so `scale` doubles the drops, their height, speed and fall but not the area. The [second worked example](#2-hit-flash-dissolve-and-an-explosion) shows a colour change applied to an effect scene.

`{path, recipe, changed: [{node, property, old_value, value}], conflicts: [{node, property, value, tool_value, wanted}], added, removed, params, dry_run, file?, saved?, notes?}` plus the edit fields. `added` and `removed` list layers that appear or go (for example the explosion's scorch decal with `{"scorch": false}`).

## Catalogue

### Shader templates

Every template is a file in `addons/godot_mcp_max/vfx/shaders/` with a short `@template` header (title, category, needs, works with, renderers, notes) and a `/** ... */` description on each uniform; the written shader keeps the descriptions as comments. All compile with their defaults and with every parameter set on all three renderers.

#### Surface
| Template | What it is | Parameters | Renderers |
|---|---|---|---|
| `detail_blend` | A base colour or texture with a fine detail texture tiled over it that fades out with distance, so large surfaces look rich up close without visible tiling far away. | `tint`, `albedo_texture`, `detail_texture`, `detail_scale`, `detail_strength`, `detail_fade_distance`, `roughness` | all |
| `emissive_pulse` | A surface that glows and breathes: the emission rises and falls over time. For power cores, pickups, warning lights and runes. | `tint`, `emission_color`, `intensity`, `speed`, `min_level`, `sharpness`, `emission_mask`, `roughness` | all |
| `triplanar` | Projects a texture from the three world axes and blends where they meet, so rocks, cliffs and level blocks need no UVs and never stretch. | `tint`, `tint_dark`, `albedo_texture`, `scale`, `blend_sharpness`, `roughness`, `world_space` | all |
| `vertex_wind` | Sways grass, bushes, flags and tree leaves in the wind: vertices bend more the higher they are, with gusts that travel across the world so neighbours do not move in step. | `tint`, `tip_tint`, `albedo_texture`, `strength`, `speed`, `scale`, `height`, `direction`, `alpha_cut` | all |

#### Stylized
| Template | What it is | Parameters | Renderers |
|---|---|---|---|
| `fresnel_rim` | A glowing rim where the surface turns away from the camera: for ghosts, selected units, shields, magic items and to lift characters off a dark background. | `tint`, `rim_color`, `intensity`, `rim_power`, `body_alpha`, `roughness` | all |
| `matcap` | Lit-sphere shading: the colour comes from a picture of a lit ball, looked up by the direction the surface faces on screen. Ignores scene lights; cheap, stable and stylish for sculpt previews, toys and UI 3D models. | `tint`, `matcap_texture`, `intensity` | all |
| `outline` | An ink outline around a 3D object: the mesh drawn again, pushed out along its normals and showing only its back faces. Goes in the next pass of the object's own material, so it works with any surface shader. | `edge_color`, `edge_width`, `constant_width` | all |
| `toon` | Cel shading: light in a few hard bands, a rim light on the silhouette and a small hard specular highlight. | `tint`, `shadow_tint`, `bands`, `band_softness`, `rim_color`, `rim_width`, `specular_size`, `specular_strength` | all |

#### Effects (`fx`)
| Template | What it is | Parameters | Renderers |
|---|---|---|---|
| `dissolve` | Burns the surface away along a noise pattern as progress goes from 0 to 1, with a glowing edge where it burns. | `tint`, `albedo_texture`, `progress`, `edge_color`, `intensity`, `edge_width`, `scale`, `noise_texture` | all |
| `distortion` | Bends what is behind the surface: heat haze over fire and exhausts, shimmer around magic, the air ripple of a shockwave. The surface itself is invisible. | `strength`, `speed`, `scale`, `waviness`, `edge_fade`, `tint`, `noise_texture` | all |
| `energy_scroll` | Glowing energy that flows along the surface: noise scrolling in one direction, bright where it bunches up, fading at the ends. For beams, lasers, sword trails, pipes, auras and portal rims. | `tint`, `edge_color`, `intensity`, `speed`, `scale`, `end_fade`, `coverage`, `noise_texture` | all |
| `force_field` | An energy shield for a sphere or dome: a bright rim, a slowly moving pattern, and a glowing line where it cuts into the ground and other objects. | `tint`, `intensity`, `rim_power`, `edge_width`, `pattern_scale`, `speed`, `pattern_strength`, `noise_texture` | all |
| `hit_flash` | Flashes the object a solid colour when it takes damage: animate flash from 1 back to 0 over a tenth of a second. | `tint`, `albedo_texture`, `flash_color`, `flash`, `roughness` | all |
| `hologram` | A see-through projected look: glowing scan lines that crawl up the object, bright edges and a faint flicker. | `tint`, `intensity`, `line_density`, `speed`, `edge_power`, `flicker`, `base_level` | all |
| `light_shaft` | A soft beam of light with dust drifting in it, for god rays through windows and tree canopies, spotlights and holy beams. Put it on a quad or an open cylinder along the beam. | `tint`, `intensity`, `speed`, `edge_softness`, `length_fade`, `view_fade`, `noise_texture` | all |
| `lightning_bolt` | A jagged electric bolt drawn on a quad along its height, with a white-hot core and a coloured glow. It re-forks over time; animate seed for a new shape on each strike. | `tint`, `intensity`, `width`, `jaggedness`, `speed`, `seed`, `billboard` | all |
| `portal_swirl` | A swirling vortex on a disc: twisted noise turning around the centre, a bright rim and a dark heart. For portals, black holes, summoning circles and teleporters. | `tint`, `edge_color`, `core_color`, `intensity`, `speed`, `twist`, `edge_width`, `noise_texture` | all |
| `shockwave` | An expanding glowing ring on a flat quad: animate progress from 0 to 1 and it grows from the centre to the edge and fades. For explosions, landings, stomps and spell impacts. | `tint`, `intensity`, `progress`, `edge_width`, `breakup`, `noise_texture` | all |
| `soft_glow` | A soft round glow that always faces the camera: the bright heart of an orb, a muzzle flash, a lamp halo or a lens bloom without post-processing. | `tint`, `intensity`, `falloff`, `core_size`, `billboard` | all |
| `soft_particle_additive` | A material for glowing particles (sparks, embers, magic, flames): additive, facing the camera, coloured by the particle colour, and soft where it meets other surfaces instead of cut by a hard line. | `tint`, `intensity`, `albedo_texture`, `softness`, `billboard` | all |

#### Water
| Template | What it is | Parameters | Renderers |
|---|---|---|---|
| `water_simple` | Light, cheap water that does not read the screen or depth: colour that deepens with the viewing angle, rolling waves, moving ripples and sun glints. For mobile, distant water, pools and toy-like scenes. | `shallow_color`, `deep_color`, `alpha`, `wave_height`, `wave_scale`, `speed`, `ripple_scale`, `ripple_strength`, `roughness`, `normal_texture`, `normal_texture_2` | all |
| `water_stylized` | Water that reads the scene under it: clear and light in the shallows, deep colour further down, a band of foam where it touches the shore and objects, rolling waves, moving ripples and a slight bend of what is under the surface. | `shallow_color`, `deep_color`, `depth_distance`, `clarity`, `edge_color`, `edge_width`, `wave_height`, `wave_scale`, `speed`, `ripple_scale`, `ripple_strength`, `refraction`, `roughness`, `normal_texture`, `normal_texture_2` | all |

#### 2D sprites (`canvas_2d`)
| Template | What it is | Parameters | Renderers |
|---|---|---|---|
| `dissolve_2d` | Burns a sprite away along a noise pattern as progress goes from 0 to 1, with a glowing edge. For deaths, teleports and things fading out of existence. | `progress`, `edge_color`, `edge_width`, `intensity`, `scale`, `noise_texture` | all |
| `flash_2d` | Flashes a sprite a solid colour, keeping its shape: the classic hit flash. Animate flash from 1 back to 0 over a tenth of a second. | `flash_color`, `flash` | all |
| `outline_2d` | An outline around a sprite's shape, drawn outside its pixels: for selection, highlighting what can be picked up, and a cartoon look. | `edge_color`, `edge_width`, `alpha_threshold` | all |
| `palette_swap_2d` | Replaces up to four colours of a sprite with others: team colours, enemy variants, damage states and seasonal skins from one texture. | `from_color_1`, `to_color_1`, `from_color_2`, `to_color_2`, `from_color_3`, `to_color_3`, `from_color_4`, `to_color_4`, `tolerance`, `keep_shading` | all |
| `shadow_2d` | A soft drop shadow of the sprite's own shape behind it: lifts characters, items and UI icons off the background. | `shadow_color`, `offset`, `softness` | all |
| `shine_2d` | A bright band that sweeps across a sprite now and then: coins, gems, pickups, buttons and logos that catch the light. | `shine_color`, `intensity`, `width`, `angle`, `speed`, `sweep_share`, `progress` | all |
| `wave_2d` | Makes a sprite ripple like a flag, a reflection in water or a heat shimmer: rows shift sideways in a moving wave. | `amplitude`, `frequency`, `speed`, `vertical`, `pin_top`, `pin_left` | all |

#### Post effects (`post`, for `add_post_process`)
| Template | What it is | Parameters | Renderers |
|---|---|---|---|
| `blur` | Blurs the whole image: behind pause menus and dialogs, for being dazed or underwater, and for focus pulls. | `radius`, `tint` | all |
| `chromatic_aberration` | Splits red and blue apart towards the screen edges like a cheap lens: for impacts, damage, dream sequences and a camera feel. | `strength`, `edge_only` | all |
| `color_grade` | Grades the final image like a colourist: lift (shadows), gamma (mids) and gain (highlights) colours, exposure, contrast, saturation, warmth and a tint. Gives a game one consistent mood. | `exposure`, `contrast`, `saturation`, `temperature`, `lift`, `gamma`, `gain`, `tint`, `amount` | all |
| `crt` | An old tube screen: curved glass, dark scan lines, an RGB shadow mask, a little bleed and dark corners. | `curvature`, `scanline_strength`, `scanline_size`, `mask_strength`, `bleed`, `vignette`, `brightness` | all |
| `edge_outline` | Ink lines on the edges of everything in 3D: silhouettes from depth jumps and, on Forward+, creases from changes in surface direction. A full-screen comic or technical-drawing look. | `edge_color`, `edge_width`, `depth_threshold`, `normal_threshold`, `fade_distance` | forward_plus: yes, mobile: partial, compatibility: partial |
| `film_grain` | Fine moving noise over the image like film stock or a sensor in low light: hides banding in dark gradients and adds texture to horror and noir looks. | `intensity`, `grain_size`, `speed`, `shadow_bias`, `colored` | all |
| `pixelate` | Turns the image into big square pixels, with optional colour steps: retro looks, transitions, censoring and low-resolution menus. | `pixel_size`, `color_levels` | all |
| `underwater` | Puts the camera under water: a wavy wobble, a blue-green tint that thickens towards the edges, softened detail and moving caustic light. | `tint`, `tint_strength`, `wobble`, `speed`, `softness`, `caustics` | all |
| `vignette` | Darkens the corners and edges of the screen, which pulls the eye to the centre. | `strength`, `radius`, `softness`, `tint`, `roundness` | all |

Every post effect is visible at its defaults, so adding one shows what it does: `chromatic_aberration` splits colours by up to 10 pixels at the edges, half of that near the centre (`edge_only` 0.5), `color_grade` is a gentle warm grade (contrast 1.15, saturation 1.2, temperature 0.5, bluish lift, warm gain; the neutral values in its `notes` leave the image unchanged), and `edge_outline` draws 2-pixel lines from a depth step of 0.04. The `distortion` template likewise bends what is behind it visibly at its defaults (strength 0.03, a mix of noise haze and regular waves set by `waviness`).
### Effect recipes

Every recipe is a JSON file in `addons/godot_mcp_max/vfx/recipes/`: its layers (particle systems with ParticleProcessMaterial settings, lights, meshes with a library shader, sprites, a decal or a fog volume), a palette and an animation. Particle layers use the same settings as [`create_particles`](Visual.md#create_particles). Every recipe builds, saves and reloads with the same result in a fresh editor on every renderer. One-shot durations are the recipe's; `create_vfx` reports the duration of the built effect.

| Recipe | Category | Kind | What it is | Layers | Own parameters |
|---|---|---|---|---|---|
| `aura` | magic | loop, 1.6 s | A glowing column of energy around a character's feet with motes rising through it: buffs, power-ups, a chosen one, a boss charging up. Sized for a person standing at the node. | Column (mesh energy_scroll), Ring (mesh shockwave), Motes (particles), Light (light) + animation | — |
| `campfire` | fire | loop, 1.0 s | A steady fire for a camp, a hearth or a burning wreck: licking flames, embers drifting up and away, a column of thin smoke and a warm, flickering light. | Flames (particles), Embers (particles), Smoke (particles), Light (light) + animation | — |
| `confetti_2d` | 2d | one-shot, 2.6 s | A burst of coloured paper that flies up, tumbles and flutters down: wins, level ups, birthdays and celebrations. The pieces are spinning paper strips in many colours. | Paper (particles) | — |
| `dust_2d` | 2d | one-shot, 0.9 s | A puff of dust thrown out along the ground to both sides: landings, dashes, skids and things falling on the floor in a side view. Sits on the ground at the node. | Left (particles), Right (particles) | — |
| `dust_motes` | ambient | loop, 8.0 s | Tiny specks of dust hanging and drifting in the air, catching the light: old rooms, attics, sunbeams and caves. Fills a box around the node. | Motes (particles) | `area` |
| `dust_puff` | impact | one-shot, 1.3 s | A ring of dust kicked up from the ground with a few bits of grit: landings, footsteps of heavy things, bodies hitting the floor, and bullets hitting dirt. | Dust (particles), Grit (particles) | — |
| `energy_orb` | magic | loop, 1.0 s | A ball of crackling energy that hums with light: a hot core, a shell of flowing energy and sparks circling it. For magic projectiles, power cells, wisps and boss weak points. | Core (mesh soft_glow), Shell (mesh energy_scroll), Sparks (particles), Light (light) + animation | — |
| `explosion` | impact | one-shot, 2.4 s | A fireball with a blinding flash, a ball of fire that rolls up into a billowing column of dark smoke, sparks thrown out on arcs, a shockwave ring along the ground and a scorch mark left behind. For grenades, barrels, rockets and destroyed things. | Flash (mesh soft_glow), Fire (particles), Smoke (particles), Base (particles), Sparks (particles), Shockwave (mesh shockwave), Scorch (decal), Light (light) + animation | `scorch` |
| `explosion_2d` | 2d | one-shot, 1.6 s | A 2D blast: a flash, a ring that bursts out, a ball of fire, sparks and smoke that rises and fades, with a light on the surroundings (shows on lit 2D scenes). | Smoke (particles), Fire (particles), Sparks (particles), Ring (sprite), Flash (sprite), Light (light) + animation | — |
| `falling_leaves` | ambient | loop, 7.0 s | Leaves tumbling down from above and swaying in the air: autumn forests, under trees, courtyards. Fills a box around the node; area sets its width. | Leaves (particles) | `area` |
| `fire_trail` | fire | loop, 0.7 s | Fire that streams behind a moving object: flaming arrows, fireballs, burning comets, a speeding car on fire. The particles stay where they were born (world space), so the trail only appears while the node moves; standing still it is a small upright flame with a wisp of smoke. | Fire (particles), Smoke (particles), Light (light) | — |
| `fireflies` | ambient | loop, 5.0 s | Fireflies wandering over grass at dusk, each glowing up and fading at its own pace: gardens, forests, night meadows. Fills a box around the node. | Flies (particles), Light (light) | `area` |
| `fog_bank` | weather | loop, 12.0 s | A low bank of fog lying over the ground, thick at the bottom and thinning upwards, with slow drifting patches: swamps, graveyards, valleys at dawn. On Forward+ a FogVolume (needs volumetric fog in the WorldEnvironment); elsewhere large soft particles. | Fog (fog_volume) | `area` |
| `god_rays` | ambient | loop, 8.0 s | Shafts of light slanting down through a gap, with dust glinting in them: windows in dark halls, holes in a cave roof, a forest canopy. The beams start at the node and fall towards -Y and +X. | Beam (mesh light_shaft), Beam2 (mesh light_shaft), Beam3 (mesh light_shaft), Dust (particles) | — |
| `heal` | magic | one-shot, 1.8 s | A soft wash of healing over a character: a column of green light rising and fading, sparkles floating up around them and a gentle glow. Sized for a person standing at the node. | Column (mesh energy_scroll), Sparkles (particles), Light (light) + animation | — |
| `hit_spark` | impact | one-shot, 0.6 s | A sharp impact: a white-hot flash, streaking sparks that arc down and a short burst of light. For bullets hitting metal, sword clashes and hits. | Flash (mesh soft_glow), Sparks (particles), Light (light) + animation | — |
| `hit_spark_2d` | 2d | one-shot, 0.5 s | A sharp 2D impact: a white flash and sparks shooting out and falling. For hits in platformers, fighting games and shooters. | Flash (sprite), Sparks (particles) + animation | — |
| `lightning_flash` | magic | one-shot, 0.8 s | A bolt from above that strikes the node's position: two quick flickers of a jagged bolt, a blinding flash of light over the area and sparks where it hits. For storms, lightning spells and electric traps. | Bolt (mesh lightning_bolt), Branch (mesh lightning_bolt), Impact (particles), Glow (mesh soft_glow), Light (light) + animation | — |
| `muzzle_flash` | impact | one-shot, 0.7 s | The burst at the end of a gun barrel: a star of flame thrown forward, a bright flash of light and a wisp of smoke. Fires along -Z, the forward direction of a Godot node: put it at the barrel's tip as a child of the gun. | Flash (mesh soft_glow), Flame (particles), Smoke (particles), Light (light) + animation | — |
| `pickup_sparkle` | magic | one-shot, 0.9 s | The pop when something is collected: a quick bright flash, a ring that opens out and a burst of glinting stars that drift and fade. For coins, gems, power-ups and keys. | Flash (mesh soft_glow), Ring (mesh shockwave), Stars (particles), Light (light) + animation | — |
| `portal` | magic | loop, 1.2 s | A standing doorway of swirling energy with sparks pulled into it and a glow on its surroundings: teleporters, rifts, level exits and summoning gates. Faces +Z, 2.4 m across. | Swirl (mesh portal_swirl), Inflow (particles), Light (light) + animation | — |
| `rain` | weather | loop, 0.9 s | Steady rain over an area: falling streaks and splashes on the ground. Put the node on the ground in the middle of the area; area sets its width. | Drops (particles), Splashes (particles) | `area` |
| `rain_2d` | 2d | loop, 0.8 s | Rain slanting across a 2D scene with splashes along the ground line: put the node at the ground under the middle of the view; area sets the width covered. | Drops (particles), Splashes (particles) | `area` |
| `shockwave` | impact | one-shot, 0.9 s | A ring of force that races out along the ground with a flash and a skirt of dust: stomps, landings from high, spell impacts and the push of a blast. | Ring (mesh shockwave), Dust (particles), Flash (mesh soft_glow), Light (light) + animation | — |
| `snow` | weather | loop, 7.0 s | Snow drifting down over an area, small flakes and a few larger ones swaying on the air. Put the node on the ground in the middle of the area; area sets its width. | Flakes (particles), LargeFlakes (particles) | `area` |
| `snow_2d` | 2d | loop, 8.0 s | Snow drifting down across a 2D scene: put the node above the middle of the view; area sets the width covered. | Flakes (particles) | `area` |
| `sparkle_2d` | 2d | loop, 1.0 s | Glints that pop in and out around an item: treasure, rare drops, collectables and things worth clicking. A soft glow sits behind them. | Glow (sprite), Glints (particles) | — |
| `torch` | fire | loop, 0.6 s | A small, lively flame for wall torches, candles in a group, braziers and lanterns: a tight flame, a few sparks and a flickering light. Its base is at the node. | Flame (particles), Glow (mesh soft_glow), Sparks (particles), Light (light) + animation | — |
## Worked examples

Each example is one run of the calls in a windowed editor (Godot 4.7.2, Forward+) on a small arena scene with a coin, an enemy capsule, a floor, a sun and a WorldEnvironment; every image was looked at.

### 1. A coin pickup

1. **Find an effect.** `list_vfx_recipes {"query": "pickup"}` ([result](#list_vfx_recipes)): one recipe, `pickup_sparkle` (magic, 3D, one-shot, 0.9 s) with the parts Flash (mesh, `soft_glow`), Ring (mesh, `shockwave`), Stars (particles), Light and AnimationPlayer.
2. **Make the coin shine.** `create_shader_from_template {"template": "fresnel_rim", "assign_to": "Coin", "params": {"tint": "#8a6a20", "rim_color": "#ffd870", "intensity": 3, "rim_power": 2.5}}` ([result](#create_shader_from_template)). `capture_view_set {"target": "Coin", "views": [{"yaw": 50, "pitch": 15, "distance": 2}]}` shows a gold disc whose edge, where it turns away from the camera, is lit brighter yellow.
3. **Add the pop.** `create_vfx {"recipe": "pickup_sparkle", "position": [-2, 0.8, 0]}` ([result](#create_vfx)) writes the controller, the two library shaders, a noise texture and `res://vfx/pickup_sparkle.tscn`, and places an instance that waits for `play()`.
4. **Watch it.** `capture_time_sequence {"target": "PickupSparkle", "times": [0, 0.1, 0.3, 0.6, 1.2], "camera": {"yaw": 0, "pitch": 10, "distance": 3}}` returns `particles_alive` 18, 18, 18, 18, 0. The frames: a white flash on the coin, then the flash bursting with stars, a yellow ring opening round the coin, stars drifting out and fading, and at 1.2 the coin alone.
5. **Play it from the game.** The coin's script calls `$PickupSparkle.play()` when it is collected, or spawns a copy: `add_child(preload("res://vfx/pickup_sparkle.tscn").instantiate())`, which plays, emits `finished` and frees itself.

### 2. Hit flash, dissolve and an explosion

1. **Hit flash.** `create_shader_from_template {"template": "hit_flash", "assign_to": "Enemy", "params": {"tint": "#3a6a8a"}}`; its note shows how to tween `flash` from 1 to 0 in code. `set_shader_param {"path": "Enemy", "param": "flash", "value": 1}` changes `flash` from 0 to 1, and a capture shows the enemy solid white; at 0 it is its blue-grey.
2. **Death by dissolve.** `create_shader_from_template {"template": "dissolve", "assign_to": "Enemy", "params": {"tint": "#3a6a8a", "progress": 0.55, "edge_color": "#ff6a20"}}` writes `dissolve.gdshader` and `dissolve_noise_texture.tres` and replaces the material: the capture shows the blue capsule eaten away in patches, every hole rimmed in glowing orange. In the game, animate `progress` from 0 to 1.
3. **The explosion.** `create_vfx {"recipe": "explosion", "position": [2, 0, 0], "params": {"scale": 0.7}}` places Flash, Fire, Smoke, Sparks, Shockwave, Scorch, Light and the AnimationPlayer under the controller; the built effect lasts 2.99 s.
4. **Make it magic.** `set_vfx_params {"path": "Explosion", "params": {"color": "#60a0ff"}, "dry_run": true}` lists six changes, then the same call without `dry_run` makes them:

   ```json
   {"path": "Explosion", "recipe": "explosion",
    "changed": [
      {"node": "Fire", "property": "process_material:color_ramp:gradient:colors",
       "old_value": ["Color(1, 0.93333334, 0.7529412, 0.84705883)", "Color(1, 0.6901961, 0.2509804, 0.78431374)", "Color(1, 0.3529412, 0.09411765, 0.627451)", "Color(0.1882353, 0.078431375, 0.047058824, 0)"],
       "value": ["Color(0.8156863, 0.8392157, 1, 0.84705883)", "Color(0.4392157, 0.5882353, 1, 0.78431374)", "Color(0.3254902, 0.7058824, 1, 0.627451)", "Color(0.08235294, 0.14901961, 0.1882353, 0)"]},
      {"node": "Flash", "property": "material_override:shader_parameter/tint", "old_value": "Color(1, 0.7529412, 0.4392157, 1)", "value": "Color(0.5813863, 0.7043664, 1, 1)"},
      {"node": "Light", "property": "light_color", "old_value": "Color(1, 0.627451, 0.3137255, 1)", "value": "Color(0.48771054, 0.6906167, 1, 1)"},
      {"node": "Shockwave", "property": "material_override:shader_parameter/tint", "old_value": "Color(1, 0.6901961, 0.3764706, 1)", "value": "Color(0.5345484, 0.6974915, 1, 1)"},
      {"node": "Smoke", "property": "process_material:color_ramp:gradient:colors", "...": "dark grey turned slightly blue"},
      {"node": "Sparks", "property": "process_material:color_ramp:gradient:colors", "...": "white stays white, the orange turns blue"}],
    "conflicts": [], "added": [], "removed": [],
    "params": {"scale": 0.7, "color": "#60a0ffff", "colors": ["#ff8a2aff", "#5a524cff"], "intensity": 1, "duration": 2.4, "amount": 1, "scorch": true},
    "dry_run": false, "file": "res://vfx/explosion.tscn",
    "notes": ["res://vfx/explosion.tscn was changed and saved, so every instance of it changed. The change is one step in that scene's own history: undo it there (it stays open in a tab) and save."],
    "scene": "res://vfx/explosion.tscn", "unsaved": false, "undo_action": "Set VFX params of Explosion", "saved": true}
   ```

   The scale set at creation stays: only colours changed.
5. **Watch it.** `capture_time_sequence {"target": "Explosion", "times": [0.05, 0.3, 0.8, 1.6], "camera": {"yaw": 0, "pitch": 12, "distance": 7}}`: `particles_alive` 53, 74, 88, 26; the frames show a blue-white flash lighting the ground, the fireball with falling sparks and a blue ring on the ground, then grey smoke thinning round the (dissolved) enemy.

### 3. A look for the whole scene

1. **Measure the plain game.** `play_scene`, `get_game_screenshot {"max_size": 640}` and `analyze_image` on it: luminance mean 0.5743 (median 0.5412, p5 0.3882, p95 0.7608), contrast 0.3725, saturation mean 0.1733 (p95 0.2275, measured over all pixels), average colour `#889786`, grid rows 0.70 to 0.72 (sky) over 0.51 to 0.55, no findings. A flat, grey-green midday.
2. **A preset.** `apply_look_preset {"preset": "golden_hour"}` (see [Lookdev](Lookdev.md#apply_look_preset)) changes the sky colours, ambient light (0.8), exposure (1.1), glow, fog, volumetric fog, SSAO and colour adjustments, and turns the sun low and orange (energy 1.1).
3. **Grade it.** `add_post_process {"effect": "color_grade", "params": {"contrast": 1.15, "saturation": 1.2, "temperature": 0.15}}`: layer 105, writes `res://vfx/post/color_grade.gdshader` and `res://vfx/post_process.gd`.
4. **Frame it.** `add_post_process {"effect": "vignette", "params": {"strength": 0.5}}` ([result](#add_post_process)): layer 107, drawn over the grade.
5. **Measure again** in the game: luminance mean 0.4542 (median 0.3647, p5 0.2627, p95 0.7569), contrast 0.4941, saturation mean 0.5788 (p95 0.7294), average colour `#a06c43`, no findings. The grid now runs from 0.63 to 0.74 at the top (corners lower, 0.628 and 0.643, from the vignette) down to 0.27 to 0.32 in the bottom row: a warm, darker, more contrasted evening with dark corners. The editor's 2D view is not covered, and `get_editor_errors` is empty.

## Limits

- Effects are judged by eye; the checks measure that pixels appear and go, not that an explosion looks good. Small effects (`hit_spark_2d`, `sparkle_2d`, `dust_motes`) are small by design; raise `scale` or `intensity` for a bigger or more distant view.
- `fire_trail` only trails when its node moves (its particles stay in world space where they were born); standing still it is a small upright flame with a wisp of smoke.
- Post effects on canvas layers show only in the running game (and `edge_outline`, a 3D quad, also in the editor's 3D view). They also draw over 2D game UI on lower layers (the default canvas, or a CanvasLayer below the stack's 100 to 109): put the UI's CanvasLayer above the stack, or the stack lower with `order`.
- `set_vfx_params` on an effect scene switches the editor to that scene and back, and saves it; its undo lives in that scene's history.
- Particle colours set by `color` follow the recipe's palette roles: a hand-made gradient on a particle system is reported as a conflict and kept.
- Rain splashes are a separate emitter on the plane of the node, not collisions: on uneven ground they appear at the node's height.
- `fog_bank` on Forward+ needs volumetric fog in the WorldEnvironment (`apply_look_preset` with `golden_hour` and some other looks turns it on).
