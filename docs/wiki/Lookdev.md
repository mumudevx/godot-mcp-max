# Lookdev

Look development: see a 3D asset or effect the way the game draws it, measure the picture, and change its lighting and look in one step each. All eight tools are in the `lookdev` toolset and need Godot 4.5 or newer.

| Tool | Status | Purpose |
|---|---|---|
| [`capture_view_set`](#capture_view_set) | stable | Renders a node from several views (front, right, top, three-quarter, ... or any yaw and pitch) as one labelled sheet or separate images. |
| [`capture_turntable`](#capture_turntable) | stable | Frames evenly spaced around a node, turning the camera or the light. |
| [`capture_time_sequence`](#capture_time_sequence) | stable | Particles and animations at chosen times after a restart, as a sheet. |
| [`capture_comparison`](#capture_comparison) | stable | Before and after, side by side, as a difference, split or all three, with numbers. |
| [`analyze_image`](#analyze_image) | stable | Luminance, clipping, contrast, colour, a brightness grid and plain findings for an image or a capture. |
| [`validate_shader`](#validate_shader) | stable | Compiles a shader without the shader editor and describes it: errors with lines, uniforms, varyings, functions, includes, built-ins used. |
| [`setup_light_rig`](#setup_light_rig) | stable | A ready-made light rig placed and scaled around a node; one undo step. |
| [`apply_look_preset`](#apply_look_preset) | stable | A look (environment and sun) from seven presets, at a strength, with features the renderer cannot draw skipped and named; one undo step. |

The capture tools need a windowed editor (a headless one draws nothing: they fail with `headless_editor`); `analyze_image` on an image file, `capture_comparison` of two files, `validate_shader`, `setup_light_rig` and `apply_look_preset` also work headless.

All examples below are real results from a windowed Godot 4.7.2 editor on a small scene, `res://props/vase.tscn`: a clay-coloured cylinder (`Model/Body`) with a brass sphere on top (`Model/Lid`), on a floor plane, under a nearly black `WorldEnvironment` and no light. The [worked example](#worked-example) builds its look step by step.

## How captures render

A capture never uses the editor's own view. It renders off screen in a `SubViewport` with a camera of its own, at the size asked for, independent of the editor window's size:

- **What the game draws.** With `environment: "scene"` (the default) the viewport shares the edited scene's `World3D`, so it shows the scene's meshes, lights, environment, particles and shaders as they are, unsaved changes included. What the editor adds to its view and the game does not have is left out:
  - The **grid, gizmos, selection outline, light and camera icons** live on the editor's own visual layers; the capture camera sees layers 1 to 20 only. `overlays: true` (in `capture_view_set`) adds them back.
  - The **preview sun and preview sky** the editor lights a scene with while it has no `DirectionalLight3D` or `WorldEnvironment` are not part of the game: the preview sun is hidden while a capture draws and shown again right after, and instead of the preview sky the capture uses the project's default environment (`rendering/environment/defaults/default_environment`) or, when there is none, an empty `Environment`, which draws what a game without an environment draws. A capture of a scene without its own light and environment was compared with a screenshot of the running game pixel by pixel: the same colours. Results say in `notes` when the preview sun or sky was left out.
- **A neutral studio.** `environment: "neutral"` renders a copy of the target alone in a world of its own: grey background and ambient light, filmic tonemapping, and a key, fill and rim light that keep their place relative to the camera. The copy has no lights, cameras or `WorldEnvironment`; the scene is not touched. Use it to judge an asset apart from the scene's lighting.
- **Framing.** Each view is framed to the bounds of the target's visible geometry (meshes, CSG, sprites and other geometry; not lights, not particles), with a 40° field of view and a small margin. A target with no geometry but particle emitters (an effect made only of particles) is framed to the emitters instead: each emission shape grown by how far a particle travels at its fastest starting speed in its lifetime, plus half its draw size, and kept inside the visibility AABB (the box the engine culls the particles with, often far larger than the effect looks, which was used before). `bounds.source` says which: `"geometry"`, `"emitters"` or `"none"`, and a capture framed to emitters says so in `notes`. A view's `distance` overrides the framing.
- **Settling.** Effects that build up over several frames (TAA, volumetric fog with temporal reprojection, SDFGI) get 8 or 24 frames before the frame that is kept; a single frame of a scene with volumetric fog was visibly lighter than the frames after it. Other captures draw one frame (about 100 ms each).
- **Moved things.** Transform changes reach the renderer once per frame; every capture waits one frame after placing its camera (and turning a light), so it never shows the previous placement.
- **Nothing changes.** The scene, its undo history, its unsaved state, the selection and the editor's view camera are as they were after every capture (the windowed tests check all five after each call). What a capture changes for its frames is put back: the preview sun, a light or sky turned for a turntable (restored to its exact transform), and particle and animation state (see [`capture_time_sequence`](#capture_time_sequence)). Nothing is added to the scene: the viewport hangs off the editor's own interface.
- **Files.** Images are PNG. Each call returns its images as image content (at most 5 MB per image and 8 MB per call; images over that are listed in `images_omitted` with their paths) and keeps them in `.godot/mcp_max/lookdev/` (the newest 60 files are kept), or at `save_path`: a `res://` path, or an absolute path ending in `.png` outside the project. With `layout: "separate"` each image gets the label as a suffix (`views.png` becomes `views_front.png`, `views_back.png`, ...). `max_size` (default 1024) caps the longest side of each returned image.
- **Labels.** Sheets are labelled in each cell (view name, angle or time) in a small built-in pixel font.

## Common inputs

| Name | Type | Default | Description |
|---|---|---|---|
| `target` | node path | the scene root | The 3D node to frame, relative to the scene root. |
| `size` | `[width, height]` | `[512, 512]` | Size of each rendered image, 16 to 2048 each. |
| `layout` | `sheet` \| `separate` | `sheet` | One labelled contact sheet (2 columns up to 4 images, 3 up to 9, 4 above) or one image per view. |
| `environment` | `scene` \| `neutral` | `scene` | The scene as the game draws it, or the target alone in a grey studio. |
| `save_path` | string | none | Where to keep the PNG (see Files above). |
| `max_size` | integer | 1024 | Longest side of each returned image, 16 to 4096. |

A view is a name or `{yaw, pitch, distance?, name?}`. Yaw is degrees around the target: 0 looks at its front (the +Z side), 90 at its right (+X), 180 at its back. Pitch is degrees above it (90 straight down, −90 from below).

| Name | Yaw, pitch |
|---|---|
| `front` | 0, 0 |
| `right` | 90, 0 |
| `back` | 180, 0 |
| `left` | −90, 0 |
| `top` | 0, 90 |
| `bottom` | 0, −90 |
| `three_quarter` | 45, 30 |
| `three_quarter_back` | −135, 30 |

## `capture_view_set`

Renders the target from several views. Default views: `front`, `right`, `top`, `three_quarter`; up to 16. `orthogonal: true` uses an orthogonal camera sized to the bounds. `overlays: true` keeps the editor's grid and gizmos (with `environment: "scene"` only).

### Example

```json
{"target": "Model", "size": [320, 320]}
```

```json
{
  "views": [
    {"name": "front", "yaw": 0, "pitch": 0, "distance": 3.228},
    {"name": "right", "yaw": 90, "pitch": 0, "distance": 3.228},
    {"name": "top", "yaw": 0, "pitch": 90, "distance": 3.228},
    {"name": "three_quarter", "yaw": 45, "pitch": 30, "distance": 3.228}
  ],
  "bounds": {"center": [0, 0.8, 0], "size": [0.9, 1.6, 0.9], "radius": 1.0223, "found": true},
  "target": "Model",
  "environment": "scene",
  "orthogonal": false,
  "notes": ["The editor's preview sun was left out, as the running game does not have it; the scene has no light of its own, so only its environment lights it."],
  "layout": {"kind": "sheet", "count": 4, "columns": 2, "rows": 2, "cell_size": [320, 320], "gap": 4, "scale": 1},
  "image_size": [644, 644],
  "images": [{"path": "res://.godot/mcp_max/lookdev/views_1797038154448_001.png", "width": 644, "height": 644, "label": "sheet"}]
}
```

The image: four labelled cells, the vase nearly black on a nearly black background in each, which is what the game shows with no light (the editor's own view, lit by its preview sun, looks bright). `bounds` values are rounded here.

### Result

`{views: [{name, yaw, pitch, distance}], bounds: {center, size, radius, found, source}, target, environment, orthogonal, layout: {kind, count, columns?, rows?, cell_size?, gap?, scale?}, image_size, images: [{path, width, height, label}], saved?, notes, images_omitted?}` plus the images. `found: false` means the target has no visible geometry; the views are then framed around its position with a radius of 1 m.

## `capture_turntable`

Frames evenly spaced around the target. `frames` 1 to 36 (default 8), `pitch` −89 to 89 (default 20), `distance` (default: fit the bounds).

- `rotate: "camera"` (default): the camera goes round the target at `pitch`; frame *i* is at yaw 360 × *i* / `frames`.
- `rotate: "light"`: the camera stays at the front and the light turns round the target's vertical axis, to see how a surface takes light from every side. With `environment: "scene"` the light is the scene's first visible `DirectionalLight3D`, else its first visible light, else the sky of its `WorldEnvironment` (`sky_rotation`); `turned` names it. With `environment: "neutral"` the studio's key light turns. A scene with none of these is refused with `invalid_params`. The light is put back to its exact transform afterwards.

### Example

After the [worked example](#worked-example) lit the vase:

```json
{"target": "Model", "frames": 4, "rotate": "light", "size": [240, 240]}
```

```json
{
  "views": [
    {"name": "0 deg", "angle": 0, "yaw": 0, "pitch": 20, "distance": 3.228},
    {"name": "90 deg", "angle": 90, "yaw": 0, "pitch": 20, "distance": 3.228},
    {"name": "180 deg", "angle": 180, "yaw": 0, "pitch": 20, "distance": 3.228},
    {"name": "270 deg", "angle": 270, "yaw": 0, "pitch": 20, "distance": 3.228}
  ],
  "rotate": "light",
  "turned": {"kind": "light", "path": "Lighting/Sun"},
  "target": "Model",
  "environment": "scene",
  "notes": [],
  "layout": {"kind": "sheet", "count": 4, "columns": 2, "rows": 2, "cell_size": [240, 240], "gap": 4, "scale": 1},
  "image_size": [484, 484],
  "images": [{"path": "res://.godot/mcp_max/lookdev/turntable_1797038154750_006.png", "width": 484, "height": 484, "label": "sheet"}]
}
```

The image: the same front view four times, the sun's shadow of the vase falling to a different side of the floor in each cell and the brass highlight moving across the lid.

### Result

`{views: [{name, angle, yaw, pitch, distance}], rotate, turned?: {kind: "light", path} | {kind: "sky"} | {kind: "studio_key_light"}, bounds, target, environment, layout, image_size, images, saved?, notes}` plus the images.

## `capture_time_sequence`

Renders the particle systems (GPU and CPU, 3D) and AnimationPlayers at and under `target` (inside instanced scenes too, such as the effect scenes of [`create_vfx`](VFX.md#create_vfx)) at chosen times after a restart, as one labelled sheet: a burst at 0, 0.1, 0.25, 0.5 and 1 s shows how it opens, peaks and fades.

- **Times.** `times` lists seconds (up to 36, each 0 to 60), or `duration` and `frames` (2 to 36) spread them evenly from 0. Without either: 6 frames over the effects' own length (the longest particle lifetime plus emission time, or the animation's length), at least 0.5 s and at most 10 s.
- **Particles** are simulated to each time: the tool sets `speed_scale` 0, restarts the system with its own seed, and asks the engine to process exactly that time (`request_particles_process`), so a frame shows the effect *t* seconds after it started, the same on every call. `particles_alive` is an estimate from `amount`, `amount_ratio`, `lifetime`, `explosiveness`, `one_shot` and `preprocess`, not a count read from the GPU.
- **Animations** are seeked (`seek(t, true)`) on `animation` (default: the player's assigned or autoplay animation; a wrong name is `not_found` with the names there are).
- **Camera.** `camera: "editor"` (default) uses the editor's current view: position, angle and field of view. A view (name or `{yaw, pitch, distance?}`) is framed to the target instead.
- **Put back.** After the last frame every particle system gets its `emitting`, `speed_scale` and the rest back (a system that was emitting restarts), and every player its animation, position, playing state and the values its tracks had set. The scene's stored properties are as they were and nothing is in the undo history.
- **The running game.** `game: true` captures the running game instead: the game restarts the effects under `target` (a node path of the game; default its current scene) and grabs its own frames at the times, in real time; `actual_time` says when each frame was drawn, and timing depends on the game's frame rate. Needs a windowed game, like [`get_game_screenshot`](Runtime.md#get_game_screenshot); `camera` is not used.

### Example

The vase scene with a `sparks` particle system from [`create_particles`](Visual.md#create_particles) added at the root:

```json
{"target": "Sparks", "times": [0, 0.2, 0.5, 1.0], "camera": {"yaw": 45, "pitch": 25, "distance": 9}, "size": [240, 240]}
```

```json
{
  "frames": [
    {"time": 0, "particles_alive": 1},
    {"time": 0.2, "particles_alive": 15},
    {"time": 0.5, "particles_alive": 38},
    {"time": 1, "particles_alive": 40}
  ],
  "targets": [{"path": "Sparks", "kind": "GPUParticles3D"}],
  "camera": {"kind": "view", "name": "yaw 45 pitch 25", "yaw": 45, "pitch": 25, "distance": 9},
  "source": "editor",
  "notes": [],
  "layout": {"kind": "sheet", "count": 4, "columns": 2, "rows": 2, "cell_size": [240, 240], "gap": 4, "scale": 1},
  "image_size": [484, 484],
  "images": [{"path": "res://.godot/mcp_max/lookdev/time_1797038304075_008.png", "width": 484, "height": 484, "label": "sheet"}]
}
```

The image: four cells labelled `T 0.0S` to `T 1.0S`; no sparks at 0, a few bright dots above the lid at 0.2 s, a spray around the vase at 0.5 s, and sparks spread wide and falling at 1 s.

### Result

`{frames: [{time, particles_alive?, actual_time? (game)}], targets: [{path, kind, animation?, note?}], camera: {kind: "editor", position, rotation_degrees, fov} | {kind: "view", name, yaw, pitch, distance} | {kind: "game"}, framing? ("geometry" or "emitters", when a view framed the target), source: "editor" | "game", game_folder? (game), layout, image_size, images, saved?, notes}` plus the images. A target with no particles or AnimationPlayers under it is `invalid_params`; 2D particles are listed with a note (a 3D capture does not draw them).

## `capture_comparison`

Compares a before and an after image and returns them composed, with numbers. Three forms:

- **Two images.** `before` and `after`, each an image path (`res://` or a file in `.godot/mcp_max/`, PNG, JPG or WebP), `"capture"` (the editor's current view, rendered as the game draws it), or `{"capture": {view?, target?, size?, environment?}}`.
- **Mark, then compare.** `{"mark": "name"}` renders the editor's view (or `capture`'s view) now and stores it with its camera and settings under `.godot/mcp_max/lookdev/marks/`. After the change, `{"against": "name"}` renders again **with the same camera and settings**, even when the editor's view has moved since, and compares. A mark stays until it is made again; marks are per project.

`mode`: `side_by_side` (default; before and after, labelled), `diff` (the after image dimmed to grey with changed pixels in red), `split` (left half before, right half after, with a white line), `all` (before, after and diff). A pixel counts as changed when one of its channels differs by more than `tolerance` (0 to 255, default 8); `grid` (default 4) splits the image into regions. An after image of another size is scaled to the before image's size (`same_size: false`). This is the pixel comparison of [`compare_screenshots`](Editor.md#compare_screenshots).

### Example

The mark from the [worked example](#worked-example), taken before the vase was lit, against a capture after the light rig and look preset:

```json
{"against": "before_rig", "mode": "all"}
```

```json
{
  "mode": "all",
  "before": {"source": "mark", "path": "res://.godot/mcp_max/lookdev/marks/before_rig.png", "width": 320, "height": 320, "mark": "before_rig"},
  "after": {"source": "capture", "path": "res://.godot/mcp_max/lookdev/capture_1797038154629_004.png", "width": 320, "height": 320},
  "width": 320,
  "height": 320,
  "same_size": true,
  "changed_fraction": 1,
  "mean_delta": 213.5107,
  "max_delta": 255,
  "bounding_box": {"x": 0, "y": 0, "width": 320, "height": 320},
  "regions": [{"row": 0, "column": 0, "changed_ratio": 1}, "... 16 regions, all 1"],
  "identical": false,
  "images": [{"path": "res://.godot/mcp_max/lookdev/comparison_all_1797038154659_005.png", "width": 968, "height": 320, "label": "all"}],
  "mark": "before_rig"
}
```

The image: three labelled panels; BEFORE the dark vase on black, AFTER the lit vase under a warm sky with a brass highlight and a soft shadow on the floor, DIFF entirely red (every pixel changed).

### Result

`{mode, before: {source, path, width, height, mark?}, after: {...}, width, height, same_size, changed_fraction, mean_delta, max_delta (channel values 0 to 255), bounding_box: {x, y, width, height} | null, regions: [{row, column, changed_ratio}], identical, images: [{path, width, height, label}], mark?, saved?}` plus the composed image. With `mark`: `{mark, path, width, height, camera: {position, rotation_degrees, fov}}` plus the stored image. `against` a mark that does not exist is `not_found` with the marks there are.

## `analyze_image`

Measures an image and names what stands out. The image is `image` (a path, as for `capture_comparison`), or `source: "editor"` (default; renders the editor's view as the game draws it, or `capture`'s view; needs a windowed editor) or `source: "game"` (a screenshot of the running game). `region` measures a rectangle only; `grid` (default `[4, 4]`, rows and columns) sets the brightness grid.

**What the numbers mean.** All values are display values: the stored, sRGB-encoded channel values scaled to 0 to 1, after tonemapping, as a person sees them on screen. They are not linear light. Luminance is the Rec. 709 luma of those values (0.2126 R′ + 0.7152 G′ + 0.0722 B′).

| Field | Meaning |
|---|---|
| `luminance` | `mean`, `median`, `p5`, `p95` (5th and 95th percentile) and `histogram` (16 bins, shares of the pixels). |
| `clipped` | Shares of pixels clipped `black` (every channel at most 2 of 255) and `white` (every channel at least 253). |
| `contrast` | `p95 − p5` of luminance. |
| `saturation` | `mean` and `p95` of HSV saturation, measured only over pixels whose brightest channel is at least `min_value` (26 of 255, about 0.1): a nearly black pixel has no meaningful colour. `measured` is the share of pixels that were bright enough. |
| `average_color`, `dominant_colors` | The mean colour, and up to five colours by share (pixels grouped by 16 levels per channel, each reported as the mean of its pixels). |
| `grid` | Mean luminance per cell, rows top to bottom. |
| `sharpness` | Mean absolute Laplacian of luminance. |
| `noise` | Estimated standard deviation of noise (Immerkær's method); fine texture counts too. |

**Findings** are observations with the value and the threshold that triggered them, and a suggestion; never a verdict on taste:

| Finding | Threshold |
|---|---|
| clipped white | more than 2% of the pixels |
| clipped black | more than 5% |
| too dark | mean luminance under 0.12 |
| very bright | mean luminance above 0.85 |
| flat | contrast under 0.25 |
| almost grey / very saturated | mean saturation under 0.05 / above 0.75 (only when at least 2% of the pixels were bright enough to measure) |
| blown-out area (per grid cell, with `where`) | cell mean above 0.95 |
| black area (per grid cell, when the image is not dark overall) | cell mean under 0.02 |
| noisy | noise above 0.03 |
| soft | sharpness under 0.004 (with enough contrast to judge) |

A background that is black on purpose also counts as clipped black; read findings with the picture in mind.

### Example

Before the [worked example](#worked-example) lit the vase (no pixel reaches 26 of 255 in any channel, so `saturation.measured` is 0 and no saturation is reported):

```json
{"source": "editor", "capture": {"view": "three_quarter", "target": "Model", "size": [320, 320]}}
```

```json
{
  "size": [320, 320],
  "luminance": {"mean": 0.017, "median": 0.0196, "p5": 0, "p95": 0.0196, "histogram": [1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]},
  "clipped": {"black": 0.0543, "white": 0},
  "contrast": 0.0196,
  "saturation": {"mean": 0, "p95": 0, "measured": 0, "min_value": 0.102},
  "average_color": "#050405",
  "dominant_colors": [{"color": "#050405", "share": 1}],
  "grid": [[0.02, 0.018, 0.018, 0.02], [0.02, 0.01, 0.01, 0.02], [0.02, 0.011, 0.011, 0.02], [0.02, 0.016, 0.016, 0.02]],
  "sharpness": 0.00022,
  "noise": 0.00004,
  "findings": [
    {"what": "5.4% of the pixels are clipped black (above 5%).", "value": 0.0543, "threshold": 0.05, "suggestion": "Raise the ambient light or add a fill light, unless the black is a background on purpose."},
    {"what": "The image is too dark to read: mean luminance 0.017 (under 0.12).", "value": 0.017, "threshold": 0.12, "suggestion": "Add or strengthen lights (setup_light_rig), raise the ambient light or the exposure."},
    {"what": "The image is flat: the 5th to 95th percentile luminance range is 0.0196 (under 0.25).", "value": 0.0196, "threshold": 0.25, "suggestion": "Give the key light more weight against the fill and ambient light, add a rim light, or raise contrast in the environment's adjustments."}
  ],
  "values": "Display values (sRGB-encoded, 0 to 1) as stored in the image, after tonemapping; luminance is Rec. 709 luma of those values, not linear light.",
  "image": {"source": "editor", "path": "res://.godot/mcp_max/lookdev/capture_1797038301741_002.png"}
}
```

### Result

`{size, region?, luminance, clipped, contrast, saturation, average_color, dominant_colors, grid, sharpness, noise, findings: [{what, where?, value, threshold, suggestion}], values, image: {source: "file" | "editor" | "game", path}}`. No image is returned (the capture is kept at `image.path`). A `region` outside the image is `invalid_params`.

## `validate_shader`

Compiles a shader and describes it, without the shader editor, and without saving or assigning anything. Pass exactly one of:

- `path`: a `.gdshader`, a `.gdshaderinc`, or a `ShaderMaterial` resource (`.tres`, `.res`, `.material`).
- `code`: shader text. `type` (`spatial`, `canvas_item`, `particles`, `sky`, `fog`) adds `shader_type` on line 1 when the code has none, so line numbers stay those of the code; a `type` that disagrees with the code's `shader_type` is refused. Relative includes resolve from `res://`.
- `node`: a node whose material has a shader; `surface` picks a surface index or a material target (`material_override`, `material_overlay`, `process_material`, ...; default the first `ShaderMaterial` found).

**How it checks.** The shader is compiled by the engine's own shader compiler, the check the [shader tools](Shader.md#the-check) run after every write. It works in a headless editor: its dummy renderer runs the same compiler front end (preprocessor, parser, type checks) and gives the same messages as a windowed one; no drawing device is needed, so `compiled` is true whenever the file is a shader. The compiler's messages go to the log; they are taken out of it while the check runs, so a check adds nothing to [`get_editor_errors`](Editor.md#get_editor_errors). An error inside an included file names that file, its line, and the line of the `#include` (`include_chain`). `column` is where the quoted name in the message first appears on the line, when it does.

**Warnings.** The engine reports its shader warnings (unused uniforms, varyings, constants and functions) only to the shader editor; they are worked out here from the text the same way: a declaration whose name appears nowhere else in the shader and its includes. A processor function (`vertex`, `fragment`, `light`, `start`, `process`, `sky`, `fog`) is never unused.

**An include file** alone is not a shader: `valid` is null, `compiled` false with a `reason`, and the static part (functions, uniforms, includes) is listed. Validate a shader that includes it to compile it.

`uses` names built-ins that change how the material is drawn, and `notes` says what they mean (screen and depth textures put the material in the transparent pass, `normal_roughness` needs Forward+, writing `ALPHA` makes it transparent, `TIME` makes captures differ from moment to moment, `render_mode unshaded` ignores lights).

### Example

`res://props/glow.gdshader`:

```glsl
shader_type spatial;
uniform vec4 tint : source_color = vec4(1.0);
uniform float unused_power = 2.0;

void fragment() {
	ALBEDO = tint.rgb;
	EMISSION = tint.rgb * pulse;
}
```

```json
{"path": "res://props/glow.gdshader"}
```

```json
{
  "valid": false,
  "compiled": true,
  "source": {"kind": "file", "path": "res://props/glow.gdshader"},
  "errors": [{"line": 7, "message": "Unknown identifier in expression: 'pulse'.", "file": "res://props/glow.gdshader", "source_line": "\tEMISSION = tint.rgb * pulse;", "column": 24}],
  "warnings": [{"code": "unused_uniform", "message": "The uniform unused_power is declared but never used.", "line": 3}],
  "shader_type": "spatial",
  "render_modes": [],
  "uniforms": [
    {"name": "tint", "type": "vec4", "value_type": "Color", "line": 2, "hint": "source_color", "default": "Color(1, 1, 1, 1)"},
    {"name": "unused_power", "type": "float", "value_type": "float", "line": 3, "default": 2}
  ],
  "varyings": [],
  "functions": [{"name": "fragment", "returns": "void", "arguments": "", "line": 5}],
  "constants": [],
  "includes": [],
  "uses": {"screen_texture": false, "depth_texture": false, "normal_roughness": false, "time": false, "discard": false, "alpha": false},
  "notes": []
}
```

An error in an included file (from the integration test): `{"line": 3, "message": "Unknown identifier in expression: 'missing_factor'.", "file": "res://look/helpers.gdshaderinc", "include_chain": [{"file": "res://look/uses_include.gdshader", "line": 2}], "source_line": "\treturn y * missing_factor;", "column": 13}`.

### Result

`{valid: bool | null, compiled, reason?, source: {kind: "file" | "material" | "shader_resource" | "node" | "code", path?, node?, target?, shader?}, errors: [{line, column?, message, file, include_chain?: [{file, line}], source_line}], warnings: [{code, message, line, file?}], shader_type, render_modes, uniforms: [{name, type, value_type, hint?, default?, group?, line, file?, array_size?, instance?, global?}], varyings: [{name, type, interpolation?, line, file?}], functions: [{name, returns, arguments, line, file?}], constants: [{name, type, line, file?}], includes: [{include, path, line, exists, includes?}], uses: {screen_texture, depth_texture, normal_roughness, time, discard, alpha}, notes}`. A material file that is not a `ShaderMaterial` (a `StandardMaterial3D` has no shader) and a node without a `ShaderMaterial` are `invalid_params`, naming the node's material targets.

## `setup_light_rig`

Adds a ready-made light rig around a target (default: the whole scene) as children of a `Node3D` named `name` (default `LightRig`) under `parent` (default the root). One undo step ("Set up light rig (three_point)"); a node of that name is refused with `already_exists` unless `replace: true`, which swaps it in the same step.

Each light is placed from the target's bounds: `yaw` and `pitch` as in the [views](#common-inputs) give its direction from the bounds' centre, its distance is a multiple of the bounds' radius, and it is aimed at the centre. Spot and omni lights get a range of 2.5 × their distance plus the radius; spots a cone that covers the target (15° to 60°). Their energy grows with distance by the light's own attenuation curve, so a small prop and a large room receive the same light; the table gives energies at 3 m. Directional lights (sun, moon) only take the direction. `intensity` multiplies every energy, `key_color` replaces the colour of the key or sun, `shadows: false` turns off the rig's shadows.

| Rig | Lights: role, type, yaw / pitch, distance × radius, energy at 3 m, colour |
|---|---|
| `three_point` | `Key` key spot 45° / 35°, 3, 3.0, `#fff1e0`, shadows; `Fill` fill spot −50° / 15°, 3.5, 1.0, `#e0ecff`; `Rim` rim spot 165° / 40°, 3, 2.5, white |
| `studio_soft` | `Key` key spot 35° / 30°, 3.5, 2.2, `#fff6ec`, shadows, light size 1 × radius; `Fill` fill omni −60° / 10°, 3.5, 1.0, `#eef2ff`; `Bounce` bounce omni 0° / −50°, 2.5, 0.35, `#fff0dc` |
| `outdoor_sun` | `Sun` sun directional 30° / 50°, 1.3, `#fff3dc`, shadows; `SkyFill` fill omni −150° / 30°, 3.5, 0.5, `#c8d8ff`; `Bounce` bounce omni 30° / −40°, 2.5, 0.3, `#e8d8c0` |
| `dramatic_rim` | `Key` key spot 75° / 20°, 3, 1.6, `#ffd2a0`, shadows; `RimLeft` rim spot −150° / 30°, 3, 5.0, `#a0c8ff`; `RimRight` rim spot 150° / 30°, 3, 4.0, `#a0c8ff` |
| `night_moon` | `Moon` key directional −30° / 40°, 0.3, `#8ca6ff`, shadows; `Fill` fill omni 60° / 15°, 3.5, 0.25, `#4060a0`; `Rim` rim spot 180° / 30°, 3, 1.5, `#a0b8ff` |

`notes` say when the scene has other lights (they still light it), when a directional rig makes a second sun, when the scene has no `DirectionalLight3D` (the editor's view then still shows its preview sun, which captures leave out), when the target has no geometry, and that the Compatibility renderer ignores light size.

### Example

```json
{"rig": "three_point", "target": "Model"}
```

```json
{
  "rig": "three_point",
  "path": "LightRig",
  "lights": [
    {"path": "LightRig/Key", "type": "spot", "role": "key", "energy": 3.0668, "color": "#fff1e0"},
    {"path": "LightRig/Fill", "type": "spot", "role": "fill", "energy": 1.1926, "color": "#e0ecff"},
    {"path": "LightRig/Rim", "type": "spot", "role": "rim", "energy": 2.5556, "color": "#ffffff"}
  ],
  "target": "Model",
  "bounds": {"center": [0, 0.8, 0], "size": [0.9, 1.6, 0.9], "radius": 1.0223, "found": true},
  "replaced": false,
  "renderer": {"method": "forward_plus", "name": "Forward+"},
  "notes": ["The scene has no DirectionalLight3D, so the editor's 3D view still adds its preview sun (the game has none); the look-dev captures leave it out."],
  "scene": "res://props/vase.tscn",
  "unsaved": true,
  "undo_action": "Set up light rig (three_point)"
}
```

### Result

`{rig, path, lights: [{path, type: "spot" | "omni" | "directional", role: "key" | "fill" | "rim" | "sun" | "bounce", energy, color}], target, bounds, replaced, renderer, notes, scene, unsaved, undo_action, changes}`.

## `apply_look_preset`

Gives a 3D scene a look: the environment of the [`setup_environment` preset](Visual.md#environment-presets) of the same name and a sun, in one undo step ("Apply look preset (golden_hour)").

| Preset | Environment | Sun: rotation (degrees), colour, energy |
|---|---|---|
| `filmic_day` | `filmic_day` | −50, −30; `#fff3dc`; 1.2 |
| `golden_hour` | `golden_hour` | −12, −60; `#ffb070`; 1.1 |
| `overcast` | `overcast` | −70, −20; `#d6dde8`; 0.45 |
| `night` | `night` | −40, 30; `#8ca6ff`; 0.12 |
| `stylized_bright` | `stylized_bright` | −55, −35; white; 1.4 |
| `moody_interior` | `moody_interior` | none (`sun` is skipped) |
| `neutral_studio` | `neutral_studio` | −45, −40; white; 1.0 |

- **Where it goes.** The scene's `WorldEnvironment` (made when missing; two are refused; an `Environment` saved in its own file is refused, as by `setup_environment`) and the scene's first `DirectionalLight3D` (visible ones first), or a new `Lighting/Sun` where [`setup_lighting`](Visual.md#setup_lighting) keeps it.
- **features** picks what to apply, default all: `tonemap`, `glow`, `ssao`, `ssil`, `sdfgi`, `fog`, `volumetric_fog`, `adjustments`, `sky` (sky and ambient light) and `sun`. A feature the preset does not use is turned off, as `setup_environment` does with a preset; features not asked for are left alone.
- **strength** (0 to 1, default 1) moves numbers and colours of things that are already there only that far from their current values; switches, modes and things the call creates take the preset's values. Calling with the same preset again changes nothing (`undo_action` null).
- **Renderer.** With `renderer_check` (default true) a feature the project's renderer does not draw (Mobile and Compatibility: `ssao`, `ssil`, `sdfgi`, `volumetric_fog`) is skipped and named in `skipped` with the reason; with `renderer_check: false` it is applied and named in `warnings`. A call whose every feature is skipped is `invalid_params`.

### Example

After the light rig of the [worked example](#worked-example):

```json
{"preset": "golden_hour", "strength": 0.8}
```

```json
{
  "preset": "golden_hour",
  "strength": 0.8,
  "world_environment": "WorldEnvironment",
  "applied": {
    "background_mode": {"old": 1, "new": 2},
    "sky": {"old": null, "new": {"$resource": null, "class": "Sky"}},
    "ambient_light_source": {"old": 2, "new": 3},
    "ambient_light_energy": {"old": 0.3, "new": 0.7},
    "tonemap_mode": {"old": 0, "new": 2},
    "tonemap_exposure": {"old": 1, "new": 1.08},
    "glow_enabled": {"old": false, "new": true},
    "glow_intensity": {"old": 0.3, "new": 0.62},
    "glow_bloom": {"old": 0, "new": 0.064},
    "fog_enabled": {"old": false, "new": true},
    "fog_light_color": {"old": "Color(0.518, 0.553, 0.608, 1)", "new": "Color(0.85490197, 0.6627451, 0.52156866, 1)"},
    "fog_density": {"old": 0.01, "new": 0.0052},
    "fog_sky_affect": {"old": 1, "new": 0.52},
    "volumetric_fog_enabled": {"old": false, "new": true},
    "volumetric_fog_density": {"old": 0.05, "new": 0.018},
    "volumetric_fog_albedo": {"old": "Color(1, 1, 1, 1)", "new": "Color(1, 0.8509804, 0.7019608, 1)"},
    "ssao_enabled": {"old": false, "new": true},
    "ssao_intensity": {"old": 2, "new": 1.36},
    "adjustment_enabled": {"old": false, "new": true},
    "adjustment_contrast": {"old": 1, "new": 1.04},
    "adjustment_saturation": {"old": 1, "new": 1.08},
    "Sun.rotation": {"old": null, "new": "Vector3(-0.20943952, -1.0471976, 0)"},
    "Sun.light_color": {"old": null, "new": "Color(1, 0.6901961, 0.4392157, 1)"},
    "Sun.light_energy": {"old": null, "new": 1.1},
    "Sun.shadow_enabled": {"old": null, "new": true}
  },
  "skipped": [],
  "created": ["Lighting", "Lighting/Sun"],
  "renderer": {"method": "forward_plus", "name": "Forward+"},
  "warnings": [],
  "sun": "Lighting/Sun",
  "scene": "res://props/vase.tscn",
  "unsaved": true,
  "undo_action": "Apply look preset (golden_hour)"
}
```

Floats are rounded here (the result has `0.699999988079071` and the like). The same call in a project using the Mobile renderer gives `"skipped": [{"feature": "ssao", "reason": "The Mobile renderer does not draw ssao; it shows only with Forward+."}, {"feature": "volumetric_fog", ...}]` and leaves those groups alone.

### Result

`{preset, strength, world_environment: path | null, sun?, applied: {property: {old, new}}, skipped: [{feature, reason}], created, renderer, warnings, scene, unsaved, undo_action}`. Sun properties are prefixed with the light's name (`Sun.light_energy`); `old` is null for objects the call made.

## Worked example

Light the dark vase scene and compare. Every result below came from one run of these calls in a windowed editor; the images were looked at.

1. **See it as the game would.** `capture_view_set {"target": "Model", "size": [320, 320]}` ([result](#capture_view_set)): four nearly black views. The editor's own view shows the vase lit, by its preview sun; the game has no light.
2. **Measure.** `analyze_image {"source": "editor", "capture": {"view": "three_quarter", "target": "Model", "size": [320, 320]}}` ([result](#analyze_image)): mean luminance 0.017, findings "too dark", "flat" and "clipped black".
3. **Mark the before state.** `capture_comparison {"mark": "before_rig", "capture": {"view": "three_quarter", "target": "Model", "size": [320, 320]}}` returns the stored image and `{"mark": "before_rig", "path": "res://.godot/mcp_max/lookdev/marks/before_rig.png", "width": 320, "height": 320, "camera": {"position": [1.9767, 2.414, 1.9767], "rotation_degrees": [-30, 45, 0], "fov": 40}}`.
4. **Light it.** `setup_light_rig {"rig": "three_point", "target": "Model"}` ([result](#setup_light_rig)).
5. **Measure again.** The same `analyze_image` call: mean luminance 0.3286, p5 0.0196, p95 0.6941, contrast 0.6745, clipped white 0.0004, `findings: []`; the grid is dark in the top row (background) and 0.43 to 0.58 in the bottom rows (vase and floor).
6. **Give it a look.** `apply_look_preset {"preset": "golden_hour", "strength": 0.8}` ([result](#apply_look_preset)).
7. **Compare.** `capture_comparison {"against": "before_rig", "mode": "all"}` ([result](#capture_comparison)) renders with the mark's camera and settings: before, after and the difference side by side.
8. **Check the light from every side.** `capture_turntable {"target": "Model", "frames": 4, "rotate": "light", "size": [240, 240]}` ([result](#capture_turntable)) turns the new sun.
9. **The asset alone.** `capture_view_set {"target": "Model", "views": ["front"], "environment": "neutral", "size": [320, 320]}`: the vase on grey in the studio light, the brass lid with two highlights; `notes`: "Neutral studio: a copy of the target without its lights, cameras and world environment, lit by a grey studio (key, fill and rim light that turn with the camera)."

The scene now has the rig, the environment changes and the sun as two undo steps (one per edit call) and is unsaved; the captures added nothing.

## Limits

- Captures need a windowed editor that draws: minimised, or fully covered on macOS (where the system stops drawing the window), a capture times out after 5 s with `timeout`.
- `particles_alive` is an estimate; a particles shader or sub-emitters are not modelled. Particle collision, attractors and trails are simulated by the engine as usual.
- Turning a light for a turntable turns it round the target's vertical axis through the bounds' centre; a light far from the target moves far.
- Time sequences in the editor do not run scripts: an effect started or driven by a script shows only with `game: true`.
- `analyze_image` measures pixels, not intent: a black background counts as clipped black, a starry sky as noise.
