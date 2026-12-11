@tool
extends RefCounted
## AnimationTree graphs: node types, addressing, structure and parameters.
##
## How a tree stores itself (verified on Godot 4.7.2). An AnimationTree holds
## one AnimationRootNode in tree_root. Graph nodes are resources inside it:
## - AnimationNodeStateMachine: states/<name>/node and states/<name>/position
##   (Start and End always exist), transitions as a flat array [from, to,
##   AnimationNodeStateMachineTransition, ...], graph_offset;
## - AnimationNodeBlendTree: nodes/<name>/node and nodes/<name>/position
##   ("output" has only a position), node_connections as a flat array
##   [node, input index, connected node, ...];
## - AnimationNodeBlendSpace1D/2D: blend_point_<i>/node, /pos and /name
##   (points must be added in index order; 2D triangles are made
##   automatically while auto_triangles is on).
## The loader sets a node before its position, nodes before transitions and
## connections, and points in index order; the tools use the add/remove
## methods (add_node, add_transition, connect_node, add_blend_point), which
## keep that order by construction.
##
## Parameters. The tree lists parameters/<path>/<name> properties for every
## node: user parameters (conditions, blend_position, blend_amount,
## request, ...) are stored with the scene; current_* values are read-only;
## parameters/<machine path>/playback holds the state machine's playback
## (current state, travel path) and is never saved. The list is rebuilt
## right after the graph changes.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const PropertyAccess := preload("res://addons/godot_mcp_max/core/property_access.gd")
const AnimationData := preload("res://addons/godot_mcp_max/core/animation_data.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")

## Friendly type names and their classes.
const NODE_TYPES: Dictionary[String, String] = {
	"animation": "AnimationNodeAnimation",
	"state_machine": "AnimationNodeStateMachine",
	"blend_tree": "AnimationNodeBlendTree",
	"blend_space_1d": "AnimationNodeBlendSpace1D",
	"blend_space_2d": "AnimationNodeBlendSpace2D",
	"blend2": "AnimationNodeBlend2",
	"blend3": "AnimationNodeBlend3",
	"add2": "AnimationNodeAdd2",
	"add3": "AnimationNodeAdd3",
	"sub2": "AnimationNodeSub2",
	"one_shot": "AnimationNodeOneShot",
	"time_scale": "AnimationNodeTimeScale",
	"time_seek": "AnimationNodeTimeSeek",
	"transition": "AnimationNodeTransition",
}
const ROOT_TYPES: PackedStringArray = ["state_machine", "blend_tree", "blend_space_1d", "blend_space_2d", "animation"]
const STATE_TYPES: PackedStringArray = ["animation", "state_machine", "blend_tree", "blend_space_1d", "blend_space_2d"]
const SWITCH_MODES: Dictionary[String, int] = {"immediate": 0, "sync": 1, "at_end": 2}
const ADVANCE_MODES: Dictionary[String, int] = {"disabled": 0, "enabled": 1, "auto": 2}
const RESERVED_STATES: PackedStringArray = ["Start", "End"]
const MAX_DEPTH: int = 16
## Usage bit the engine sets on read-only parameters (current_length, ...).
const READ_ONLY_USAGE: int = PROPERTY_USAGE_READ_ONLY


static func type_of(node: AnimationNode) -> String:
	for name: String in NODE_TYPES:
		if node.get_class() == NODE_TYPES[name]:
			return name
	return node.get_class()


static func make(type_name: String) -> AnimationNode:
	var made: Object = ClassDB.instantiate(NODE_TYPES[type_name])
	var node: AnimationNode = made
	return node


## True when node holds named child nodes (a state machine, blend tree or
## blend space).
static func is_container(node: AnimationNode) -> bool:
	return node is AnimationNodeStateMachine or node is AnimationNodeBlendTree or node is AnimationNodeBlendSpace1D or node is AnimationNodeBlendSpace2D


## The child named name of a container node, or null.
static func child(node: AnimationNode, name: String) -> AnimationNode:
	if node is AnimationNodeStateMachine:
		var machine: AnimationNodeStateMachine = node
		return machine.get_node(StringName(name)) if machine.has_node(StringName(name)) and not RESERVED_STATES.has(name) else null
	if node is AnimationNodeBlendTree:
		var blend_tree: AnimationNodeBlendTree = node
		return blend_tree.get_node(StringName(name)) if blend_tree.has_node(StringName(name)) and name != "output" else null
	for entry: Array in AnimationData.children_of(node):
		if str(entry[0]) == name:
			var found: AnimationNode = entry[1]
			return found
	return null


static func child_names(node: AnimationNode) -> Array:
	var out: Array = []
	for entry: Array in AnimationData.children_of(node):
		out.append(entry[0])
	return out


## Resolves a path of names from the tree root ("" is the root). Returns the
## AnimationNode or an error naming the children at the failing level.
static func resolve(tree_root: AnimationNode, path: String, key: String) -> Variant:
	var text: String = path.strip_edges().trim_prefix("/").trim_suffix("/")
	if text.is_empty() or text == ".":
		return tree_root
	var node: AnimationNode = tree_root
	var walked: PackedStringArray = PackedStringArray()
	for part: String in text.split("/"):
		var next: AnimationNode = child(node, part) if is_container(node) else null
		if next == null:
			var names: Array = child_names(node) if is_container(node) else []
			var at: String = "/".join(walked) if not walked.is_empty() else "the tree root"
			var suggestions: Array = PropertyAccess.suggest(part, names)
			return Errors.not_found(
				"%s has no node %s (%s: %s)." % [at, part, key, text],
				("Did you mean %s? " % ", ".join(PackedStringArray(suggestions)) if not suggestions.is_empty() else "") + ("Its nodes: %s." % ", ".join(PackedStringArray(names)) if not names.is_empty() else "It is a %s and has no nodes inside." % type_of(node)),
				{"path": text, "nodes": names, "suggestions": suggestions}
			)
		node = next
		walked.append(part)
	return node


## Checks a node name for a state machine or blend tree. Returns null or an
## error.
static func check_name(name: String, what: String) -> Errors.McpError:
	if name.strip_edges().is_empty():
		return Errors.invalid_params("The %s name must not be empty." % what)
	for character: String in ["/", ":", ",", "[", "\"", "%", "."]:
		if name.contains(character):
			return Errors.invalid_params("The %s name %s contains %s, which tree node names may not contain." % [what, name, character])
	return null


## The parameter prefix of a node at path ("parameters/" for the root).
static func parameter_prefix(path: String) -> String:
	var text: String = path.strip_edges().trim_prefix("/").trim_suffix("/")
	return "parameters/" if text.is_empty() else "parameters/%s/" % text


# --- structure --------------------------------------------------------------------


## The structure of node down to depth levels: {"type", "animation"?,
## "nodes"?, "transitions"?, "connections"?, "points"?, ...}.
static func describe(node: AnimationNode, depth: int) -> Dictionary:
	var out: Dictionary = {"type": type_of(node)}
	if node is AnimationNodeAnimation:
		out["animation"] = str((node as AnimationNodeAnimation).animation)
		return out
	if node is AnimationNodeStateMachine:
		var machine: AnimationNodeStateMachine = node
		var nodes: Array = []
		for name: StringName in machine.get_node_list():
			var entry: Dictionary = {"name": str(name), "position": VariantCodec.encode(machine.get_node_position(name))}
			if not RESERVED_STATES.has(str(name)):
				entry.merge(_child_entry(machine.get_node(name), depth))
			else:
				entry["type"] = str(name).to_lower()
			nodes.append(entry)
		out["nodes"] = nodes
		var transitions: Array = []
		for i: int in machine.get_transition_count():
			transitions.append(transition_entry(machine, i))
		out["transitions"] = transitions
		out["state_machine_type"] = ["root", "nested", "grouped"][machine.state_machine_type]
		out["start"] = start_targets(machine)
		out["end"] = end_sources(machine)
		return out
	if node is AnimationNodeBlendTree:
		var blend_tree: AnimationNodeBlendTree = node
		var nodes: Array = []
		for name: StringName in blend_tree.get_node_list():
			var entry: Dictionary = {"name": str(name), "position": VariantCodec.encode(blend_tree.get_node_position(name))}
			if str(name) != "output":
				entry.merge(_child_entry(blend_tree.get_node(name), depth))
				entry["inputs"] = input_names(blend_tree.get_node(name))
			else:
				entry["type"] = "output"
			nodes.append(entry)
		out["nodes"] = nodes
		out["connections"] = connections(blend_tree)
		return out
	if node is AnimationNodeBlendSpace1D or node is AnimationNodeBlendSpace2D:
		var points: Array = []
		var count: int = Params.whole(node.call("get_blend_point_count"))
		for i: int in count:
			var point_node: AnimationNode = node.call("get_blend_point_node", i)
			var entry: Dictionary = {"name": AnimationData.point_name(node as AnimationRootNode, i), "index": i, "position": VariantCodec.encode(node.call("get_blend_point_position", i))}
			entry.merge(_child_entry(point_node, depth))
			points.append(entry)
		out["points"] = points
		out["min_space"] = VariantCodec.encode(node.get("min_space"))
		out["max_space"] = VariantCodec.encode(node.get("max_space"))
		out["blend_mode"] = ["interpolated", "discrete", "discrete_carry"][Params.whole(node.get("blend_mode"))]
		return out
	var properties: Dictionary = {}
	for info: Dictionary in node.get_property_list():
		var usage: int = info["usage"]
		var name: String = str(info["name"])
		if (usage & PROPERTY_USAGE_STORAGE) == 0 or name.begins_with("resource_") or name == "script":
			continue
		properties[name] = VariantCodec.encode(node.get(name))
	if not properties.is_empty():
		out["properties"] = properties
	out["inputs"] = input_names(node)
	return out


static func _child_entry(child_node: AnimationNode, depth: int) -> Dictionary:
	if child_node == null:
		return {"type": null}
	if depth <= 1 and is_container(child_node):
		return {"type": type_of(child_node), "truncated": true}
	return describe(child_node, depth - 1)


static func input_names(node: AnimationNode) -> Array:
	var out: Array = []
	for i: int in node.get_input_count():
		out.append(node.get_input_name(i))
	return out


static func transition_entry(machine: AnimationNodeStateMachine, index: int) -> Dictionary:
	var transition: AnimationNodeStateMachineTransition = machine.get_transition(index)
	var entry: Dictionary = {
		"from": str(machine.get_transition_from(index)),
		"to": str(machine.get_transition_to(index)),
		"switch_mode": AnimationData.name_of(SWITCH_MODES, transition.switch_mode),
		"advance_mode": AnimationData.name_of(ADVANCE_MODES, transition.advance_mode),
		"xfade_time": AnimationData.short(transition.xfade_time),
		"priority": transition.priority,
		"reset": transition.reset,
	}
	if not str(transition.advance_condition).is_empty():
		entry["advance_condition"] = str(transition.advance_condition)
	if not transition.advance_expression.is_empty():
		entry["advance_expression"] = transition.advance_expression
	if transition.xfade_curve != null:
		entry["xfade_curve"] = VariantCodec.encode(transition.xfade_curve)
	if transition.break_loop_at_end:
		entry["break_loop_at_end"] = true
	return entry


static func start_targets(machine: AnimationNodeStateMachine) -> Array:
	var out: Array = []
	for i: int in machine.get_transition_count():
		if str(machine.get_transition_from(i)) == "Start":
			out.append(str(machine.get_transition_to(i)))
	return out


static func end_sources(machine: AnimationNodeStateMachine) -> Array:
	var out: Array = []
	for i: int in machine.get_transition_count():
		if str(machine.get_transition_to(i)) == "End":
			out.append(str(machine.get_transition_from(i)))
	return out


## Index of the transition from -> to, or -1.
static func find_transition(machine: AnimationNodeStateMachine, from: String, to: String) -> int:
	for i: int in machine.get_transition_count():
		if str(machine.get_transition_from(i)) == from and str(machine.get_transition_to(i)) == to:
			return i
	return -1


## [{"node", "input", "input_name", "from"}] of a blend tree.
static func connections(blend_tree: AnimationNodeBlendTree) -> Array:
	var out: Array = []
	var flat: Array = blend_tree.get("node_connections")
	var i: int = 0
	while i + 2 < flat.size():
		var node_name: String = str(flat[i])
		var input: int = Params.whole(flat[i + 1])
		var entry: Dictionary = {"node": node_name, "input": input, "from": str(flat[i + 2])}
		if node_name != "output" and blend_tree.has_node(StringName(node_name)):
			var target: AnimationNode = blend_tree.get_node(StringName(node_name))
			if input < target.get_input_count():
				entry["input_name"] = target.get_input_name(input)
		out.append(entry)
		i += 3
	return out


# --- parameters ------------------------------------------------------------------


## The settable parameters of a tree: [{"path" (without "parameters/"),
## "type", "value", "default"?}], sorted by path.
static func parameters(tree: AnimationTree) -> Array:
	var out: Array = []
	# The defaults: what a new tree on the same root starts with.
	var fresh: AnimationTree = AnimationTree.new()
	fresh.tree_root = tree.tree_root
	var defaults: Dictionary = {}
	for info: Dictionary in fresh.get_property_list():
		var default_name: String = str(info["name"])
		if default_name.begins_with("parameters/"):
			var default_value: Variant = fresh.get(default_name)
			if not default_value is Object:
				defaults[default_name] = default_value
	fresh.tree_root = null
	fresh.free()
	for info: Dictionary in tree.get_property_list():
		var name: String = str(info["name"])
		if not name.begins_with("parameters/"):
			continue
		var usage: int = info["usage"]
		if (usage & PROPERTY_USAGE_STORAGE) == 0 or (usage & READ_ONLY_USAGE) != 0:
			continue
		var value: Variant = tree.get(name)
		var entry: Dictionary = {"path": name.trim_prefix("parameters/"), "type": VariantCodec.type_name(value) if Params.whole(info["type"]) == TYPE_NIL else type_string(Params.whole(info["type"])), "value": VariantCodec.encode(value)}
		if defaults.has(name):
			entry["default"] = VariantCodec.encode(defaults[name])
		var hint: int = info["hint"]
		if hint == PROPERTY_HINT_ENUM:
			entry["options"] = Array(str(info["hint_string"]).split(","))
		out.append(entry)
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return str(a["path"]) < str(b["path"]))
	return out


## The property info of parameters/<parameter> on tree, or an error with
## suggestions.
static func parameter_info(tree: AnimationTree, parameter: String) -> Variant:
	var wanted: String = parameter.strip_edges()
	if not wanted.begins_with("parameters/"):
		wanted = "parameters/" + wanted
	var names: Array = []
	for info: Dictionary in tree.get_property_list():
		var name: String = str(info["name"])
		if not name.begins_with("parameters/"):
			continue
		var usage: int = info["usage"]
		if name == wanted:
			if (usage & READ_ONLY_USAGE) != 0 or (usage & PROPERTY_USAGE_STORAGE) == 0:
				return Errors.invalid_params(
					"%s is a read-only parameter (the tree computes it)." % wanted.trim_prefix("parameters/"),
					"Set user parameters such as conditions/<name>, <blend space>/blend_position or <blend node>/blend_amount; get_animation_tree_structure lists them."
				)
			return info
		if (usage & PROPERTY_USAGE_STORAGE) != 0 and (usage & READ_ONLY_USAGE) == 0:
			names.append(name.trim_prefix("parameters/"))
	var suggestions: Array = PropertyAccess.suggest(wanted.trim_prefix("parameters/"), names)
	return Errors.not_found(
		"The tree has no parameter %s." % wanted.trim_prefix("parameters/"),
		("Did you mean %s? " % ", ".join(PackedStringArray(suggestions)) if not suggestions.is_empty() else "") + "Its parameters: %s." % ", ".join(PackedStringArray(names.slice(0, 40))),
		{"parameter": wanted.trim_prefix("parameters/"), "suggestions": suggestions, "parameters": names}
	)


# --- problems ---------------------------------------------------------------------


## The problems of a tree: animations the player lacks, state machines
## without a start transition, states nothing reaches, a missing player.
static func problems(tree: AnimationTree, root: Node) -> Array:
	var out: Array = []
	var player: Node = tree.get_node_or_null(tree.anim_player)
	if tree.tree_root == null:
		out.append({"problem": "the tree has no root node"})
		return out
	if str(tree.anim_player).is_empty() or not player is AnimationPlayer:
		if tree.get_animation_library_list().is_empty():
			out.append({"problem": "anim_player (%s) does not point at an AnimationPlayer" % str(tree.anim_player)})
	var known: Array = []
	if player is AnimationPlayer:
		known = AnimationData.animation_names(player as AnimationPlayer)
	else:
		known = AnimationData.animation_names(tree)
	_node_problems(tree.tree_root, "", known, out, 0)
	if player != null and root != null:
		var others: Array = []
		for other: Node in root.find_children("*", "AnimationTree", true, false):
			if other != tree and (other as AnimationTree).get_node_or_null((other as AnimationTree).anim_player) == player:
				others.append(SceneAccess.node_path(root, other))
		if not others.is_empty():
			out.append({"problem": "other AnimationTrees drive the same player: %s" % ", ".join(PackedStringArray(others))})
	return out


static func _node_problems(node: AnimationNode, at: String, known: Array, out: Array, depth: int) -> void:
	if depth > MAX_DEPTH or node == null:
		return
	var label: String = at if not at.is_empty() else "(root)"
	if node is AnimationNodeAnimation:
		var name: String = str((node as AnimationNodeAnimation).animation)
		if name.is_empty():
			out.append({"node": label, "problem": "no animation is set"})
		elif not known.has(name):
			out.append({"node": label, "problem": "the player has no animation %s" % name})
		return
	if node is AnimationNodeStateMachine:
		var machine: AnimationNodeStateMachine = node
		var states: Array = []
		for state: StringName in machine.get_node_list():
			if not RESERVED_STATES.has(str(state)):
				states.append(str(state))
		var grouped: bool = machine.state_machine_type == AnimationNodeStateMachine.STATE_MACHINE_TYPE_GROUPED
		if not states.is_empty() and start_targets(machine).is_empty() and not grouped:
			out.append({"node": label, "problem": "no transition from Start, so the state machine never enters a state"})
		var reached: Dictionary = {"Start": true}
		var changed: bool = true
		while changed:
			changed = false
			for i: int in machine.get_transition_count():
				if reached.has(str(machine.get_transition_from(i))) and not reached.has(str(machine.get_transition_to(i))):
					reached[str(machine.get_transition_to(i))] = true
					changed = true
		if not grouped:
			for state: String in states:
				if not reached.has(state):
					out.append({"node": label, "state": state, "problem": "state %s cannot be reached from Start" % state})
	if node is AnimationNodeBlendTree:
		var blend_tree: AnimationNodeBlendTree = node
		var connected: bool = false
		for entry: Dictionary in connections(blend_tree):
			if entry["node"] == "output":
				connected = true
		if not connected:
			out.append({"node": label, "problem": "nothing is connected to the blend tree's output"})
	for entry: Array in AnimationData.children_of(node):
		var name: String = entry[0]
		var child_node: AnimationNode = entry[1]
		_node_problems(child_node, name if at.is_empty() else at + "/" + name, known, out, depth + 1)
