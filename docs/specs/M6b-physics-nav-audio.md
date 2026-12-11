# M6b spec: physics, navigation and audio

Seventeen new tools in three new toolsets: `physics` (6), `navigation` (5), `audio` (6). Scene tools take `scene?` like the node tools, make one undo step per call and return the edit fields. Use the existing code paths (`PropertyAccess`, `ValueParser`, `VisualBatch`, the `$new` value form, the file-resource rules). Each tool works for 2D and 3D and picks the dimension from the node it is given; a mix (a 2D shape under a 3D body) is refused with a hint. Conventions as in the existing code and earlier specs.

## 0. First: make the windowed tests reliable

The gated windowed files now fail often with `game_not_drawing` when run four files at a time: the windows cover each other, and macOS stops drawing a covered window. Run one file at a time they pass.

- Move the windowed files into their own vitest project (`windowed`, one file at a time) with `npm run test:windowed`, which sets `GODOT_MCP_MAX_WINDOWED_TESTS=1` itself. `npm run test:integration` keeps skipping them. Update README and the wiki where the old command is named.
- Find out what keeps a test window drawing when other windows are in front of it (window position and size, always-on-top through a project-setting override, or something else) and apply it in the test helpers only, never in the plugin or in the user's project. The windows must not take keyboard focus away more than they do today.
- A test that still gets `game_not_drawing` may retry once; log each retry so the count is visible in the run output.
- Done when `npm run test:windowed` is green five times in a row. Report the retry counts.

## 1. Things to find out first

Write the answers in the report.

1. **Shapes.** Which shape resource each collision node takes in 2D and 3D, how to size a shape from a sibling's visible bounds (Sprite2D texture and region, MeshInstance3D AABB with scale, CSG, Polygon2D), and when a shape should be shared or unique. Which shapes are wrong for which body (concave trimesh on a moving body) and what the engine warns about.
2. **Layer names.** Where layer names are stored (`layer_names/2d_physics/layer_N`, `3d_physics`, `2d_navigation`, `3d_navigation`, `avoidance`), how a change reaches the open editor (the Inspector's layer grid) without a restart, and how to keep one undo step or say why not.
3. **Configuration warnings.** Which physics, navigation and audio nodes report warnings (a body without a shape, a shape without a body, an agent outside a region) and how the tools can return them in the result.
4. **Baking.** How to bake a NavigationRegion2D polygon and a NavigationRegion3D mesh from the editor headless: synchronous or threaded, how to know it finished, what source geometry modes exist (`parsed_geometry_type`, `source_geometry_mode`, groups), and what an empty result looks like. How NavigationObstacle and NavigationLink nodes take part.
5. **Running-game proof.** How to read in a running game, through the existing bridge: a body's contacts and overlaps, a ray's hit, the navigation map's path between two points, an agent's `is_navigation_finished`, and whether an AudioStreamPlayer is playing and at what position. Add bridge commands only where the existing ones cannot read it.
6. **Audio buses.** How the editor edits the bus layout (`AudioServer` with `default_bus_layout.tres`, the project setting `audio/buses/default_bus_layout`), how to save it so the game uses it, how the Audio panel reacts to tool edits, and whether edits can be undone (the editor's own bus edits are). Effect classes and their properties. What headless does to audio (the dummy driver): what can be tested headless and what needs a real driver.
7. **Streams.** Which stream types can be assigned (`.wav`, `.ogg`, `.mp3` imports, AudioStreamRandomizer, AudioStreamPlaylist, AudioStreamInteractive, AudioStreamPolyphonic), loop settings that live in the import settings, and how a tiny test sound can be generated without binary fixtures made by other tools (a hand-written WAV from a script is fine).

## 2. Physics tools

### `setup_collision`
Input: `path` (a body, an area, or any node that should get a collision shape child), `shape` (`auto` default, `rectangle`/`box`, `circle`/`sphere`, `capsule`, `cylinder`, `polygon`/`convex`, `concave`/`trimesh`, `segment`, `world_boundary`, `separation_ray`), `size?`/`radius?`/`height?`/`points?`, `fit_to?` (a node to take the size from; default the first visual sibling or child), `name?`, `position?`, `rotation?`, `one_way?` (2D), `disabled?`, `replace?` (change the shape of the existing child instead of adding another), `margin?`.
Result: `{"path", "shape": {"class", <its sizes>}, "fitted_to"?, "created", "replaced", "body", "warnings"}`. `auto` picks a box or rectangle from the bounds of `fit_to`; without anything to measure it uses a documented default size and says so. A parent that cannot hold shapes is refused with the classes that can.

### `set_physics_layers`
Input: one of: `path` or `paths` with `layer?` and `mask?` (each a list of layer numbers or names, or `{"add": [...], "remove": [...]}`), or `names: {"2d_physics": {"1": "player", ...}, "3d_physics": {...}}` to name layers in the project. Both in one call are allowed.
Result: `{"nodes": [{"path", "layer": [..numbers..], "layer_names": [...], "mask": [...], "mask_names": [...], "changed"}], "names_changed"?}`. An unknown layer name is refused with the named layers; numbers outside 1..32 are refused. Works on every class with `collision_layer`/`collision_mask` (bodies, areas, rays, shape casts, TileMapLayer and GridMap where they have them, CSG with collision).

### `get_physics_layers`
Input: `dimension?` (`2d`, `3d`, both by default), `include_usage` (default true: for the open scene, which nodes are on and scan each layer), `include_navigation?`.
Result: `{"2d": [{"layer", "name", "on": [paths], "scanned_by": [paths]}], "3d": [...], "problems": [<a layer something scans but nothing is on, and the other way round, within this scene>]}`. Only named or used layers are listed.

### `add_raycast`
Input: `parent`, `name?`, `target` (a vector relative to the ray, or `{"node": path}` to point at a node's current position), `kind` (`ray` default, `shape_cast` with `shape`), `mask?`, `collide_with_areas?`, `collide_with_bodies?`, `hit_from_inside?`, `exclude_parent?`, `enabled?`, `position?`.
Result: `{"path", "class", "target_position", "mask", "mask_names", "created"}`. 2D or 3D from the parent.

### `setup_physics_body`
Input: `path` (an existing body to configure, or a node to convert with `type`), `type?` (`static`, `rigid`, `character`, `animatable`, `area`; converting keeps the node's name, children, groups, script and the properties the two classes share), plus the settings by plain names mapped per class: `mass`, `gravity_scale`, `friction`, `bounce` (a PhysicsMaterial is made or updated), `linear_damp`, `angular_damp`, `freeze`, `freeze_mode`, `continuous_cd`, `lock_rotation`/axis locks, `contact_monitor` with `max_contacts`, `motion_mode`, `floor_max_angle_degrees`, `up_direction`, `platform` settings, area `gravity_*`, `monitoring`, `monitorable`, and `properties?` for anything else.
Result: `{"path", "class", "converted_from"?, "changes": [{"property", "old_value", "value"}], "warnings"}`. A setting the class does not have is refused naming the classes that do. Converting is one undo step and keeps references to the node (signals, NodePaths, animation tracks) working; say in the result what could not be kept.

### `get_collision_info`
Input: `path?` (a node, or the whole scene), `game?` (read the running game instead: current overlaps, contacts, a ray's hit), `instance?`.
Result (editor): `{"nodes": [{"path", "class", "layer", "mask", "layer_names", "mask_names", "shapes": [{"path", "class", <sizes>, "disabled"}], "warnings"}], "pairs"?: [<which listed nodes can detect which, from layers and masks>], "problems": [<bodies without shapes, shapes without a body, zero-size shapes, non-uniform scale on shapes, mask 0>]}`. With `game: true`: per node `{"overlapping_bodies", "overlapping_areas", "contacts", "is_colliding", "collider", "point", "normal", "on_floor"...}` as the class offers.

## 3. Navigation tools

### `setup_navigation_region`
Input: `parent?`, `name?`, `path?` (configure an existing region), `dimension?` (when it cannot be taken from the parent), `outline?` (2D: points of the walkable area) or `source` (`{"mode": "root_children" | "group_with_children" | "group_explicit", "group"?, "geometry": "meshes" | "colliders" | "both"}`), agent settings (`agent_radius`, `agent_height`, `agent_max_climb`, `agent_max_slope`, `cell_size`, `cell_height`), `layers?`, `enabled?`, `bake` (default true), `save_as?` (write the mesh or polygon to a `.tres`).
Result: `{"path", "class", "created", "baked"?: {"polygons", "vertices", "bounds", "time_ms"}, "warnings"}`. A bake that produces nothing is not an error but a warning that names the likely cause (no source geometry in the parsed set, cell size against the map's cell size).

### `bake_navigation_mesh`
Input: `path?` (one region; default every region in the scene), `timeout_ms` (default 30000), `save?`.
Result: `{"regions": [{"path", "polygons", "vertices", "bounds", "time_ms", "changed"}], "warnings"}`. Waits until the bake is finished; reports progress for long bakes with the bridge progress message. Undo restores the previous mesh.

### `setup_navigation_agent`
Input: `parent` (the node that moves), `name?`, `path?` (configure an existing agent), `radius?`, `height?`, `max_speed?`, `path_desired_distance?`, `target_desired_distance?`, `path_max_distance?`, `avoidance?` (`{"enabled", "neighbor_distance", "max_neighbors", "time_horizon", "layers", "mask", "priority"}`), `layers?`, `debug?`, `properties?`.
Result: `{"path", "class", "created", "changes", "warnings", "usage"}` where `usage` is a short text on what the parent's script must do each physics frame (`get_next_path_position`, `velocity_computed` with avoidance). The tool does not write scripts.

### `set_navigation_layers`
Input: `path` or `paths` (regions, agents, links), `layers` (numbers or names, or `{"add", "remove"}`), `names?` (`{"2d_navigation": {...}, "3d_navigation": {...}}`).
Result: as `set_physics_layers`.

### `get_navigation_info`
Input: `path?` (default the whole scene), `game?` with `from?` and `to?` (ask the running game's navigation map for a path between two points), `instance?`.
Result (editor): `{"regions": [{"path", "class", "enabled", "layers", "layer_names", "polygons", "vertices", "bounds", "baked", "source"}], "agents": [{"path", <settings>}], "links": [...], "obstacles": [...], "problems": [<unbaked regions, agents whose layers match no region, an agent radius larger than the baked one>]}`. With `game: true`: `{"maps": [{"regions", "agents", "edge_count"...}], "agents": [{"path", "target", "finished", "reachable", "distance_to_target", "next_position"}], "path"?: {"points", "length", "reachable"}}`.

## 4. Audio tools

### `get_audio_bus_layout`
Input: none.
Result: `{"layout_file", "buses": [{"index", "name", "volume_db", "send", "mute", "solo", "bypass_effects", "effects": [{"index", "class", "enabled", "properties"}]}], "used_by": {<bus>: [<players in the open scene>]}, "problems": [<a player whose bus does not exist, a send to a missing bus>]}`.

### `add_audio_bus`
Input: `name`, `send?` (default `Master`), `volume_db?`, `index?`, `mute?`, `solo?`, `bypass_effects?`, `effects?` (in the `add_audio_bus_effect` form).
Result: `{"bus": {...as above...}, "created", "layout_file", "saved"}`. An existing name is `already_exists`. The layout file is saved so the game uses it.

### `set_audio_bus`
Input: `bus` (name or index), any of `name` (rename: players in open scenes that used the old name are updated and listed; players in other scene files are listed as needing the change), `volume_db`, `send`, `mute`, `solo`, `bypass_effects`, `index` (move), `remove: true` (with `confirm: true` when players use it), `remove_effect?`, `set_effect?` (`{"index", "enabled"?, "properties"?}`).
Result: `{"bus", "changes", "updated_players", "stale_players", "layout_file", "saved"}`. `Master` cannot be removed, renamed or moved; a send that would make a loop is refused.

### `add_audio_bus_effect`
Input: `bus`, `effect` (a short name: `reverb`, `delay`, `chorus`, `compressor`, `limiter`, `eq` (6, 10 or 21 bands), `low_pass`, `high_pass`, `band_pass`, `notch`, `distortion`, `phaser`, `pitch_shift`, `amplify`, `panner`, `stereo_enhance`, `spectrum_analyzer`, `capture`, `record`, or a class name), `properties?`, `index?`, `enabled?`, `preset?` (a few named starting points per effect where they make sense, for example reverb `room`, `hall`, `cave`; documented with their values).
Result: `{"bus", "effect": {"index", "class", "enabled", "properties"}, "layout_file", "saved"}`. Unknown properties are refused with the effect's property list.

### `add_audio_player`
Input: `parent`, `name?`, `kind?` (`auto` from the parent: `2d`, `3d` or plain; or explicit), `stream?` (a path, or `{"randomizer": [paths], "pitch_variation"?, "volume_variation"?}`, or `{"playlist": [paths], "loop"?, "shuffle"?}`), `bus?` (must exist), `volume_db?`, `pitch_scale?`, `autoplay?`, `max_polyphony?`, `loop?` (see question 7: say where the setting really lives and change it there or refuse with the way to do it), positional settings (`max_distance`, `attenuation`, `unit_size`, `panning_strength`, `area_mask`), `properties?`.
Result: `{"path", "class", "created", "stream": {"path"?, "class", "length", "loops"}, "bus", "warnings"}`. A file that is not an imported audio stream is refused with a hint to `wait_for_import`.

### `get_audio_info`
Input: `path?` (default every audio player and listener in the scene), `game?` (read the running game: playing, position, the bus volumes and peaks), `instance?`.
Result (editor): `{"players": [{"path", "class", "stream", "bus", "bus_exists", "volume_db", "autoplay", "positional"?}], "listeners": [...], "problems"}`. With `game: true`: `{"players": [{"path", "playing", "position", "stream_paused"}], "buses": [{"name", "volume_db", "mute", "peak_db"}], "driver"}`.

## 5. Tests

- Fixtures under `test/fixtures/physics/`, `navigation/`, `audio/`: 2D and 3D scenes with bodies, areas and visuals of known size; a floor with obstacles for baking in both dimensions; small generated sounds (question 7) and a scene with players.
- Per tool: happy path, every refusal, edge cases, with the edit-cycle helper (undo, redo, save, fresh editor); exactly one undo step per call; a failed call changes nothing. Project-level edits (layer names, bus layout): the file on disk, the open editor's state and a fresh editor agree, and the fixture project is restored after the test.
- Shapes fitted to visuals have the measured size, for each supported visual, with scale.
- Runtime proof, headless, driven through physics ticks:
  - a rigid body made by the tools falls and rests on a static floor made by the tools; with the layers set so they do not match it falls through;
  - an area reports the body entering; a ray reports the hit point and loses it when the mask changes;
  - a body converted from static to rigid starts to fall and its signal connections still fire;
  - an agent on a baked region with an obstacle in the way reaches a target on the other side (a small fixture script moves it), in 2D and 3D, and the path asked through `get_navigation_info` goes around the obstacle;
  - a player made by the tools is playing on its bus in the game, as far as the headless audio driver can show (question 6); a bus added by the tools exists in the game with its volume and effects.
- Keep physics, navigation and audio nodes from changing the edited scene between dumps (compare the lesson from active AnimationTrees).
- **M6b acceptance scenario**: with tools only, build a small 3D level (floor, two walls, a character body with a collision shape, a pickup area on its own layer, a navigation region with an enemy agent, footstep and pickup sounds on an `SFX` bus with a reverb), run it, and show with the runtime tools that the character stands on the floor, the pickup fires when the character is moved onto it, the enemy reaches the character around a wall, and the sound players report playing. The same in 2D with a smaller level.
- e2e: every new tool once through the MCP client, and `--toolsets physics,navigation,audio`.
- All default suites green in three consecutive runs and `npm run test:windowed` five times (section 0); no Godot process left; isolated home kept.

## 6. Docs

`docs/wiki/Physics.md`, `docs/wiki/Navigation.md`, `docs/wiki/Audio.md` (each with one worked example); update `docs/wiki/Home.md`, `docs/TOOLS.md`, README. A tool is `stable` only when its tests pass in this environment.

## 7. Ground rules

Same as the earlier specs: English, statically typed GDScript with no analyzer warnings, own code, no commits or pushes, no mention of AI tools, stop Godot processes by pid only, every Godot process through the isolated-home helpers, headless by default and windowed only in gated tests, never move the real pointer or send OS-level input, no sound from the speakers during tests (mute or the dummy driver). Prefer public editor APIs; isolate internals in `core/editor_ui.gd` and list them. Report deviations and anything you could not verify.
