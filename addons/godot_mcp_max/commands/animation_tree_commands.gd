@tool
extends RefCounted
## AnimationTree tools: create_animation_tree, get_animation_tree_structure,
## add_state_machine_state, remove_state_machine_state,
## add_state_machine_transition, remove_state_machine_transition,
## set_blend_tree_node, set_tree_parameter.
##
## Nodes inside a tree are addressed by a path of names from the tree root:
## "" is the root, "Locomotion" a node of the root, "Locomotion/Run" a node
## inside it (core/animation_tree_data.gd). Every edit is one undo step made
## of the graph's own methods (add_node/remove_node, add_transition/
## remove_transition, connect_node/disconnect_node, add_blend_point/
## remove_blend_point), so the graph objects stay the same and the editor's
## AnimationTree panel keeps working on them. A tree root saved in its own
## .tres is edited in the editor's global history and saved there; the
## parameters always belong to the AnimationTree node (the scene). With
## game: true, get_animation_tree_structure and set_tree_parameter read and
## set the running game's tree instead (no undo, not saved).

## Blend points of AnimationNodeBlendSpace1D/2D have a name property
## (blend_point_<i>/name) from this Godot version on.
const MIN_BLEND_POINT_NAMES: String = "4.7"
const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const NodeRules := preload("res://addons/godot_mcp_max/core/node_rules.gd")
const NodeReferences := preload("res://addons/godot_mcp_max/core/node_references.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")
const AnimationData := preload("res://addons/godot_mcp_max/core/animation_data.gd")
const AnimationTreeData := preload("res://addons/godot_mcp_max/core/animation_tree_data.gd")
const AnimationEdit := preload("res://addons/godot_mcp_max/core/animation_edit.gd")
const ResourceCommands := preload("res://addons/godot_mcp_max/commands/resource_commands.gd")
const GameSession := preload("res://addons/godot_mcp_max/core/game_session.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")

const MAX_STATES: int = 200
const MAX_INSTANCE: int = 64
const GAME_CALL_TIMEOUT_MS: int = 10000
const STATE_SPACING: float = 220.0
const TRANSITION_KEYS: PackedStringArray = ["from", "to", "switch_mode", "advance_mode", "advance_condition", "advance_expression", "xfade_time", "xfade_curve", "priority", "reset", "break_loop_at_end", "both_ways"]

var _log_buffer: LogBuffer = null
var _session: GameSession = null


func _init(log_buffer: LogBuffer, session: GameSession) -> void:
	_log_buffer = log_buffer
	_session = session


func register(router: CommandRouter) -> void:
	router.register("create_animation_tree", create_animation_tree)
	router.register("get_animation_tree_structure", get_animation_tree_structure)
	router.register("add_state_machine_state", add_state_machine_state)
	router.register("remove_state_machine_state", remove_state_machine_state)
	router.register("add_state_machine_transition", add_state_machine_transition)
	router.register("remove_state_machine_transition", remove_state_machine_transition)
	router.register("set_blend_tree_node", set_blend_tree_node)
	router.register("set_tree_parameter", set_tree_parameter)


static func _finish(result: Dictionary, fields: Variant, flags: Variant) -> Dictionary:
	if fields is Dictionary:
		var field_values: Dictionary = fields
		result.merge(field_values)
	if flags is Dictionary:
		var flag_fields: Dictionary = flags
		result.merge(flag_fields)
	return result


## {"root", "flags", "tree"} for a call on an existing AnimationTree, or an
## error.
func _tree_target(params: Dictionary, edit: bool) -> Variant:
	var path_text: Variant = Params.required_string(params, "path")
	if path_text is Errors.McpError:
		return path_text
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var resolved: Variant = AnimationData.resolve_node(root, str(path_text), "path", edit)
	if resolved is Errors.McpError:
		return resolved
	var node: Node = resolved
	if not node is AnimationTree:
		var trees: Array = []
		for found: Node in root.find_children("*", "AnimationTree", true, false):
			trees.append(SceneAccess.node_path(root, found))
		return Errors.invalid_params(
			"%s is a %s, not an AnimationTree." % [SceneAccess.node_path(root, node), node.get_class()],
			"The scene's AnimationTrees: %s. create_animation_tree adds one." % (", ".join(PackedStringArray(trees)) if not trees.is_empty() else "none"),
			{"trees": trees}
		)
	return {"root": root, "flags": info["flags"], "tree": node}


## Puts edit in the mode the tree's root resource needs. Returns null or an
## error (read-only roots, a tree without a root).
static func _prepare(edit: AnimationEdit, root: Node, tree: AnimationTree) -> Errors.McpError:
	if tree.tree_root == null:
		return Errors.invalid_params(
			"%s has no tree root." % tree.name,
			"Give it one with create_animation_tree, or update_property tree_root {\"$new\": \"AnimationNodeStateMachine\"}."
		)
	var reason: String = AnimationData.read_only_reason(tree.tree_root, root)
	if not reason.is_empty():
		return Errors.invalid_params("The tree root of %s is read-only: %s." % [tree.name, reason], "Give the tree its own root, or open the file it comes from.")
	# Brings the tree's parameter map up to date before the edit. The tree
	# rebuilds it only when its property list is read; an edit (or its undo)
	# that removes a node from a blend tree the map does not know yet logs
	# "Condition !property_reference_map.has(p_oid)" (seen on Godot 4.5).
	tree.get_property_list()
	var file: String = AnimationData.saved_file(tree.tree_root, root)
	if file.is_empty():
		return null
	var writable: Variant = Paths.check_writable(file)
	if writable is Errors.McpError:
		return writable
	var owner: Resource = tree.tree_root
	if tree.tree_root.resource_path.contains("::"):
		owner = ResourceLoader.load(file)
	edit.begin_file(file, owner)
	return null


## The animation names a tree can use (its player's, else its own).
static func _known_animations(tree: AnimationTree) -> Array:
	var player: Node = tree.get_node_or_null(tree.anim_player) if tree.is_inside_tree() else null
	if player is AnimationPlayer:
		return AnimationData.animation_names(player as AnimationPlayer)
	return AnimationData.animation_names(tree)


static func _check_animation(known: Array, name: String, label: String) -> Errors.McpError:
	if known.has(name):
		return null
	var suggestions: Array = AnimationData.PropertyAccess.suggest(name, known)
	return Errors.not_found(
		"The player has no animation %s (%s)." % [name, label],
		("Did you mean %s? " % ", ".join(PackedStringArray(suggestions)) if not suggestions.is_empty() else "") + "Its animations: %s. Make one with create_animation." % (", ".join(PackedStringArray(known)) if not known.is_empty() else "none"),
		{"animation": name, "animations": known, "suggestions": suggestions}
	)


static func _machine_at(tree: AnimationTree, path: String, key: String) -> Variant:
	var resolved: Variant = AnimationTreeData.resolve(tree.tree_root, path, key)
	if resolved is Errors.McpError:
		return resolved
	var node: AnimationNode = resolved
	if not node is AnimationNodeStateMachine:
		return Errors.invalid_params(
			"%s is a %s, not a state machine." % [path if not path.is_empty() else "The tree root", AnimationTreeData.type_of(node)],
			"Address a state machine with %s (\"\" is the tree root, \"Locomotion\" a state machine inside it)." % key
		)
	return node


## A new graph node of a state type, built from a spec {"animation"?,
## "type"?, "points"?}. Returns the AnimationNode or an error.
static func _new_state(spec: Dictionary, known: Array, label: String) -> Variant:
	var animation: Variant = spec.get("animation")
	var type_raw: Variant = spec.get("type")
	if animation != null and not animation is String:
		return Errors.invalid_params("%s.animation must be an animation name." % label)
	if type_raw != null and (not type_raw is String or not AnimationTreeData.STATE_TYPES.has(str(type_raw))):
		return Errors.invalid_params("%s.type must be one of %s." % [label, ", ".join(AnimationTreeData.STATE_TYPES)], "", {"allowed": Array(AnimationTreeData.STATE_TYPES)})
	var type_name: String = str(type_raw) if type_raw != null else ("animation" if animation != null else "")
	if type_name.is_empty():
		return Errors.invalid_params("%s needs animation (an animation name) or type (%s)." % [label, ", ".join(AnimationTreeData.STATE_TYPES)])
	if type_name == "animation":
		if animation == null or str(animation).is_empty():
			return Errors.invalid_params("%s: an animation state needs animation." % label)
		var missing: Errors.McpError = _check_animation(known, str(animation), label)
		if missing != null:
			return missing
		var node: AnimationNodeAnimation = AnimationNodeAnimation.new()
		node.animation = StringName(str(animation))
		return node
	if animation != null:
		return Errors.invalid_params("%s: animation goes with type animation only; a %s gets its animations through points or its own nodes." % [label, type_name])
	var made: AnimationNode = AnimationTreeData.make(type_name)
	if spec.get("points") != null:
		if not made is AnimationNodeBlendSpace1D and not made is AnimationNodeBlendSpace2D:
			return Errors.invalid_params("%s.points goes with blend_space_1d and blend_space_2d." % label)
		var filled: Errors.McpError = _fill_points(made, spec["points"], known, label + ".points")
		if filled != null:
			return filled
	return made


## Adds blend points [{"animation", "position", "name"?}] to a new blend
## space. Returns null or an error.
static func _fill_points(space: AnimationNode, raw: Variant, known: Array, label: String) -> Errors.McpError:
	if not raw is Array:
		return Errors.invalid_params("%s must be an array of {\"animation\", \"position\"}." % label)
	var points: Array = raw
	var two_d: bool = space is AnimationNodeBlendSpace2D
	for i: int in points.size():
		if not points[i] is Dictionary:
			return Errors.invalid_params("%s[%d] must be an object {\"animation\", \"position\"}." % [label, i])
		var point: Dictionary = points[i]
		var animation: Variant = point.get("animation")
		if not animation is String or str(animation).is_empty():
			return Errors.invalid_params("%s[%d].animation is required." % [label, i])
		var missing: Errors.McpError = _check_animation(known, str(animation), "%s[%d]" % [label, i])
		if missing != null:
			return missing
		var node: AnimationNodeAnimation = AnimationNodeAnimation.new()
		node.animation = StringName(str(animation))
		var parsed: Dictionary = ValueParser.parse(point.get("position"), TYPE_VECTOR2 if two_d else TYPE_FLOAT, PROPERTY_HINT_NONE, "", "%s[%d].position" % [label, i])
		if not parsed["ok"]:
			return ValueParser.to_error(parsed, "%s[%d]" % [label, i])
		space.call("add_blend_point", node, parsed["value"])
		if point.get("name") is String:
			var name_key: String = "blend_point_%d/name" % i
			if not name_key in space:
				return Errors.unsupported_version(
					"%s[%d].name: blend points have names from Godot %s; this is %s." % [label, i, MIN_BLEND_POINT_NAMES, Engine.get_version_info()["string"]],
					"Leave name out: the point is then known by its index.",
					{"needed": MIN_BLEND_POINT_NAMES}
				)
			space.set(name_key, str(point["name"]))
	return null


## Applies transition settings of spec to transition (a new one) or records
## them in edit (an existing one, live). Returns {"condition": name or ""}
## or an error.
static func _apply_transition(transition: AnimationNodeStateMachineTransition, spec: Dictionary, edit: AnimationEdit, live: bool, label: String) -> Variant:
	var values: Dictionary = {}
	for key: String in ["switch_mode", "advance_mode"]:
		var raw: Variant = spec.get(key)
		if raw == null:
			continue
		var table: Dictionary = AnimationTreeData.SWITCH_MODES if key == "switch_mode" else AnimationTreeData.ADVANCE_MODES
		if not raw is String or not table.has(str(raw)):
			return Errors.invalid_params("%s.%s must be one of %s." % [label, key, ", ".join(PackedStringArray(table.keys()))], "", {"allowed": table.keys()})
		values[key] = table[str(raw)]
	var condition: Variant = spec.get("advance_condition")
	if condition != null:
		if not condition is String:
			return Errors.invalid_params("%s.advance_condition must be a parameter name such as \"moving\"." % label)
		var text: String = str(condition).strip_edges()
		if text.contains("/") or text.contains(":"):
			return Errors.invalid_params("%s.advance_condition is a plain name (it becomes parameters/conditions/<name>); got %s." % [label, text])
		values["advance_condition"] = StringName(text)
		if not text.is_empty() and spec.get("advance_mode") == null:
			values["advance_mode"] = AnimationTreeData.ADVANCE_MODES["auto"]
	var expression: Variant = spec.get("advance_expression")
	if expression != null:
		if not expression is String:
			return Errors.invalid_params("%s.advance_expression must be a string (a GDScript expression on the tree's advance_expression_base_node)." % label)
		if not str(expression).strip_edges().is_empty():
			if spec.get("advance_mode") == null:
				values["advance_mode"] = AnimationTreeData.ADVANCE_MODES["auto"]
		values["advance_expression"] = str(expression)
	var xfade: Variant = spec.get("xfade_time")
	if xfade != null:
		if not (xfade is float or xfade is int) or Params.num(xfade) < 0.0:
			return Errors.invalid_params("%s.xfade_time must be a number of seconds, 0 or more." % label)
		values["xfade_time"] = Params.num(xfade)
	var priority: Variant = spec.get("priority")
	if priority != null:
		if not (priority is int or priority is float) or Params.num(priority) != floorf(Params.num(priority)) or Params.num(priority) < 0:
			return Errors.invalid_params("%s.priority must be a whole number, 0 or more (lower runs first)." % label)
		values["priority"] = Params.whole(priority)
	for flag: String in ["reset", "break_loop_at_end"]:
		var raw_flag: Variant = spec.get(flag)
		if raw_flag != null:
			if not raw_flag is bool:
				return Errors.invalid_params("%s.%s must be true or false." % [label, flag])
			values[flag] = raw_flag
	if spec.get("xfade_curve") != null:
		var parsed: Dictionary = ValueParser.parse(spec["xfade_curve"], TYPE_OBJECT, PROPERTY_HINT_RESOURCE_TYPE, "Curve", label + ".xfade_curve")
		if not parsed["ok"]:
			return ValueParser.to_error(parsed, label + ".xfade_curve")
		values["xfade_curve"] = parsed["value"]
	for key: Variant in values:
		var name: String = str(key)
		if live:
			var old: Variant = transition.get(name)
			if not AnimationData.PropertyAccess.same_value(old, values[key]):
				edit.property(transition, name, values[key], old)
		else:
			transition.set(name, values[key])
	return {"condition": str(values.get("advance_condition", transition.advance_condition))}


## A new transition: from Start it advances by itself (auto), as the
## editor's state machine editor makes it; others need travel (enabled)
## unless the spec says otherwise.
static func _new_transition(from: String) -> AnimationNodeStateMachineTransition:
	var transition: AnimationNodeStateMachineTransition = AnimationNodeStateMachineTransition.new()
	if from == "Start":
		transition.advance_mode = AnimationNodeStateMachineTransition.ADVANCE_MODE_AUTO
	return transition


static func _check_transition_spec(spec: Dictionary, label: String) -> Errors.McpError:
	for key: Variant in spec:
		if not TRANSITION_KEYS.has(str(key)):
			return Errors.invalid_params("%s has an unknown field %s." % [label, str(key)], "Transitions take %s." % ", ".join(TRANSITION_KEYS))
	for key: String in ["from", "to"]:
		if not spec.get(key) is String or str(spec.get(key)).is_empty():
			return Errors.invalid_params("%s.%s is required: a state name (Start and End allowed)." % [label, key])
	return null


## Checks that from and to name states of machine. Returns null or an error.
static func _check_ends(machine: AnimationNodeStateMachine, from: String, to: String) -> Errors.McpError:
	for pair: Array in [[from, "from"], [to, "to"]]:
		var name: String = pair[0]
		if not machine.has_node(StringName(name)):
			var names: Array = []
			for state: StringName in machine.get_node_list():
				names.append(str(state))
			var suggestions: Array = AnimationData.PropertyAccess.suggest(name, names)
			return Errors.not_found(
				"The state machine has no state %s (%s)." % [name, pair[1]],
				("Did you mean %s? " % ", ".join(PackedStringArray(suggestions)) if not suggestions.is_empty() else "") + "Its states: %s." % ", ".join(PackedStringArray(names)),
				{"state": name, "states": names, "suggestions": suggestions}
			)
	if to == "Start":
		return Errors.invalid_params("No transition can lead to Start.")
	if from == "End":
		return Errors.invalid_params("No transition can leave End.")
	if from == to and not machine.allow_transition_to_self:
		return Errors.invalid_params("A transition from %s to itself needs the state machine's allow_transition_to_self." % from)
	return null


## The position right of the rightmost node of a state machine or blend tree.
static func _next_position(names: Array, position_of: Callable, skip: PackedStringArray) -> Vector2:
	var best: Vector2 = Vector2(200, 100)
	var found: bool = false
	for name: Variant in names:
		if skip.has(str(name)):
			continue
		var position: Vector2 = position_of.call(StringName(str(name)))
		if not found or position.x > best.x:
			best = position
			found = true
	return best + Vector2(STATE_SPACING, 0) if found else Vector2(400, 100)


## Makes the undo put the machine's transitions back in their present
## order (removing and adding them again appends at the end).
static func _keep_transition_order(edit: AnimationEdit, machine: AnimationNodeStateMachine) -> void:
	var listed: Array = []
	for i: int in machine.get_transition_count():
		listed.append([machine.get_transition_from(i), machine.get_transition_to(i), machine.get_transition(i)])
	for item: Array in listed:
		edit.undo_finally(machine, "remove_transition", [item[0], item[1]])
	for item: Array in listed:
		var transition: AnimationNodeStateMachineTransition = item[2]
		edit.undo_finally(machine, "add_transition", [item[0], item[1], transition])
		edit.keep_on_undo(transition)


## Makes the tree rebuild its parameter list after the change and after the
## undo (graph edits such as transitions do not always announce it).
static func _refresh(edit: AnimationEdit, tree: AnimationTree) -> void:
	if edit.is_empty():
		return
	edit.do_only(tree.tree_root, "emit_signal", [&"tree_changed"])
	edit.undo_finally(tree.tree_root, "emit_signal", [&"tree_changed"])


static func _parse_position(raw: Variant, label: String) -> Variant:
	var parsed: Dictionary = ValueParser.parse(raw, TYPE_VECTOR2, PROPERTY_HINT_NONE, "", label)
	if not parsed["ok"]:
		return ValueParser.to_error(parsed, label)
	return parsed["value"]


# --- create_animation_tree -------------------------------------------------------


## Returns {"path", "player", "root": {"type"}, "created": true, "active",
## "states", "transitions", "other_trees", "saved_as"?} plus the edit fields.
func create_animation_tree(params: Dictionary) -> Variant:
	var player_text: Variant = Params.required_string(params, "player")
	if player_text is Errors.McpError:
		return player_text
	var parent_text: Variant = Params.optional_string(params, "parent", ".")
	if parent_text is Errors.McpError:
		return parent_text
	var name_param: Variant = Params.optional_string(params, "name", "")
	if name_param is Errors.McpError:
		return name_param
	var root_type: Variant = Params.optional_enum(params, "root", "state_machine", AnimationTreeData.ROOT_TYPES)
	if root_type is Errors.McpError:
		return root_type
	var active: Variant = Params.optional_bool(params, "active", true)
	if active is Errors.McpError:
		return active
	var save_as_param: Variant = Params.optional_string(params, "save_as", "")
	if save_as_param is Errors.McpError:
		return save_as_param
	var states_raw: Variant = params.get("states")
	var transitions_raw: Variant = params.get("transitions")
	if (states_raw != null or transitions_raw != null) and root_type != "state_machine":
		return Errors.invalid_params("states and transitions build a state machine; they need root: state_machine (the default).")
	if states_raw != null and (not states_raw is Array or _size(states_raw) > MAX_STATES):
		return Errors.invalid_params("states must be an array of at most %d states {\"name\", \"animation\" or \"type\", \"position\"?}." % MAX_STATES)
	if transitions_raw != null and not transitions_raw is Array:
		return Errors.invalid_params("transitions must be an array of {\"from\", \"to\", ...}.")
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var player_resolved: Variant = AnimationData.resolve_player(root, str(player_text), false)
	if player_resolved is Errors.McpError:
		return player_resolved
	var player: AnimationPlayer = player_resolved
	var parent_resolved: Variant = SceneAccess.resolve(root, str(parent_text), "parent")
	if parent_resolved is Errors.McpError:
		return parent_resolved
	var parent: Node = parent_resolved
	var tree_name: String = str(name_param)
	if tree_name.is_empty():
		tree_name = AnimationEditNames.unique(parent, "AnimationTree")
	else:
		var bad_name: Errors.McpError = NodeRules.check_node_name(tree_name)
		if bad_name != null:
			return bad_name
		if parent.get_node_or_null(NodePath(tree_name)) != null:
			return Errors.already_exists("%s already has a child named %s." % [SceneAccess.node_path(root, parent), tree_name], "Pick another name.", {"path": tree_name})
	var save_as: String = ""
	if not str(save_as_param).is_empty():
		var writable: Variant = Paths.check_writable(str(save_as_param))
		if writable is Errors.McpError:
			return writable
		save_as = writable
		if save_as.get_extension().is_empty():
			save_as += ".tres"
		if not ["tres", "res"].has(save_as.get_extension().to_lower()):
			return Errors.invalid_params("save_as must name a .tres or .res file.")
		if Paths.file_exists(save_as):
			return Errors.already_exists("%s already exists." % save_as, "Pick another save_as path.", {"path": save_as})
	var known: Array = AnimationData.animation_names(player)
	var tree_root: AnimationRootNode = AnimationTreeData.make(str(root_type)) as AnimationRootNode
	if root_type == "animation":
		var animation: Variant = params.get("animation")
		if not animation is String or str(animation).is_empty():
			return Errors.invalid_params("root: animation needs animation: the animation it plays.")
		var missing: Errors.McpError = _check_animation(known, str(animation), "animation")
		if missing != null:
			return missing
		(tree_root as AnimationNodeAnimation).animation = StringName(str(animation))
	var made_states: Array = []
	var made_transitions: Array = []
	if tree_root is AnimationNodeStateMachine:
		var machine: AnimationNodeStateMachine = tree_root
		if states_raw is Array:
			var states: Array = states_raw
			for i: int in states.size():
				if not states[i] is Dictionary:
					return Errors.invalid_params("states[%d] must be an object {\"name\", \"animation\" or \"type\", \"position\"?}." % i)
				var spec: Dictionary = states[i]
				var state_name: Variant = spec.get("name")
				if not state_name is String:
					return Errors.invalid_params("states[%d].name is required." % i)
				var bad: Errors.McpError = AnimationTreeData.check_name(str(state_name), "state")
				if bad != null:
					return bad
				if machine.has_node(StringName(str(state_name))):
					return Errors.already_exists("states[%d]: the state %s is listed twice (or is Start or End)." % [i, str(state_name)])
				var node: Variant = _new_state(spec, known, "states[%d]" % i)
				if node is Errors.McpError:
					return node
				var position: Vector2 = Vector2(400 + i * STATE_SPACING, 100)
				if spec.get("position") != null:
					var parsed_position: Variant = _parse_position(spec["position"], "states[%d].position" % i)
					if parsed_position is Errors.McpError:
						return parsed_position
					position = parsed_position
				var state_node: AnimationNode = node
				machine.add_node(StringName(str(state_name)), state_node, position)
				made_states.append({"name": str(state_name), "type": AnimationTreeData.type_of(state_node)})
			if not states.is_empty():
				machine.set_node_position(&"End", Vector2(400 + states.size() * STATE_SPACING, 100))
		var has_start: bool = false
		if transitions_raw is Array:
			var transitions: Array = transitions_raw
			for i: int in transitions.size():
				if not transitions[i] is Dictionary:
					return Errors.invalid_params("transitions[%d] must be an object {\"from\", \"to\", ...}." % i)
				var spec: Dictionary = transitions[i]
				var bad_spec: Errors.McpError = _check_transition_spec(spec, "transitions[%d]" % i)
				if bad_spec != null:
					return bad_spec
				var pairs: Array = [[str(spec["from"]), str(spec["to"])]]
				if spec.get("both_ways") == true:
					pairs.append([str(spec["to"]), str(spec["from"])])
				for pair: Array in pairs:
					var bad_ends: Errors.McpError = _check_ends(machine, str(pair[0]), str(pair[1]))
					if bad_ends != null:
						return bad_ends
					if AnimationTreeData.find_transition(machine, str(pair[0]), str(pair[1])) >= 0:
						return Errors.already_exists("transitions[%d]: %s -> %s is listed twice." % [i, str(pair[0]), str(pair[1])])
					var transition: AnimationNodeStateMachineTransition = _new_transition(str(pair[0]))
					var applied: Variant = _apply_transition(transition, spec, null, false, "transitions[%d]" % i)
					if applied is Errors.McpError:
						return applied
					machine.add_transition(StringName(str(pair[0])), StringName(str(pair[1])), transition)
					if str(pair[0]) == "Start":
						has_start = true
		if not has_start and not made_states.is_empty():
			var first: Dictionary = made_states[0]
			machine.add_transition(&"Start", StringName(str(first["name"])), _new_transition("Start"))
		for i: int in machine.get_transition_count():
			made_transitions.append(AnimationTreeData.transition_entry(machine, i))
	var tree: AnimationTree = AnimationTree.new()
	tree.name = tree_name
	var tree_path: NodePath = NodePath(str(parent.get_path()) + "/" + tree_name)
	tree.anim_player = NodePath(NodeReferences.relative_path(tree_path, player.get_path()))
	if not save_as.is_empty():
		var dir_error: Error = DirAccess.make_dir_recursive_absolute(save_as.get_base_dir())
		if dir_error != OK:
			return Errors.internal("Could not create the folder %s: %s." % [save_as.get_base_dir(), error_string(dir_error)])
		var save_error: Error = ResourceSaver.save(tree_root, save_as)
		if save_error != OK:
			return Errors.internal("Could not save %s: %s." % [save_as, error_string(save_error)])
		await EditorFiles.file_written(save_as)
		var loaded: Resource = ResourceLoader.load(save_as)
		if not loaded is AnimationRootNode:
			return Errors.internal("%s was saved but could not be loaded back." % save_as)
		tree_root = loaded
	tree.tree_root = tree_root
	tree.active = active == true
	var other_trees: Array = []
	for other: Node in root.find_children("*", "AnimationTree", true, false):
		if (other as AnimationTree).get_node_or_null((other as AnimationTree).anim_player) == player:
			other_trees.append(SceneAccess.node_path(root, other))
	var edit: AnimationEdit = AnimationEdit.new(root)
	edit.add_node(parent, tree)
	# An active tree poses the scene in the editor: the undo puts the values
	# back after the tree is gone.
	var pose: Array = AnimationData.pose_snapshot(player)
	for item: Array in pose:
		var posed_object: Object = item[0]
		edit.undo_finally(posed_object, "set_indexed", [item[1], item[2]])
	var fields: Variant = edit.commit("Create AnimationTree %s" % tree_name)
	if fields is Errors.McpError:
		return fields
	var posed: Array = []
	if tree.active:
		# Apply the tree's first pose now rather than at the editor's next
		# frames, which a headless or idle editor runs late. The editor plays
		# an active tree on its own afterwards.
		tree.advance(0.0)
		tree.advance(0.0)
		for item: Array in pose:
			var item_object: Object = item[0]
			var item_path: NodePath = item[1]
			var now: Variant = item_object.get_indexed(item_path)
			if not AnimationData.PropertyAccess.same_value(now, item[2]):
				var posed_node: Node = item_object as Node
				posed.append({"node": SceneAccess.node_path(root, posed_node) if posed_node != null else "", "property": str(item[1]), "before": VariantCodec.encode(item[2]), "now": VariantCodec.encode(now)})
	var out: Dictionary = {
		"path": SceneAccess.node_path(root, tree),
		"player": SceneAccess.node_path(root, player),
		"anim_player": str(tree.anim_player),
		"root": {"type": AnimationTreeData.type_of(tree_root)},
		"created": true,
		"active": tree.active,
		"states": made_states,
		"transitions": made_transitions,
		"other_trees": other_trees,
	}
	if not save_as.is_empty():
		out["saved_as"] = save_as
	if not posed.is_empty():
		out["posed"] = posed
		var has_reset: bool = player.has_animation(&"RESET")
		out["warnings"] = ["The active tree changed %d animated values in the editor (posed); they are saved with the scene as they are now%s. Undo puts them back." % [posed.size(), "" if not has_reset else ", unless the RESET animation restores them on save (reset_on_save)"]]
		if not has_reset:
			out["hint"] = "Make a RESET animation with the rest values (create_animation name RESET, one key each at 0) so saving restores them, or create the tree with active: false."
	return _finish(out, fields, info["flags"])


## Unique child names, as the editor makes them.
class AnimationEditNames:
	static func unique(parent: Node, base: String) -> String:
		if parent.get_node_or_null(NodePath(base)) == null:
			return base
		var number: int = 2
		while parent.get_node_or_null(NodePath("%s%d" % [base, number])) != null:
			number += 1
		return "%s%d" % [base, number]


# --- get_animation_tree_structure ------------------------------------------------


## Returns {"path", "player", "active", "node", "root": {...},
## "parameters": [...], "problems": [...], "game"?: {...}}.
func get_animation_tree_structure(params: Dictionary) -> Variant:
	var node_param: Variant = Params.optional_string(params, "node", "")
	if node_param is Errors.McpError:
		return node_param
	var depth: Variant = Params.optional_int(params, "depth", 3, 1, 16)
	if depth is Errors.McpError:
		return depth
	var game: Variant = Params.optional_bool(params, "game", false)
	if game is Errors.McpError:
		return game
	var addressed: Variant = await _tree_target(params, false)
	if addressed is Errors.McpError:
		return addressed
	var info: Dictionary = addressed
	var root: Node = info["root"]
	var tree: AnimationTree = info["tree"]
	var player: Node = tree.get_node_or_null(tree.anim_player)
	var out: Dictionary = {
		"path": SceneAccess.node_path(root, tree),
		"player": null,
		"anim_player": str(tree.anim_player),
		"active": tree.active,
		"node": str(node_param),
		"root": null,
		"parameters": AnimationTreeData.parameters(tree),
		"problems": AnimationTreeData.problems(tree, root),
	}
	if player != null and (player == root or root.is_ancestor_of(player)):
		out["player"] = SceneAccess.node_path(root, player)
	if tree.tree_root != null:
		var file: String = AnimationData.saved_file(tree.tree_root, root)
		if not file.is_empty():
			out["file"] = file
		var resolved: Variant = AnimationTreeData.resolve(tree.tree_root, str(node_param), "node")
		if resolved is Errors.McpError:
			return resolved
		var described_node: AnimationNode = resolved
		out["root"] = AnimationTreeData.describe(described_node, Params.whole(depth))
	if game == true:
		var live: Variant = await _game_call("get_animation_tree_state", {"path": SceneAccess.node_path(root, tree), "instance": params.get("instance")})
		if live is Errors.McpError:
			return live
		out["game"] = live
	return _finish(out, {}, info["flags"])


## Forwards a call to the running game. Returns the game's result or an
## error (game_not_running when no game runs).
func _game_call(method: String, params: Dictionary) -> Variant:
	var instance: Variant = Params.optional_int(params, "instance", 0, 0, MAX_INSTANCE)
	if instance is Errors.McpError:
		return instance
	var forwarded: Dictionary = params.duplicate()
	for key: String in ["game", "instance", "scene"]:
		forwarded.erase(key)
	return await _session.call_game(method, forwarded, GAME_CALL_TIMEOUT_MS, Params.whole(instance))


# --- add_state_machine_state -----------------------------------------------------


## Returns {"path", "machine", "state": {"name", "type", "animation"?,
## "position"}, "start_transition"} plus the edit fields.
func add_state_machine_state(params: Dictionary) -> Variant:
	var name_param: Variant = Params.required_string(params, "name")
	if name_param is Errors.McpError:
		return name_param
	var machine_param: Variant = Params.optional_string(params, "machine", "")
	if machine_param is Errors.McpError:
		return machine_param
	var start: Variant = Params.optional_bool(params, "start", false)
	if start is Errors.McpError:
		return start
	var bad: Errors.McpError = AnimationTreeData.check_name(str(name_param), "state")
	if bad != null:
		return bad
	if AnimationTreeData.RESERVED_STATES.has(str(name_param)):
		return Errors.invalid_params("%s is a built-in state of every state machine." % str(name_param))
	var addressed: Variant = await _tree_target(params, true)
	if addressed is Errors.McpError:
		return addressed
	var info: Dictionary = addressed
	var root: Node = info["root"]
	var tree: AnimationTree = info["tree"]
	var edit: AnimationEdit = AnimationEdit.new(root)
	var mode_error: Errors.McpError = _prepare(edit, root, tree)
	if mode_error != null:
		return mode_error
	var machine_variant: Variant = _machine_at(tree, str(machine_param), "machine")
	if machine_variant is Errors.McpError:
		return machine_variant
	var machine: AnimationNodeStateMachine = machine_variant
	var state_name: StringName = StringName(str(name_param))
	if machine.has_node(state_name):
		return Errors.already_exists(
			"The state machine already has a state %s." % state_name,
			"Pick another name, or remove it first with remove_state_machine_state.",
			{"state": str(state_name)}
		)
	var spec: Dictionary = {}
	for key: String in ["animation", "type", "points"]:
		if params.get(key) != null:
			spec[key] = params[key]
	var node: Variant = _new_state(spec, _known_animations(tree), "state")
	if node is Errors.McpError:
		return node
	var position: Vector2 = _next_position(Array(machine.get_node_list()), machine.get_node_position, PackedStringArray())
	if params.get("position") != null:
		var parsed: Variant = _parse_position(params["position"], "position")
		if parsed is Errors.McpError:
			return parsed
		position = parsed
	edit.pair(machine, "add_node", [state_name, node, position], machine, "remove_node", [state_name])
	var new_state: AnimationNode = node
	edit.keep_on_do(new_state)
	var start_transition: bool = false
	if start == true:
		if AnimationTreeData.find_transition(machine, "Start", str(state_name)) < 0:
			var transition: AnimationNodeStateMachineTransition = _new_transition("Start")
			edit.pair(machine, "add_transition", [&"Start", state_name, transition], machine, "remove_transition", [&"Start", state_name])
			edit.keep_on_do(transition)
			start_transition = true
	_refresh(edit, tree)
	var fields: Variant = edit.commit("Add State %s" % state_name)
	if fields is Errors.McpError:
		return fields
	var state: Dictionary = {"name": str(state_name), "type": AnimationTreeData.type_of(new_state), "position": VariantCodec.encode(position)}
	if new_state is AnimationNodeAnimation:
		var animation_state: AnimationNodeAnimation = new_state
		state["animation"] = str(animation_state.animation)
	return _finish({"path": SceneAccess.node_path(root, tree), "machine": str(machine_param), "state": state, "start_transition": start_transition}, fields, info["flags"])


# --- remove_state_machine_state --------------------------------------------------


## Returns {"path", "machine", "removed": {"name", "type"},
## "transitions_removed": [...]} plus the edit fields.
func remove_state_machine_state(params: Dictionary) -> Variant:
	var name_param: Variant = Params.required_string(params, "name")
	if name_param is Errors.McpError:
		return name_param
	var machine_param: Variant = Params.optional_string(params, "machine", "")
	if machine_param is Errors.McpError:
		return machine_param
	if AnimationTreeData.RESERVED_STATES.has(str(name_param)):
		return Errors.invalid_params("%s is a built-in state and cannot be removed." % str(name_param))
	var addressed: Variant = await _tree_target(params, true)
	if addressed is Errors.McpError:
		return addressed
	var info: Dictionary = addressed
	var root: Node = info["root"]
	var tree: AnimationTree = info["tree"]
	var edit: AnimationEdit = AnimationEdit.new(root)
	var mode_error: Errors.McpError = _prepare(edit, root, tree)
	if mode_error != null:
		return mode_error
	var machine_variant: Variant = _machine_at(tree, str(machine_param), "machine")
	if machine_variant is Errors.McpError:
		return machine_variant
	var machine: AnimationNodeStateMachine = machine_variant
	var state_name: StringName = StringName(str(name_param))
	if not machine.has_node(state_name):
		var bad: Errors.McpError = _check_ends(machine, str(state_name), "End")
		return bad if bad != null else Errors.not_found("No state %s." % state_name)
	var node: AnimationNode = machine.get_node(state_name)
	var position: Vector2 = machine.get_node_position(state_name)
	var removed_transitions: Array = []
	for i: int in machine.get_transition_count():
		var from: StringName = machine.get_transition_from(i)
		var to: StringName = machine.get_transition_to(i)
		if from == state_name or to == state_name:
			removed_transitions.append(AnimationTreeData.transition_entry(machine, i))
			var transition: AnimationNodeStateMachineTransition = machine.get_transition(i)
			edit.pair(machine, "remove_transition", [from, to], machine, "add_transition", [from, to, transition])
			edit.keep_on_undo(transition)
	edit.pair(machine, "remove_node", [state_name], machine, "add_node", [state_name, node, position])
	edit.keep_on_undo(node)
	_keep_transition_order(edit, machine)
	_refresh(edit, tree)
	var fields: Variant = edit.commit("Remove State %s" % state_name)
	if fields is Errors.McpError:
		return fields
	return _finish({
		"path": SceneAccess.node_path(root, tree),
		"machine": str(machine_param),
		"removed": {"name": str(state_name), "type": AnimationTreeData.type_of(node)},
		"transitions_removed": removed_transitions,
	}, fields, info["flags"])


# --- add_state_machine_transition ------------------------------------------------


## Returns {"path", "machine", "transitions": [...], "replaced",
## "condition_parameter"?} plus the edit fields.
func add_state_machine_transition(params: Dictionary) -> Variant:
	var machine_param: Variant = Params.optional_string(params, "machine", "")
	if machine_param is Errors.McpError:
		return machine_param
	var spec: Dictionary = {}
	for key: String in TRANSITION_KEYS:
		if params.get(key) != null:
			spec[key] = params[key]
	var bad_spec: Errors.McpError = _check_transition_spec(spec, "transition")
	if bad_spec != null:
		bad_spec.message = bad_spec.message.replace("transition.", "")
		return bad_spec
	var both: Variant = Params.optional_bool(params, "both_ways", false)
	if both is Errors.McpError:
		return both
	var addressed: Variant = await _tree_target(params, true)
	if addressed is Errors.McpError:
		return addressed
	var info: Dictionary = addressed
	var root: Node = info["root"]
	var tree: AnimationTree = info["tree"]
	var edit: AnimationEdit = AnimationEdit.new(root)
	var mode_error: Errors.McpError = _prepare(edit, root, tree)
	if mode_error != null:
		return mode_error
	var machine_variant: Variant = _machine_at(tree, str(machine_param), "machine")
	if machine_variant is Errors.McpError:
		return machine_variant
	var machine: AnimationNodeStateMachine = machine_variant
	var pairs: Array = [[str(spec["from"]), str(spec["to"])]]
	if both == true:
		pairs.append([str(spec["to"]), str(spec["from"])])
	var replaced: bool = false
	var condition: String = ""
	var touched: Array = []
	for pair: Array in pairs:
		var from: String = pair[0]
		var to: String = pair[1]
		var bad_ends: Errors.McpError = _check_ends(machine, from, to)
		if bad_ends != null:
			return bad_ends
		var index: int = AnimationTreeData.find_transition(machine, from, to)
		var applied: Variant = null
		if index >= 0:
			replaced = true
			applied = _apply_transition(machine.get_transition(index), spec, edit, true, "transition")
		else:
			var transition: AnimationNodeStateMachineTransition = _new_transition(from)
			applied = _apply_transition(transition, spec, edit, false, "transition")
			if applied is Errors.McpError:
				return applied
			edit.pair(machine, "add_transition", [StringName(from), StringName(to), transition], machine, "remove_transition", [StringName(from), StringName(to)])
			edit.keep_on_do(transition)
		if applied is Errors.McpError:
			return applied
		var applied_info: Dictionary = applied
		condition = str(applied_info["condition"])
		touched.append([from, to])
	_refresh(edit, tree)
	var fields: Variant = edit.commit("Add Transition %s -> %s" % [str(spec["from"]), str(spec["to"])])
	if fields is Errors.McpError:
		return fields
	var transitions: Array = []
	for pair: Array in touched:
		var index: int = AnimationTreeData.find_transition(machine, str(pair[0]), str(pair[1]))
		if index >= 0:
			transitions.append(AnimationTreeData.transition_entry(machine, index))
	var out: Dictionary = {"path": SceneAccess.node_path(root, tree), "machine": str(machine_param), "transitions": transitions, "replaced": replaced}
	if not condition.is_empty():
		var prefix: String = AnimationTreeData.parameter_prefix(str(machine_param))
		out["condition_parameter"] = (prefix + "conditions/" + condition).trim_prefix("parameters/")
	return _finish(out, fields, info["flags"])


# --- remove_state_machine_transition ---------------------------------------------


## Returns {"path", "machine", "removed": [...]} plus the edit fields.
func remove_state_machine_transition(params: Dictionary) -> Variant:
	var machine_param: Variant = Params.optional_string(params, "machine", "")
	if machine_param is Errors.McpError:
		return machine_param
	var from_param: Variant = Params.required_string(params, "from")
	if from_param is Errors.McpError:
		return from_param
	var to_param: Variant = Params.required_string(params, "to")
	if to_param is Errors.McpError:
		return to_param
	var both: Variant = Params.optional_bool(params, "both_ways", false)
	if both is Errors.McpError:
		return both
	var addressed: Variant = await _tree_target(params, true)
	if addressed is Errors.McpError:
		return addressed
	var info: Dictionary = addressed
	var root: Node = info["root"]
	var tree: AnimationTree = info["tree"]
	var edit: AnimationEdit = AnimationEdit.new(root)
	var mode_error: Errors.McpError = _prepare(edit, root, tree)
	if mode_error != null:
		return mode_error
	var machine_variant: Variant = _machine_at(tree, str(machine_param), "machine")
	if machine_variant is Errors.McpError:
		return machine_variant
	var machine: AnimationNodeStateMachine = machine_variant
	var pairs: Array = [[str(from_param), str(to_param)]]
	if both == true:
		pairs.append([str(to_param), str(from_param)])
	var removed: Array = []
	for pair: Array in pairs:
		var index: int = AnimationTreeData.find_transition(machine, str(pair[0]), str(pair[1]))
		if index < 0:
			var existing: Array = []
			for i: int in machine.get_transition_count():
				existing.append("%s -> %s" % [machine.get_transition_from(i), machine.get_transition_to(i)])
			return Errors.not_found(
				"There is no transition %s -> %s." % [str(pair[0]), str(pair[1])],
				"The transitions: %s." % (", ".join(PackedStringArray(existing)) if not existing.is_empty() else "none"),
				{"transitions": existing}
			)
		removed.append(AnimationTreeData.transition_entry(machine, index))
		var transition: AnimationNodeStateMachineTransition = machine.get_transition(index)
		edit.pair(machine, "remove_transition", [StringName(str(pair[0])), StringName(str(pair[1]))], machine, "add_transition", [StringName(str(pair[0])), StringName(str(pair[1])), transition])
		edit.keep_on_undo(transition)
	_keep_transition_order(edit, machine)
	_refresh(edit, tree)
	var fields: Variant = edit.commit("Remove Transition %s -> %s" % [str(from_param), str(to_param)])
	if fields is Errors.McpError:
		return fields
	return _finish({"path": SceneAccess.node_path(root, tree), "machine": str(machine_param), "removed": removed}, fields, info["flags"])


# --- set_blend_tree_node ---------------------------------------------------------


## Returns {"path", "tree", "node": {...}, "created" | "updated" |
## "removed": true, "replaced"?, "connections": [...],
## "connections_removed"?} plus the edit fields.
func set_blend_tree_node(params: Dictionary) -> Variant:
	var name_param: Variant = Params.required_string(params, "name")
	if name_param is Errors.McpError:
		return name_param
	var tree_param: Variant = Params.optional_string(params, "tree", "")
	if tree_param is Errors.McpError:
		return tree_param
	var remove: Variant = Params.optional_bool(params, "remove", false)
	if remove is Errors.McpError:
		return remove
	var type_param: Variant = params.get("type")
	if type_param != null and (not type_param is String or not AnimationTreeData.NODE_TYPES.has(str(type_param))):
		return Errors.invalid_params("type must be one of %s." % ", ".join(PackedStringArray(AnimationTreeData.NODE_TYPES.keys())), "", {"allowed": AnimationTreeData.NODE_TYPES.keys()})
	var node_name: String = str(name_param)
	if node_name == "output":
		return Errors.invalid_params("output is the blend tree's own output node; connect to it with connect_to {\"node\": \"output\"}.")
	var bad: Errors.McpError = AnimationTreeData.check_name(node_name, "node")
	if bad != null:
		return bad
	var addressed: Variant = await _tree_target(params, true)
	if addressed is Errors.McpError:
		return addressed
	var info: Dictionary = addressed
	var root: Node = info["root"]
	var tree: AnimationTree = info["tree"]
	var edit: AnimationEdit = AnimationEdit.new(root)
	var mode_error: Errors.McpError = _prepare(edit, root, tree)
	if mode_error != null:
		return mode_error
	var resolved: Variant = AnimationTreeData.resolve(tree.tree_root, str(tree_param), "tree")
	if resolved is Errors.McpError:
		return resolved
	if not resolved is AnimationNodeBlendTree:
		return Errors.invalid_params(
			"%s is a %s, not a blend tree." % [str(tree_param) if not str(tree_param).is_empty() else "The tree root", AnimationTreeData.type_of(_node(resolved))],
			"Address a blend tree with tree (\"\" is the tree root)."
		)
	var blend_tree: AnimationNodeBlendTree = resolved
	var exists: bool = blend_tree.has_node(StringName(node_name))
	var old_connections: Array = AnimationTreeData.connections(blend_tree)
	var out: Dictionary = {"path": SceneAccess.node_path(root, tree), "tree": str(tree_param)}
	if remove == true:
		if not exists:
			return _no_blend_node(blend_tree, node_name)
		var removed_node: AnimationNode = blend_tree.get_node(StringName(node_name))
		var position: Vector2 = blend_tree.get_node_position(StringName(node_name))
		var taken: Array = []
		for entry: Dictionary in old_connections:
			if entry["node"] == node_name or entry["from"] == node_name:
				taken.append(entry)
				if entry["node"] != node_name:
					# Connections into other nodes come back on undo.
					edit.pair(blend_tree, "disconnect_node", [StringName(str(entry["node"])), Params.whole(entry["input"])], blend_tree, "connect_node", [StringName(str(entry["node"])), Params.whole(entry["input"]), StringName(node_name)])
		var reconnect: Array = []
		for entry: Dictionary in taken:
			if entry["node"] == node_name:
				reconnect.append(entry)
		# Undo runs in reverse: the node comes back, then its inputs.
		for entry: Dictionary in reconnect:
			edit.undo_only(blend_tree, "connect_node", [StringName(node_name), Params.whole(entry["input"]), StringName(str(entry["from"]))])
		edit.pair(blend_tree, "remove_node", [StringName(node_name)], blend_tree, "add_node", [StringName(node_name), removed_node, position])
		edit.keep_on_undo(removed_node)
		_refresh(edit, tree)
		var fields_removed: Variant = edit.commit("Remove Blend Node %s" % node_name)
		if fields_removed is Errors.McpError:
			return fields_removed
		out["node"] = {"name": node_name, "type": AnimationTreeData.type_of(removed_node)}
		out["removed"] = true
		out["connections_removed"] = taken
		out["connections"] = AnimationTreeData.connections(blend_tree)
		return _finish(out, fields_removed, info["flags"])
	var known: Array = _known_animations(tree)
	var animation: Variant = params.get("animation")
	if animation != null and (not animation is String or str(animation).is_empty()):
		return Errors.invalid_params("animation must be an animation name.")
	var type_name: String = str(type_param) if type_param != null else ""
	if type_name.is_empty() and animation != null and not exists:
		type_name = "animation"
	var node: AnimationNode = null
	var created: bool = false
	var replaced: bool = false
	if exists:
		node = blend_tree.get_node(StringName(node_name))
		if not type_name.is_empty() and AnimationTreeData.type_of(node) != type_name:
			replaced = true
	elif type_name.is_empty():
		return Errors.invalid_params(
			"The blend tree has no node %s; pass type to add one (%s)." % [node_name, ", ".join(PackedStringArray(AnimationTreeData.NODE_TYPES.keys()))],
			"", {"nodes": AnimationTreeData.child_names(blend_tree)}
		)
	var fresh: AnimationNode = null
	if not exists or replaced:
		fresh = AnimationTreeData.make(type_name)
		created = not exists
	var target_node: AnimationNode = fresh if fresh != null else node
	var live: bool = fresh == null
	if animation != null:
		if not target_node is AnimationNodeAnimation:
			return Errors.invalid_params("animation goes with nodes of type animation; %s is a %s." % [node_name, AnimationTreeData.type_of(target_node)])
		var missing: Errors.McpError = _check_animation(known, str(animation), "animation")
		if missing != null:
			return missing
	var inputs: Variant = params.get("inputs")
	if inputs != null:
		if not target_node is AnimationNodeTransition:
			return Errors.invalid_params("inputs sets the input count of a transition node; %s is a %s." % [node_name, AnimationTreeData.type_of(target_node)])
		if not (inputs is int or inputs is float) or Params.num(inputs) != floorf(Params.num(inputs)) or Params.whole(inputs) < 1 or Params.whole(inputs) > 64:
			return Errors.invalid_params("inputs must be a whole number from 1 to 64.")
	var properties: Variant = params.get("properties")
	if properties != null and not properties is Dictionary:
		return Errors.invalid_params("properties must be an object of property names and values.")
	# Values on a scratch copy first, so a bad one changes nothing.
	var scratch: AnimationNode = target_node.duplicate() as AnimationNode if live else target_node
	var assignments: Array = []
	if animation != null:
		assignments.append(["animation", StringName(str(animation))])
	if inputs != null:
		assignments.append(["input_count", Params.whole(inputs)])
	for pair: Array in assignments:
		scratch.set(str(pair[0]), pair[1])
	if properties is Dictionary:
		var property_values: Dictionary = properties
		for key: Variant in property_values:
			var planned: Variant = ResourceCommands._plan(scratch, "", str(key), property_values[key], "properties.%s" % str(key))
			if planned is Errors.McpError:
				return planned
			var plan: Dictionary = planned
			ResourceCommands._apply(plan)
			var planned_object: Object = plan["object"]
			assignments.append([str(plan["property"]), planned_object.get(str(plan["property"]))])
	var position_value: Variant = null
	if params.get("position") != null:
		position_value = _parse_position(params["position"], "position")
		if position_value is Errors.McpError:
			return position_value
	# Connections: [[node, input, from], ...] after the call.
	var planned_connections: Array = []
	for entry: Dictionary in old_connections:
		if replaced and entry["node"] == node_name:
			continue
		planned_connections.append([str(entry["node"]), Params.whole(entry["input"]), str(entry["from"])])
	var input_count: int = scratch.get_input_count()
	var connect_raw: Variant = params.get("connect")
	if connect_raw != null:
		if not connect_raw is Array:
			return Errors.invalid_params("connect must be an array of {\"input\": <index or name>, \"from\": <node name>}.")
		var connect_list: Array = connect_raw
		for i: int in connect_list.size():
			var item: Variant = connect_list[i]
			if not item is Dictionary:
				return Errors.invalid_params("connect[%d] must be an object {\"input\", \"from\"}." % i)
			var link: Dictionary = item
			var input_index: Variant = _input_index(scratch, link.get("input"), "connect[%d].input" % i)
			if input_index is Errors.McpError:
				return input_index
			var from: Variant = link.get("from")
			if not from is String or (not blend_tree.has_node(StringName(str(from))) and str(from) != node_name) or str(from) == "output":
				return _no_blend_node(blend_tree, str(from), "connect[%d].from" % i)
			planned_connections = planned_connections.filter(func(c: Array) -> bool: return not (c[0] == node_name and c[1] == input_index))
			planned_connections.append([node_name, Params.whole(input_index), str(from)])
	var connect_to: Variant = params.get("connect_to")
	if connect_to != null:
		if not connect_to is Dictionary:
			return Errors.invalid_params("connect_to must be an object {\"node\": <node name or \"output\">, \"input\": <index or name>}.")
		var link_to: Dictionary = connect_to
		var to_name: Variant = link_to.get("node")
		if not to_name is String or (str(to_name) != "output" and not blend_tree.has_node(StringName(str(to_name)))):
			return _no_blend_node(blend_tree, str(to_name), "connect_to.node")
		var to_index: Variant = 0
		if str(to_name) != "output":
			to_index = _input_index(blend_tree.get_node(StringName(str(to_name))), link_to.get("input", 0), "connect_to.input")
			if to_index is Errors.McpError:
				return to_index
		planned_connections = planned_connections.filter(func(c: Array) -> bool: return not (c[0] == str(to_name) and c[1] == to_index))
		planned_connections.append([str(to_name), Params.whole(to_index), node_name])
	for c: Array in planned_connections:
		if c[0] == node_name and Params.whole(c[1]) >= input_count:
			return Errors.invalid_params("%s has %d inputs; input %d does not exist." % [node_name, input_count, Params.whole(c[1])])
	var cycle: String = _find_cycle(planned_connections)
	if not cycle.is_empty():
		return Errors.invalid_params("The connections would make a cycle: %s." % cycle, "A blend tree must flow from animations to output without loops.")
	# Record: node changes first, then connections.
	if fresh != null:
		for pair: Array in assignments:
			fresh.set(str(pair[0]), pair[1])
		var position: Vector2 = _next_position(Array(blend_tree.get_node_list()), blend_tree.get_node_position, PackedStringArray(["output"]))
		if replaced:
			position = blend_tree.get_node_position(StringName(node_name))
		if position_value != null:
			position = position_value
		if replaced:
			for entry: Dictionary in old_connections:
				if entry["from"] == node_name:
					edit.pair(blend_tree, "disconnect_node", [StringName(str(entry["node"])), Params.whole(entry["input"])], blend_tree, "connect_node", [StringName(str(entry["node"])), Params.whole(entry["input"]), StringName(node_name)])
			for entry: Dictionary in old_connections:
				if entry["node"] == node_name:
					edit.undo_only(blend_tree, "connect_node", [StringName(node_name), Params.whole(entry["input"]), StringName(str(entry["from"]))])
			edit.pair(blend_tree, "remove_node", [StringName(node_name)], blend_tree, "add_node", [StringName(node_name), node, blend_tree.get_node_position(StringName(node_name))])
			edit.keep_on_undo(node)
		edit.pair(blend_tree, "add_node", [StringName(node_name), fresh, position], blend_tree, "remove_node", [StringName(node_name)])
		edit.keep_on_do(fresh)
	else:
		for pair: Array in assignments:
			var old: Variant = node.get(str(pair[0]))
			if not AnimationData.PropertyAccess.same_value(old, pair[1]):
				edit.property(node, str(pair[0]), pair[1], old)
		if position_value != null and blend_tree.get_node_position(StringName(node_name)) != position_value:
			edit.pair(blend_tree, "set_node_position", [StringName(node_name), position_value], blend_tree, "set_node_position", [StringName(node_name), blend_tree.get_node_position(StringName(node_name))])
	var current: Array = []
	for entry: Dictionary in old_connections:
		if replaced and (entry["node"] == node_name or entry["from"] == node_name):
			continue
		current.append([str(entry["node"]), Params.whole(entry["input"]), str(entry["from"])])
	for c: Array in current:
		if not _has_connection(planned_connections, c):
			edit.pair(blend_tree, "disconnect_node", [StringName(str(c[0])), Params.whole(c[1])], blend_tree, "connect_node", [StringName(str(c[0])), Params.whole(c[1]), StringName(str(c[2]))])
	# A connection replaced by a new one into the same input was disconnected
	# above, and its undo reconnects it after the new one is gone.
	for c: Array in planned_connections:
		if not _has_connection(current, c):
			edit.pair(blend_tree, "connect_node", [StringName(str(c[0])), Params.whole(c[1]), StringName(str(c[2]))], blend_tree, "disconnect_node", [StringName(str(c[0])), Params.whole(c[1])])
	_refresh(edit, tree)
	var fields: Variant = edit.commit("Set Blend Node %s" % node_name)
	if fields is Errors.McpError:
		return fields
	var final_node: AnimationNode = blend_tree.get_node(StringName(node_name))
	var described: Dictionary = {"name": node_name, "position": VariantCodec.encode(blend_tree.get_node_position(StringName(node_name)))}
	described.merge(AnimationTreeData.describe(final_node, 1))
	out["node"] = described
	if created:
		out["created"] = true
	else:
		out["updated"] = true
	if replaced:
		out["replaced"] = true
	out["connections"] = AnimationTreeData.connections(blend_tree)
	return _finish(out, fields, info["flags"])


static func _size(value: Variant) -> int:
	var list: Array = value
	return list.size()


static func _node(value: Variant) -> AnimationNode:
	var node: AnimationNode = value
	return node


static func _has_connection(list: Array, c: Array) -> bool:
	for item: Array in list:
		if item[0] == c[0] and Params.whole(item[1]) == Params.whole(c[1]) and item[2] == c[2]:
			return true
	return false


static func _no_blend_node(blend_tree: AnimationNodeBlendTree, name: String, key: String = "name") -> Errors.McpError:
	var names: Array = AnimationTreeData.child_names(blend_tree)
	var suggestions: Array = AnimationData.PropertyAccess.suggest(name, names)
	return Errors.not_found(
		"The blend tree has no node %s (%s)." % [name, key],
		("Did you mean %s? " % ", ".join(PackedStringArray(suggestions)) if not suggestions.is_empty() else "") + "Its nodes: %s." % (", ".join(PackedStringArray(names)) if not names.is_empty() else "none"),
		{"nodes": names, "suggestions": suggestions}
	)


## The input index of node for an index or an input name. Returns an int or
## an error.
static func _input_index(node: AnimationNode, raw: Variant, label: String) -> Variant:
	var count: int = node.get_input_count()
	var names: Array = AnimationTreeData.input_names(node)
	if raw is int or raw is float:
		var number: float = Params.num(raw)
		if number == floorf(number) and number >= 0 and int(number) < count:
			return int(number)
	elif raw is String:
		var index: int = names.find(str(raw))
		if index >= 0:
			return index
	return Errors.invalid_params(
		"%s must name an input of the node: an index from 0 to %d or one of %s." % [label, count - 1, ", ".join(PackedStringArray(names))] if count > 0 else "%s: the node has no inputs." % label,
		"", {"inputs": names}
	)


## A description of a cycle in the connections ("" when there is none).
static func _find_cycle(connections: Array) -> String:
	var edges: Dictionary = {}
	for c: Array in connections:
		var into: String = str(c[0])
		if not edges.has(into):
			edges[into] = []
		var into_edges: Array = edges[into]
		into_edges.append(str(c[2]))
	for start: Variant in edges:
		var stack: Array = [[str(start), [str(start)]]]
		var guard: int = 0
		while not stack.is_empty() and guard < 10000:
			guard += 1
			var item: Array = stack.pop_back()
			var at: String = item[0]
			var trail: Array = item[1]
			for next: Variant in edges.get(at, []):
				if str(next) == str(start):
					return " <- ".join(PackedStringArray(trail + [str(start)]))
				if not trail.has(str(next)):
					stack.append([str(next), trail + [str(next)]])
	return ""


# --- set_tree_parameter ----------------------------------------------------------


## Returns {"path", "changes": [{"parameter", "old_value", "value"}]} plus
## the edit fields; with game: true {"path", "changes", "game": true,
## "travel"?}.
func set_tree_parameter(params: Dictionary) -> Variant:
	var game: Variant = Params.optional_bool(params, "game", false)
	if game is Errors.McpError:
		return game
	var values: Variant = _requested_parameters(params)
	if values is Errors.McpError:
		return values
	var requested: Dictionary = values
	if game != true and (params.get("travel") != null or params.get("start") != null):
		return Errors.invalid_params("travel and start act on the running game; pass game: true.")
	if requested.is_empty() and params.get("travel") == null and params.get("start") == null:
		return Errors.invalid_params("Pass parameter and value, or parameters (an object of parameter to value).")
	if game == true:
		var path_text: Variant = Params.required_string(params, "path")
		if path_text is Errors.McpError:
			return path_text
		var target: Variant = await SceneAccess.target(params, _log_buffer)
		if target is Errors.McpError:
			return target
		var info_game: Dictionary = target
		var root_game: Node = info_game["root"]
		var forwarded: Dictionary = {"path": str(path_text), "parameters": requested, "instance": params.get("instance")}
		var tree_node: Node = root_game.get_node_or_null(NodePath(str(path_text).trim_prefix("./")))
		if tree_node != null:
			forwarded["path"] = SceneAccess.node_path(root_game, tree_node)
		for key: String in ["travel", "start"]:
			if params.get(key) != null:
				forwarded[key] = params[key]
		return await _game_call("set_animation_tree_parameter", forwarded)
	var addressed: Variant = await _tree_target(params, true)
	if addressed is Errors.McpError:
		return addressed
	var info: Dictionary = addressed
	var root: Node = info["root"]
	var tree: AnimationTree = info["tree"]
	var edit: AnimationEdit = AnimationEdit.new(root)
	var changes: Array = []
	for key: Variant in requested:
		var property: Variant = AnimationTreeData.parameter_info(tree, str(key))
		if property is Errors.McpError:
			return property
		var property_info: Dictionary = property
		var name: String = str(property_info["name"])
		var parsed: Dictionary = ValueParser.parse_property(requested[key], property_info, "parameters.%s" % str(key))
		if not parsed["ok"]:
			return ValueParser.to_error(parsed, "the parameter %s" % name.trim_prefix("parameters/"))
		var old: Variant = tree.get(name)
		var entry: Dictionary = {"parameter": name.trim_prefix("parameters/"), "old_value": VariantCodec.encode(old), "value": VariantCodec.encode(parsed["value"])}
		if AnimationData.PropertyAccess.same_value(old, parsed["value"]):
			entry["unchanged"] = true
		else:
			edit.property(tree, name, parsed["value"], old)
		changes.append(entry)
	var fields: Variant = edit.commit("Set Tree Parameters")
	if fields is Errors.McpError:
		return fields
	return _finish({"path": SceneAccess.node_path(root, tree), "changes": changes}, fields, info["flags"])


## {parameter: raw value} from parameter + value or parameters.
static func _requested_parameters(params: Dictionary) -> Variant:
	var out: Dictionary = {}
	var single: Variant = params.get("parameter")
	var many: Variant = params.get("parameters")
	if single != null and many != null:
		return Errors.invalid_params("Pass parameter and value, or parameters, not both.")
	if single != null:
		if not single is String or str(single).is_empty():
			return Errors.invalid_params("parameter must be a parameter path such as \"conditions/moving\".")
		if not params.has("value"):
			return Errors.invalid_params("parameter needs value.")
		out[str(single)] = params["value"]
	elif many != null:
		if not many is Dictionary:
			return Errors.invalid_params("parameters must be an object of parameter path to value.")
		out = many
	return out
