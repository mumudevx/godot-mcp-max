extends RefCounted
## Commands the game bridge runs inside the game (runtime/game_bridge.gd).
##
## Loaded only when the engine debugger is active. Uses the addon's
## editor-free core scripts (errors, params, the output codec, the value
## parser and property paths); nothing here may use an editor class, since a
## game has none.
##
## Node paths are absolute from the root ("/root/Main/Player") or relative to
## the current scene ("Player", "."); results report absolute paths.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const PropertyAccess := preload("res://addons/godot_mcp_max/core/property_access.gd")
const ShaderParams := preload("res://addons/godot_mcp_max/core/shader_params.gd")
const PerformanceMonitors := preload("res://addons/godot_mcp_max/runtime/performance_monitors.gd")
const GameLogger := preload("res://addons/godot_mcp_max/runtime/game_logger.gd")
const GameExec := preload("res://addons/godot_mcp_max/runtime/game_exec.gd")
const GameCapture := preload("res://addons/godot_mcp_max/runtime/game_capture.gd")
const GameInput := preload("res://addons/godot_mcp_max/runtime/game_input.gd")
const GameObserve := preload("res://addons/godot_mcp_max/runtime/game_observe.gd")
const GameRecorder := preload("res://addons/godot_mcp_max/runtime/game_recorder.gd")
const GameUi := preload("res://addons/godot_mcp_max/runtime/game_ui.gd")
const GameWorld := preload("res://addons/godot_mcp_max/runtime/game_world.gd")
const GameTesting := preload("res://addons/godot_mcp_max/runtime/game_testing.gd")
const GameAnimation := preload("res://addons/godot_mcp_max/runtime/game_animation.gd")
const GameSystems := preload("res://addons/godot_mcp_max/runtime/game_systems.gd")
const GameLookdev := preload("res://addons/godot_mcp_max/runtime/game_lookdev.gd")

const TREE_DEFAULT_DEPTH: int = 6
const TREE_MAX_DEPTH: int = 64
const TREE_DEFAULT_LIMIT: int = 500
const TREE_MAX_LIMIT: int = 5000
const MAX_PROPERTY_NAMES: int = 200
const PROPERTIES_DEFAULT_LIMIT: int = 200
const PROPERTIES_MAX_LIMIT: int = 1000
const MAX_BATCH_QUERIES: int = 100
const WAIT_DEFAULT_MS: int = 5000
const WAIT_MAX_MS: int = 60000
const FIND_DEFAULT_LIMIT: int = 100
const FIND_MAX_LIMIT: int = 5000
const MAX_SUGGESTION_NODES: int = 5000
const STRUCTURE_USAGE: int = PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP
const AUTOLOAD_PREFIX: String = "autoload/"

var _bridge: Node = null
var _logger: GameLogger = null
var _exec: GameExec = null
var _capture: GameCapture = null
var _input: GameInput = null
var _observe: GameObserve = null
var _recorder: GameRecorder = null
var _ui: GameUi = null
var _world: GameWorld = null
var _testing: GameTesting = null
var _animation: GameAnimation = null
var _systems: GameSystems = null
var _lookdev: GameLookdev = null
var _handlers: Dictionary[String, Callable] = {}
## Id of the call being dispatched; set by the bridge right before
## dispatch(), read by long commands before their first await.
var current_call_id: int = 0


func _init(bridge: Node) -> void:
	_bridge = bridge
	_logger = GameLogger.new()
	OS.add_logger(_logger)
	_exec = GameExec.new(_logger)
	_capture = GameCapture.new()
	_input = GameInput.new(self, _capture)
	_observe = GameObserve.new(resolve_node)
	_recorder = GameRecorder.new(_input, resolve_node)
	_ui = GameUi.new(self, _input)
	_world = GameWorld.new(self, _input)
	_testing = GameTesting.new(self, _input, _capture, _logger, _ui, _world)
	_animation = GameAnimation.new(resolve_node)
	_systems = GameSystems.new(resolve_node)
	_lookdev = GameLookdev.new(_capture, resolve_node)
	_handlers = {
		"ping": ping,
		"get_game_scene_tree": get_game_scene_tree,
		"get_game_node_properties": get_game_node_properties,
		"batch_get_properties": batch_get_properties,
		"set_game_node_property": set_game_node_property,
		"execute_game_script": _exec.execute,
		"wait_for_node": wait_for_node,
		"find_nodes_by_script": find_nodes_by_script,
		"get_autoload": get_autoload,
		"get_performance_monitors": get_performance_monitors,
		"get_game_screenshot": _capture.screenshot,
		"capture_frames": _capture.capture_frames,
		"record_frames": _capture.record_frames,
		"get_shader_params": get_shader_params,
		"set_shader_param": set_shader_param,
		"simulate_key": _input.simulate_key,
		"simulate_mouse_click": _input.simulate_mouse_click,
		"simulate_mouse_move": _input.simulate_mouse_move,
		"simulate_action": _input.simulate_action,
		"simulate_sequence": _simulate_sequence,
		"release_inputs": _input.release_all_command,
		"monitor_properties": _monitor_properties,
		"watch_signals": _watch_signals,
		"set_game_speed": _observe.set_game_speed,
		"get_input_actions": _observe.get_input_actions,
		"apply_input_action": _observe.apply_input_action,
		"start_recording": _recorder.start_recording,
		"stop_recording": _recorder.stop_recording,
		"replay_recording": _replay_recording,
		"find_ui_elements": _ui.find_ui_elements,
		"click_button_by_text": _ui.click_button_by_text,
		"assert_screen_text": _ui.assert_screen_text,
		"find_nearby_nodes": _world.find_nearby_nodes,
		"navigate_to": _navigate_to,
		"move_to": _move_to,
		"assert_node_state": _testing.assert_node_state,
		"run_test_scenario": _run_test_scenario,
		"run_stress_test": _run_stress_test,
		"get_animation_tree_state": _animation.get_animation_tree_state,
		"set_animation_tree_parameter": _animation.set_animation_tree_parameter,
		"get_collision_state": _systems.get_collision_state,
		"get_physics_layer_usage": _systems.get_physics_layer_usage,
		"get_navigation_state": _systems.get_navigation_state,
		"get_audio_state": _systems.get_audio_state,
		"lookdev_time_capture": _lookdev.time_capture,
	}


func shutdown() -> void:
	if _recorder != null:
		_recorder.shutdown()
	if _input != null:
		_input.release_all()
	if _logger != null:
		OS.remove_logger(_logger)
		_logger = null


## Debugger names of the execute_game_script code running now.
func exec_paths() -> PackedStringArray:
	return _exec.running_paths() if _exec != null else PackedStringArray()


## The latest error the game logged, or null (for break reports).
func last_error() -> Variant:
	return _logger.last_error() if _logger != null else null


## Runs a command. Returns [ok, body]: the result Dictionary, or the error
## as {code, message, hint?, data?}.
func dispatch(method: String, params: Dictionary) -> Array:
	if not _handlers.has(method):
		return [false, Errors.unknown_method("The game bridge has no method %s." % method, "The editor plugin and the game may run different versions of the addon; restart the game.").to_dict()]
	var handler: Callable = _handlers[method]
	var result: Variant = await handler.call(params)
	if result is Errors.McpError:
		var err: Errors.McpError = result
		return [false, err.to_dict()]
	if result is Dictionary:
		return [true, result]
	return [false, Errors.internal("The game command %s failed without a result (most likely a script error in the game)." % method, "Read the game's errors with get_editor_errors.").to_dict()]


## A Callable that sends a progress chunk of call id to the editor, or an
## invalid one when the bridge cannot.
func _progress_for(id: int) -> Callable:
	if id <= 0 or _bridge == null or not _bridge.has_method("send_progress"):
		return Callable()
	var bridge: Node = _bridge
	return func(chunk: Dictionary) -> void:
		if is_instance_valid(bridge):
			bridge.call("send_progress", id, chunk)


func _simulate_sequence(params: Dictionary) -> Variant:
	var progress: Callable = _progress_for(current_call_id)
	return await _input.simulate_sequence(params, progress)


func _replay_recording(params: Dictionary) -> Variant:
	return await _recorder.replay_recording(params, _progress_for(current_call_id))


func _navigate_to(params: Dictionary) -> Variant:
	return await _world.navigate_to(params, _progress_for(current_call_id))


func _move_to(params: Dictionary) -> Variant:
	return await _world.move_to(params, _progress_for(current_call_id))


func _run_test_scenario(params: Dictionary) -> Variant:
	return await _testing.run_scenario(params, _progress_for(current_call_id))


func _run_stress_test(params: Dictionary) -> Variant:
	return await _testing.run_stress_test(params, _progress_for(current_call_id))


func _monitor_properties(params: Dictionary) -> Variant:
	var progress: Callable = _progress_for(current_call_id)
	return await _observe.monitor_properties(params, progress)


func _watch_signals(params: Dictionary) -> Variant:
	var progress: Callable = _progress_for(current_call_id)
	return await _observe.watch_signals(params, progress)


func ping(_params: Dictionary) -> Variant:
	return {"pong": true, "frame": Engine.get_process_frames(), "pid": OS.get_process_id()}


# --- node lookup -----------------------------------------------------------


static func tree() -> SceneTree:
	return Engine.get_main_loop() as SceneTree


## The node a path names, or an error with close paths.
static func resolve_node(text: String, key: String = "path") -> Variant:
	var path_text: String = text.strip_edges()
	if path_text.is_empty():
		return Errors.invalid_params("%s must not be empty." % key)
	var node: Node = find_node(path_text)
	if node != null:
		return node
	var current: Node = tree().current_scene
	if not path_text.begins_with("/") and current == null:
		return Errors.not_found(
			"%s is relative, but the game has no current scene." % path_text,
			"Use an absolute path such as /root/Main."
		)
	var suggestions: Array = suggest_paths(path_text)
	var hint: String = "List the nodes with get_game_scene_tree."
	if not suggestions.is_empty():
		hint = "Did you mean %s?" % ", ".join(PackedStringArray(suggestions))
	return Errors.not_found("No node at %s in the running game." % path_text, hint, {"path": path_text, "suggestions": suggestions})


## The node at an absolute or scene-relative path, or null.
static func find_node(path_text: String) -> Node:
	var root: Window = tree().root
	if path_text.begins_with("/"):
		return root.get_node_or_null(NodePath(path_text))
	var current: Node = tree().current_scene
	if current == null:
		return null
	var node: Node = current.get_node_or_null(NodePath(path_text))
	if node != null:
		return node
	# A leading current-scene name is accepted: "Main/Player" for "Player".
	var parts: PackedStringArray = path_text.split("/", false, 1)
	if parts.size() >= 1 and parts[0] == str(current.name):
		return current if parts.size() == 1 else current.get_node_or_null(NodePath(parts[1]))
	return null


## Up to five node paths that look like path_text (absolute for an
## absolute input, scene-relative otherwise).
static func suggest_paths(path_text: String) -> Array:
	var candidates: Array = []
	var current: Node = tree().current_scene
	var absolute: bool = path_text.begins_with("/")
	var stack: Array[Node] = [tree().root]
	while not stack.is_empty() and candidates.size() < MAX_SUGGESTION_NODES:
		var node: Node = stack.pop_back()
		if absolute:
			candidates.append(str(node.get_path()))
		elif current != null and (node == current or current.is_ancestor_of(node)):
			candidates.append(str(current.get_path_to(node)))
		for child: Node in node.get_children():
			stack.append(child)
	return PropertyAccess.suggest(path_text, candidates)


static func script_path(node: Object) -> Variant:
	return GameCommandsStatic.script_of(node)


# --- get_game_scene_tree ---------------------------------------------------


## Returns {"root": node, "total_nodes", "returned_nodes", "truncated",
## "current_scene", "paused", "matched_nodes"?}.
func get_game_scene_tree(params: Dictionary) -> Variant:
	var root_param: Variant = Params.optional_string(params, "root", "")
	if root_param is Errors.McpError:
		return root_param
	var max_depth: Variant = Params.optional_int(params, "max_depth", TREE_DEFAULT_DEPTH, 1, TREE_MAX_DEPTH)
	if max_depth is Errors.McpError:
		return max_depth
	var limit: Variant = Params.optional_int(params, "limit", TREE_DEFAULT_LIMIT, 1, TREE_MAX_LIMIT)
	if limit is Errors.McpError:
		return limit
	var properties: Variant = Params.optional_string_array(params, "include_properties", PackedStringArray(), 50)
	if properties is Errors.McpError:
		return properties
	var filter_type: Variant = Params.optional_string(params, "filter_type", "")
	if filter_type is Errors.McpError:
		return filter_type
	var filter_group: Variant = Params.optional_string(params, "filter_group", "")
	if filter_group is Errors.McpError:
		return filter_group
	var root_text: String = root_param
	var start: Node = null
	if root_text.strip_edges().is_empty():
		start = tree().current_scene
		if start == null:
			start = tree().root
	else:
		var resolved: Variant = resolve_node(root_text, "root")
		if resolved is Errors.McpError:
			return resolved
		start = resolved
	var walk: TreeWalk = TreeWalk.new()
	walk.max_depth = max_depth
	walk.limit = limit
	walk.properties = properties
	walk.filter_type = str(filter_type).strip_edges()
	walk.filter_group = str(filter_group).strip_edges()
	var root_out: Dictionary = walk.run(start)
	var current: Node = tree().current_scene
	var result: Dictionary = {
		"root": root_out,
		"total_nodes": walk.total,
		"returned_nodes": walk.emitted,
		"truncated": walk.truncated,
		"current_scene": null,
		"paused": tree().paused,
	}
	if current != null:
		result["current_scene"] = str(current.get_path())
	if walk.filtering():
		result["matched_nodes"] = walk.matched
	return result


## Walks the game's nodes. Without a filter: breadth first, so a small limit
## keeps the shallow nodes. With filter_type or filter_group: the nodes that
## match (marked "matched": true) and the ancestors that lead to them.
class TreeWalk:
	extends RefCounted

	var max_depth: int = 6
	var limit: int = 500
	var properties: PackedStringArray = PackedStringArray()
	var filter_type: String = ""
	var filter_group: String = ""
	var total: int = 0
	var emitted: int = 0
	var matched: int = 0
	var truncated: bool = false

	func filtering() -> bool:
		return not filter_type.is_empty() or not filter_group.is_empty()

	func run(start: Node) -> Dictionary:
		if filtering():
			return _run_filtered(start)
		var root: Dictionary = describe(start)
		total = 1
		emitted = 1
		var queue: Array = [[start, root, 1]]
		var head: int = 0
		while head < queue.size():
			var item: Array = queue[head]
			head += 1
			var node: Node = item[0]
			var out: Dictionary = item[1]
			var depth: int = item[2]
			var listed: Array = []
			out["children"] = listed
			var omitted: int = 0
			for child: Node in node.get_children():
				if depth < max_depth and emitted < limit:
					emitted += 1
					total += 1
					var child_out: Dictionary = describe(child)
					listed.append(child_out)
					queue.append([child, child_out, depth + 1])
				else:
					omitted += 1
					total += GameCommandsStatic.count_nodes(child)
			if omitted > 0:
				out["children_omitted"] = omitted
				truncated = true
		return root

	func _run_filtered(start: Node) -> Dictionary:
		var found: Array[Node] = []
		var stack: Array = [[start, 0]]
		while not stack.is_empty():
			var item: Array = stack.pop_back()
			var node: Node = item[0]
			var depth: int = item[1]
			total += 1
			if matches(node):
				matched += 1
				if found.size() < limit:
					found.append(node)
			var children: Array[Node] = node.get_children()
			for i: int in range(children.size() - 1, -1, -1):
				if depth < max_depth:
					stack.append([children[i], depth + 1])
				else:
					total += GameCommandsStatic.count_nodes(children[i])
		truncated = matched > found.size()
		var outs: Dictionary = {}
		var root: Dictionary = describe(start)
		root["children"] = []
		outs[start.get_instance_id()] = root
		emitted = 1
		if matches(start) and found.has(start):
			root["matched"] = true
		for node: Node in found:
			var chain: Array[Node] = []
			var walker: Node = node
			while walker != start and walker != null:
				chain.push_front(walker)
				walker = walker.get_parent()
			var parent_out: Dictionary = root
			for link: Node in chain:
				var id: int = link.get_instance_id()
				if not outs.has(id):
					var link_out: Dictionary = describe(link)
					link_out["children"] = []
					outs[id] = link_out
					var siblings: Array = parent_out["children"]
					siblings.append(link_out)
					emitted += 1
				parent_out = outs[id]
			if node != start:
				parent_out["matched"] = true
		return root

	func matches(node: Node) -> bool:
		if not filter_group.is_empty() and not node.is_in_group(StringName(filter_group)):
			return false
		if not filter_type.is_empty() and not GameCommandsStatic.is_of_type(node, filter_type):
			return false
		return true

	func describe(node: Node) -> Dictionary:
		var out: Dictionary = {
			"name": str(node.name),
			"type": node.get_class(),
			"path": str(node.get_path()),
		}
		var script: Variant = GameCommandsStatic.script_of(node)
		if script != null:
			out["script"] = script
		if not node.scene_file_path.is_empty():
			out["instance"] = node.scene_file_path
		var groups: Array = []
		for group: StringName in node.get_groups():
			if not str(group).begins_with("_"):
				groups.append(str(group))
		if not groups.is_empty():
			out["groups"] = groups
		if node is CanvasItem:
			var canvas_item: CanvasItem = node
			out["visible"] = canvas_item.visible
		elif node is Node3D:
			var node_3d: Node3D = node
			out["visible"] = node_3d.visible
		elif node is Window:
			var window: Window = node
			out["visible"] = window.visible
		if not properties.is_empty():
			var values: Dictionary = {}
			var infos: Dictionary = PropertyAccess.property_infos(node)
			for name: String in properties:
				if infos.has(name):
					values[name] = VariantCodec.encode(node.get(name))
			if not values.is_empty():
				out["properties"] = values
		return out


## Static helpers the inner class needs.
class GameCommandsStatic:
	## The res:// path of node's script, or null.
	static func script_of(node: Object) -> Variant:
		var script: Variant = node.get_script()
		if script is Script:
			var s: Script = script
			if not s.resource_path.is_empty():
				return s.resource_path
		return null

	static func count_nodes(node: Node) -> int:
		var count: int = 1
		for child: Node in node.get_children():
			count += count_nodes(child)
		return count

	## True when node is of the engine class type_name, or its script (or one
	## of the script's base scripts) has that class_name.
	static func is_of_type(node: Node, type_name: String) -> bool:
		if ClassDB.class_exists(type_name) and node.is_class(type_name):
			return true
		var script: Variant = node.get_script()
		while script is Script:
			var s: Script = script
			if str(s.get_global_name()) == type_name:
				return true
			script = s.get_base_script()
		return false


static func is_of_type(node: Node, type_name: String) -> bool:
	return GameCommandsStatic.is_of_type(node, type_name)


# --- properties ------------------------------------------------------------


## The readable properties of object in list order: editor-visible
## properties and script variables, without categories and groups.
static func readable_properties(object: Object) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var seen: Dictionary = {}
	for prop: Dictionary in object.get_property_list():
		var usage: int = prop["usage"]
		if (usage & STRUCTURE_USAGE) != 0:
			continue
		if (usage & (PROPERTY_USAGE_EDITOR | PROPERTY_USAGE_SCRIPT_VARIABLE)) == 0:
			continue
		var name: String = str(prop["name"])
		if seen.has(name):
			continue
		seen[name] = true
		out.append(prop)
	return out


## The type label of a property value: the class for objects, the typed
## container form ("Array[int]"), else the type of the value (the declared
## type for null).
static func type_label(info: Dictionary, value: Variant) -> String:
	var declared: int = info.get("type", TYPE_NIL)
	if value is Object or declared == TYPE_OBJECT:
		if is_instance_valid(value):
			return VariantCodec.type_name(value)
		var class_text: String = str(info.get("class_name", ""))
		return class_text if not class_text.is_empty() else "Object"
	if value == null:
		return "Variant" if declared == TYPE_NIL else type_string(declared)
	return VariantCodec.type_name(value)


## [true, default]: the script's default for a script variable, else the
## class default (null when the class does not know the property).
static func default_of(object: Object, name: String) -> Array:
	var script: Variant = object.get_script()
	if script is Script:
		var s: Script = script
		for prop: Dictionary in s.get_script_property_list():
			if str(prop["name"]) == name:
				var value: Variant = s.get_property_default_value(name)
				return [true, value]
	return [true, ClassDB.class_get_property_default_value(object.get_class(), name)]


## Reads properties of node. names empty: every readable property (only
## changed ones with changed_only). Unknown names are errors, or collected
## in missing when missing is given. Returns {"properties", "total",
## "truncated"} or an error.
static func read_properties(node: Node, names: PackedStringArray, changed_only: bool, limit: int, missing: Variant = null) -> Variant:
	var properties: Dictionary = {}
	var total: int = 0
	if names.is_empty():
		for prop: Dictionary in readable_properties(node):
			var name: String = str(prop["name"])
			var value: Variant = node.get(name)
			if changed_only:
				var default: Array = default_of(node, name)
				if default.size() == 2 and PropertyAccess.same_value(value, default[1]):
					continue
			total += 1
			if properties.size() < limit:
				properties[name] = {"value": VariantCodec.encode(value), "type": type_label(prop, value)}
		return {"properties": properties, "total": total, "truncated": total > properties.size()}
	for name: String in names:
		var access: Variant = PropertyAccess.resolve(node, name, "names")
		if access is Errors.McpError:
			if missing is Array:
				var missing_list: Array = missing
				missing_list.append(name)
				continue
			var err: Errors.McpError = access
			if err.hint == "List the properties with get_node_properties.":
				err.hint = "List the properties with get_game_node_properties."
			return err
		var found: Dictionary = access
		var info: Dictionary = found["info"]
		var value: Variant = found["value"]
		total += 1
		if properties.size() < limit:
			properties[name] = {"value": VariantCodec.encode(value), "type": type_label(info, value)}
	return {"properties": properties, "total": total, "truncated": total > properties.size()}


## Returns {"path", "type", "script"?, "properties", "total", "truncated"}.
func get_game_node_properties(params: Dictionary) -> Variant:
	var path: Variant = Params.required_string(params, "path")
	if path is Errors.McpError:
		return path
	var resolved: Variant = resolve_node(str(path))
	if resolved is Errors.McpError:
		return resolved
	var node: Node = resolved
	return node_properties(node, params)


## get_game_node_properties for a node already found.
static func node_properties(node: Node, params: Dictionary) -> Variant:
	var names: Variant = Params.optional_string_array(params, "names", PackedStringArray(), MAX_PROPERTY_NAMES)
	if names is Errors.McpError:
		return names
	var changed_only: Variant = Params.optional_bool(params, "changed_only", false)
	if changed_only is Errors.McpError:
		return changed_only
	var limit: Variant = Params.optional_int(params, "limit", PROPERTIES_DEFAULT_LIMIT, 1, PROPERTIES_MAX_LIMIT)
	if limit is Errors.McpError:
		return limit
	var name_list: PackedStringArray = names
	var only_changed: bool = changed_only
	var max_count: int = limit
	var read: Variant = read_properties(node, name_list, only_changed, max_count)
	if read is Errors.McpError:
		return read
	var read_dict: Dictionary = read
	var out: Dictionary = {"path": str(node.get_path()), "type": node.get_class()}
	var script: Variant = script_path(node)
	if script != null:
		out["script"] = script
	out.merge(read_dict)
	return out


## Returns {"results": [{"path", "found", "properties", "missing"}]}; every
## query is read in the same frame.
func batch_get_properties(params: Dictionary) -> Variant:
	var raw: Variant = params.get("queries")
	if not raw is Array:
		return Errors.invalid_params("queries is required: an array of {\"path\", \"names\"}.")
	var queries: Array = raw
	if queries.is_empty():
		return Errors.invalid_params("queries must not be empty.")
	if queries.size() > MAX_BATCH_QUERIES:
		return Errors.invalid_params("queries may hold at most %d entries; got %d." % [MAX_BATCH_QUERIES, queries.size()])
	var checked: Array = []
	for i: int in queries.size():
		var query: Variant = queries[i]
		if not query is Dictionary:
			return Errors.invalid_params("queries[%d] must be an object with path and names." % i)
		var dict: Dictionary = query
		var path: Variant = Params.required_string(dict, "path")
		if path is Errors.McpError:
			return Errors.invalid_params("queries[%d].path is required and must be a non-empty string." % i)
		var names: Variant = Params.optional_string_array(dict, "names", PackedStringArray(), MAX_PROPERTY_NAMES)
		if names is Errors.McpError:
			return Errors.invalid_params("queries[%d].names must be an array of strings (at most %d)." % [i, MAX_PROPERTY_NAMES])
		var name_list: PackedStringArray = names
		if name_list.is_empty():
			return Errors.invalid_params("queries[%d].names must name at least one property." % i)
		checked.append([str(path), name_list])
	var results: Array = []
	for item: Array in checked:
		var path_text: String = item[0]
		var names_list: PackedStringArray = item[1]
		var node: Node = find_node(path_text.strip_edges())
		if node == null:
			results.append({"path": path_text, "found": false, "properties": {}, "missing": Array(names_list)})
			continue
		var missing: Array = []
		var read: Variant = read_properties(node, names_list, false, MAX_PROPERTY_NAMES, missing)
		var read_dict: Dictionary = read
		results.append({"path": str(node.get_path()), "found": true, "properties": read_dict["properties"], "missing": missing})
	return {"results": results, "frame": Engine.get_process_frames()}


## Returns {"path", "property", "old_value", "value", "type"}.
func set_game_node_property(params: Dictionary) -> Variant:
	var path: Variant = Params.required_string(params, "path")
	if path is Errors.McpError:
		return path
	var property: Variant = Params.required_string(params, "property")
	if property is Errors.McpError:
		return property
	if not params.has("value"):
		return Errors.invalid_params("value is required (null clears an object property).")
	var resolved: Variant = resolve_node(str(path))
	if resolved is Errors.McpError:
		return resolved
	var node: Node = resolved
	var access: Variant = PropertyAccess.resolve(node, str(property))
	if access is Errors.McpError:
		var err: Errors.McpError = access
		if err.hint == "List the properties with get_node_properties.":
			err.hint = "List the properties with get_game_node_properties."
		return err
	var found: Dictionary = access
	var top_info: Dictionary = found["top_info"]
	var usage: int = top_info.get("usage", 0)
	if (usage & PROPERTY_USAGE_READ_ONLY) != 0:
		return Errors.invalid_params("%s is read-only." % property)
	var info: Dictionary = found["info"]
	var parsed: Dictionary = ValueParser.parse_property(params["value"], info, "value")
	if parsed.get("ok") != true:
		return ValueParser.to_error(parsed, "%s of %s" % [property, node.get_class()])
	var target: Object = found["object"]
	var name: String = found["property"]
	var sub: String = found["sub"]
	var old_value: Variant = found["value"]
	var new_value: Variant = parsed["value"]
	if sub.is_empty():
		target.set(name, new_value)
	else:
		target.set_indexed(NodePath(name + ":" + sub), new_value)
	var now: Variant = target.get(name) if sub.is_empty() else target.get_indexed(NodePath(name + ":" + sub))
	return {
		"path": str(node.get_path()),
		"property": str(property),
		"old_value": VariantCodec.encode(old_value),
		"value": VariantCodec.encode(now),
		"type": type_label(info, now),
	}


# --- shader parameters -------------------------------------------------------


## The ShaderMaterial a call addresses in the game: path (a node) with an
## optional target, or resource (a material file, as the game loaded it).
## Returns {"material", "summary"} or an error.
func _game_material(params: Dictionary) -> Variant:
	var resource: Variant = Params.optional_string(params, "resource", "")
	if resource is Errors.McpError:
		return resource
	var target: Variant = Params.optional_string(params, "target", "")
	if target is Errors.McpError:
		return target
	if not str(resource).is_empty():
		var file: String = str(resource)
		if not ResourceLoader.exists(file):
			return Errors.not_found("The game cannot load %s." % file, "resource must name a ShaderMaterial file of the project.", {"resource": file})
		var loaded: Resource = ResourceLoader.load(file)
		if not loaded is ShaderMaterial:
			return Errors.invalid_params("%s is a %s, not a ShaderMaterial." % [file, loaded.get_class() if loaded != null else "file the game cannot load"])
		var material: ShaderMaterial = loaded
		return {"material": material, "summary": ShaderParams.summary(material)}
	var path: Variant = Params.required_string(params, "path")
	if path is Errors.McpError:
		return path
	var resolved: Variant = resolve_node(str(path))
	if resolved is Errors.McpError:
		return resolved
	var node: Node = resolved
	var label: String = str(node.get_path())
	var found: Variant = ShaderParams.find_material(node, str(target), label)
	if found is Errors.McpError:
		return found
	var info: Dictionary = found
	var material_found: ShaderMaterial = info["material"]
	var summary: Dictionary = ShaderParams.summary(material_found)
	summary["node"] = label
	summary["target"] = info["target"]
	return {"material": material_found, "summary": summary}


## Returns {"material", "shader", "params", "game": true}.
func get_shader_params(params: Dictionary) -> Variant:
	var addressed: Variant = _game_material(params)
	if addressed is Errors.McpError:
		return addressed
	var info: Dictionary = addressed
	var material: ShaderMaterial = info["material"]
	var shader: Shader = material.shader
	var result: Dictionary = {
		"material": info["summary"],
		"shader": null,
		"params": ShaderParams.material_params(material),
		"game": true,
	}
	if shader != null:
		result["shader"] = shader.resource_path
	return result


## Returns {"material", "changes", "game": true}. Not undoable, not saved.
func set_shader_param(params: Dictionary) -> Variant:
	var requested: Variant = ShaderParams.requested_params(params)
	if requested is Errors.McpError:
		return requested
	var addressed: Variant = _game_material(params)
	if addressed is Errors.McpError:
		return addressed
	var info: Dictionary = addressed
	var material: ShaderMaterial = info["material"]
	var summary: Dictionary = info["summary"]
	var values: Dictionary = requested
	var planned: Variant = ShaderParams.plan_params(material, values, str(summary.get("node", summary.get("path", "the material"))))
	if planned is Errors.McpError:
		return planned
	var plans: Array = planned
	for plan: Dictionary in plans:
		material.set_shader_parameter(str(plan["param"]), plan["new"])
	var changes: Array = []
	for plan: Dictionary in plans:
		changes.append(ShaderParams.change_entry(material, plan))
	return {"material": summary, "changes": changes, "warnings": ShaderParams.warnings_of(plans), "game": true}


# --- wait_for_node ---------------------------------------------------------


## Returns {"found", "path"?, "value"?, "waited_ms"}. found is true when the
## condition was met (with gone: the node no longer exists).
func wait_for_node(params: Dictionary) -> Variant:
	var given: Array = []
	for key: String in ["path", "group", "type"]:
		var value: Variant = Params.optional_string(params, key, "")
		if value is Errors.McpError:
			return value
		if not str(value).strip_edges().is_empty():
			given.append([key, str(value).strip_edges()])
	if given.size() != 1:
		return Errors.invalid_params(
			"Pass exactly one of path, group or type.",
			"For example {\"path\": \"Enemy\"}, {\"group\": \"enemies\"} or {\"type\": \"CharacterBody2D\"}."
		)
	var timeout_ms: Variant = Params.optional_int(params, "timeout_ms", WAIT_DEFAULT_MS, 0, WAIT_MAX_MS)
	if timeout_ms is Errors.McpError:
		return timeout_ms
	var gone: Variant = Params.optional_bool(params, "gone", false)
	if gone is Errors.McpError:
		return gone
	var property: Variant = Params.optional_string(params, "property", "")
	if property is Errors.McpError:
		return property
	var property_name: String = str(property).strip_edges()
	var has_equals: bool = params.has("equals")
	if has_equals and property_name.is_empty():
		return Errors.invalid_params("equals needs property: the property whose value to wait for.")
	if not property_name.is_empty() and not has_equals:
		return Errors.invalid_params("property needs equals: the value to wait for.")
	if gone == true and not property_name.is_empty():
		return Errors.invalid_params("gone cannot be combined with property and equals.")
	var by: String = given[0][0]
	var wanted: String = given[0][1]
	if by == "type" and not ClassDB.class_exists(wanted) and not _is_global_class(wanted):
		return Errors.invalid_params(
			"%s is not an engine class or a script class_name." % wanted,
			"Use a class such as Node2D, or a class_name your scripts declare."
		)
	var started: int = Time.get_ticks_msec()
	var deadline: int = started + Params.whole(timeout_ms)
	var parsed_cache: Dictionary = {}
	while true:
		var node: Node = _first_match(by, wanted)
		var met: bool = false
		var value: Variant = null
		if gone == true:
			met = node == null
		elif node != null:
			if property_name.is_empty():
				met = true
			else:
				var check: Variant = _property_equals(node, property_name, params["equals"], parsed_cache)
				if check is Errors.McpError:
					return check
				var pair: Array = check
				met = pair[0]
				value = pair[1]
		if met or Time.get_ticks_msec() >= deadline:
			var out: Dictionary = {"found": met, "waited_ms": Time.get_ticks_msec() - started}
			if node != null:
				out["path"] = str(node.get_path())
			if not property_name.is_empty() and node != null:
				out["value"] = VariantCodec.encode(value)
			return out
		await tree().process_frame
	return Errors.internal("Unreachable.")


static func _is_global_class(name: String) -> bool:
	for entry: Dictionary in ProjectSettings.get_global_class_list():
		if str(entry.get("class", "")) == name:
			return true
	return false


func _first_match(by: String, wanted: String) -> Node:
	match by:
		"path":
			return find_node(wanted)
		"group":
			for node: Node in tree().get_nodes_in_group(StringName(wanted)):
				if node.is_inside_tree():
					return node
			return null
		_:
			var stack: Array[Node] = [tree().root]
			while not stack.is_empty():
				var node: Node = stack.pop_front()
				if is_of_type(node, wanted):
					return node
				stack.append_array(node.get_children())
			return null


## [equal, current value] or an error when the property does not exist or
## equals does not fit its type.
static func _property_equals(node: Node, property: String, equals: Variant, cache: Dictionary) -> Variant:
	var access: Variant = PropertyAccess.resolve(node, property)
	if access is Errors.McpError:
		return access
	var found: Dictionary = access
	var info: Dictionary = found["info"]
	var key: String = "%s/%d" % [node.get_class(), Params.whole(info.get("type", 0))]
	if not cache.has(key):
		var parsed: Dictionary = ValueParser.parse_property(equals, info, "equals")
		if parsed.get("ok") != true:
			return ValueParser.to_error(parsed, "equals for %s" % property)
		cache[key] = parsed["value"]
	var target: Variant = cache[key]
	var current: Variant = found["value"]
	return [values_equal(current, target), current]


## Equality for waiting: floats and float vectors compare approximately.
static func values_equal(a: Variant, b: Variant) -> bool:
	return GameInput.values_equal(a, b)


# --- find_nodes_by_script ----------------------------------------------------


## Returns {"script", "nodes": [{"path", "type", "script"}], "total",
## "truncated"}.
func find_nodes_by_script(params: Dictionary) -> Variant:
	var script_param: Variant = Params.required_string(params, "script")
	if script_param is Errors.McpError:
		return script_param
	var include_subclasses: Variant = Params.optional_bool(params, "include_subclasses", true)
	if include_subclasses is Errors.McpError:
		return include_subclasses
	var limit: Variant = Params.optional_int(params, "limit", FIND_DEFAULT_LIMIT, 1, FIND_MAX_LIMIT)
	if limit is Errors.McpError:
		return limit
	var target: Variant = _script_for(str(script_param).strip_edges())
	if target is Errors.McpError:
		return target
	var wanted: Script = target
	var subclasses: bool = include_subclasses == true
	var nodes: Array = []
	var total: int = 0
	var stack: Array[Node] = [tree().root]
	while not stack.is_empty():
		var node: Node = stack.pop_front()
		if _uses_script(node, wanted, subclasses):
			total += 1
			if nodes.size() < Params.whole(limit):
				nodes.append({"path": str(node.get_path()), "type": node.get_class(), "script": script_path(node)})
		stack.append_array(node.get_children())
	return {"script": wanted.resource_path, "nodes": nodes, "total": total, "truncated": total > nodes.size()}


static func _script_for(text: String) -> Variant:
	if text.is_empty():
		return Errors.invalid_params("script must not be empty.")
	var path: String = text
	if not text.begins_with("res://") and not text.begins_with("uid://"):
		var names: Array = []
		path = ""
		for entry: Dictionary in ProjectSettings.get_global_class_list():
			names.append(str(entry.get("class", "")))
			if str(entry.get("class", "")) == text:
				path = str(entry.get("path", ""))
		if path.is_empty():
			var suggestions: Array = PropertyAccess.suggest(text, names)
			return Errors.not_found(
				"No script declares class_name %s." % text,
				"Did you mean %s?" % ", ".join(PackedStringArray(suggestions)) if not suggestions.is_empty() else "Pass a res:// script path or a class_name the project declares.",
				{"script": text, "suggestions": suggestions}
			)
	if not ResourceLoader.exists(path):
		return Errors.not_found("%s does not exist." % path, "Pass a res:// script path or a class_name.", {"script": path})
	var loaded: Variant = load(path)
	if not loaded is Script:
		return Errors.invalid_params("%s is not a script." % path)
	return loaded


static func _uses_script(node: Node, wanted: Script, include_subclasses: bool) -> bool:
	var script: Variant = node.get_script()
	while script is Script:
		var s: Script = script
		if s == wanted or (not wanted.resource_path.is_empty() and s.resource_path == wanted.resource_path):
			return true
		if not include_subclasses:
			return false
		script = s.get_base_script()
	return false


# --- get_autoload ------------------------------------------------------------


## The project's autoloads as [{"name", "file", "singleton"}], in order.
static func autoload_entries() -> Array:
	var out: Array = []
	for prop: Dictionary in ProjectSettings.get_property_list():
		var key: String = str(prop["name"])
		if not key.begins_with(AUTOLOAD_PREFIX):
			continue
		var raw: String = str(ProjectSettings.get_setting(key, ""))
		var file: String = raw.trim_prefix("*")
		if file.begins_with("uid://"):
			var id: int = ResourceUID.text_to_id(file)
			if id != ResourceUID.INVALID_ID and ResourceUID.has_id(id):
				file = ResourceUID.get_id_path(id)
		out.append({"name": key.trim_prefix(AUTOLOAD_PREFIX), "file": file, "singleton": raw.begins_with("*")})
	return out


## Without name: {"autoloads": [{"name", "path", "type", "script"?, "file",
## "singleton"}]}. With name: that autoload's properties like
## get_game_node_properties, plus "name".
func get_autoload(params: Dictionary) -> Variant:
	var name_param: Variant = Params.optional_string(params, "name", "")
	if name_param is Errors.McpError:
		return name_param
	var wanted: String = str(name_param).strip_edges()
	var entries: Array = autoload_entries()
	var root: Window = tree().root
	# Autoload nodes are the first children of the root, in project order.
	entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var node_a: Node = root.get_node_or_null(NodePath(str(a["name"])))
		var node_b: Node = root.get_node_or_null(NodePath(str(b["name"])))
		var index_a: int = node_a.get_index() if node_a != null else 1 << 30
		var index_b: int = node_b.get_index() if node_b != null else 1 << 30
		return index_a < index_b)
	if wanted.is_empty():
		var listed: Array = []
		for entry: Dictionary in entries:
			var node: Node = root.get_node_or_null(NodePath(str(entry["name"])))
			if node == null:
				listed.append({"name": entry["name"], "path": null, "file": entry["file"], "singleton": entry["singleton"], "loaded": false})
				continue
			var item: Dictionary = {"name": entry["name"], "path": str(node.get_path()), "type": node.get_class(), "file": entry["file"], "singleton": entry["singleton"]}
			var script: Variant = script_path(node)
			if script != null:
				item["script"] = script
			listed.append(item)
		return {"autoloads": listed}
	var names: Array = []
	for entry: Dictionary in entries:
		names.append(entry["name"])
		if entry["name"] == wanted:
			var node: Node = root.get_node_or_null(NodePath(wanted))
			if node == null:
				return Errors.not_found(
					"The autoload %s is registered but has no node in the running game." % wanted,
					"Its file %s may have failed to load; read the game's errors with get_editor_errors." % entry["file"],
					{"name": wanted}
				)
			var read: Variant = node_properties(node, params)
			if read is Dictionary:
				var read_dict: Dictionary = read
				var out: Dictionary = {"name": wanted}
				out.merge(read_dict)
				return out
			return read
	var suggestions: Array = PropertyAccess.suggest(wanted, names)
	var hint: String = "Autoloads of this game: %s." % ", ".join(PackedStringArray(names)) if not names.is_empty() else "The project has no autoloads."
	if not suggestions.is_empty():
		hint = "Did you mean %s?" % ", ".join(PackedStringArray(suggestions))
	return Errors.not_found("The game has no autoload named %s." % wanted, hint, {"name": wanted, "suggestions": suggestions})


# --- get_performance_monitors ------------------------------------------------


## Returns {"monitors": {name: value | {min, max, mean}}, "frames",
## "headless", "custom_monitors"}.
func get_performance_monitors(params: Dictionary) -> Variant:
	var checked: Variant = PerformanceMonitors.sampling_params(params)
	if checked is Errors.McpError:
		return checked
	var setup: Dictionary = checked
	var names: PackedStringArray = setup["names"]
	var samples: int = setup["samples"]
	var result: Dictionary = await PerformanceMonitors.sample_monitors(names, samples)
	result["headless"] = DisplayServer.get_name() == "headless"
	return result


