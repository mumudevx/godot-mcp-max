@tool
extends RefCounted
## Signal and group tools: connect_signal, disconnect_signal,
## get_node_groups, set_node_groups, find_nodes_in_group.
##
## Connections are made the way the editor's Node dock makes them: with the
## persist flag (so the scene saves them), binds and unbinds on the callable,
## as one undo step. Connections and groups that come from an instanced or
## inherited scene's own file (Godot marks such connections with
## CONNECT_INHERITED_FLAG) cannot be removed here, as in the editor.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const Undo := preload("res://addons/godot_mcp_max/core/undo.gd")
const NodeRules := preload("res://addons/godot_mcp_max/core/node_rules.gd")
const PropertyAccess := preload("res://addons/godot_mcp_max/core/property_access.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")

## The first Godot whose scenes keep binds and unbinds of one connection.
const MIN_BINDS_WITH_UNBINDS: String = "4.6"

## Object.CONNECT_INHERITED (32 in Godot 4.7): set on connections that an
## instanced or inherited scene brings. Not exposed to GDScript.
const CONNECT_INHERITED_FLAG: int = 32

const FLAG_NAMES: Dictionary[String, int] = {
	"deferred": CONNECT_DEFERRED,
	"one_shot": CONNECT_ONE_SHOT,
	"reference_counted": CONNECT_REFERENCE_COUNTED,
}
const MAX_BINDS: int = 32
const MAX_UNBINDS: int = 32
const GLOBAL_GROUP_PREFIX: String = "global_group/"
const FIND_LIMIT_MIN: int = 1
const FIND_LIMIT_MAX: int = 2000
const FIND_LIMIT_DEFAULT: int = 200
const MAX_GROUPS_PER_CALL: int = 200

var _log_buffer: LogBuffer = null


func _init(log_buffer: LogBuffer) -> void:
	_log_buffer = log_buffer


func register(router: CommandRouter) -> void:
	router.register("connect_signal", connect_signal)
	router.register("disconnect_signal", disconnect_signal)
	router.register("get_node_groups", get_node_groups)
	router.register("set_node_groups", set_node_groups)
	router.register("find_nodes_in_group", find_nodes_in_group)


static func _finish(result: Dictionary, fields: Dictionary, flags: Variant) -> Dictionary:
	result.merge(fields)
	if flags is Dictionary:
		var flag_fields: Dictionary = flags
		result.merge(flag_fields)
	return result


# --- signals -----------------------------------------------------------------


## Returns {"source", "signal", "target", "method", "flags", "binds",
## "unbinds", "method_exists"} plus the edit fields.
func connect_signal(params: Dictionary) -> Variant:
	var common: Variant = await _connection_params(params)
	if common is Errors.McpError:
		return common
	var c: Dictionary = common
	var flag_names: Variant = Params.optional_string_array(params, "flags", PackedStringArray(), 3)
	if flag_names is Errors.McpError:
		return flag_names
	var flags: int = CONNECT_PERSIST
	var flag_list: Array = []
	for name: String in flag_names:
		if not FLAG_NAMES.has(name):
			return Errors.invalid_params(
				"Unknown connection flag %s." % name,
				"Flags are %s." % ", ".join(PackedStringArray(FLAG_NAMES.keys())),
				{"allowed": FLAG_NAMES.keys()}
			)
		if not flag_list.has(name):
			flag_list.append(name)
			flags |= FLAG_NAMES[name]
	var binds_raw: Variant = params.get("binds")
	var binds: Array = []
	if binds_raw != null:
		if not binds_raw is Array:
			return Errors.invalid_params("binds must be an array of values passed to the method after the signal's arguments.")
		var raw_binds: Array = binds_raw
		if raw_binds.size() > MAX_BINDS:
			return Errors.invalid_params("binds may hold at most %d values." % MAX_BINDS)
		for i: int in raw_binds.size():
			var parsed: Dictionary = ValueParser.parse(raw_binds[i], TYPE_NIL, PROPERTY_HINT_NONE, "", "binds[%d]" % i)
			if not parsed["ok"]:
				return ValueParser.to_error(parsed, "binds[%d]" % i)
			binds.append(parsed["value"])
	var unbinds_value: Variant = Params.optional_int(params, "unbinds", 0, 0, MAX_UNBINDS)
	if unbinds_value is Errors.McpError:
		return unbinds_value
	var unbinds: int = unbinds_value
	# Before Godot 4.6 a scene stores either binds or unbinds for a connection,
	# never both: saving or loading drops the binds.
	if not binds.is_empty() and unbinds > 0 and not _saves_binds_with_unbinds():
		return Errors.unsupported_version(
			"binds together with unbinds needs Godot %s or newer: this Godot drops the binds when the scene is saved or loaded." % MIN_BINDS_WITH_UNBINDS,
			"Use binds or unbinds alone, or Godot %s or newer." % MIN_BINDS_WITH_UNBINDS,
			{"needed": MIN_BINDS_WITH_UNBINDS}
		)
	var allow_missing: Variant = Params.optional_bool(params, "allow_missing_method", false)
	if allow_missing is Errors.McpError:
		return allow_missing

	var root: Node = c["root"]
	var source: Node = c["source"]
	var target: Node = c["target"]
	var signal_name: String = c["signal"]
	var method: String = c["method"]
	var exists: bool = method_exists(target, method)
	var missing_allowed: bool = allow_missing
	if not exists and not missing_allowed:
		var methods: Array = PropertyAccess.suggest(method, script_methods(target))
		var hint: String = "Add the method to the target's script first, or pass allow_missing_method: true to connect anyway."
		if not methods.is_empty():
			hint = "Did you mean %s? %s" % [", ".join(PackedStringArray(methods)), hint]
		return Errors.invalid_params(
			"%s (%s) has no method %s." % [SceneAccess.node_path(root, target), _class_label(target), method],
			hint,
			{"method": method, "suggestions": methods}
		)
	var existing: Dictionary = find_connection(source, signal_name, target, method)
	if not existing.is_empty():
		return Errors.already_exists(
			"%s.%s is already connected to %s.%s." % [_label(root, source), signal_name, _label(root, target), method],
			"Disconnect it first with disconnect_signal to change its flags or binds.",
			{"connection": describe_connection(root, source, signal_name, existing)}
		)
	var callable: Callable = Callable(target, method)
	if not binds.is_empty():
		callable = callable.bindv(binds)
	if unbinds > 0:
		callable = callable.unbind(unbinds)
	var step: Undo.Step = Undo.begin("Connect %s.%s to %s.%s" % [_label(root, source), signal_name, _label(root, target), method], root)
	step.manager.add_do_method(source, "connect", signal_name, callable, flags)
	step.manager.add_undo_method(source, "disconnect", signal_name, callable)
	var fields: Dictionary = step.commit()
	return _finish(
		{
			"source": SceneAccess.node_path(root, source),
			"signal": signal_name,
			"target": SceneAccess.node_path(root, target),
			"method": method,
			"flags": flag_list,
			"binds": VariantCodec.encode(binds),
			"unbinds": unbinds,
			"method_exists": exists,
		},
		fields,
		c["flags"]
	)


## Returns the removed connection {"source", "signal", "target", "method",
## "flags", "binds", "unbinds"} plus the edit fields.
func disconnect_signal(params: Dictionary) -> Variant:
	var common: Variant = await _connection_params(params)
	if common is Errors.McpError:
		return common
	var c: Dictionary = common
	var root: Node = c["root"]
	var source: Node = c["source"]
	var target: Node = c["target"]
	var signal_name: String = c["signal"]
	var method: String = c["method"]
	var connection: Dictionary = find_connection(source, signal_name, target, method)
	if connection.is_empty():
		var existing: Array = []
		for entry: Dictionary in source.get_signal_connection_list(signal_name):
			existing.append(describe_connection(root, source, signal_name, entry))
		return Errors.not_found(
			"%s.%s is not connected to %s.%s." % [_label(root, source), signal_name, _label(root, target), method],
			"The signal's connections are listed in data.connections." if not existing.is_empty() else "The signal has no connections.",
			{"connections": existing}
		)
	var flags: int = connection["flags"]
	if (flags & CONNECT_INHERITED_FLAG) != 0:
		var origin: String = _connection_origin(root, source)
		return Errors.invalid_params(
			"This connection comes from the scene file %s and is saved there, not in this scene; it cannot be removed here." % origin,
			"Open %s with open_scene and disconnect it there." % origin,
			{"connection": describe_connection(root, source, signal_name, connection), "defined_in": origin}
		)
	if (flags & CONNECT_PERSIST) == 0:
		return Errors.invalid_params(
			"This connection was made by code at run time in the editor (it is not saved with the scene); only saved connections can be removed here.",
			"",
			{"connection": describe_connection(root, source, signal_name, connection)}
		)
	var callable: Callable = connection["callable"]
	var step: Undo.Step = Undo.begin("Disconnect %s.%s from %s.%s" % [_label(root, source), signal_name, _label(root, target), method], root)
	step.manager.add_do_method(source, "disconnect", signal_name, callable)
	step.manager.add_undo_method(source, "connect", signal_name, callable, flags)
	var fields: Dictionary = step.commit()
	return _finish(describe_connection(root, source, signal_name, connection), fields, c["flags"])


## Reads and checks source, signal, target and method. Returns {"root",
## "source", "target", "signal", "method", "flags"} or an error.
func _connection_params(params: Dictionary) -> Variant:
	var source_param: Variant = Params.required_string(params, "source")
	if source_param is Errors.McpError:
		return source_param
	var signal_param: Variant = Params.required_string(params, "signal")
	if signal_param is Errors.McpError:
		return signal_param
	var target_param: Variant = Params.required_string(params, "target")
	if target_param is Errors.McpError:
		return target_param
	var method_param: Variant = Params.required_string(params, "method")
	if method_param is Errors.McpError:
		return method_param
	var method: String = method_param
	if not method.is_valid_ascii_identifier():
		return Errors.invalid_params("%s is not a valid method name." % method, "Method names are identifiers such as _on_button_pressed.")
	var scene_target: Variant = await SceneAccess.target(params, _log_buffer)
	if scene_target is Errors.McpError:
		return scene_target
	var info: Dictionary = scene_target
	var root: Node = info["root"]
	var source_result: Variant = SceneAccess.resolve(root, str(source_param), "source")
	if source_result is Errors.McpError:
		return source_result
	var target_result: Variant = SceneAccess.resolve(root, str(target_param), "target")
	if target_result is Errors.McpError:
		return target_result
	var source: Node = source_result
	var signal_name: String = signal_param
	if not source.has_signal(signal_name):
		var names: Array = []
		for sig: Dictionary in source.get_signal_list():
			names.append(str(sig["name"]))
		var suggestions: Array = PropertyAccess.suggest(signal_name, names)
		var hint: String = "List the signals in the editor's Node dock or the class reference."
		if not suggestions.is_empty():
			hint = "Did you mean %s?" % ", ".join(PackedStringArray(suggestions))
		return Errors.not_found(
			"%s (%s) has no signal %s." % [SceneAccess.node_path(root, source), _class_label(source), signal_name],
			hint,
			{"signal": signal_name, "suggestions": suggestions}
		)
	return {"root": root, "source": source, "target": target_result, "signal": signal_name, "method": method, "flags": info["flags"]}


static func _class_label(node: Node) -> String:
	var script_name: String = NodeRules.script_class_name(node)
	if not script_name.is_empty():
		return script_name
	var script: Variant = NodeRules.script_path(node)
	if script != null:
		return "%s with %s" % [node.get_class(), script]
	return node.get_class()


## True when target's class or script (or a base script) has the method.
static func method_exists(target: Node, method: String) -> bool:
	if ClassDB.class_has_method(target.get_class(), method):
		return true
	return script_methods(target).has(method)


## Names of the methods defined by target's script and its base scripts.
static func script_methods(target: Node) -> Array:
	var out: Array = []
	var attached: Variant = target.get_script()
	var script: Script = attached if attached is Script else null
	var depth: int = 0
	while script != null and depth < 32:
		for info: Dictionary in script.get_script_method_list():
			var name: String = str(info["name"])
			if not out.has(name):
				out.append(name)
		script = script.get_base_script()
		depth += 1
	return out


## The connection of source's signal to target.method as returned by
## get_signal_connection_list(), or {}.
static func find_connection(source: Node, signal_name: String, target: Node, method: String) -> Dictionary:
	for entry: Dictionary in source.get_signal_connection_list(signal_name):
		var callable: Callable = entry["callable"]
		if callable.get_object() == target and str(callable.get_method()) == method:
			return entry
	return {}


## {"source", "signal", "target", "method", "flags", "binds", "unbinds",
## "saved"?, "inherited"?} of a connection entry.
static func describe_connection(root: Node, source: Node, signal_name: String, entry: Dictionary) -> Dictionary:
	var callable: Callable = entry["callable"]
	var flags: int = entry["flags"]
	var target: Object = callable.get_object()
	var target_text: Variant = null
	if target is Node:
		var target_node: Node = target
		target_text = SceneAccess.node_path(root, target_node) if target_node == root or root.is_ancestor_of(target_node) else str(target_node.get_path())
	elif target != null:
		target_text = target.get_class()
	var flag_list: Array = []
	for name: String in FLAG_NAMES:
		if (flags & FLAG_NAMES[name]) != 0:
			flag_list.append(name)
	var out: Dictionary = {
		"source": SceneAccess.node_path(root, source),
		"signal": signal_name,
		"target": target_text,
		"method": str(callable.get_method()),
		"flags": flag_list,
		"binds": VariantCodec.encode(callable.get_bound_arguments()),
		"unbinds": callable.get_unbound_arguments_count(),
	}
	if (flags & CONNECT_PERSIST) == 0:
		out["saved"] = false
	if (flags & CONNECT_INHERITED_FLAG) != 0:
		out["inherited"] = true
	return out


## The scene file a source node's inherited connections are saved in: the
## file of the instance it belongs to, or the base scene of the edited scene.
static func _connection_origin(root: Node, source: Node) -> String:
	if source != root and not source.scene_file_path.is_empty():
		return source.scene_file_path
	var owner: Node = NodeRules.foreign_owner(root, source)
	if owner != null:
		return owner.scene_file_path
	var base: String = NodeRules.base_scene_path(root)
	return base if not base.is_empty() else str(root.scene_file_path)


# --- groups ------------------------------------------------------------------


## Returns {"path", "groups": [{"name", "source", "global"}]}.
func get_node_groups(params: Dictionary) -> Variant:
	var resolved: Variant = await _target_node(params)
	if resolved is Errors.McpError:
		return resolved
	var info: Dictionary = resolved
	var root: Node = info["root"]
	var node: Node = info["node"]
	var result: Dictionary = {"path": SceneAccess.node_path(root, node), "groups": describe_groups(root, node)}
	var flags: Dictionary = info["flags"]
	result.merge(flags)
	return result


func _target_node(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var resolved: Variant = SceneAccess.resolve(root, str(path_param), "path")
	if resolved is Errors.McpError:
		return resolved
	return {"root": root, "node": resolved, "flags": info["flags"]}


## The groups of node, sorted: [{"name", "source": "scene" | "instance" |
## "inherited", "global"}].
static func describe_groups(root: Node, node: Node) -> Array:
	var from_file: Array = SceneAccess.inherited_groups(root, node)
	var file_source: String = "inherited"
	if SceneAccess.is_instance_root(root, node) or NodeRules.foreign_owner(root, node) != null:
		file_source = "instance"
	var names: Array = []
	for group: StringName in node.get_groups():
		var text: String = str(group)
		if not text.begins_with("_"):
			names.append(text)
	names.sort()
	var out: Array = []
	for name: String in names:
		out.append({
			"name": name,
			"source": file_source if from_file.has(name) else "scene",
			"global": ProjectSettings.has_setting(GLOBAL_GROUP_PREFIX + name),
		})
	return out


## Returns {"path", "groups", "added", "removed"} plus the edit fields
## (undo_action null when nothing changed).
func set_node_groups(params: Dictionary) -> Variant:
	var has_full: bool = params.get("groups") != null
	var has_delta: bool = params.get("add") != null or params.get("remove") != null
	if has_full == has_delta:
		return Errors.invalid_params(
			"Pass either groups (the complete new list) or add and/or remove.",
			"For example {\"path\": \"Enemy\", \"add\": [\"enemies\"]}."
		)
	var lists: Dictionary = {}
	for key: String in ["groups", "add", "remove"]:
		var value: Variant = Params.optional_string_array(params, key, PackedStringArray(), MAX_GROUPS_PER_CALL)
		if value is Errors.McpError:
			return value
		var names: PackedStringArray = value
		for name: String in names:
			var bad: Errors.McpError = NodeRules.check_group_name(name, "%s entry" % key)
			if bad != null:
				return bad
		lists[key] = names
	var resolved: Variant = await _target_node(params)
	if resolved is Errors.McpError:
		return resolved
	var info: Dictionary = resolved
	var root: Node = info["root"]
	var node: Node = info["node"]
	var current: Array = describe_groups(root, node)
	var current_names: Array = []
	var locked: Array = []
	for entry: Dictionary in current:
		current_names.append(entry["name"])
		if entry["source"] != "scene":
			locked.append(entry["name"])
	var to_add: Array = []
	var to_remove: Array = []
	if has_full:
		var wanted: PackedStringArray = lists["groups"]
		for name: String in wanted:
			if not current_names.has(name) and not to_add.has(name):
				to_add.append(name)
		for name: String in current_names:
			if not wanted.has(name):
				to_remove.append(name)
	else:
		var adding: PackedStringArray = lists["add"]
		var removing: PackedStringArray = lists["remove"]
		for name: String in adding:
			if removing.has(name):
				return Errors.invalid_params("%s is both in add and in remove." % name)
			if not current_names.has(name) and not to_add.has(name):
				to_add.append(name)
		for name: String in removing:
			if current_names.has(name) and not to_remove.has(name):
				to_remove.append(name)
	var refused: Array = []
	for name: String in to_remove:
		if locked.has(name):
			refused.append(name)
	if not refused.is_empty():
		var sources: Dictionary = {}
		for entry: Dictionary in current:
			if refused.has(entry["name"]):
				sources[entry["name"]] = entry["source"]
		return Errors.invalid_params(
			"%s cannot be removed from %s: the group(s) come from the scene's %s file, where they are saved." % [
				", ".join(PackedStringArray(refused)), SceneAccess.node_path(root, node), "instanced" if sources.values().has("instance") else "base"],
			"Remove them in that scene instead (open it with open_scene); nothing was changed.",
			{"groups": refused, "sources": sources}
		)
	var fields: Dictionary = {}
	if to_add.is_empty() and to_remove.is_empty():
		fields = {"scene": SceneAccess.path_or_null(root), "unsaved": SceneAccess.is_unsaved(root), "undo_action": null}
	else:
		var step: Undo.Step = Undo.begin("Set groups of %s" % SceneAccess.node_path(root, node), root)
		for name: String in to_add:
			step.manager.add_do_method(node, "add_to_group", name, true)
			step.manager.add_undo_method(node, "remove_from_group", name)
		for name: String in to_remove:
			step.manager.add_do_method(node, "remove_from_group", name)
			step.manager.add_undo_method(node, "add_to_group", name, true)
		fields = step.commit()
	to_add.sort()
	to_remove.sort()
	return _finish(
		{"path": SceneAccess.node_path(root, node), "groups": describe_groups(root, node), "added": to_add, "removed": to_remove},
		fields,
		info["flags"]
	)


## Returns {"group", "nodes": [{"path", "name", "type"}], "total", "truncated",
## "known_groups"?}.
func find_nodes_in_group(params: Dictionary) -> Variant:
	var group_param: Variant = Params.required_string(params, "group")
	if group_param is Errors.McpError:
		return group_param
	var limit_param: Variant = Params.optional_int(params, "limit", FIND_LIMIT_DEFAULT, FIND_LIMIT_MIN, FIND_LIMIT_MAX)
	if limit_param is Errors.McpError:
		return limit_param
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var group: String = group_param
	var limit: int = limit_param
	var nodes: Array = []
	var total: int = 0
	var known: Array = []
	var queue: Array[Node] = [root]
	var q: int = 0
	while q < queue.size():
		var node: Node = queue[q]
		q += 1
		if node.is_in_group(group):
			total += 1
			if nodes.size() < limit:
				nodes.append({"path": SceneAccess.node_path(root, node), "name": str(node.name), "type": node.get_class()})
		for name: StringName in node.get_groups():
			var text: String = str(name)
			if not text.begins_with("_") and not known.has(text):
				known.append(text)
		queue.append_array(SceneAccess.scene_children(root, node))
	var result: Dictionary = {"group": group, "nodes": nodes, "total": total, "truncated": total > nodes.size()}
	if total == 0:
		known.sort()
		result["known_groups"] = known
	var flags: Dictionary = info["flags"]
	result.merge(flags)
	return result


## Name of a node for messages and undo actions: its path, or the root's
## name for the scene root (so "Start.pressed to HUD._on_pressed", not "..").
static func _label(root: Node, node: Node) -> String:
	if node == root:
		return str(root.name)
	return SceneAccess.node_path(root, node)


static func _saves_binds_with_unbinds() -> bool:
	var info: Dictionary = Engine.get_version_info()
	var major: int = info["major"]
	var minor: int = info["minor"]
	return major > 4 or (major == 4 and minor >= 6)
