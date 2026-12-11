extends RefCounted
## AnimationTree commands inside the running game: get_animation_tree_state
## and set_animation_tree_parameter (the game: true paths of
## get_animation_tree_structure and set_tree_parameter).
##
## No editor classes: this runs in the game. Node paths are resolved by the
## game commands' resolver (absolute, or relative to the current scene).

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const PropertyAccess := preload("res://addons/godot_mcp_max/core/property_access.gd")

const MAX_DEPTH: int = 16

var _resolve: Callable


func _init(resolve: Callable) -> void:
	_resolve = resolve


func _tree(params: Dictionary) -> Variant:
	var path: Variant = Params.required_string(params, "path")
	if path is Errors.McpError:
		return path
	var resolved: Variant = _resolve.call(str(path), "path")
	if resolved is Errors.McpError:
		return resolved
	if not resolved is AnimationTree:
		var node: Node = resolved
		return Errors.invalid_params("%s is a %s, not an AnimationTree." % [str(path), node.get_class()])
	return resolved


## Returns {"path", "active", "parameters": {path: value}, "state_machines":
## [{"machine", "current", "travel_path", "playing", "position", "length",
## "fading_from"?}], "game": true}.
func get_animation_tree_state(params: Dictionary) -> Variant:
	var resolved: Variant = _tree(params)
	if resolved is Errors.McpError:
		return resolved
	var tree: AnimationTree = resolved
	var parameters: Dictionary = {}
	var machines: Array = []
	for info: Dictionary in tree.get_property_list():
		var name: String = str(info["name"])
		if not name.begins_with("parameters/"):
			continue
		var value: Variant = tree.get(name)
		if value is AnimationNodeStateMachinePlayback:
			var playback: AnimationNodeStateMachinePlayback = value
			var machine: String = name.trim_prefix("parameters/").trim_suffix("playback").trim_suffix("/")
			var entry: Dictionary = {
				"machine": machine,
				"current": str(playback.get_current_node()),
				"travel_path": Array(playback.get_travel_path()).map(func(s: StringName) -> String: return str(s)),
				"playing": playback.is_playing(),
				"position": playback.get_current_play_position(),
				"length": playback.get_current_length(),
			}
			var fading: StringName = playback.get_fading_from_node()
			if not str(fading).is_empty():
				entry["fading_from"] = str(fading)
			machines.append(entry)
			continue
		if value is Object:
			continue
		parameters[name.trim_prefix("parameters/")] = VariantCodec.encode(value)
	return {"path": str(tree.get_path()), "active": tree.active, "parameters": parameters, "state_machines": machines, "game": true}


## Returns {"path", "changes": [{"parameter", "old_value", "value"}],
## "travel"?: {"machine", "to", "current"}, "game": true}. Not undoable.
func set_animation_tree_parameter(params: Dictionary) -> Variant:
	var resolved: Variant = _tree(params)
	if resolved is Errors.McpError:
		return resolved
	var tree: AnimationTree = resolved
	var requested: Variant = params.get("parameters", {})
	if not requested is Dictionary:
		return Errors.invalid_params("parameters must be an object of parameter path to value.")
	var values: Dictionary = requested
	var plans: Array = []
	for key: Variant in values:
		var wanted: String = str(key)
		if not wanted.begins_with("parameters/"):
			wanted = "parameters/" + wanted
		var info: Dictionary = {}
		var names: Array = []
		for property: Dictionary in tree.get_property_list():
			var name: String = str(property["name"])
			if name.begins_with("parameters/"):
				names.append(name.trim_prefix("parameters/"))
				if name == wanted:
					info = property
		if info.is_empty():
			var suggestions: Array = PropertyAccess.suggest(wanted.trim_prefix("parameters/"), names)
			return Errors.not_found(
				"The running tree has no parameter %s." % wanted.trim_prefix("parameters/"),
				("Did you mean %s?" % ", ".join(PackedStringArray(suggestions))) if not suggestions.is_empty() else "Read the parameters with get_animation_tree_structure {\"game\": true}.",
				{"suggestions": suggestions}
			)
		var parsed: Dictionary = ValueParser.parse_property(values[key], info, "parameters.%s" % str(key))
		if not parsed["ok"]:
			return ValueParser.to_error(parsed, "the parameter %s" % wanted.trim_prefix("parameters/"))
		plans.append([wanted, parsed["value"]])
	var travel: Variant = params.get("travel")
	var start: Variant = params.get("start")
	var playback: AnimationNodeStateMachinePlayback = null
	var to: String = ""
	var machine: String = ""
	for request: Variant in [travel, start]:
		if request == null:
			continue
		var request_info: Dictionary = request if request is Dictionary else {}
		if not request_info.get("to") is String:
			return Errors.invalid_params("travel and start take {\"machine\"?: <state machine path>, \"to\": <state name>}.")
		machine = str(request_info.get("machine", "")) if request_info.get("machine") is String else ""
		to = str(request_info["to"])
		var playback_path: String = "parameters/playback" if machine.is_empty() else "parameters/%s/playback" % machine
		var found: Variant = tree.get(playback_path)
		if not found is AnimationNodeStateMachinePlayback:
			return Errors.not_found("The running tree has no state machine at %s." % (machine if not machine.is_empty() else "its root"), "travel and start need a state machine; machine is its path in the tree.")
		playback = found
	var changes: Array = []
	for plan: Array in plans:
		var old: Variant = tree.get(str(plan[0]))
		tree.set(str(plan[0]), plan[1])
		changes.append({"parameter": str(plan[0]).trim_prefix("parameters/"), "old_value": VariantCodec.encode(old), "value": VariantCodec.encode(tree.get(str(plan[0])))})
	var out: Dictionary = {"path": str(tree.get_path()), "changes": changes, "game": true}
	if playback != null:
		if start != null:
			playback.start(StringName(to))
		else:
			playback.travel(StringName(to))
		out["travel" if start == null else "start"] = {"machine": machine, "to": to, "current": str(playback.get_current_node()), "travel_path": Array(playback.get_travel_path()).map(func(s: StringName) -> String: return str(s))}
	return out
