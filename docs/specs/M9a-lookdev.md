# M9a spec: look-dev review tools

The first group beyond parity. Its purpose: let a client *see and measure* how a scene looks, so lighting, materials, shaders and effects can be improved in a loop instead of blind. One new toolset, `lookdev`, with eight tools. Existing tools it builds on: `get_editor_screenshot`, `get_game_screenshot`, `compare_screenshots`, `capture_frames`, `record_frames`, `setup_lighting`, `setup_environment`, `set_editor_camera`, `focus_node`, the shader and particle tools. Do not duplicate them: read their code first and share it.

## 0. First: two test problems seen under load

1. `test/integration/input-sequence.test.ts` > "no stuck inputs": in one of four full runs all five tests failed because the game did not answer `execute_game_script` within 15 s (then `simulate_key` within 10 s). The file passes alone.
2. `test/windowed/input-windowed.test.ts`: one test fails in about one full run out of two (a different test each time; once the real pointer check, once "a sequence's screenshot steps come back as images"). The file passes alone.
Find the cause of each (a game left running by an earlier test in the file, a paused debugger, a game window behind another, worker contention, the real mouse being used) with evidence, and fix what is ours. Where the cause is the person using the machine, make the test say so in its failure message instead of failing as if the product were wrong. Do not weaken what the tests check.

## 1. Things to find out first

Write the answers in the report.

1. **Rendering what the game renders, from the editor.** How close the editor 3D viewport is to the game (environment, tonemap, glow, post effects, preview sun/environment toggles, gizmos, grid, selection outline), how to hide editor-only overlays for a capture and put them back, and whether a capture can be made at a chosen size without resizing the user's window (a `SubViewport` sharing the edited scene's `World3D`, with its own `Camera3D`). Headless editors do not draw: say what each tool does there (error `not_drawing`, as the existing screenshot tools do).
2. **Time in the editor.** How to advance particles and animations in the edited scene to a known time for a capture (`GPUParticles3D.restart`, `preprocess`, `speed_scale`, `AnimationPlayer.seek`, the editor's own particle preview), and whether it leaves the scene changed. Captures must leave the scene, its undo history and its unsaved state exactly as they were.
3. **Shader errors.** How to get compile errors of a `.gdshader` or `ShaderMaterial` without the editor's shader panel: what the engine reports and where (the log, `RenderingServer`, `Shader.get_shader_uniform_list` after a failed compile), whether it needs a drawing device, how `#include` and line numbers map, and what the existing shader tools already return.
4. **Measuring an image.** Which measurements are cheap and useful to a client judging a render: luminance histogram, share of clipped black and white pixels, average and dominant colours, contrast (percentile range), saturation, a per-region grid of mean luminance (to find flat or blown-out areas), sharpness/noise estimate. Linear against display values: say which the numbers are in.

## 2. Tools

Every capture tool returns image content blocks plus the structured result, takes `save_path?` (res:// or absolute; PNG), and `max_size?` (longest side, default 1024) to keep results small. A capture never changes the scene, the selection, the editor camera or the undo history; a test proves it.

### `capture_view_set`
Input: `target?` (a node to frame; default the whole scene's visible bounds), `views?` (default `["front", "right", "top", "three_quarter"]`; also `back`, `left`, `bottom`, `three_quarter_back`, or `{yaw, pitch, distance?}`), `size?` (default [512, 512] each), `layout?`: `"sheet"` (one labelled contact sheet, default) | `"separate"`, `orthogonal?`, `overlays?` (default false: no gizmos, grid or selection), `environment?`: `"scene"` (default) | `"neutral"` (a plain studio look, for judging a model's material without the level's light).
Result: `{"views": [{"name", "yaw", "pitch", "distance"}], "bounds", "layout", "image_size", "saved"?}`.

### `capture_turntable`
Input: `target?`, `frames` (default 8, at most 36), `pitch?` (default 20), `distance?`, `size?`, `layout?`: `"sheet"` | `"separate"`, `rotate`: `"camera"` (default) | `"light"` (the camera stays; the key light or the sky turns: shows how a surface answers light), `environment?`.
Result: as above, with the angle of each frame.

### `capture_time_sequence`
Input: `target?` (a particle system, an `AnimationPlayer`, or a node holding them; default every one in the scene), `times` (seconds, e.g. `[0, 0.1, 0.25, 0.5, 1, 2]`) or `duration` and `frames`, `animation?`, `camera?`: the editor view (default) or a view as in `capture_view_set`, `size?`, `layout?`, `game?` (true: capture from the running game at those times after a restart of the effect, through the existing frame capture).
Result: `{"frames": [{"time", "particles_alive"?}], "layout", "saved"?}`. For judging an effect's shape over its life in one image.

### `capture_comparison`
Input: `before` and `after`: each an image path, or `"capture"` with `{"view"?}`; or the two-call form `{"mark": "<name>"}` (stores the current view as the before image) and later `{"against": "<name>"}`. `mode?`: `"side_by_side"` (default) | `"diff"` | `"split"` | `"all"`.
Result: the composed image, `{"changed_fraction", "mean_delta", "max_delta", "regions": [<where it changed most, as a grid>]}`. Shares the image code of `compare_screenshots`.

### `analyze_image`
Input: `image?` (a path) or `source?`: `"editor"` | `"game"` (take a capture now), `grid?` (default [4, 4]), `region?`.
Result: `{"size", "luminance": {"mean", "median", "p5", "p95", "histogram": [16 bins]}, "clipped": {"black", "white"}, "contrast", "saturation": {"mean", "p95"}, "average_color", "dominant_colors": [{"color", "share"}], "grid": [[<mean luminance per cell>]], "findings": [{"what", "where"?, "suggestion"}]}`. Findings are plain observations with a threshold each (for example more than 2% clipped white: lower the light energy or the exposure, or enable a filmic tonemap; p95−p5 under 0.25: the image is flat; mean under 0.12: too dark to read), never a verdict on taste.

### `validate_shader`
Input: `path?` (a `.gdshader`/`.gdshaderinc` or a material resource) or `code` with `type?`, or `node` and `surface?` (the shader a node uses).
Result: `{"valid", "errors": [{"line", "column"?, "message", "file", "include_chain"?, "source_line"}], "warnings": [...], "shader_type", "render_modes", "uniforms": [{"name", "type", "hint"?, "default"?, "group"?}], "varyings", "functions", "includes", "uses": {"screen_texture", "depth_texture", "normal_roughness", "time", "discard"}, "notes": [<e.g. reads the screen texture: drawn in the transparent pass>]}`. Nothing is saved or assigned. If the answer needs a drawing device and there is none, the static part is returned with `"compiled": false` and the reason.

### `setup_light_rig`
Input: `rig`: `"three_point"` | `"studio_soft"` | `"outdoor_sun"` | `"dramatic_rim"` | `"night_moon"`, `target?` (a node to light; default the scene's bounds), `parent?`, `name?` (default `LightRig`), `intensity?`, `key_color?`, `shadows?`, `replace?` (true: replaces an earlier rig of that name).
Result: the edit fields plus `{"rig", "lights": [{"path", "type", "role": "key" | "fill" | "rim" | "sun" | "bounce", "energy", "color"}], "notes"}`. One undo step. Lights are placed from the target's bounds, so the rig fits a small prop and a large room. Built on `setup_lighting`'s code.

### `apply_look_preset`
Input: `preset`: `"filmic_day"` | `"golden_hour"` | `"overcast"` | `"night"` | `"stylized_bright"` | `"moody_interior"` | `"neutral_studio"`, `strength?` (0 to 1), `features?`: which parts to apply (`tonemap`, `glow`, `ssao`, `ssil`, `sdfgi`, `fog`, `volumetric_fog`, `adjustments`, `sky`, `sun`), `renderer_check?` (default true).
Result: the edit fields plus `{"preset", "applied": {<each setting with old and new value>}, "skipped": [{"feature", "reason"}]}`. One undo step, on the scene's `WorldEnvironment` (made if missing) and, for `sun`, its `DirectionalLight3D`. A feature the project's renderer does not support (SDFGI, SSIL, volumetric fog outside Forward+) is skipped and named, not set silently. Built on `setup_environment`'s code; if that tool already has presets, extend them instead of adding a second list.

## 3. Tests

- Headless: every tool's input checks and errors; `validate_shader` on good and bad shaders (spatial, canvas_item, particles, sky, fog; an `#include` with the error in the included file; a material path; inline code), `analyze_image` on generated images with known answers (all black, all white, a gradient, two flat colours, a clipped highlight), `setup_light_rig` and `apply_look_preset` (values, one undo step each, undo and redo, saved and reloaded in a fresh editor, renderer skip list under Compatibility and Mobile), `capture_comparison` with image paths.
- Windowed (in `server/test/windowed/`, serial): the capture tools on a fixture scene with a coloured mesh and a light: the sheet has the expected size and cell count, each view differs from the others, the front and back views of a two-coloured cube show the right colours, `rotate: "light"` changes luminance across frames, a time sequence of a particle burst shows more lit pixels mid-life than at time 0, overlays are absent, and after every capture the scene dump, unsaved state, selection, editor camera and undo history are unchanged.
- A lighting loop test: a dark scene → `analyze_image` reports "too dark" → `setup_light_rig` → `analyze_image` no longer does.
- Tests make no sound and never move the real pointer.

## 4. Docs

`docs/wiki/Lookdev.md` with a worked example ("light and grade a prop": view set → analyze → rig → look preset → comparison), `Home.md`, `README.md`, `docs/TOOLS.md` (a new "Beyond parity" section; 8 tools `stable`).
