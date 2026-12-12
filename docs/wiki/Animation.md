# Animation

AnimationPlayer animations with their tracks and keys, AnimationTree graphs (state machines, blend trees, blend spaces) with their parameters, and skeleton IK modifiers. All are in the `animation` toolset and need Godot 4.5 or newer (the IK classes have their own versions, see [setup_ik_modifier](#setup_ik_modifier)).

| Tool | Status | Purpose |
|---|---|---|
| [`list_animations`](#list_animations) | stable | The players of a scene with their libraries and animations. |
| [`create_animation`](#create_animation) | stable | A new animation, with all its tracks and keys in one call if wanted. |
| [`add_animation_track`](#add_animation_track) | stable | One track, checked against its node and property. |
| [`set_animation_keyframe`](#set_animation_keyframe) | stable | Insert, replace, remove or clear keys; change length, loop and step. |
| [`get_animation_info`](#get_animation_info) | stable | Settings, tracks, keys, values at a time and problems. |
| [`remove_animation`](#remove_animation) | stable | An animation, one track, or a whole library. |
| [`create_animation_tree`](#create_animation_tree) | stable | An AnimationTree for a player, with a whole state machine in one call if wanted. |
| [`get_animation_tree_structure`](#get_animation_tree_structure) | stable | The graph, parameters and problems of a tree, in the editor or the running game. |
| [`add_state_machine_state`](#add_state_machine_state) | stable | A state (an animation, a nested machine, a blend tree or a blend space). |
| [`remove_state_machine_state`](#remove_state_machine_state) | stable | A state and its transitions. |
| [`add_state_machine_transition`](#add_state_machine_transition) | stable | A transition, or an update of the one that exists. |
| [`remove_state_machine_transition`](#remove_state_machine_transition) | stable | A transition (both ways if wanted). |
| [`set_blend_tree_node`](#set_blend_tree_node) | stable | Add, change, replace or remove a blend tree node and its connections. |
| [`set_tree_parameter`](#set_tree_parameter) | stable | Tree parameters in the editor (undoable) or the running game (with travel). |
| [`setup_ik_modifier`](#setup_ik_modifier) | stable | An IK or look-at modifier under a Skeleton3D, with target and pole. |

All examples are real results from a headless Godot 4.7.2 editor on the animation test fixture (`test/fixtures/animation/`, copied to `res://animation/`): `stage.tscn` (an AnimationPlayer `Player` with built-in animations `idle` and `move`, the animation file `flash.tres` and the library file `shared_lib.tres`, a Skeleton3D with bones Root, Mid, Tip), `robot.tscn` (an instanced glTF model whose animation is imported) and `character.tscn` (a player with `RESET`, `idle`, `walk` and `jump` and a tree with a state machine and a blend tree).

## Common rules

- **Scene and paths.** Every tool takes `scene` (a `res://` path; default the scene being edited) and node paths relative to the scene root, as the [node tools](Node.md) do. Read tools also accept nodes inside instanced scenes; edit tools only nodes of the scene itself.
- **Animation names.** A player holds libraries; the default library is `""`. Its animations are named plainly (`idle`), the others `library/name` (`shared/bounce`). `create_animation` with `library/name` creates the library when it is missing.
- **One undo step.** Every editing call is one step and marks the scene unsaved; the result carries `scene`, `unsaved` and `undo_action` (null when nothing changed). A call that fails changes nothing. Edits go through the graph's own methods (`add_node`, `add_transition`, `connect_node`, ...), so an open Animation or AnimationTree panel keeps working on the same objects, and undo puts transitions back in their order.
- **Files.** An animation or library saved in its own `.tres` (here `flash.tres`, `shared_lib.tres`), or a tree root saved with `save_as`, is edited in the editor's global history and the file is saved after the change and after its undo, as [`edit_resource`](Resource.md#edit_resource) does: the result has `resource`, `saved` and `undo_action` instead of the scene fields, and the scene stays unchanged.
- **Read-only animations.** Animations imported from a model (`robot_arm.gltf::Animation_...`, tracks marked imported) or built into another scene are read-only: the read tools work, every edit is refused with `invalid_params` and a hint: in the Animation panel, Animation > Manage Animations > Make Unique (or save the library to a `.tres`); in the model's Advanced Import Settings, Save to File with Keep Custom Tracks; or an editable copy in a new library of the scene with `create_animation {"name": "edited/wave", "duplicate_from": "wave"}`.
- **Track paths.** Tools take `node` relative to the scene root and write the track path relative to the player's `root_node` (default `..`, the player's parent), as the Animation panel does: `Dot:position`, `Skeleton:Mid`, `Face:Smile`.
- **Renamed and moved nodes.** [`rename_node`](Node.md#rename_node) and [`move_node`](Node.md#move_node) rewrite the track paths of built-in animations and of animations saved in their own file (saved with the scene, as the editor does) in the same undo step and list them in `updated_references`. Tracks of animations inside a library file are not rewritten: they are listed in `stale_references`, and `get_animation_info` then reports `no node at Dot` in `problems`. Imported tracks are never rewritten.
- **Values.** Key values are parsed for the property's type like [`update_property`](Values.md#input) values: colours `"red"`, `"#ff8800"`, `[1, 0, 0]`; vectors `[x, y]`; resources by `res://` path or `{"$new": ...}`.

## Keys

The fields of a key per track type:

| Track type | Key | Stored |
|---|---|---|
| `value` | `{time, value, transition?}` | value parsed for the property type; `update_mode` continuous, discrete or capture |
| `position_3d`, `scale_3d` | `{time, value: [x, y, z], transition?}` | Vector3 |
| `rotation_3d` | `{time, value: [x, y, z] (Euler degrees) or [x, y, z, w] (quaternion), transition?}` | Quaternion; read back with `euler_degrees` |
| `blend_shape` | `{time, value, transition?}` | float, 0 to 1 by convention |
| `method` | `{time, method, args?, transition?}` | the method must exist on the node (script methods included) |
| `bezier` | `{time, value, in_handle?: [t, v], out_handle?: [t, v]}` | float; the property must be a number or a component (`position:y`) |
| `audio` | `{time, stream, start_offset?, end_offset?}` | stream is a `res://` path; the node must be an AudioStreamPlayer (2D, 3D) |
| `animation` | `{time, animation}` | an animation of the other AnimationPlayer |

- `transition` is the easing of the segment that starts at the key: a number (1 linear, the default; 0 constant; 2 ease in; 0.5 ease out; negative values ease in and out) or a name: `linear`, `constant`, `ease_in`, `ease_out`, `ease_in_out`, `ease_out_in`.
- Keys are kept sorted by time, whatever order they are given in.
- A key within half a step (at least 0.0001 s) of an existing key's time replaces it (`replaced` counts them); the engine itself replaces only at the exact time.
- Times are stored as 32-bit floats: `0.1` is stored as 0.10000000149 and read back as `0.1` (the shortest decimal with the same 32-bit value).
- A key after the end of the animation never plays. Such keys are refused naming the length, unless `extend: true` lengthens the animation to its last key.
- New tracks have the engine's defaults: interpolation `linear`, update mode `continuous`, `loop_wrap` true.

## Previewing in the editor

Setting `assigned_animation` and calling `seek(time, true)` on a player in the editor applies the pose of that time to the scene without marking it unsaved; saving then stores the posed values, unless the player has a `RESET` animation and `reset_on_save` (default true), which puts the `RESET` values back while saving. The tools never seek; for a picture of an animation at a time, play the game and seek there (see `windowed/m6a-acceptance.test.ts`, run with `npm run test:windowed`), or use a `RESET` animation before posing in the editor.

An active AnimationTree plays in the editor: its state machine enters its first state and advances whenever the editor runs frames, so the animated properties keep changing in the edited scene (and are saved as they are at that moment unless a `RESET` animation restores them). With the default `deterministic` blending the tracks the current state does not animate get their `RESET` value, or a zero value when there is no `RESET` (a colour animated elsewhere becomes black). [`create_animation_tree`](#create_animation_tree) applies the tree's first pose at once (time 0), reports the values that pose changed in `posed`, and undo puts back the values from before the tree. Create a tree with `active: false` to keep the edited scene still; the game plays the tree once it is made active (the fixture `character.tscn` saves its tree inactive for this reason).

## list_animations

Input: `path?` (one AnimationPlayer; default every player in the scene), `library?`.

```json
{"players": [{"path": "Arm/AnimationPlayer", "root_node": "..", "autoplay": "",
  "libraries": [{"name": "", "read_only": true, "path": "res://animation/robot_arm.gltf::AnimationLibrary_r6w13",
    "animations": [{"name": "wave", "length": 1, "loop_mode": "none", "tracks": 1, "step": 0.033333335, "read_only": true}]}]}]}
```

`path` names the file a library is saved in or comes from. A node that is not an AnimationPlayer is `invalid_params` naming the players of the scene.

## create_animation

Input: `player`, `name` (`walk` or `library/walk`), `length?` (default 1), `loop_mode?` (`none`, `linear`, `pingpong`), `step?`, `autoplay?`, `tracks?` (each in the [add_animation_track](#add_animation_track) form with `keys`), `overwrite` (default false), `duplicate_from?`, `extend?`, `create_player?` with `parent?`.

```json
{"player": "Player", "name": "everything", "length": 2, "loop_mode": "pingpong", "step": 0.1,
 "tracks": [{"node": "Dot", "property": "position", "keys": [{"time": 1, "value": [10, 0]}, {"time": 0, "value": [0, 0]}]},
            {"type": "rotation_3d", "node": "Box", "keys": [{"time": 0, "value": [0, 90, 0]}]},
            {"type": "method", "node": "Receiver", "keys": [{"time": 0.5, "method": "ping", "args": [7]}]}]}
```

Result: `{player, player_created?, library, name, length, loop_mode, step, tracks: [{index, type, path, keys}], created, overwritten, library_created}` (`keys` is the count here). An existing animation is refused (`already_exists`, hint: `overwrite`); `overwrite` replaces its content in place, so trees and players that use it keep working. With `create_player: true` a missing `player` path is created (`"Dot/Anim"` makes an AnimationPlayer named Anim under Dot); `duplicate_from` copies another animation of the player first, imported ones included (the copy is editable; imported flags are cleared). A `RESET` animation is an ordinary animation here; see [Previewing](#previewing-in-the-editor) for what the editor does with it. `autoplay` cannot be combined with an animation saved in its own file (one call changes one of the scene and the file).

## add_animation_track

Input: `player`, `animation`, `type` (`value` default, `position_3d`, `rotation_3d`, `scale_3d`, `blend_shape`, `method`, `bezier`, `audio`, `animation`), `node`, `property?`, `keys?`, `interpolation?` (`nearest`, `linear`, `cubic`, `linear_angle`, `cubic_angle`), `update_mode?` (value tracks), `loop_wrap?`, `enabled?`, `index?`, `allow_duplicate?`, `extend?`.

`property` is the property (sub-paths such as `position:x` allowed) for value and bezier tracks, the bone for 3D tracks on a Skeleton3D, and the blend shape for blend shape tracks. The node and property are checked: a missing property is `not_found` with suggestions, a wrong node class is `invalid_params` (3D tracks need a Node3D, blend shapes a MeshInstance3D, audio tracks an AudioStreamPlayer, animation tracks another AnimationPlayer), an unknown bone or blend shape lists those that exist. A second track for the same path and type is refused with a hint to [set_animation_keyframe](#set_animation_keyframe), unless `allow_duplicate: true`.

Result: `{player, animation, track: {index, type, path, keys: [...]}}`.

## set_animation_keyframe

Input: `player`, `animation`, `track` (an index, or `{node, property?, type?}`), one of `keys`, `remove_times` and `clear: true`, `create_track` (default true), `length?`, `loop_mode?`, `step?`, `extend?`.

```json
{"player": "Player", "animation": "idle", "track": 0,
 "keys": [{"time": 0.75, "value": [1, 1]}, {"time": 0.25, "value": [2, 2]}, {"time": 0.5, "value": [3, 3]}]}
```

```json
{"player": "Player", "animation": "idle", "track": {"index": 0, "type": "value", "path": "Dot:position", "keys": 5},
 "track_created": false, "inserted": 2, "replaced": 1, "removed": 0, "keys_total": 5, "length": 1,
 "scene": "res://animation/keys.tscn", "unsaved": true, "undo_action": "Set Animation Keys"}
```

A track addressed by node and property that does not exist is created unless `create_track: false`. `remove_times` names keys by time (within half a step); a time without a key is `not_found` listing the key times. On an animation saved in its own file the result has `resource: "res://animation/flash.tres", saved: true`.

## get_animation_info

Input: `player`, `animation`, `tracks?` (indices, or `{node}` for the tracks of one node), `include_keys` (default true), `limit` (keys per track, default 200), `at?`.

Result: `{player, library, name, length, loop_mode, step, read_only, read_only_reason?, file?, autoplay, at?, tracks: [{index, type, path, node_exists, property_exists, enabled, imported?, interpolation?, loop_wrap?, update_mode?, keys_total, keys?, value_at?}], tracks_total, problems}`. With `at`, `value_at` is each track's value at that time as the engine interpolates it (`move` at 1 s: Box at `Vector3(2, 0, 0)`, Tint `Color(0.5, 0.5, 1, 1)`). `problems` lists tracks whose node or property is missing and keys after the end.

## remove_animation

Input: `player`, and `animation` (with `track?` for one track) or `library` (with `confirm: true`).

Result: `{player, removed: {animation, track?, tracks?, length?} | {library, animations}, was_autoplay, referenced_by}`. The player's `autoplay` is cleared when it named a removed animation. An animation still used is removed and reported: `referenced_by` lists `{kind: "tree", tree, node}` for AnimationTree nodes and `{kind: "animation_track", player, animation, track}` for animation tracks of other players. Removing a library without `confirm` is refused naming its animations.

## AnimationTree tools

Nodes inside a tree are addressed by a path of names from the tree root: `""` the root, `"Locomotion"` a node of the root, `"Locomotion/Run"` a node inside it. `machine` (state machine tools) and `tree` (blend tree tool) take such a path; the default is the root.

Transition fields, in results and inputs: `from`, `to`, `switch_mode` (`immediate`, `sync`, `at_end`), `advance_mode` (`disabled`, `enabled`: by travel, `auto`: by itself when its condition holds), `advance_condition` (a name: the boolean parameter `conditions/<name>`), `advance_expression`, `xfade_time`, `xfade_curve`, `priority`, `reset`, `break_loop_at_end`.

## create_animation_tree

Input: `player`, `parent?`, `name?`, `root` (`state_machine` default, `blend_tree`, `blend_space_1d`, `blend_space_2d`, `animation` with `animation`), `active` (default true), `states?`, `transitions?`, `save_as?`.

States are `{name, animation}` or `{name, type, points?}` with `points: [{animation, position, name?}]` for blend spaces. Blend points have names from Godot 4.7; a `name` on an older Godot is refused with `unsupported_version` (`data.needed`: `"4.7"`). When no transition starts from `Start`, one from `Start` to the first state is added. A new transition from `Start` is `auto` unless the call says otherwise (as the editor's state machine editor makes it), so the machine enters its first state by itself.

Result: `{path, player, anim_player, root: {type}, created, active, states, transitions, other_trees, saved_as?, posed?, warnings?, hint?}`. `anim_player` is the path from the tree to the player (`../Player`). A second tree driving the same player is allowed and listed in `other_trees`. On `stage.tscn`, whose player has no `RESET`, an active tree reports `posed: [{node: "Tint", property: "color", before: "Color(1, 1, 1, 1)", now: "Color(0, 0, 0, 1)"}]` with a warning that the values are saved with the scene and a hint to add a `RESET` animation or pass `active: false`.

## get_animation_tree_structure

Input: `path`, `node?`, `depth` (default 3), `game?`, `instance?`.

```json
{"path": "Tree", "player": "Player", "anim_player": "../Player", "active": true, "node": "",
 "root": {"type": "state_machine", "state_machine_type": "root", "start": ["Idle"], "end": [],
  "nodes": [{"name": "Blend", "type": "blend_tree", "position": "Vector2(840, 100)",
             "nodes": [{"name": "Mix", "type": "blend2", "inputs": ["in", "blend"], "properties": {"filter_enabled": false, "filters": [], "sync": false}}, "..."],
             "connections": [{"node": "output", "input": 0, "from": "Mix"}, {"node": "Mix", "input": 0, "from": "IdleAnim", "input_name": "in"}]},
            {"name": "Idle", "type": "animation", "animation": "idle", "position": "Vector2(400, 100)"}, "..."],
  "transitions": [{"from": "Idle", "to": "Walk", "switch_mode": "immediate", "advance_mode": "auto", "xfade_time": 0, "priority": 1, "reset": true, "advance_condition": "moving"}, "..."]},
 "parameters": [{"path": "Blend/Mix/blend_amount", "type": "float", "value": 0, "default": 0},
                {"path": "conditions/moving", "type": "bool", "value": false, "default": false}],
 "problems": []}
```

`parameters` are the tree's user parameters (the computed ones, such as `playback` and `current_*`, are left out). `problems` lists animations the player does not have, states that cannot be reached from `Start`, a machine without a `Start` transition, a blend tree output with nothing connected and other trees on the same player. With `game: true` the result also has `game: {parameters, state_machines: [{machine, current, travel_path, playing, position, length, fading_from?}]}` from the running game.

## add_state_machine_state

Input: `path`, `machine?`, `name`, `animation?` or `type` (`state_machine`, `blend_tree`, `blend_space_1d`, `blend_space_2d` with `points?`), `position?`, `start?`.

Result: `{path, machine, state: {name, type, animation?, position}, start_transition}`. The default position is right of the rightmost node. An animation the player does not have is `not_found` with the list; `Start` and `End` are built in.

## remove_state_machine_state

Input: `path`, `machine?`, `name`. Result: `{path, machine, removed: {name, type}, transitions_removed}`. The condition parameters of the removed transitions disappear from the tree's parameters.

## add_state_machine_transition

Input: `path`, `machine?`, `from`, `to`, the transition fields, `both_ways?`.

Result: `{path, machine, transitions, replaced, condition_parameter?}`. An existing transition between the two states is updated (only the given fields change), not duplicated. `advance_condition` or `advance_expression` set `advance_mode` to `auto` unless `advance_mode` is given; `condition_parameter` is the parameter to set (`conditions/jumping`). Transitions to `Start`, from `End`, and to the same state (unless the machine allows it) are refused.

## remove_state_machine_transition

Input: `path`, `machine?`, `from`, `to`, `both_ways?`. Result: `{path, machine, removed}`. A missing transition is `not_found` listing the transitions.

## set_blend_tree_node

Input: `path`, `tree?`, `name`, `type?` (`animation`, `blend2`, `blend3`, `add2`, `add3`, `sub2`, `one_shot`, `time_scale`, `time_seek`, `transition`, `blend_space_1d`, `blend_space_2d`, `state_machine`, `blend_tree`), `properties?`, `animation?`, `inputs?` (transition nodes), `connect?`, `connect_to?`, `position?`, `remove?`.

```json
{"path": "Tree", "tree": "Blend", "name": "Speed", "type": "time_scale",
 "connect": [{"input": "in", "from": "Mix"}], "connect_to": {"node": "output"}, "position": [400, 50]}
```

```json
{"tree": "Blend", "created": true, "node": {"name": "Speed", "type": "time_scale", "position": "Vector2(400, 50)", "inputs": ["in"]},
 "connections": [{"node": "output", "input": 0, "from": "Speed"}, {"node": "Mix", "input": 0, "from": "IdleAnim", "input_name": "in"},
                 {"node": "Mix", "input": 1, "from": "WalkAnim", "input_name": "blend"}, {"node": "Speed", "input": 0, "from": "Mix", "input_name": "in"}]}
```

`type` adds the node, or replaces a node of another type at the same place: the connection from its output stays, its inputs are connected again only through `connect`. Without `type` the node is changed. Inputs are named or numbered; `"output"` is the tree's output. A connection into an input replaces the one there; connections that would make a cycle are refused. `remove: true` removes the node and reports `connections_removed`.

## set_tree_parameter

Input: `path`, `parameter` with `value` or `parameters` (`{path: value}`), `game?`, `travel?`, `start?`, `instance?`.

```json
{"path": "Tree", "changes": [{"parameter": "conditions/moving", "old_value": false, "value": true},
                             {"parameter": "Blend/Mix/blend_amount", "old_value": 0, "value": 0.5}],
 "scene": "res://animation/char_h.tscn", "unsaved": true, "undo_action": "Set Tree Parameters"}
```

Parameter paths are those of `get_animation_tree_structure`, with or without `parameters/`. In the editor the change is one undo step and is saved with the scene. With `game: true` the values are set in the running game (no undo, not saved), and `travel: {machine?, to}` or `start: {machine?, to}` calls the state machine playback's `travel` or `start`; the result has `travel` or `start` with `current` and `travel_path`. An unknown parameter is `not_found` with suggestions; a computed one (`playback`) is `invalid_params`.

## setup_ik_modifier

Input: `skeleton`, `type`, `name?`, `root_bone?`, `middle_bone?`, `tip_bone`, `target?`, `create_target?`, `pole?`, `properties?`, `active?`.

| `type` | Class | Godot | Needs |
|---|---|---|---|
| `two_bone` | TwoBoneIK3D | 4.6 | `root_bone`, `tip_bone` (`middle_bone` found for three-bone chains), `target`, a pole node |
| `fabrik`, `ccdik`, `jacobian` | FABRIK3D, CCDIK3D, JacobianIK3D | 4.6 | `root_bone`, `tip_bone`, `target` |
| `spline` | SplineIK3D | 4.6 | `root_bone`, `tip_bone`, a Path3D as `target` |
| `look_at` | LookAtModifier3D | 4.4 | `tip_bone` (the bone turned), `target` |
| `aim` | AimModifier3D | 4.6 | `tip_bone`, `target` (Godot 4.5 has the class, but it aims only at another bone, not at a node: refused there) |
| `skeleton_ik` | SkeletonIK3D (deprecated) | 4.0 | `root_bone`, `tip_bone`, `target`; solves only after `start()` |

The versions were checked against Godot 4.5-stable, 4.6-stable and 4.7.2-stable. A type whose class this Godot lacks is refused with `unsupported_version` naming the version that has it and `available` (the types this Godot has).

```json
{"path": "Skeleton/ArmIK", "class": "TwoBoneIK3D", "type": "two_bone", "skeleton": "Skeleton",
 "bones": {"tip": "Tip", "root": "Root", "chain": ["Root", "Mid", "Tip"], "middle": "Mid"},
 "target": "ArmIKTarget", "target_path_from_modifier": "../../ArmIKTarget", "target_created": true,
 "pole": "ArmIKPole", "pole_created": true, "created": true, "active": true, "warnings": [], "changes": []}
```

- The 4.6 solvers keep their bones in settings: the tool fills setting 0 (`settings/0/root_bone_name`, `settings/0/end_bone_name`, `settings/0/target_node`, `settings/0/pole_node`, ...); `properties` sets anything else, settings paths included (`{"settings/0/forward_axis": 2}`, `{"max_iterations": 12}`).
- `create_target: true` adds a Marker3D at the tip bone beside the skeleton; for `two_bone` without `pole` it also adds a pole Marker3D beside the middle bone. TwoBoneIK3D bends the chain only toward a pole node (checked on 4.7.2: with `pole_direction` alone it leaves the chain as it is), so without a pole the result has a warning.
- `tip_bone` must be below `root_bone`; unknown bones get suggestions from the skeleton.
- LookAtModifier3D and AimModifier3D turn one bone: set `forward_axis` (and for LookAtModifier3D `primary_rotation_axis`) to the bone's own axis, for example `{"forward_axis": 2, "primary_rotation_axis": 2, "use_secondary_rotation": false}` for a bone along +Y bending in the XY plane.
- Modifiers change the pose only while the skeleton updates: in a running game read a modified bone pose in a `skeleton_updated` handler.

## Worked example

A walking character driven by input, with the tools only (the [M6a acceptance test](../../server/test/integration/m6a-acceptance.test.ts)). `hero.tscn` has a `Body` with a `Rect` and a `Driver` script that sets `conditions/moving`, `conditions/stopped` and `conditions/jumping` from the `move_right` and `jump` actions.

1. Animations, `RESET` first so the editor restores the rest pose on save:

   ```json
   {"tool": "create_animation", "player": "AnimationPlayer", "create_player": true, "name": "RESET", "length": 0.001,
    "tracks": [{"node": "Body", "property": "position", "keys": [{"time": 0, "value": [0, 0]}]},
               {"node": "Body/Rect", "property": "color", "keys": [{"time": 0, "value": "white"}]}]}
   {"tool": "create_animation", "player": "AnimationPlayer", "name": "walk", "length": 0.5, "loop_mode": "linear",
    "tracks": [{"node": "Body", "property": "position", "keys": [{"time": 0, "value": [0, 0]}, {"time": 0.25, "value": [8, 0]}, {"time": 0.5, "value": [0, 0]}]}]}
   ```

   and `idle` and `jump` the same way.

2. The state machine:

   ```json
   {"tool": "create_animation_tree", "player": "AnimationPlayer",
    "states": [{"name": "Idle", "animation": "idle"}, {"name": "Walk", "animation": "walk"}, {"name": "Jump", "animation": "jump"}],
    "transitions": [{"from": "Idle", "to": "Walk", "advance_condition": "moving"},
                    {"from": "Walk", "to": "Idle", "advance_condition": "stopped"},
                    {"from": "Idle", "to": "Jump", "advance_condition": "jumping"},
                    {"from": "Jump", "to": "Idle", "switch_mode": "at_end", "advance_mode": "auto"}]}
   ```

   The result has no `posed` (the animations start at the saved pose) and `get_animation_tree_structure` reports no problems.

3. Input actions with [`set_input_action`](Project.md#set_input_action), `save_scene`, `play_scene`; then [`simulate_action`](Input.md#simulate_action) `{"action": "move_right", "mode": "press"}` and `get_animation_tree_structure {"path": "AnimationTree", "game": true}` shows `current: "Walk"` while [`monitor_properties`](Runtime.md#monitor_properties) sees `Body:position:x` swing up to 8; releasing it returns to `Idle`; `jump` goes to `Jump` and back to `Idle` at its end.
