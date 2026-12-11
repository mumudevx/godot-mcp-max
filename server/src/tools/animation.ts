import { z } from "zod";
import { defineTool, type ToolContext } from "./manifest.js";

/**
 * Animation tools: AnimationPlayer animations and their tracks and keys,
 * AnimationTree graphs (state machines, blend trees, blend spaces) and their
 * parameters, and skeleton IK modifiers. Every edit is one undo step; an
 * animation or tree root saved in its own .tres is edited in the editor's
 * global history and saved there. Animations imported from a model are
 * read-only.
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

const playerPath = nodePath("The AnimationPlayer");
const animationName = z
  .string()
  .min(1)
  .describe('Animation name: "walk" in the default library, "library/walk" in another library.');
const treePath = nodePath("The AnimationTree");
const machinePath = z
  .string()
  .optional()
  .describe('State machine inside the tree, as a path of node names from the tree root ("" the root, default; "Locomotion", "Locomotion/Air").');
const gameFlag = z.boolean().default(false);
const gameInstance = z.number().int().min(0).max(63).optional().describe("With game: which running game (0 = the first).");
const position2 = z.unknown().optional().describe('Position in the graph editor: [x, y] or "Vector2(x, y)". Default: right of the rightmost node.');

const EDIT_RESULT =
  "Every call is one undo step and the result carries scene, unsaved and undo_action (null when nothing " +
  "changed); when the edited animation, library or tree root is saved in its own .tres the step is in the " +
  "editor's global history, the file is saved and the result carries resource, saved and undo_action " +
  "instead. A call that fails changes nothing.";

const KEYS =
  'Keys per track type: value {time, value, transition?} (value parsed for the property type: colours "red" ' +
  'or [1, 0, 0], vectors [x, y], resources by path); position_3d and scale_3d {time, value: [x, y, z]}; ' +
  "rotation_3d {time, value: [x, y, z] Euler degrees or [x, y, z, w] quaternion}; blend_shape {time, value}; " +
  "method {time, method, args?}; bezier {time, value, in_handle?: [t, v], out_handle?: [t, v]}; audio {time, " +
  "stream: res:// path, start_offset?, end_offset?}; animation {time, animation: a name in the other player}. " +
  "transition is a number (1 linear, 0 constant, 2 ease in) or a name: linear, constant, ease_in, ease_out, " +
  "ease_in_out, ease_out_in. A key at the time of an existing key (within half a step) replaces it.";

const TRACK_FORM =
  "{type?: value (default) | position_3d | rotation_3d | scale_3d | blend_shape | method | bezier | audio | " +
  "animation, node: scene-relative node path, property?: for value and bezier tracks (sub-paths such as " +
  '"position:x" allowed) and the blend shape name for blend_shape tracks, keys?: [...], interpolation?: nearest | ' +
  "linear | cubic | linear_angle | cubic_angle, update_mode?: continuous | discrete | capture (value tracks), " +
  "loop_wrap?, enabled?, index?, allow_duplicate?}";

const trackSpec = z.record(z.string(), z.unknown()).describe(`A track: ${TRACK_FORM}.`);
const keyList = z.array(z.record(z.string(), z.unknown())).max(10000);

// --- AnimationPlayer ---------------------------------------------------------------

export const listAnimations = defineTool({
  name: "list_animations",
  toolset: "animation",
  status: "stable",
  title: "List animations",
  description:
    "Lists the AnimationPlayers of a scene (or one at path) with their libraries and animations. Result: " +
    "{players: [{path, root_node, autoplay, current?, inside_instance?, libraries: [{name, path?, read_only, " +
    "read_only_reason?, animations: [{name, length, loop_mode, step, tracks}]}]}]}. Animations of the default " +
    'library ("") are named plainly, others "library/name". read_only marks libraries imported from a model ' +
    "or built into another scene; their animations can be read but not edited (the error of an edit names how " +
    "to make them editable). Players inside instanced scenes are listed and read-only.",
  input: z.object({
    scene: sceneTarget,
    path: z.string().min(1).optional().describe("One AnimationPlayer, relative to the scene root. Default: every AnimationPlayer in the scene."),
    library: z.string().optional().describe('Only this library ("" the default library).'),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("list_animations"),
});

export const createAnimation = defineTool({
  name: "create_animation",
  toolset: "animation",
  status: "stable",
  title: "Create an animation",
  description:
    "Creates an animation in an AnimationPlayer, optionally with all its tracks and keys in one call (tracks, " +
    "each in the add_animation_track form with keys). A name library/name adds to that library and creates it " +
    "when missing. With create_player: true a missing player is created (player is its path, or pass parent " +
    "for one named AnimationPlayer there). overwrite replaces an existing animation in place (else it is " +
    "refused); duplicate_from copies another animation of the player (imported ones included: the copy is " +
    "editable) before the tracks are added. autoplay: true makes it the player's autoplay animation. Keys " +
    "after the end are refused unless extend: true lengthens the animation. A RESET animation is an ordinary " +
    "animation here; the editor uses it to restore values on save (reset_on_save). Result: {player, " +
    "player_created?, library, name, length, loop_mode, step, tracks: [{index, type, path, keys (count)}], " +
    "created, overwritten, library_created}. " +
    KEYS +
    " " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    player: z.string().min(1).optional().describe("The AnimationPlayer, relative to the scene root (with create_player: the path of the new one)."),
    create_player: z.boolean().default(false).describe("Create the player when it does not exist. Default false."),
    parent: z.string().min(1).optional().describe("With create_player and no player: the parent of a new player named AnimationPlayer."),
    name: animationName,
    length: z.number().positive().optional().describe("Length in seconds. Default 1 (or the copied animation's)."),
    loop_mode: z.enum(["none", "linear", "pingpong"]).optional().describe("Loop mode. Default none."),
    step: z.number().min(0).max(10).optional().describe("Snap step of the editor in seconds; also the key time tolerance (half a step)."),
    autoplay: z.boolean().optional().describe("Make it the player's autoplay animation."),
    tracks: z.array(trackSpec).max(200).optional().describe("Tracks with their keys, in the add_animation_track form."),
    overwrite: z.boolean().default(false).describe("Replace an existing animation of that name. Default false."),
    duplicate_from: z.string().min(1).optional().describe("An animation of the player to copy first."),
    extend: z.boolean().default(false).describe("Lengthen the animation to its last key instead of refusing keys after the end."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("create_animation"),
});

export const addAnimationTrack = defineTool({
  name: "add_animation_track",
  toolset: "animation",
  status: "stable",
  title: "Add an animation track",
  description:
    "Adds a track to an animation. node is scene-relative; the track path is written relative to the player's " +
    "root_node, as the Animation panel does. The node and property are checked (value tracks: the property " +
    "must exist; bezier tracks: a number or a component such as position:x; 3D tracks: a Node3D, or a " +
    "Skeleton3D with property = bone name; blend_shape: a MeshInstance3D with property = blend shape name; " +
    "audio: an AudioStreamPlayer node; animation: another AnimationPlayer), and keys are parsed for the " +
    "property type. A second track for the same path and type is refused (add keys with " +
    "set_animation_keyframe) unless allow_duplicate: true. Result: {player, animation, track: {index, type, " +
    "path, keys: [...]}}. " +
    KEYS +
    " " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    player: playerPath,
    animation: animationName,
    type: z
      .enum(["value", "position_3d", "rotation_3d", "scale_3d", "blend_shape", "method", "bezier", "audio", "animation"])
      .default("value")
      .describe("Track type. Default value."),
    node: nodePath("The node the track animates"),
    property: z.string().optional().describe('Property for value and bezier tracks ("modulate", "position:x"), bone name for 3D tracks on a Skeleton3D, blend shape name.'),
    keys: keyList.optional().describe("Keys to add (see the description for the form per type)."),
    interpolation: z.enum(["nearest", "linear", "cubic", "linear_angle", "cubic_angle"]).optional().describe("Interpolation. Default linear."),
    update_mode: z.enum(["continuous", "discrete", "capture"]).optional().describe("Update mode of a value track. Default continuous."),
    loop_wrap: z.boolean().optional().describe("Interpolate from the last key to the first when looping. Default true."),
    enabled: z.boolean().optional().describe("Track enabled. Default true."),
    index: z.number().int().min(0).optional().describe("Position of the track. Default: last."),
    allow_duplicate: z.boolean().default(false).describe("Allow a second track for the same path and type."),
    extend: z.boolean().default(false).describe("Lengthen the animation to its last key instead of refusing keys after the end."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("add_animation_track"),
});

export const setAnimationKeyframe = defineTool({
  name: "set_animation_keyframe",
  toolset: "animation",
  status: "stable",
  title: "Set animation keys",
  description:
    "Inserts or replaces keys in a track (a key within half a step of an existing key's time replaces it), " +
    "removes keys at remove_times, or clears the track (clear: true); pass one of the three. track is an index " +
    "or {node, property?, type?}: a track addressed by node and property that does not exist is created " +
    "(create_track, default true). length, loop_mode and step change the animation in the same call. A key " +
    "after the end is refused naming the length unless extend: true. Key times are stored as 32-bit floats " +
    "(0.1 reads back as 0.1). Result: {player, animation, track: {index, type, path, keys (count)}, " +
    "track_created, inserted, replaced, removed, keys_total, length}. " +
    KEYS +
    " " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    player: playerPath,
    animation: animationName,
    track: z
      .union([z.number().int().min(0), z.record(z.string(), z.unknown())])
      .optional()
      .describe('A track index, or {"node", "property"?, "type"?}.'),
    keys: keyList.optional().describe("Keys to insert or replace."),
    remove_times: z.array(z.number()).max(10000).optional().describe("Times of keys to remove (within half a step)."),
    clear: z.boolean().default(false).describe("Remove every key of the track."),
    create_track: z.boolean().default(true).describe("Create a track addressed by node and property when missing. Default true."),
    length: z.number().positive().optional().describe("New length in seconds."),
    loop_mode: z.enum(["none", "linear", "pingpong"]).optional().describe("New loop mode."),
    step: z.number().min(0).max(10).optional().describe("New step."),
    extend: z.boolean().default(false).describe("Lengthen the animation to its last key instead of refusing keys after the end."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("set_animation_keyframe"),
});

export const getAnimationInfo = defineTool({
  name: "get_animation_info",
  toolset: "animation",
  status: "stable",
  title: "Read an animation",
  description:
    "Reads an animation: its settings, tracks and keys. tracks limits the tracks (indices, or {node} for the " +
    "tracks of one node); limit caps the keys per track; at also returns each track's value at that time " +
    "(value_at, interpolated as the engine does). Result: {player, library, name, length, loop_mode, step, " +
    "read_only, read_only_reason?, file?, tracks: [{index, type, path, node_exists, property_exists, " +
    "interpolation?, update_mode?, loop_wrap, enabled, imported, keys_total, keys, value_at?}], problems: " +
    "[{track, path, problem}] (missing nodes or properties, keys after the end). Rotation keys carry both " +
    "the quaternion and euler_degrees.",
  input: z.object({
    scene: sceneTarget,
    player: playerPath,
    animation: animationName,
    tracks: z
      .union([z.array(z.number().int().min(0)), z.record(z.string(), z.unknown())])
      .optional()
      .describe('Track indices, or {"node": <node path>}. Default: every track.'),
    include_keys: z.boolean().default(true).describe("Return the keys. Default true."),
    limit: z.number().int().min(0).max(10000).default(200).describe("Keys per track. Default 200."),
    at: z.number().min(0).optional().describe("A time in seconds: also return each track's value there."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_animation_info"),
});

export const removeAnimation = defineTool({
  name: "remove_animation",
  toolset: "animation",
  status: "stable",
  title: "Remove an animation",
  description:
    "Removes an animation, one track of it (track), or a whole library (library with confirm: true). An " +
    "animation still used by an AnimationTree or by another animation's animation track is removed and " +
    "reported in referenced_by; the player's autoplay is cleared when it named a removed animation. Result: " +
    "{player, removed: {animation, track?} | {library, animations}, was_autoplay, referenced_by: [{kind: tree, " +
    "tree, node} | {kind: animation_track, player, animation, track}]}. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    player: playerPath,
    animation: z.string().min(1).optional().describe("The animation to remove (or the animation of track)."),
    track: z.number().int().min(0).optional().describe("Remove only this track of animation."),
    library: z.string().optional().describe('Remove this whole library ("" the default library); needs confirm: true.'),
    confirm: z.boolean().default(false).describe("Confirm removing a library."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("remove_animation"),
});

// --- AnimationTree -----------------------------------------------------------------

const TREE_ADDRESSING =
  'Nodes inside a tree are addressed by a path of names from the tree root: "" the root, "Locomotion" a node ' +
  'of the root, "Locomotion/Run" a node inside it.';

const stateSpec = z
  .record(z.string(), z.unknown())
  .describe(
    'A state: {"name", "animation"? (an animation of the player) or "type"? (state_machine, blend_tree, ' +
      'blend_space_1d, blend_space_2d), "points"? (blend spaces: [{"animation", "position", "name"?}]), "position"?}.',
  );
const transitionSpec = z
  .record(z.string(), z.unknown())
  .describe(
    'A transition: {"from", "to", "switch_mode"?, "advance_mode"?, "advance_condition"?, "advance_expression"?, ' +
      '"xfade_time"?, "xfade_curve"?, "priority"?, "reset"?, "break_loop_at_end"?, "both_ways"?}.',
  );

export const createAnimationTree = defineTool({
  name: "create_animation_tree",
  toolset: "animation",
  status: "stable",
  title: "Create an AnimationTree",
  description:
    "Adds an AnimationTree driving player, with a new tree root (state_machine default, blend_tree, " +
    "blend_space_1d, blend_space_2d, or animation with animation), optionally a whole state machine in one call " +
    "(states and transitions; a transition from Start to the first state is added when none starts from " +
    "Start). Animations must exist in the player. save_as writes the tree root to a .tres the tree references. " +
    "An active tree (default) poses the scene in the editor at its start state and keeps playing there: the " +
    "values its first pose changed are listed in posed, undo puts back the values from before, and posed values " +
    "are saved with the scene unless a RESET animation restores them (the result then has a warning and a " +
    "hint); active: false keeps the edited scene still. A second tree driving the same player is allowed and " +
    "listed in other_trees. Result: {path, player, anim_player, root: {type}, created, active, states, " +
    "transitions, other_trees, saved_as?, posed?, warnings?}. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    parent: z.string().min(1).optional().describe('Parent of the tree, relative to the scene root. Default "." (the root).'),
    name: z.string().min(1).optional().describe("Name of the tree node. Default AnimationTree, made unique."),
    player: playerPath,
    root: z
      .enum(["state_machine", "blend_tree", "blend_space_1d", "blend_space_2d", "animation"])
      .default("state_machine")
      .describe("Type of the tree root. Default state_machine."),
    animation: z.string().min(1).optional().describe("With root: animation, the animation it plays."),
    active: z.boolean().default(true).describe("Active tree. Default true."),
    states: z.array(stateSpec).max(200).optional().describe("States of the root state machine."),
    transitions: z.array(transitionSpec).max(1000).optional().describe("Transitions of the root state machine."),
    save_as: z.string().min(1).optional().describe("Write the tree root to this .tres file."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("create_animation_tree"),
});

export const getAnimationTreeStructure = defineTool({
  name: "get_animation_tree_structure",
  toolset: "animation",
  status: "stable",
  title: "Read an AnimationTree",
  description:
    "Reads an AnimationTree: its graph from node (default the root) down to depth levels, its parameters and " +
    "problems. " +
    TREE_ADDRESSING +
    " With game: true it also reads the running game's tree: parameter values and, per state machine, the " +
    "current state, travel path, play position and length. Result: {path, player, anim_player, active, node, " +
    "file?, root: {type, nodes: [{name, type, animation?, position, nodes?, ...}], transitions?: [{from, to, " +
    "switch_mode, advance_mode, advance_condition?, advance_expression?, xfade_time, priority, reset}], " +
    "connections?: [{node, input, input_name?, from}], points?, start?, end?}, parameters: [{path, type, value, " +
    "default?}], problems: [{node, state?, problem}] (missing animations, states unreachable from Start, no " +
    "Start transition, a blend tree output with nothing connected, another tree on the same player), game?: " +
    "{parameters, state_machines: [{machine, current, travel_path, playing, position, length}]}}.",
  input: z.object({
    scene: sceneTarget,
    path: treePath,
    node: z.string().optional().describe('A node inside the tree to start from ("" the root, default).'),
    depth: z.number().int().min(1).max(16).default(3).describe("Levels of nested graphs to describe. Default 3."),
    game: gameFlag.describe("Also read the running game's tree. Default false."),
    instance: gameInstance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("get_animation_tree_structure", 30_000),
});

export const addStateMachineState = defineTool({
  name: "add_state_machine_state",
  toolset: "animation",
  status: "stable",
  title: "Add a state",
  description:
    "Adds a state to a state machine of an AnimationTree: animation (an animation of the player) makes an " +
    "animation state; type makes a nested state_machine, blend_tree, blend_space_1d or blend_space_2d (blend " +
    "spaces with points). start: true also adds the transition from Start. An animation the player does not " +
    "have is refused with the list. " +
    TREE_ADDRESSING +
    " Result: {path, machine, state: {name, type, animation?, position}, start_transition}. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    path: treePath,
    machine: machinePath,
    name: z.string().min(1).describe("Name of the new state."),
    animation: z.string().min(1).optional().describe("Animation the state plays."),
    type: z.enum(["animation", "state_machine", "blend_tree", "blend_space_1d", "blend_space_2d"]).optional().describe("Type of the state. Default animation."),
    points: z.array(z.record(z.string(), z.unknown())).max(64).optional().describe('Blend space points: [{"animation", "position", "name"?}].'),
    position: position2,
    start: z.boolean().default(false).describe("Also add the transition from Start. Default false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("add_state_machine_state"),
});

export const removeStateMachineState = defineTool({
  name: "remove_state_machine_state",
  toolset: "animation",
  status: "stable",
  title: "Remove a state",
  description:
    "Removes a state and the transitions to and from it (Start and End cannot be removed). " +
    TREE_ADDRESSING +
    " Result: {path, machine, removed: {name, type}, transitions_removed: [...]}. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    path: treePath,
    machine: machinePath,
    name: z.string().min(1).describe("The state to remove."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("remove_state_machine_state"),
});

export const addStateMachineTransition = defineTool({
  name: "add_state_machine_transition",
  toolset: "animation",
  status: "stable",
  title: "Add a transition",
  description:
    "Adds a transition between two states (Start and End allowed), or updates the one that exists (replaced: " +
    "true; only the given fields change). advance_condition names a boolean parameter " +
    "(parameters/conditions/<name>, returned as condition_parameter) and advance_expression a GDScript " +
    "expression; either sets advance_mode auto unless advance_mode is given (a new transition from Start is auto " +
    "too, as the editor makes it, so the machine enters its first state by itself). both_ways also adds or updates the " +
    "transition back. " +
    TREE_ADDRESSING +
    " Result: {path, machine, transitions: [{from, to, switch_mode, advance_mode, xfade_time, priority, reset, " +
    "advance_condition?, advance_expression?}], replaced, condition_parameter?}. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    path: treePath,
    machine: machinePath,
    from: z.string().min(1).describe("State the transition leaves (Start allowed)."),
    to: z.string().min(1).describe("State the transition leads to (End allowed)."),
    switch_mode: z.enum(["immediate", "sync", "at_end"]).optional().describe("When it switches. Default immediate."),
    advance_mode: z.enum(["disabled", "enabled", "auto"]).optional().describe("enabled: by travel; auto: by itself when its condition holds. Default enabled (auto from Start, as the editor makes it)."),
    advance_condition: z.string().optional().describe('Boolean condition parameter name, such as "moving".'),
    advance_expression: z.string().optional().describe("GDScript expression that must be true to advance."),
    xfade_time: z.number().min(0).optional().describe("Cross-fade time in seconds."),
    xfade_curve: z.unknown().optional().describe('Cross-fade Curve: a res:// path or {"$new": "Curve", ...}.'),
    priority: z.number().int().min(0).optional().describe("Priority (lower first) when travelling."),
    reset: z.boolean().optional().describe("Restart the state it goes to."),
    break_loop_at_end: z.boolean().optional().describe("With at_end: break the loop of the state it leaves."),
    both_ways: z.boolean().default(false).describe("Also the transition back. Default false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("add_state_machine_transition"),
});

export const removeStateMachineTransition = defineTool({
  name: "remove_state_machine_transition",
  toolset: "animation",
  status: "stable",
  title: "Remove a transition",
  description:
    "Removes the transition from one state to another (both_ways: also the one back). " +
    TREE_ADDRESSING +
    " Result: {path, machine, removed: [...]}. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    path: treePath,
    machine: machinePath,
    from: z.string().min(1).describe("State the transition leaves."),
    to: z.string().min(1).describe("State the transition leads to."),
    both_ways: z.boolean().default(false).describe("Also remove the transition back. Default false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("remove_state_machine_transition"),
});

export const setBlendTreeNode = defineTool({
  name: "set_blend_tree_node",
  toolset: "animation",
  status: "stable",
  title: "Set a blend tree node",
  description:
    "Adds, changes, replaces or removes a node of a blend tree (tree: a blend tree inside the AnimationTree, " +
    "default the root). type adds the node, or replaces one of another type at the same place (the connection " +
    "from its output stays; its inputs are connected again only through connect); without type the node is changed. properties sets its properties (filter_enabled, " +
    "fadein_time, ...), animation the animation of an animation node, inputs the input count of a transition " +
    "node. connect links its inputs ([{input: index or name, from: node}]); connect_to links its output into " +
    'another node\'s input ({node, input}; "output" is the tree\'s output). Connections that would make a cycle ' +
    "are refused; remove: true removes the node and reports the connections it took with it. " +
    TREE_ADDRESSING +
    " Result: {path, tree, node: {name, type, position, inputs?, animation?, properties?}, created | updated | " +
    "removed, replaced?, connections: [{node, input, input_name?, from}], connections_removed?}. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    path: treePath,
    tree: z.string().optional().describe('The blend tree inside the AnimationTree ("" the root, default).'),
    name: z.string().min(1).describe("Name of the node."),
    type: z
      .enum([
        "animation",
        "blend2",
        "blend3",
        "add2",
        "add3",
        "sub2",
        "one_shot",
        "time_scale",
        "time_seek",
        "transition",
        "blend_space_1d",
        "blend_space_2d",
        "state_machine",
        "blend_tree",
      ])
      .optional()
      .describe("Type, to add the node or replace it."),
    animation: z.string().min(1).optional().describe("Animation of an animation node."),
    inputs: z.number().int().min(1).max(64).optional().describe("Input count of a transition node."),
    properties: z.record(z.string(), z.unknown()).optional().describe("Properties of the node."),
    connect: z.array(z.record(z.string(), z.unknown())).max(64).optional().describe('Inputs of the node: [{"input": <index or name>, "from": <node>}].'),
    connect_to: z.record(z.string(), z.unknown()).optional().describe('Where its output goes: {"node": <node or "output">, "input"?: <index or name>}.'),
    position: position2,
    remove: z.boolean().default(false).describe("Remove the node. Default false."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("set_blend_tree_node"),
});

export const setTreeParameter = defineTool({
  name: "set_tree_parameter",
  toolset: "animation",
  status: "stable",
  title: "Set AnimationTree parameters",
  description:
    "Sets parameters of an AnimationTree (as get_animation_tree_structure lists them, with or without the " +
    '"parameters/" prefix: conditions/moving, Blend/blend_position, Mix/blend_amount, ...): parameter with ' +
    "value, or parameters {path: value}. Values are parsed for the parameter's type; an unknown parameter gets " +
    "suggestions. In the editor the change is one undo step and is saved with the scene. With game: true the " +
    "values are set in the running game instead (no undo, not saved), and travel {machine?, to} or start " +
    "{machine?, to} calls the state machine playback's travel or start. Result: {path, changes: [{parameter, " +
    "old_value, value, unchanged?}], travel? | start?: {machine, to, current, travel_path}, game?} plus, in the " +
    "editor, scene, unsaved and undo_action.",
  input: z.object({
    scene: sceneTarget,
    path: treePath,
    parameter: z.string().min(1).optional().describe('A parameter path such as "conditions/moving".'),
    value: z.unknown().optional().describe("Its value."),
    parameters: z.record(z.string(), z.unknown()).optional().describe("Several parameters: {path: value}."),
    game: gameFlag.describe("Set it in the running game. Default false."),
    travel: z.record(z.string(), z.unknown()).optional().describe('With game: {"machine"?, "to"}: travel to a state.'),
    start: z.record(z.string(), z.unknown()).optional().describe('With game: {"machine"?, "to"}: jump to a state.'),
    instance: gameInstance,
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("set_tree_parameter", 30_000),
});

// --- IK ---------------------------------------------------------------------------

export const setupIkModifier = defineTool({
  name: "setup_ik_modifier",
  toolset: "animation",
  status: "stable",
  title: "Set up an IK modifier",
  description:
    "Adds an IK or look-at modifier under a Skeleton3D. type: two_bone (TwoBoneIK3D, Godot 4.6+: root_bone, " +
    "middle_bone (found when the chain has three bones), tip_bone, target, and a pole node it bends toward: " +
    "without one it leaves the chain as it is, so create_target also creates a pole), fabrik, ccdik, jacobian " +
    "(FABRIK3D, CCDIK3D, JacobianIK3D, 4.6+: root_bone to tip_bone toward target), spline (SplineIK3D, 4.6+: " +
    "along the Path3D target), look_at (LookAtModifier3D, 4.4+: tip_bone turned toward target), aim " +
    "(AimModifier3D, 4.5+: tip_bone aimed at target), skeleton_ik (SkeletonIK3D, deprecated: solves only after " +
    "start() is called from a script). create_target: true adds a Marker3D at the tip bone as the target (and " +
    "for two_bone without pole a Marker3D pole beside the middle bone). " +
    "Unknown bones get suggestions; a type whose class this Godot lacks is refused with unsupported_version " +
    "naming the version that has it and the types available. Result: {path, class, type, skeleton, bones: " +
    "{root?, middle?, tip, chain?}, target?, target_path_from_modifier?, target_created?, pole?, pole_created?, " +
    "created, active, warnings, changes}. " +
    EDIT_RESULT,
  input: z.object({
    scene: sceneTarget,
    skeleton: nodePath("The Skeleton3D"),
    type: z.enum(["two_bone", "fabrik", "ccdik", "jacobian", "spline", "look_at", "aim", "skeleton_ik"]).describe("The modifier."),
    name: z.string().min(1).optional().describe("Name of the modifier node. Default its class name, made unique."),
    root_bone: z.string().min(1).optional().describe("First bone of the chain (two_bone, fabrik, ccdik, jacobian, spline, skeleton_ik)."),
    middle_bone: z.string().min(1).optional().describe("two_bone: the joint that bends."),
    tip_bone: z.string().min(1).describe("Last bone of the chain, or the bone turned (look_at, aim)."),
    target: z.string().min(1).optional().describe("Target node (a Node3D; a Path3D for spline), relative to the scene root."),
    create_target: z.boolean().default(false).describe("Create a Marker3D target at the tip bone. Default false."),
    pole: z.string().min(1).optional().describe("two_bone: the pole node the joint bends toward."),
    properties: z.record(z.string(), z.unknown()).optional().describe('Other properties of the modifier, such as {"influence": 0.5}.'),
    active: z.boolean().default(true).describe("Active modifier. Default true."),
  }),
  minGodot: "4.5",
  usesEditor: true,
  handler: handler("setup_ik_modifier"),
});

export const ANIMATION_TOOLS = [
  listAnimations,
  createAnimation,
  addAnimationTrack,
  setAnimationKeyframe,
  getAnimationInfo,
  removeAnimation,
  createAnimationTree,
  getAnimationTreeStructure,
  addStateMachineState,
  removeStateMachineState,
  addStateMachineTransition,
  removeStateMachineTransition,
  setBlendTreeNode,
  setTreeParameter,
  setupIkModifier,
];
