# M6a spec: animation and AnimationTree

Fifteen new tools in a new `animation` toolset: six for AnimationPlayer and nine for AnimationTree. All are editor-side scene edits: `scene?` like the node tools, one undo step per call, the edit fields in results, and the existing code paths (`PropertyAccess`, `ValueParser`, `VisualBatch` for multi-object edits with snapshot undo, the file-resource rules with the global history and the saver for libraries or trees saved in their own files). Conventions as in the existing code and earlier specs; windowed runs are allowed for tests gated by `GODOT_MCP_MAX_WINDOWED_TESTS=1`.

## 1. Things to find out first

Write the answers in the report.

1. **Where animations live.** AnimationPlayer, AnimationLibrary (the default `""` library and named ones), animations built into the scene against libraries saved as files or imported from a model (read-only: say so and offer the engine's way to make them editable); how the editor's Animation panel reacts when a tool edits an animation it is showing, and how to refresh it.
2. **Track paths.** How track NodePaths resolve (relative to the player's `root_node`), property sub-paths (`position:x`), and what the engine does when the target node is renamed or moved. The existing rename and move tools must keep tracks working, or say what they do not follow: test it and fix or document it.
3. **Key value types.** Which value type each track type and property expects, how key times are ordered (inserting keys out of order, replacing a key at the same time), transitions (easing), update modes, interpolation and loop wrap, and 32-bit float rounding of times and values.
4. **Undo.** How to make one undo step for an edit that touches an Animation resource and its library and player, with correct redo, including when the Animation panel is open on it.
5. **Previewing.** How to pose the scene at a time of an animation in the editor for a screenshot (seek without leaving the scene modified or the pose saved into the `.tscn`), headless and windowed.
6. **AnimationTree internals.** How AnimationNodeStateMachine, BlendTree, BlendSpace1D/2D and nested trees store nodes, positions, transitions and connections; which properties are dynamic (`nodes/*`, `parameters/*`) and the order they must be set in; how to read the tree's runtime parameters and the state machine's current state in a running game.
7. **IK.** Which IK and skeleton modifier nodes Godot 4.5, 4.6 and 4.7 have (SkeletonIK3D deprecated, `SkeletonModifier3D` family, the IK nodes added in 4.6), what each needs (a Skeleton3D, bone names, a target), and how `setup_ik_modifier` should refuse on a version that lacks the class.

## 2. Animation tools

### `list_animations`
Input: `path?` (an AnimationPlayer; default: every AnimationPlayer in the scene), `library?`.
Result: `{"players": [{"path", "root_node", "autoplay", "current"?, "libraries": [{"name", "path"?, "read_only", "animations": [{"name", "length", "loop_mode", "tracks", "step"}]}]}]}`.

### `create_animation`
Input: `player` (an AnimationPlayer; created under `parent?` with `name?` when `create_player: true`), `name` (may be `library/name`), `length` (default 1), `loop_mode` (`none`, `linear`, `pingpong`), `step?`, `autoplay?`, `tracks?` (a whole animation in one call: a list in the `add_animation_track` form, each with `keys`), `overwrite` (default false), `duplicate_from?` (copy an existing animation).
Result: `{"player", "library", "name", "length", "tracks": [...summary...], "created", "overwritten"}`. A `RESET` animation is not special-cased except that the docs explain it.

### `add_animation_track`
Input: `player`, `animation`, `type` (`value` default, `position_3d`, `rotation_3d`, `scale_3d`, `blend_shape`, `method`, `bezier`, `audio`, `animation`), `node` (scene-relative; the tool writes the path relative to the player's root), `property?` (for value and bezier tracks, sub-paths allowed), `keys?` (`[{"time", "value", "transition"?, ...}]`; method keys `{"time", "method", "args"}`; audio keys `{"time", "stream", "start_offset"?, "end_offset"?}`; bezier keys with optional handles), `interpolation?` (`nearest`, `linear`, `cubic`, angle variants), `update_mode?` (`continuous`, `discrete`, `capture`), `loop_wrap?`, `index?`.
Result: `{"player", "animation", "track": {"index", "type", "path", "keys"}}`. The node and the property are checked to exist and values are parsed for the property's type; a track that already exists for the same path and type is refused unless `allow_duplicate: true`, with a hint to `set_animation_keyframe`.

### `set_animation_keyframe`
Input: `player`, `animation`, `track` (an index, or `{"node", "property"?, "type"?}`), and one of `keys` (insert or replace by time, tolerance half a step), `remove_times`, `clear: true`; `length?`/`loop_mode?`/`step?` to change the animation itself in the same call; `create_track` (default true when the track is addressed by node and property and does not exist).
Result: `{"player", "animation", "track", "inserted", "replaced", "removed", "keys_total", "length"}`. A key after the end extends the animation only with `extend: true`; otherwise it is refused, naming the length.

### `get_animation_info`
Input: `player`, `animation`, `tracks?` (indices or a node filter), `include_keys` (default true), `limit` (keys per track, default 200), `at?` (a time: also return each track's interpolated value there).
Result: `{"player", "library", "name", "length", "loop_mode", "step", "read_only", "tracks": [{"index", "type", "path", "node_exists", "property_exists", "interpolation", "update_mode", "loop_wrap", "enabled", "keys": [...], "keys_total"}], "problems": [<tracks whose target is missing, and similar>]}`.

### `remove_animation`
Input: `player`, `animation`, or `track` (remove one track), or `library` (remove a whole library with `confirm: true`).
Result: `{"removed": {...}, "was_autoplay", "referenced_by": [<AnimationTree nodes and other animations' animation tracks that used it>]}`. Removing an animation still referenced by a tree is allowed and reported.

## 3. AnimationTree tools

Nodes inside a tree are addressed by a path of names from the tree root, for example `""` (the root), `"Locomotion"`, `"Locomotion/Run"`.

### `create_animation_tree`
Input: `parent?`, `name?`, `player` (the AnimationPlayer it drives), `root` (`state_machine` default, `blend_tree`, `blend_space_1d`, `blend_space_2d`, `animation` with a name), `active` (default true), `states?` and `transitions?` (a whole state machine in one call, in the forms below), `save_as?` (write the tree root to a `.tres`).
Result: `{"path", "player", "root": {"type"}, "created": true, "states", "transitions"}`. A second tree driving the same player is allowed and reported.

### `get_animation_tree_structure`
Input: `path`, `node?` (a sub-tree), `depth` (default 3), `game?` (also read live values from the running game: parameters, the current state and travel path of each state machine).
Result: `{"path", "player", "active", "root": {"type", "nodes": [{"name", "type", "animation"?, "position", "nodes"?...}], "transitions"?: [...], "connections"?: [...], "start"?, "end"?}, "parameters": [{"path", "type", "value", "default"}], "problems": [<animations that do not exist, unreachable states, missing start transition>]}`.

### `add_state_machine_state`
Input: `path`, `machine?` (default the root), `name`, `animation?` (an animation name: an AnimationNodeAnimation) or `type` (`state_machine`, `blend_tree`, `blend_space_1d`, `blend_space_2d` with `points?`), `position?` (in the graph; default laid out to the right of the last node), `start?` (also add the transition from Start).
Result: `{"path", "machine", "state": {"name", "type", "animation"?, "position"}}`. An animation that the player does not have is refused with the list.

### `remove_state_machine_state`
Input: `path`, `machine?`, `name`.
Result: `{"removed": {"name", "type"}, "transitions_removed": [...]}`.

### `add_state_machine_transition`
Input: `path`, `machine?`, `from`, `to` (`Start` and `End` allowed), `switch_mode` (`immediate` default, `sync`, `at_end`), `advance_mode` (`auto`, `enabled` default, `disabled`), `advance_condition?` (a parameter name, created as a boolean condition), `advance_expression?`, `xfade_time?`, `xfade_curve?`, `priority?`, `reset?`, `both_ways?`.
Result: `{"path", "machine", "transitions": [{"from", "to", ...}], "replaced": bool, "condition_parameter"?}`. An existing transition between the two states is updated, not duplicated.

### `remove_state_machine_transition`
Input: `path`, `machine?`, `from`, `to`, `both_ways?`.
Result: `{"removed": [...]}`.

### `set_blend_tree_node`
Input: `path`, `tree?` (a BlendTree inside the tree; default the root), `name`, `type?` (to add or replace: `animation`, `blend2`, `blend3`, `add2`, `add3`, `one_shot`, `time_scale`, `time_seek`, `transition` with `inputs`, `blend_space_1d`, `blend_space_2d`, `state_machine`, `blend_tree`, `sub2`), `properties?`, `animation?`, `connect?` (`[{"input": <index or name>, "from": <node name>}]`), `connect_to?` (`{"node", "input"}`; `"output"` is the tree's output), `position?`, `remove?`.
Result: `{"path", "tree", "node": {...}, "created" | "updated" | "removed", "connections": [...]}`. Connections that would make a cycle are refused; removing a node reports the connections it took with it.

### `set_tree_parameter`
Input: `path`, `parameter` (as listed by `get_animation_tree_structure`, with or without the `parameters/` prefix) plus `value`, or `parameters`; `game?` (set it in the running game instead: no undo, not saved; plus `travel?`: `{"machine"?, "to"}` to call the playback's `travel`, and `start?`).
Result: `{"path", "changes": [{"parameter", "old_value", "value"}]}`. An unknown parameter gets suggestions.

### `setup_ik_modifier`
Input: `skeleton` (a Skeleton3D), `type` (the classes found in question 7, with friendly names), `name?`, `root_bone?`, `tip_bone` (or the chain form the class needs), `target?` (a node; created as a Marker3D when `create_target: true`), `pole?`, `properties?`, `active?`.
Result: `{"path", "class", "skeleton", "bones": {...}, "target"?, "created": true, "warnings"}`. Unknown bone names get suggestions from the skeleton. On a Godot version without the class the tool returns `unsupported_version` naming the version that has it and the alternative that exists.

## 4. Tests

- Fixtures (`test/fixtures/animation/`): a scene with an AnimationPlayer and animations of every track type; a library saved as a file; an imported model with read-only animations and a Skeleton3D (a tiny hand-written glTF with a few bones and one animation); a character scene with a state machine tree (idle, walk, jump with conditions) and a blend tree; a script that reports the tree's state so runtime tests can read it.
- Per tool: happy path, every refusal, edge cases, with the edit-cycle helper (undo, redo, save, fresh editor); exactly one undo step per call; a failed call changes nothing.
- Keys: every track type, out-of-order insert, replace at the same time, removal, float rounding of times, values parsed for typed properties (colours, vectors, resources, enums).
- Track paths survive `rename_node` and `move_node` of the target (question 2).
- Read-only (imported) animations: reads work, edits are refused with the right hint.
- Runtime proof, headless, driven through physics ticks: an animation made by the tools moves a node to the keyed positions at the keyed times (`monitor_properties`); a state machine built by the tools goes idle to walk when the condition parameter is set with `set_tree_parameter {"game": true}`, and `travel` reaches the state; a blend tree's blend parameter changes the sampled pose.
- IK: the modifier moves the tip bone toward the target in a running game (bone pose read through the bridge), for each supported class.
- Windowed, gated: an animated colour and position show in game screenshots at two times.
- **M6a acceptance scenario**: with tools only, build an AnimationPlayer with idle, walk and jump animations for a simple character, a state machine with conditions, and drive it in the game with simulated input through a small script; the tree's state and the node's animated property follow.
- e2e: every new tool once through the MCP client, and `--toolsets animation`.
- All default suites green in three consecutive runs, the gated windowed files too; no Godot process left; isolated home kept.

## 5. Docs

`docs/wiki/Animation.md` (both groups, the key formats per track type, the tree addressing, one worked example that builds a state machine); update `docs/wiki/Home.md`, `docs/TOOLS.md`, README. A tool is `stable` only when its tests pass in this environment, including its gated windowed tests.

## 6. Ground rules

Same as the earlier specs: English, statically typed GDScript with no analyzer warnings, own code, no commits or pushes, no mention of AI tools, stop Godot processes by pid only, every Godot process through the isolated-home helpers, headless by default and windowed only in gated tests. Prefer public editor APIs; isolate internals in `core/editor_ui.gd` and list them. Report deviations and anything you could not verify.
