# M9b spec: shader templates and VFX recipes

The second group beyond parity. Purpose: a client should be able to give a scene convincing shaders and effects in one call each, from a library of proven building blocks, and then tune them. One new toolset, `vfx`, with six tools. It builds on the shader tools (`create_shader`, `assign_shader_material`, `set_shader_param`), the particle tools (`create_particles` and its presets) and `lookdev` (`validate_shader`, the capture tools). Read their code first and share it; a particle preset that exists is reused, not written again.

## 0. First: one thing left from M9a

`analyze_image` reports "colours are very saturated" for a nearly black image, because saturation of dark pixels is meaningless. Measure saturation only over pixels bright enough to have a colour (state the cut-off), report the share of pixels measured, and add a test.

## 1. Things to find out first

Write the answers in the report.

1. **What works on which renderer.** For each template and recipe: Forward+, Mobile, Compatibility. Screen and depth texture reads, `hint_screen_texture` with mipmaps, `hint_depth_texture` and `hint_normal_roughness_texture` availability, refraction, `next_pass` outlines against inverted-hull, sub-emitters, particle trails, collision, attractors, `Decal`, `FogVolume`, `CompositorEffect`. A template that cannot work on the project's renderer is refused or falls back, and the result says which.
2. **Full-screen post-processing.** `CanvasLayer` + `ColorRect` with a `canvas_item` shader reading the screen, a full-screen quad in 3D reading depth, and `CompositorEffect` (4.3+): what each can do, cost, and which the tool uses per effect. How the effect behaves in the editor view (it must not cover the 2D editor: `CanvasLayer` visibility in the editor, or made at run time).
3. **Self-contained effect scenes.** A one-shot effect as its own scene with a root controller: start on ready or on `play()`, total lifetime from its emitters, `finished` signal, freeing itself, restart; how lights and shader parameters are animated over the life (an `AnimationPlayer` in the scene against a script with tweens) and which keeps the scene editable and the capture tools working (`capture_time_sequence` must be able to scrub it).
4. **Textures without asset files.** Noise (`NoiseTexture2D`, seamless, as normal map), gradients, `CurveTexture`, and what the library needs that these cannot give. The library ships no image files unless one is really needed; if so, it is generated at install time by code.

## 2. Tools

### `list_shader_templates`
Input: `category?` (`surface`, `stylized`, `fx`, `water`, `canvas_2d`, `post`), `for?` (`"3d"` | `"2d"` | `"post"`), `query?`.
Result: `{"templates": [{"name", "title", "category", "shader_type", "description", "params": [{"name", "type", "default", "range"?, "description"}], "needs": [<e.g. screen texture, depth texture, a noise texture (made for you)>], "renderers": {"forward_plus", "mobile", "compatibility"}, "works_with": [<node kinds>]}], "total"}`. Works with no editor connected.

### `create_shader_from_template`
Input: `template`, `path?` (where the `.gdshader` is saved; default `res://shaders/<template>.gdshader`), `params?` (initial values, value encoding), `material_path?` (also save a `ShaderMaterial` `.tres`), `assign_to?` (a node, with `surface?` and `slot?`: `"override"` (default) | `"overlay"` | `"next_pass"`), `overwrite?`.
Result: the edit fields plus `{"template", "shader": path, "material"?, "assigned"?: {node, slot}, "params": {<name: value>}, "created": [<files, including generated textures>], "renderer", "fallback"?: <what was changed for this renderer>, "notes"}`. The written shader is plain, commented, editable source: no dependency on this addon at run time. One undo step for the scene part.

The library, at least: **surface** `triplanar`, `detail_blend`, `emissive_pulse`, `vertex_wind` (foliage sway); **stylized** `toon` (banded light, rim, specular), `outline` (inverted hull as `next_pass`), `fresnel_rim`, `matcap`; **fx** `dissolve` (noise threshold with a glowing edge), `hologram`, `force_field` (fresnel, depth intersection, scrolling pattern), `energy_scroll`, `hit_flash`, `distortion` (heat haze / refraction), `soft_particle_additive`; **water** `water_stylized` (depth colour, foam at intersections, waves), `water_simple` (no depth read; for Compatibility); **canvas_2d** `outline_2d`, `flash_2d`, `dissolve_2d`, `wave_2d`, `shine_2d`, `palette_swap_2d`, `shadow_2d`; **post**: see `add_post_process`.

### `add_post_process`
Input: `effect`: `vignette` | `chromatic_aberration` | `film_grain` | `pixelate` | `color_grade` (lift/gamma/gain, saturation, tint) | `crt` | `blur` | `edge_outline` (depth and normal based, 3D) | `underwater`, `params?`, `name?`, `parent?`, `order?` (layer), `enabled?`, `replace?`.
Result: the edit fields plus `{"effect", "path", "method": "canvas_layer" | "screen_quad" | "compositor", "shader", "params", "stack": [<post effects now in the scene, in order>], "notes"}`. Several effects stack in a defined order under one `PostProcess` node. Does not hide the editor's 2D view.

### `list_vfx_recipes`
Input: `category?` (`impact`, `fire`, `magic`, `weather`, `ambient`, `ui_2d`), `for?` (`"3d"` | `"2d"`), `query?`.
Result: `{"recipes": [{"name", "title", "category", "dimension", "description", "one_shot", "duration", "parts": [<emitters, lights, meshes and shaders it is made of>], "params": [...], "renderers"}], "total"}`. Works with no editor connected.

### `create_vfx`
Input: `recipe`, `name?`, `parent?`, `position?`, `params?` (`scale`, `color` / `colors`, `intensity`, `duration`, `amount`, plus the recipe's own), `as_scene?` (default true: saved as `res://vfx/<name>.tscn` and instanced; false: nodes added in place), `scene_path?`, `autoplay?`, `overwrite?`.
Result: the edit fields plus `{"recipe", "path", "scene"?, "nodes": [{"path", "type", "role"}], "created": [<files>], "params", "duration", "one_shot", "play": <how to trigger it from code, one line>, "renderer", "fallback"?, "notes"}`. One undo step.

The library, at least: **impact** `explosion` (flash light, fire burst, smoke, sparks, shockwave ring mesh with a shader, optional ground scorch decal), `hit_spark`, `muzzle_flash`, `dust_puff`, `shockwave`; **fire** `campfire` (flames, embers, smoke, flickering light), `torch`, `fire_trail`; **magic** `aura`, `portal` (ring mesh with a swirling shader, particles pulled inwards), `heal`, `pickup_sparkle`, `energy_orb`, `lightning_flash`; **weather** `rain` (with splashes), `snow`, `fog_bank`; **ambient** `dust_motes`, `fireflies`, `falling_leaves`, `god_rays` (fake, mesh-based); **ui_2d / 2D** `hit_spark_2d`, `explosion_2d`, `dust_2d`, `sparkle_2d`, `rain_2d`, `snow_2d`, `confetti_2d`.
Every recipe is several layers that read as one effect: at least a core, a secondary element and, where it fits, a light. A one-shot recipe has a controller with `play()`, a `finished` signal and `auto_free`.

### `set_vfx_params`
Input: `path` (an effect made by `create_vfx`), `params` (as above), `dry_run?`.
Result: the edit fields plus `{"path", "recipe", "changed": [{"node", "property", "old_value", "value"}], "params"}`. Rescales, recolours and retimes every layer together (emitter amounts, speeds, sizes, light energy and range, shader colours), so an effect is tuned as a whole. An effect whose nodes were edited by hand keeps those edits where they do not conflict; a conflict is reported.

## 3. Rules

- Everything written into the project is ordinary Godot content with no run-time dependency on the addon: shaders, materials, scenes, and a small controller script copied to `res://vfx/` (as `add_virtual_joystick` does with its template).
- Shader sources and recipes live in the addon as data (`.gdshader` files and recipe definitions), one file per template, so adding one is adding a file. The server reads the catalogue from them; there is one list, not one in TypeScript and one in GDScript.
- Every template declares its parameters once; names follow one convention across the library (`tint`, `intensity`, `speed`, `scale`, `edge_color`, `edge_width`, ...).
- A parameter not in the template is refused with the list of valid ones.

## 4. Tests

- Headless: every shader template compiles (through `validate_shader`'s code, on the dummy renderer) with default parameters and with every parameter set; catalogue and files agree; `create_shader_from_template` (files, material, each assign slot, one undo step, undo/redo, save and reload in a fresh editor, overwrite refusal, unknown parameter); every recipe builds headless, saves, reloads in a fresh editor with the same node dump, and its controller script passes the lint; `set_vfx_params` (scale ×2 doubles sizes and ranges, colour reaches every layer, dry run changes nothing, one undo step); renderer fallbacks under Mobile and Compatibility; `add_post_process` (stack order, replace, undo).
- Windowed (`server/test/windowed/`, serial): for **every** shader template a mesh or sprite with it is captured and differs from the same capture with a plain material, with a template-specific pixel check where one is cheap (dissolve at 0 and 1, hit_flash at 1 is the flash colour, outline adds pixels outside the silhouette, pixelate makes blocks, vignette darkens corners, palette swap). For **every** recipe a time sequence shows pixels where the effect is, more at mid-life than at time 0 for one-shots and none after the end; a one-shot run in the game emits `finished` and frees itself. No engine errors or shader compile errors in the log during any of it.
- Tests make no sound and never move the real pointer.

## 5. Docs

`docs/wiki/VFX.md`: the catalogue (every template and recipe with its parameters and a one-line use), and three worked examples with real outputs: "make a pickup feel good" (pickup_sparkle + shine), "an enemy dies" (hit_flash → dissolve → explosion), "grade the game" (look preset + vignette + colour grade, with `analyze_image` before and after). `Home.md`, `README.md`, `docs/TOOLS.md` (6 tools `stable`, under "Beyond parity").
