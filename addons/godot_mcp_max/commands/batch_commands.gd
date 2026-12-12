@tool
extends RefCounted
## Batch and refactoring tools: find_nodes_by_type, find_signal_connections,
## batch_set_property, batch_add_nodes, find_node_references,
## get_scene_dependencies and cross_scene_set_property.
##
## Reads of the open scene (or of a scene open in another tab) use its live
## nodes, so unsaved changes count, and never switch tabs. Reads of scenes
## that are not open, and project-wide reads (project: true), read the files
## as text through core/project_index.gd: nothing is opened, loaded,
## compiled or run. batch_set_property and batch_add_nodes edit the open
## scene as one undo step each (core/visual_batch.gd). cross_scene_set_property
## edits scene files as text (see its comment).

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const SceneText := preload("res://addons/godot_mcp_max/core/scene_text.gd")
const ScriptScan := preload("res://addons/godot_mcp_max/core/script_scan.gd")
const ProjectIndex := preload("res://addons/godot_mcp_max/core/project_index.gd")
const NodeQuery := preload("res://addons/godot_mcp_max/core/node_query.gd")
const NodeRules := preload("res://addons/godot_mcp_max/core/node_rules.gd")
const NodeReferences := preload("res://addons/godot_mcp_max/core/node_references.gd")
const PropertyAccess := preload("res://addons/godot_mcp_max/core/property_access.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const VisualBatch := preload("res://addons/godot_mcp_max/core/visual_batch.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")
const ScriptFiles := preload("res://addons/godot_mcp_max/core/script_files.gd")
const NodeCommands := preload("res://addons/godot_mcp_max/commands/node_commands.gd")
const SceneCommands := preload("res://addons/godot_mcp_max/commands/scene_commands.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")

const LIMIT_MAX: int = 10000
const FIND_LIMIT_DEFAULT: int = 200
const SET_LIMIT_DEFAULT: int = 500
const MAX_ADDED_NODES: int = 1000
const CONFIRM_FILES: int = 10
const STATIC_NOTE: String = "Found by reading the files as text: paths, signals and methods built at run time (string formatting, variables, call(), get_node() with a computed path, find_child()) are not seen."

var _log_buffer: LogBuffer = null
var _index: ProjectIndex = null


func _init(log_buffer: LogBuffer, index: ProjectIndex) -> void:
	_log_buffer = log_buffer
	_index = index


func register(router: CommandRouter) -> void:
	router.register("find_nodes_by_type", find_nodes_by_type)
	router.register("find_signal_connections", find_signal_connections)
	router.register("batch_set_property", batch_set_property)
	router.register("batch_add_nodes", batch_add_nodes)
	router.register("find_node_references", find_node_references)
	router.register("get_scene_dependencies", get_scene_dependencies)
	router.register("cross_scene_set_property", cross_scene_set_property)


## A whole number from a Variant that holds an int or a float (0 otherwise).
static func _int(value: Variant) -> int:
	if value is int:
		return value
	if value is float:
		var number: float = value
		return int(number)
	return 0


## A float from a Variant that holds a number (0.0 otherwise).
static func _float(value: Variant) -> float:
	if value is float or value is int:
		var number: float = value
		return number
	return 0.0


# --- shared --------------------------------------------------------------------------


static func _check_keys(params: Dictionary, known: PackedStringArray, tool: String) -> Errors.McpError:
	for key: Variant in params:
		if not known.has(str(key)):
			return Errors.invalid_params("%s has no input %s." % [tool, str(key)], "Its inputs: %s." % ", ".join(known))
	return null


## Every scene file of the project (text and binary).
func _scene_files() -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	for path: String in _index.files():
		if ProjectIndex.is_scene(path):
			out.append(path)
	return out


## Where a read looks. Returns {"mode": "live", "root", "scene"} or
## {"mode": "files", "scenes": [...], "project": bool}, or an error.
## scene: a scene open in a tab is read live (without switching to it);
## any other scene from its file.
func _read_scope(params: Dictionary) -> Variant:
	var project: Variant = Params.optional_bool(params, "project", false)
	if project is Errors.McpError:
		return project
	if project == true:
		if params.get("scene") != null:
			return Errors.invalid_params("Pass scene or project: true, not both.")
		return {"mode": "files", "scenes": _scene_files(), "project": true}
	if params.get("scene") != null:
		var checked: Variant = SceneAccess.existing_scene_path(str(params["scene"]), "scene")
		if checked is Errors.McpError:
			return checked
		var path: String = checked
		var open_root: Node = SceneAccess.find_open_root(path)
		if open_root != null:
			return {"mode": "live", "root": open_root, "scene": path}
		return {"mode": "files", "scenes": PackedStringArray([path]), "project": false}
	var root: Node = SceneAccess.edited_root()
	if root == null:
		return Errors.no_scene_open("No scene is open.", "Pass scene (a .tscn path) or project: true.")
	return {"mode": "live", "root": root, "scene": SceneAccess.path_or_null(root)}


## The nodes of the scene of root that belong to it (root, its own nodes,
## instance roots and nodes of editable instances), depth first.
static func _live_nodes(root: Node, start: Node) -> Array[Node]:
	var out: Array[Node] = []
	var stack: Array[Node] = [start]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		out.append(node)
		var children: Array[Node] = node.get_children()
		children.reverse()
		for child: Node in children:
			if SceneAccess.belongs_to_scene(root, child):
				stack.append(child)
	return out


static func _limit(params: Dictionary, default: int) -> Variant:
	return Params.optional_int(params, "limit", default, 1, LIMIT_MAX)


## Open scenes with unsaved changes, for notes on reads from files.
static func _unsaved_open() -> Array:
	return SceneAccess.unsaved_scene_paths()


# --- find_nodes_by_type ----------------------------------------------------------------


## Returns {"nodes": [{"scene", "path", "type", "script"?, "instance_of"?,
## "matched"?}], "total", "truncated", "scenes_searched", "unknown_values"?,
## "unreadable"?, "note"?}.
func find_nodes_by_type(params: Dictionary) -> Variant:
	var bad: Errors.McpError = _check_keys(params, ["type", "exact", "scene", "project", "root", "where", "in_group", "has_script", "limit"], "find_nodes_by_type")
	if bad != null:
		return bad
	var type_param: Variant = Params.required_string(params, "type")
	if type_param is Errors.McpError:
		return type_param
	var exact: Variant = Params.optional_bool(params, "exact", false)
	if exact is Errors.McpError:
		return exact
	var limit: Variant = _limit(params, FIND_LIMIT_DEFAULT)
	if limit is Errors.McpError:
		return limit
	var group: Variant = Params.optional_string(params, "in_group", "")
	if group is Errors.McpError:
		return group
	var has_script: Variant = params.get("has_script")
	if has_script != null and not has_script is bool:
		return Errors.invalid_params("has_script must be true or false.")
	var where: Variant = params.get("where")
	var bad_where: Errors.McpError = NodeQuery.check_where(where)
	if bad_where != null:
		return bad_where
	var classes: Dictionary = ProjectIndex.global_classes()
	var type_info: Variant = NodeQuery.resolve_type(str(type_param), classes)
	if type_info is Errors.McpError:
		return type_info
	var type: Dictionary = type_info
	var exact_flag: bool = exact == true
	var scope: Variant = _read_scope(params)
	if scope is Errors.McpError:
		return scope
	var info: Dictionary = scope
	var root_path: String = str(params.get("root", "")) if params.get("root") != null else ""
	var found: Array = []
	var total: int = 0
	var unknown: int = 0
	var unreadable: Array = []
	var searched: int = 0
	if info["mode"] == "live":
		var root: Node = info["root"]
		var start: Node = root
		if not root_path.is_empty():
			var resolved: Variant = SceneAccess.resolve(root, root_path, "root")
			if resolved is Errors.McpError:
				return resolved
			start = resolved
		searched = 1
		for node: Node in _live_nodes(root, start):
			if not NodeQuery.live_type_matches(node, type, exact_flag):
				continue
			if not str(group).is_empty() and not node.is_in_group(str(group)):
				continue
			if has_script != null and (node.get_script() != null) != (has_script == true):
				continue
			var check: Dictionary = NodeQuery.live_where(node, where)
			if not check["ok"]:
				continue
			total += 1
			if found.size() >= _int(limit):
				continue
			var entry: Dictionary = {"scene": info["scene"], "path": SceneAccess.node_path(root, node), "type": node.get_class()}
			var script_path: Variant = NodeRules.script_path(node)
			if script_path != null:
				entry["script"] = script_path
			if node != root and not node.scene_file_path.is_empty():
				entry["instance_of"] = node.scene_file_path
			if where != null:
				entry["matched"] = check["matched"]
			found.append(entry)
	else:
		var scenes: PackedStringArray = info["scenes"]
		for scene_path: String in scenes:
			var read: Dictionary = _index.scene_nodes(scene_path)
			if read.has("error"):
				unreadable.append({"scene": scene_path, "error": read["error"]})
				continue
			searched += 1
			for record: Dictionary in read["nodes"]:
				if not NodeQuery.under(str(record["path"]), root_path):
					continue
				if not NodeQuery.record_type_matches(_index, record, type, exact_flag, classes):
					continue
				var groups: Array = record["groups"]
				if not str(group).is_empty() and not groups.has(str(group)):
					continue
				var record_script: String = record["script"]
				if has_script != null and (not record_script.is_empty()) != (has_script == true):
					continue
				var file_check: Dictionary = NodeQuery.record_where(record, where)
				if file_check["unknown"]:
					unknown += 1
				if not file_check["ok"]:
					continue
				total += 1
				if found.size() >= _int(limit):
					continue
				var file_entry: Dictionary = {"scene": scene_path, "path": record["path"], "type": record["type"]}
				if not record_script.is_empty():
					file_entry["script"] = record_script
				if not str(record["instance_of"]).is_empty():
					file_entry["instance_of"] = record["instance_of"]
				if where != null:
					var matched_values: Dictionary = file_check["matched"]
					file_entry["matched"] = _decode_refs(matched_values, scene_path)
				found.append(file_entry)
	var out: Dictionary = {"nodes": found, "total": total, "truncated": total > found.size(), "scenes_searched": searched}
	if unknown > 0:
		out["unknown_values"] = unknown
		out["unknown_note"] = "%d node(s) of the type have a where property the file does not store (a script variable left at its default), so they were not matched." % unknown
	if not unreadable.is_empty():
		out["unreadable"] = unreadable
	if info["mode"] == "files":
		var unsaved: Array = _unsaved_open()
		if not unsaved.is_empty():
			out["note"] = "Read from the files; unsaved changes in %s are not included." % ", ".join(PackedStringArray(unsaved))
	return out


## Replaces {"$ext": id} values (as NodeQuery reports them) by the file.
func _decode_refs(matched: Dictionary, scene_path: String) -> Dictionary:
	var parsed: Dictionary = _index.scene(scene_path)
	var ext: Dictionary = parsed.get("ext", {})
	var out: Dictionary = {}
	for key: Variant in matched:
		var value: Variant = matched[key]
		if value is Dictionary:
			var ref: Dictionary = value
			if ref.has("$ext") and ext.has(str(ref["$ext"])):
				var entry: Dictionary = ext[str(ref["$ext"])]
				value = {"resource": ProjectIndex.ext_path(entry)}
			elif ref.has("$sub"):
				value = {"built_in": str(ref["$sub"])}
		out[key] = value
	return out


# --- find_signal_connections ----------------------------------------------------------


## Returns {"connections": [...], "total", "truncated", "problems"}.
func find_signal_connections(params: Dictionary) -> Variant:
	var bad: Errors.McpError = _check_keys(params, ["scene", "project", "signal", "source", "target", "method", "include_code", "limit"], "find_signal_connections")
	if bad != null:
		return bad
	var include_code: Variant = Params.optional_bool(params, "include_code", true)
	if include_code is Errors.McpError:
		return include_code
	var limit: Variant = _limit(params, FIND_LIMIT_DEFAULT)
	if limit is Errors.McpError:
		return limit
	var filters: Dictionary = {}
	for key: String in ["signal", "source", "target", "method"]:
		if params.get(key) != null:
			filters[key] = str(params[key])
	var scope: Variant = _read_scope(params)
	if scope is Errors.McpError:
		return scope
	var info: Dictionary = scope
	var classes: Dictionary = ProjectIndex.global_classes()
	var all: Array = []
	var problems: Array = []
	if info["mode"] == "live":
		var root: Node = info["root"]
		var scene_label: Variant = info["scene"]
		var types: Dictionary = {}
		var scripts: Dictionary = {}
		for node: Node in _live_nodes(root, root):
			var label: String = SceneAccess.node_path(root, node)
			types[label] = node.get_class()
			var attached: Variant = NodeRules.script_path(node)
			scripts[label] = str(attached) if attached != null else ""
		for node: Node in _live_nodes(root, root):
			var source_label: String = SceneAccess.node_path(root, node)
			for signal_info: Dictionary in node.get_signal_list():
				for connection: Dictionary in node.get_signal_connection_list(str(signal_info["name"])):
					var flags: int = connection["flags"]
					if (flags & CONNECT_PERSIST) == 0:
						continue
					var callable: Callable = connection["callable"]
					var target_object: Object = callable.get_object()
					if not target_object is Node:
						continue
					var target_node: Node = target_object
					if not SceneAccess.belongs_to_scene(root, target_node):
						continue
					var entry: Dictionary = {
						"scene": scene_label, "source": source_label, "signal": str(signal_info["name"]),
						"target": SceneAccess.node_path(root, target_node), "method": str(callable.get_method()), "flags": flags,
					}
					var binds: Array = callable.get_bound_arguments()
					if not binds.is_empty():
						entry["binds"] = VariantCodec.encode(binds)
					entry["source_type"] = node.get_class()
					all.append(entry)
					_check_connection(entry, types, scripts, classes, problems)
		if include_code == true:
			for label: Variant in scripts:
				_code_connections(str(scripts[label]), scene_label, str(label), all, classes)
	else:
		var scenes: PackedStringArray = info["scenes"]
		var code_seen: Dictionary = {}
		for scene_path: String in scenes:
			var parsed: Dictionary = _index.scene(scene_path)
			if parsed.has("error"):
				continue
			var read: Dictionary = _index.scene_nodes(scene_path)
			var types: Dictionary = {}
			var scripts: Dictionary = {}
			for record: Dictionary in read["nodes"]:
				types[str(record["path"])] = record["type"]
				scripts[str(record["path"])] = record["script"]
			for connection: Dictionary in parsed["connections"]:
				var entry: Dictionary = {
					"scene": scene_path, "source": connection["from"], "signal": connection["signal"], "target": connection["to"],
					"method": connection["method"], "flags": connection["flags"],
				}
				if not str(connection["binds"]).is_empty():
					var binds_read: Dictionary = SceneText.read_value(str(connection["binds"]))
					entry["binds"] = VariantCodec.encode(binds_read["value"]) if binds_read["ok"] else connection["binds"]
				if not str(types.get(str(connection["from"]), "")).is_empty():
					entry["source_type"] = types[str(connection["from"])]
				all.append(entry)
				_check_connection(entry, types, scripts, classes, problems)
			if include_code == true and info["project"] == false:
				for label: Variant in scripts:
					_code_connections(str(scripts[label]), scene_path, str(label), all, classes)
			elif include_code == true:
				# Project-wide: a script's connections are listed once, in the
				# scene that attaches it (the first, in path order); scripts
				# attached nowhere are listed below without a scene.
				var ext: Dictionary = parsed["ext"]
				for node: Dictionary in parsed["nodes"]:
					var node_props: Dictionary = node["props"]
					if not node_props.has("script"):
						continue
					var script_id: String = SceneText.ext_id(str(node_props["script"]))
					if script_id.is_empty() or not ext.has(script_id):
						continue
					var script_entry: Dictionary = ext[script_id]
					var attached: String = ProjectIndex.ext_path(script_entry)
					if code_seen.has(attached):
						continue
					code_seen[attached] = true
					_code_connections(attached, scene_path, str(node["path"]), all, classes)
		if include_code == true and info["project"] == true:
			for path: String in _index.files():
				if ProjectIndex.is_script(path) and not code_seen.has(path):
					code_seen[path] = true
					_code_connections(path, null, "", all, classes)
	var out_list: Array = []
	var total: int = 0
	for entry: Dictionary in all:
		var keep: bool = true
		for key: Variant in filters:
			if str(entry.get(key, "")) != str(filters[key]):
				keep = false
		if not keep:
			continue
		total += 1
		if out_list.size() < _int(limit):
			out_list.append(entry)
	var kept_problems: Array = []
	for problem: Dictionary in problems:
		var keep_problem: bool = true
		for key: Variant in filters:
			if str(problem.get(key, "")) != str(filters[key]):
				keep_problem = false
		if keep_problem:
			kept_problems.append(problem)
	var result: Dictionary = {"connections": out_list, "total": total, "truncated": total > out_list.size(), "problems": kept_problems}
	if include_code == true:
		result["note"] = STATIC_NOTE
	return result


## Adds the connections made in code by the script at script_path (attached
## to the node at node_label in scene, or a script on its own when scene is
## null) to out.
func _code_connections(script_path: String, scene: Variant, node_label: String, out: Array, _classes: Dictionary) -> void:
	if script_path.is_empty() or script_path.contains("::") or not ProjectIndex.is_script(script_path) or not ProjectIndex.exists(script_path):
		return
	var scanned: Dictionary = _index.script(script_path)
	for connection: Dictionary in scanned.get("connects", []):
		var source_expr: String = connection["source"]
		var source: String = source_expr
		if scene != null:
			source = node_label if source_expr.is_empty() else "%s (%s)" % [source_expr, node_label]
		elif source_expr.is_empty():
			source = "self"
		var entry: Dictionary = {
			"scene": scene, "source": source, "signal": connection["signal"], "target": node_label if scene != null else "self",
			"method": connection["method"], "flags": 0, "in_code": true, "file": script_path, "line": connection["line"], "text": connection["text"],
		}
		if scene != null:
			var source_path: String = _code_source_path(source_expr, node_label)
			if not source_path.is_empty():
				entry["source_path"] = source_path
		out.append(entry)


## The scene path of the node a connect() source expression names, when it
## is the script's own node or a plain $Path ("" otherwise).
static func _code_source_path(source_expr: String, node_label: String) -> String:
	if source_expr.is_empty():
		return node_label
	if not source_expr.begins_with("$") or source_expr.contains("."):
		return ""
	var path: String = source_expr.trim_prefix("$").trim_prefix("\"").trim_suffix("\"")
	if path.begins_with("%") or path.is_empty():
		return ""
	return _resolve_relative(node_label, path)


## Adds a problem when the target has no such method or the source no such
## signal (checked against the engine class and the script chain's text).
func _check_connection(entry: Dictionary, types: Dictionary, scripts: Dictionary, classes: Dictionary, problems: Array) -> void:
	var source: String = entry["source"]
	var target: String = entry["target"]
	var signal_name: String = entry["signal"]
	var method: String = entry["method"]
	if types.has(source):
		var source_type: String = types[source]
		if not source_type.is_empty() and not ClassDB.class_has_signal(source_type, signal_name) and not _script_declares(str(scripts.get(source, "")), signal_name, "signals", classes):
			var known: bool = not str(scripts.get(source, "")).is_empty() or ClassDB.class_exists(source_type)
			if known:
				problems.append(_problem(entry, "%s (%s) has no signal %s" % [source, source_type, signal_name]))
	else:
		problems.append(_problem(entry, "the source node %s is not in the scene" % source))
	if types.has(target):
		var target_type: String = types[target]
		if not target_type.is_empty() and not ClassDB.class_has_method(target_type, method) and not _script_declares(str(scripts.get(target, "")), method, "functions", classes):
			problems.append(_problem(entry, "%s (%s) has no method %s" % [target, target_type if str(scripts.get(target, "")).is_empty() else str(scripts[target]), method]))
	else:
		problems.append(_problem(entry, "the target node %s is not in the scene" % target))


static func _problem(entry: Dictionary, text: String) -> Dictionary:
	return {"scene": entry["scene"], "source": entry["source"], "signal": entry["signal"], "target": entry["target"], "method": entry["method"], "problem": text}


## True when the script (or a script it extends) declares name in list
## ("signals" or "functions"), or the native class it extends has it.
func _script_declares(script_path: String, name: String, list: String, classes: Dictionary) -> bool:
	if script_path.is_empty() or script_path.contains("::"):
		return false
	for chained: String in _index.script_chain(script_path, classes):
		var declared: Array = _index.script(chained).get(list, [])
		for item: Dictionary in declared:
			if str(item["name"]) == name:
				return true
	var native: String = _index.script_native_base(script_path, classes)
	if native.is_empty():
		return false
	if list == "signals":
		return ClassDB.class_has_signal(native, name)
	return ClassDB.class_has_method(native, name)


# --- batch_set_property ----------------------------------------------------------------


## Returns {"changed": [{"path", "changes"}], "unchanged", "skipped": [{"path",
## "reason"}], "dry_run", "matched"} plus the edit fields.
func batch_set_property(params: Dictionary) -> Variant:
	var bad: Errors.McpError = _check_keys(params, ["scene", "targets", "property", "value", "properties", "scale", "offset", "dry_run", "limit"], "batch_set_property")
	if bad != null:
		return bad
	var values: Variant = _property_values(params)
	if values is Errors.McpError:
		return values
	var wanted: Dictionary = values
	var dry_run: Variant = Params.optional_bool(params, "dry_run", false)
	if dry_run is Errors.McpError:
		return dry_run
	var limit: Variant = _limit(params, SET_LIMIT_DEFAULT)
	if limit is Errors.McpError:
		return limit
	var arithmetic: bool = params.get("scale") != null or params.get("offset") != null
	if arithmetic and (params.get("value") != null or params.get("properties") != null):
		return Errors.invalid_params("Pass value (or properties) to replace, or scale / offset to change the current values, not both.")
	if params.get("targets") == null:
		return Errors.invalid_params("targets is required: a list of node paths or a selector {type?, group?, name_pattern?, root?, where?}.")
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var target_info: Dictionary = target
	var root: Node = target_info["root"]
	var nodes: Variant = _select_live(root, params["targets"], _int(limit))
	if nodes is Errors.McpError:
		return nodes
	var selected: Array[Node] = nodes
	var batch: VisualBatch = VisualBatch.new(root)
	var changed: Array = []
	var skipped: Array = []
	var unchanged: int = 0
	var spans: Array = []
	for node: Node in selected:
		var label: String = SceneAccess.node_path(root, node)
		var first: int = batch.plans.size()
		var skip_reason: String = ""
		var raw_values: Dictionary = {}
		for property: Variant in wanted:
			var property_text: String = str(property)
			var resolved: Variant = PropertyAccess.resolve(node, property_text)
			if resolved is Errors.McpError:
				var resolve_error: Errors.McpError = resolved
				skip_reason = "%s: %s" % [property_text, resolve_error.message]
				break
			raw_values[property_text] = wanted[property]
			if arithmetic:
				var current: Variant = node.get_indexed(NodePath(property_text))
				var computed: Variant = _arithmetic(current, params.get("scale"), params.get("offset"))
				if computed is String:
					skip_reason = "%s: %s" % [property_text, str(computed)]
					break
				raw_values[property_text] = VariantCodec.encode(computed)
		if not skip_reason.is_empty():
			skipped.append({"path": label, "reason": skip_reason})
			continue
		for property_text: Variant in raw_values:
			var failed: Errors.McpError = batch.set_live(node, str(property_text), raw_values[property_text], str(property_text))
			if failed != null:
				batch.discard()
				failed.message = "%s: %s" % [label, failed.message]
				return failed
		spans.append([node, label, first, batch.plans.size()])
	if spans.is_empty():
		batch.discard()
		return Errors.invalid_params(
			"No selected node has %s, so nothing was changed." % ", ".join(PackedStringArray(wanted.keys())),
			"Check the property name and the selection.",
			{"skipped": skipped, "matched": selected.size()}
		)
	var all_changes: Array = batch.changes()
	for span: Array in spans:
		var span_first: int = span[2]
		var span_last: int = span[3]
		var node_changes: Array = all_changes.slice(span_first, span_last)
		var any_change: bool = false
		for change: Dictionary in node_changes:
			if not change.has("unchanged"):
				any_change = true
		if any_change:
			changed.append({"path": span[1], "changes": node_changes})
		else:
			unchanged += 1
	var fields: Dictionary = {}
	if dry_run == true:
		batch.discard()
		fields = {"scene": SceneAccess.path_or_null(root), "unsaved": SceneAccess.is_unsaved(root), "undo_action": null}
	else:
		var committed: Variant = batch.commit("Set %s on %d %s" % [", ".join(PackedStringArray(wanted.keys())), changed.size(), "node" if changed.size() == 1 else "nodes"])
		if committed is Errors.McpError:
			return committed
		fields = committed
	var out: Dictionary = {"changed": changed, "unchanged": unchanged, "skipped": skipped, "dry_run": dry_run == true, "matched": selected.size()}
	out.merge(fields)
	var flags: Dictionary = target_info["flags"]
	out.merge(flags)
	return out


## {property: raw value} from property + value or properties.
static func _property_values(params: Dictionary) -> Variant:
	var has_single: bool = params.get("property") != null
	var has_many: bool = params.get("properties") != null
	if has_single and has_many:
		return Errors.invalid_params("Pass property (with value, scale or offset) or properties, not both.")
	if has_many:
		var many: Dictionary = params["properties"] if params["properties"] is Dictionary else {}
		if many.is_empty():
			return Errors.invalid_params("properties must be a non-empty object of property name to value.")
		if params.get("scale") != null or params.get("offset") != null:
			return Errors.invalid_params("scale and offset go with property, not properties.")
		return params["properties"]
	if not has_single:
		return Errors.invalid_params("Pass property and value (or scale / offset), or properties.")
	var name: String = str(params["property"])
	if params.get("value") == null and params.get("scale") == null and params.get("offset") == null and not params.has("value"):
		return Errors.invalid_params("Pass value, scale or offset with property.")
	return {name: params.get("value")}


## current * scale + offset for numbers and vectors, or a reason (String).
static func _arithmetic(current: Variant, scale_raw: Variant, offset_raw: Variant) -> Variant:
	var type: int = typeof(current)
	if not type in [TYPE_INT, TYPE_FLOAT, TYPE_VECTOR2, TYPE_VECTOR2I, TYPE_VECTOR3, TYPE_VECTOR3I, TYPE_VECTOR4, TYPE_VECTOR4I]:
		return "scale and offset work on numbers and vectors; the value is a %s" % type_string(type)
	var result: Variant = current
	if scale_raw != null:
		var factor: Variant = _operand(scale_raw, current)
		if factor is String:
			return "scale: %s" % str(factor)
		result = _multiply(result, factor)
	if offset_raw != null:
		var addend: Variant = _operand(offset_raw, current)
		if addend is String:
			return "offset: %s" % str(addend)
		result = _add(result, addend)
	if type == TYPE_INT:
		var as_float: float = result
		return roundi(as_float)
	if type in [TYPE_VECTOR2I, TYPE_VECTOR3I, TYPE_VECTOR4I]:
		return _round_vector(result, type)
	return result


## A number, or a vector of the current value's float type.
static func _operand(raw: Variant, current: Variant) -> Variant:
	if raw is int or raw is float:
		var number: float = raw
		return number
	var float_type: int = typeof(current)
	match float_type:
		TYPE_VECTOR2I:
			float_type = TYPE_VECTOR2
		TYPE_VECTOR3I:
			float_type = TYPE_VECTOR3
		TYPE_VECTOR4I:
			float_type = TYPE_VECTOR4
		TYPE_INT:
			float_type = TYPE_FLOAT
	var parsed: Dictionary = ValueParser.parse(raw, float_type)
	if not parsed["ok"]:
		return str(parsed["message"])
	return parsed["value"]


static func _as_float_value(value: Variant) -> Variant:
	if value is int:
		var number: float = value
		return number
	if value is Vector2i:
		var v2i: Vector2i = value
		return Vector2(v2i)
	if value is Vector3i:
		var v3i: Vector3i = value
		return Vector3(v3i)
	if value is Vector4i:
		var v4i: Vector4i = value
		return Vector4(v4i)
	return value


static func _multiply(a: Variant, b: Variant) -> Variant:
	var left: Variant = _as_float_value(a)
	if left is float:
		var x: float = left
		return x * _float(b)
	if b is float:
		var factor: float = b
		if left is Vector2:
			var v2: Vector2 = left
			return v2 * factor
		if left is Vector3:
			var v3: Vector3 = left
			return v3 * factor
		var v4: Vector4 = left
		return v4 * factor
	if left is Vector2:
		var a2: Vector2 = left
		var b2: Vector2 = b
		return a2 * b2
	if left is Vector3:
		var a3: Vector3 = left
		var b3: Vector3 = b
		return a3 * b3
	var a4: Vector4 = left
	var b4: Vector4 = b
	return a4 * b4


static func _add(a: Variant, b: Variant) -> Variant:
	var left: Variant = _as_float_value(a)
	if left is float:
		var x: float = left
		return x + _float(b)
	if b is float:
		var d: float = b
		if left is Vector2:
			var v2: Vector2 = left
			return v2 + Vector2(d, d)
		if left is Vector3:
			var v3: Vector3 = left
			return v3 + Vector3(d, d, d)
		var v4: Vector4 = left
		return v4 + Vector4(d, d, d, d)
	if left is Vector2:
		var a2: Vector2 = left
		var b2: Vector2 = b
		return a2 + b2
	if left is Vector3:
		var a3: Vector3 = left
		var b3: Vector3 = b
		return a3 + b3
	var a4: Vector4 = left
	var b4: Vector4 = b
	return a4 + b4


static func _round_vector(value: Variant, type: int) -> Variant:
	match type:
		TYPE_VECTOR2I:
			var v2: Vector2 = value
			return Vector2i(v2.round())
		TYPE_VECTOR3I:
			var v3: Vector3 = value
			return Vector3i(v3.round())
	var v4: Vector4 = value
	return Vector4i(v4.round())


## The live nodes targets names: a list of paths, or a selector. Returns
## Array[Node] or an error.
func _select_live(root: Node, targets: Variant, limit: int) -> Variant:
	var out: Array[Node] = []
	if targets is Array:
		var list: Array = targets
		if list.is_empty():
			return Errors.invalid_params("targets is an empty list.")
		if list.size() > limit:
			return Errors.invalid_params("targets lists %d nodes, more than limit (%d)." % [list.size(), limit], "Raise limit to change more nodes in one call.")
		for item: Variant in list:
			var resolved: Variant = SceneAccess.resolve(root, str(item), "targets")
			if resolved is Errors.McpError:
				return resolved
			var node: Node = resolved
			if not out.has(node):
				out.append(node)
		return out
	var classes: Dictionary = ProjectIndex.global_classes()
	var prepared: Variant = NodeQuery.prepare_selector(targets, classes)
	if prepared is Errors.McpError:
		return prepared
	var selector: Dictionary = prepared
	var start: Node = root
	if not str(selector["root"]).is_empty():
		var resolved_root: Variant = SceneAccess.resolve(root, str(selector["root"]), "targets.root")
		if resolved_root is Errors.McpError:
			return resolved_root
		start = resolved_root
	for node: Node in _live_nodes(root, start):
		if selector["type"] != null:
			var selector_type: Dictionary = selector["type"]
			var selector_exact: bool = selector["exact"]
			if not NodeQuery.live_type_matches(node, selector_type, selector_exact):
				continue
		if not str(selector["group"]).is_empty() and not node.is_in_group(str(selector["group"])):
			continue
		if selector["name_re"] != null:
			var name_re: RegEx = selector["name_re"]
			if name_re.search(str(node.name)) == null:
				continue
		var check: Dictionary = NodeQuery.live_where(node, selector["where"])
		if not check["ok"]:
			continue
		out.append(node)
	if out.is_empty():
		return Errors.not_found("The selector matches no node in the scene.", "Check the type, group, name_pattern and where; find_nodes_by_type shows what a selector matches.")
	if out.size() > limit:
		return Errors.invalid_params(
			"The selector matches %d nodes, more than limit (%d)." % [out.size(), limit],
			"Narrow the selector, or raise limit to change them all in one call.",
			{"matched": out.size(), "limit": limit}
		)
	return out


# --- batch_add_nodes ---------------------------------------------------------------------


## Returns {"added": [{"path", "type"}], "count"} plus the edit fields.
func batch_add_nodes(params: Dictionary) -> Variant:
	var bad: Errors.McpError = _check_keys(params, ["scene", "nodes", "parent", "template", "count", "name_format", "grid", "line", "circle", "positions"], "batch_add_nodes")
	if bad != null:
		return bad
	var has_nodes: bool = params.get("nodes") != null
	var has_template: bool = params.get("template") != null
	if has_nodes == has_template:
		return Errors.invalid_params("Pass nodes (a list of nodes, each with children) or template with count (a generator), not both.")
	var entries: Array = []
	if has_nodes:
		var listed_nodes: Array = params["nodes"] if params["nodes"] is Array else []
		if listed_nodes.is_empty():
			return Errors.invalid_params("nodes must be a non-empty list of node objects.")
		entries = params["nodes"]
		for key: String in ["count", "name_format", "grid", "line", "circle", "positions"]:
			if params.get(key) != null:
				return Errors.invalid_params("%s goes with template, not nodes." % key)
	else:
		var generated: Variant = _generate(params)
		if generated is Errors.McpError:
			return generated
		entries = generated
	var total: int = _count_entries(entries, 0)
	if total > MAX_ADDED_NODES:
		return Errors.invalid_params("The call would add %d nodes; at most %d a call." % [total, MAX_ADDED_NODES], "Split it into several calls.")
	var default_parent: String = str(params.get("parent", ".")) if params.get("parent") != null else "."
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var target_info: Dictionary = target
	var root: Node = target_info["root"]
	var batch: VisualBatch = VisualBatch.new(root)
	var made: Array[Node] = []
	var by_path: Dictionary = {}
	var top: Array = []
	# Names given to new children of scene nodes in this call, per parent.
	var pending: Dictionary = {}
	for i: int in entries.size():
		var entry_label: String = ("nodes[%d]" % i) if has_nodes else ("node %d" % (i + 1))
		if not entries[i] is Dictionary:
			_abort(batch, made)
			return Errors.invalid_params("%s must be an object." % entry_label)
		var entry: Dictionary = entries[i]
		var parent_text: String = str(entry.get("parent", default_parent)) if entry.get("parent") != null else default_parent
		var parent: Node = null
		var parent_label: String = parent_text
		if by_path.has(parent_text):
			parent = by_path[parent_text]
		else:
			var resolved: Variant = SceneAccess.resolve(root, parent_text, "%s.parent" % entry_label)
			if resolved is Errors.McpError:
				_abort(batch, made)
				var resolve_error: Errors.McpError = resolved
				resolve_error.message = "%s: %s" % [entry_label, resolve_error.message]
				return resolve_error
			parent = resolved
			parent_label = SceneAccess.node_path(root, parent)
		var built: Variant = _build_node(root, entry, entry_label, batch, made, root.scene_file_path, 0)
		if built is Errors.McpError:
			_abort(batch, made)
			return built
		var node: Node = built
		if by_path.values().has(parent):
			# A node made earlier in this call: not in the scene yet.
			node.name = VisualBatch.unique_name(parent, str(node.name))
			parent.add_child(node, true)
		else:
			node.name = _free_name(parent, str(node.name), pending)
			batch.add_node(parent, node)
			top.append(node)
		var node_label: String = str(node.name) if parent_label == "." else "%s/%s" % [parent_label, str(node.name)]
		_register_paths(node, node_label, by_path)
	var committed: Variant = batch.commit("Add %d %s" % [made.size(), "node" if made.size() == 1 else "nodes"])
	if committed is Errors.McpError:
		return committed
	var fields: Dictionary = committed
	var added: Array = []
	for node: Node in made:
		added.append({"path": SceneAccess.node_path(root, node), "type": node.get_class()})
	var out: Dictionary = {"added": added, "count": added.size()}
	out.merge(fields)
	var flags: Dictionary = target_info["flags"]
	out.merge(flags)
	return out


## Frees what a failed call made: nothing was added to the scene.
static func _abort(batch: VisualBatch, made: Array[Node]) -> void:
	batch.discard()
	for item: Variant in Array(made):
		if not is_instance_valid(item):
			continue
		var node: Node = item
		if node.get_parent() == null and not node.is_inside_tree():
			node.free()


## A name for a new child of parent that no child has yet and that no
## other new child of parent got in this call (pending: {parent id: names}).
static func _free_name(parent: Node, name: String, pending: Dictionary) -> String:
	var id: int = parent.get_instance_id()
	if not pending.has(id):
		pending[id] = PackedStringArray()
	var taken: PackedStringArray = pending[id]
	var candidate: String = VisualBatch.unique_name(parent, name)
	var base: String = name
	var number: int = 2
	var digits: int = name.length()
	while digits > 0 and name[digits - 1].is_valid_int():
		digits -= 1
	if digits < name.length():
		base = name.substr(0, digits)
		number = name.substr(digits).to_int() + 1
	while taken.has(candidate) or parent.get_node_or_null(NodePath(candidate)) != null:
		candidate = "%s%d" % [base, number]
		number += 1
	taken.append(candidate)
	pending[id] = taken
	return candidate


static func _register_paths(node: Node, label: String, by_path: Dictionary) -> void:
	by_path[label] = node
	if not node.scene_file_path.is_empty():
		return
	for child: Node in node.get_children():
		_register_paths(child, "%s/%s" % [label, str(child.name)], by_path)


static func _count_entries(entries: Array, depth: int) -> int:
	var total: int = 0
	if depth > 32:
		return total
	for entry: Variant in entries:
		total += 1
		if entry is Dictionary:
			var entry_dict: Dictionary = entry
			if entry_dict.get("children") is Array:
				var children: Array = entry_dict["children"]
				total += _count_entries(children, depth + 1)
	return total


## Makes the node of one entry with its children (not yet in the scene).
## Returns the Node or an error naming the entry.
func _build_node(root: Node, entry: Dictionary, label: String, batch: VisualBatch, made: Array[Node], scene_path: String, depth: int) -> Variant:
	var known: PackedStringArray = ["type", "scene", "name", "parent", "properties", "groups", "script", "children"]
	for key: Variant in entry:
		if not known.has(str(key)):
			return Errors.invalid_params("%s has no key %s." % [label, str(key)], "Its keys: %s." % ", ".join(known))
	if depth > 0 and entry.get("parent") != null:
		return Errors.invalid_params("%s: parent is only for top-level entries; children go under their entry." % label)
	var has_type: bool = entry.get("type") != null
	var has_scene: bool = entry.get("scene") != null
	if has_type == has_scene:
		return Errors.invalid_params("%s needs type (a class) or scene (a scene file to instance), not both." % label)
	var node: Node = null
	var native: String = ""
	if has_type:
		var resolved_class: Variant = NodeRules.resolve_class(str(entry["type"]), "Node", "%s.type" % label)
		if resolved_class is Errors.McpError:
			return resolved_class
		var class_info: Dictionary = resolved_class
		native = class_info["native"]
		var instance: Object = NodeRules.instantiate(class_info)
		if not instance is Node:
			return Errors.internal("%s: could not create a %s." % [label, str(entry["type"])])
		node = instance
		node.name = NodeRules.default_node_name(str(class_info["class"]))
	else:
		var checked: Variant = SceneAccess.existing_scene_path(str(entry["scene"]), "%s.scene" % label)
		if checked is Errors.McpError:
			return checked
		var instance_path: String = checked
		var cycle: Errors.McpError = SceneCommands._check_cycle(instance_path, scene_path)
		if cycle != null:
			return cycle
		var loaded: Variant = SceneAccess.load_packed_scene(instance_path, _log_buffer)
		if loaded is Errors.McpError:
			return loaded
		var packed: PackedScene = loaded
		node = packed.instantiate(PackedScene.GEN_EDIT_STATE_INSTANCE)
		if node == null:
			return Errors.internal("%s: instancing %s failed." % [label, instance_path])
		native = node.get_class()
	made.append(node)
	if entry.get("name") != null:
		var bad_name: Errors.McpError = NodeRules.check_node_name(str(entry["name"]), "%s.name" % label)
		if bad_name != null:
			return bad_name
		node.name = str(entry["name"])
	if entry.get("script") != null:
		if has_scene:
			return Errors.invalid_params("%s: an instanced scene brings its own script; script goes with type." % label)
		var script: Variant = NodeCommands.load_script(str(entry["script"]), native)
		if script is Errors.McpError:
			return script
		var loaded_script: Script = script
		node.set_script(loaded_script)
	var properties: Dictionary = {}
	if entry.get("properties") != null:
		if not entry["properties"] is Dictionary:
			return Errors.invalid_params("%s.properties must be an object." % label)
		properties = entry["properties"]
	if node is Control and not properties.has("size") and has_type:
		var control: Control = node
		var min_size: Vector2 = control.get_minimum_size()
		control.size = Vector2(
			NodeCommands.NEW_CONTROL_SIZE if min_size.x < 4.0 else min_size.x,
			NodeCommands.NEW_CONTROL_SIZE if min_size.y < 4.0 else min_size.y
		)
	for key: Variant in properties:
		var failed: Errors.McpError = batch.set_new(node, str(key), properties[key], str(key), "%s.properties.%s" % [label, str(key)])
		if failed != null:
			failed.message = "%s: %s" % [label, failed.message]
			return failed
	if entry.get("groups") != null:
		if not entry["groups"] is Array:
			return Errors.invalid_params("%s.groups must be a list of group names." % label)
		for group: Variant in entry["groups"]:
			var bad_group: Errors.McpError = NodeRules.check_group_name(str(group), "%s.groups" % label)
			if bad_group != null:
				return bad_group
			node.add_to_group(StringName(str(group)), true)
	if entry.get("children") != null:
		if not entry["children"] is Array:
			return Errors.invalid_params("%s.children must be a list of node objects." % label)
		var children: Array = entry["children"]
		for i: int in children.size():
			var child_label: String = "%s.children[%d]" % [label, i]
			if not children[i] is Dictionary:
				return Errors.invalid_params("%s must be an object." % child_label)
			var child_entry: Dictionary = children[i]
			var child: Variant = _build_node(root, child_entry, child_label, batch, made, scene_path, depth + 1)
			if child is Errors.McpError:
				return child
			var child_node: Node = child
			child_node.name = VisualBatch.unique_name(node, str(child_node.name))
			node.add_child(child_node, true)
	return node


## The entries of a generator call. Returns Array or an error.
static func _generate(params: Dictionary) -> Variant:
	if not params["template"] is Dictionary:
		return Errors.invalid_params("template must be one node object.")
	var template: Dictionary = params["template"]
	if template.get("parent") != null:
		return Errors.invalid_params("The template has no parent; pass parent at the top level.")
	var count: Variant = Params.optional_int(params, "count", 0, 1, MAX_ADDED_NODES)
	if count is Errors.McpError:
		return count
	if params.get("count") == null:
		return Errors.invalid_params("count is required with template (1 to %d)." % MAX_ADDED_NODES)
	var n: int = count
	var layouts: Array = []
	for key: String in ["grid", "line", "circle", "positions"]:
		if params.get(key) != null:
			layouts.append(key)
	if layouts.size() > 1:
		return Errors.invalid_params("Pass at most one of grid, line, circle and positions.")
	var three_d: bool = _template_is_3d(template)
	var positions: Array = []
	if not layouts.is_empty():
		var computed: Variant = _layout_positions(str(layouts[0]), params[layouts[0]], n, three_d)
		if computed is Errors.McpError:
			return computed
		positions = computed
	var base_name: String = str(template.get("name", ""))
	if base_name.is_empty():
		base_name = str(template.get("type", "")) if template.get("type") != null else str(template.get("scene", "Node")).get_file().get_basename().to_pascal_case()
	var name_format: String = str(params.get("name_format", base_name + "{n}")) if params.get("name_format") != null else base_name + "{n}"
	if not name_format.contains("{n}") and not name_format.contains("{i}") and n > 1:
		return Errors.invalid_params("name_format must contain {n} (1, 2, ...) or {i} (0, 1, ...) to give each node its own name.")
	var entries: Array = []
	for i: int in n:
		var entry: Dictionary = template.duplicate(true)
		entry["name"] = name_format.replace("{n}", str(i + 1)).replace("{i}", str(i))
		if not positions.is_empty():
			var properties: Dictionary = entry.get("properties", {}) if entry.get("properties") is Dictionary else {}
			properties["position"] = positions[i]
			entry["properties"] = properties
		entries.append(entry)
	return entries


static func _template_is_3d(template: Dictionary) -> bool:
	if template.get("type") != null:
		var type: String = str(template["type"])
		if ClassDB.class_exists(type):
			return type == "Node3D" or ClassDB.is_parent_class(type, "Node3D")
		var classes: Dictionary = ProjectIndex.global_classes()
		var native: String = ProjectIndex.native_base(type, classes)
		return native == "Node3D" or (not native.is_empty() and ClassDB.is_parent_class(native, "Node3D"))
	if template.get("scene") != null:
		var path: String = str(template["scene"])
		if SceneText.is_text_scene(path) and FileAccess.file_exists(path):
			var parsed: Dictionary = SceneText.parse(FileAccess.get_file_as_string(path))
			for node: Dictionary in parsed["nodes"]:
				if str(node["path"]) == ".":
					var root_type: String = node["type"]
					return ClassDB.class_exists(root_type) and (root_type == "Node3D" or ClassDB.is_parent_class(root_type, "Node3D"))
	return false


## Encoded positions ([x, y] or [x, y, z]) for a layout. Returns Array or an error.
static func _layout_positions(kind: String, raw: Variant, count: int, three_d: bool) -> Variant:
	var vector_type: int = TYPE_VECTOR3 if three_d else TYPE_VECTOR2
	var out: Array = []
	match kind:
		"positions":
			var raw_list: Array = raw if raw is Array else []
			if not raw is Array or raw_list.size() != count:
				return Errors.invalid_params("positions must list exactly count (%d) positions." % count)
			for item: Variant in raw:
				var parsed: Dictionary = ValueParser.parse(item, vector_type, PROPERTY_HINT_NONE, "", "positions")
				if not parsed["ok"]:
					return ValueParser.to_error(parsed, "positions")
				out.append(VariantCodec.encode(parsed["value"]))
		"grid":
			if not raw is Dictionary:
				return Errors.invalid_params("grid must be {\"columns\", \"spacing\", \"origin\"?}.")
			var grid: Dictionary = raw
			var columns: Variant = Params.optional_int(grid, "columns", 0, 1, 100000)
			if columns is Errors.McpError or grid.get("columns") == null:
				return Errors.invalid_params("grid.columns must be a whole number of at least 1.")
			var spacing: Variant = _spacing(grid.get("spacing"), three_d)
			if spacing is Errors.McpError:
				return spacing
			var origin: Variant = _vector_or_zero(grid.get("origin"), vector_type, "grid.origin")
			if origin is Errors.McpError:
				return origin
			var cols: int = columns
			for i: int in count:
				var col: int = i % cols
				var row: int = floori(_float(i) / _float(cols))
				if three_d:
					var step3: Vector3 = spacing
					var start3: Vector3 = origin
					out.append(VariantCodec.encode(start3 + Vector3(col * step3.x, 0.0, row * step3.z)))
				else:
					var step2: Vector2 = spacing
					var start2: Vector2 = origin
					out.append(VariantCodec.encode(start2 + Vector2(col * step2.x, row * step2.y)))
		"line":
			var raw_line: Dictionary = raw if raw is Dictionary else {}
			if not raw_line.has("from") or not raw_line.has("to"):
				return Errors.invalid_params("line must be {\"from\", \"to\"}.")
			var line: Dictionary = raw
			var from_value: Dictionary = ValueParser.parse(line["from"], vector_type, PROPERTY_HINT_NONE, "", "line.from")
			var to_value: Dictionary = ValueParser.parse(line["to"], vector_type, PROPERTY_HINT_NONE, "", "line.to")
			if not from_value["ok"]:
				return ValueParser.to_error(from_value, "line.from")
			if not to_value["ok"]:
				return ValueParser.to_error(to_value, "line.to")
			for i: int in count:
				var t: float = 0.0 if count == 1 else _float(i) / _float(count - 1)
				if three_d:
					var a3: Vector3 = from_value["value"]
					var b3: Vector3 = to_value["value"]
					out.append(VariantCodec.encode(a3.lerp(b3, t)))
				else:
					var a2: Vector2 = from_value["value"]
					var b2: Vector2 = to_value["value"]
					out.append(VariantCodec.encode(a2.lerp(b2, t)))
		"circle":
			var raw_circle: Dictionary = raw if raw is Dictionary else {}
			if not raw_circle.has("radius"):
				return Errors.invalid_params("circle must be {\"center\"?, \"radius\"}.")
			var circle: Dictionary = raw
			var radius_raw: Variant = circle["radius"]
			if not (radius_raw is int or radius_raw is float):
				return Errors.invalid_params("circle.radius must be a number.")
			var radius: float = radius_raw
			var center: Variant = _vector_or_zero(circle.get("center"), vector_type, "circle.center")
			if center is Errors.McpError:
				return center
			for i: int in count:
				var angle: float = TAU * _float(i) / _float(count)
				if three_d:
					var c3: Vector3 = center
					out.append(VariantCodec.encode(c3 + Vector3(cos(angle) * radius, 0.0, sin(angle) * radius)))
				else:
					var c2: Vector2 = center
					out.append(VariantCodec.encode(c2 + Vector2(cos(angle), sin(angle)) * radius))
	return out


static func _spacing(raw: Variant, three_d: bool) -> Variant:
	if raw == null:
		return Errors.invalid_params("grid.spacing is required: a number or a vector.")
	if raw is int or raw is float:
		var d: float = raw
		if three_d:
			return Vector3(d, d, d)
		return Vector2(d, d)
	var parsed: Dictionary = ValueParser.parse(raw, TYPE_VECTOR3 if three_d else TYPE_VECTOR2, PROPERTY_HINT_NONE, "", "grid.spacing")
	if not parsed["ok"]:
		return ValueParser.to_error(parsed, "grid.spacing")
	return parsed["value"]


static func _vector_or_zero(raw: Variant, type: int, key: String) -> Variant:
	if raw == null:
		if type == TYPE_VECTOR3:
			return Vector3.ZERO
		return Vector2.ZERO
	var parsed: Dictionary = ValueParser.parse(raw, type, PROPERTY_HINT_NONE, "", key)
	if not parsed["ok"]:
		return ValueParser.to_error(parsed, key)
	return parsed["value"]


# --- find_node_references --------------------------------------------------------------


## Returns {"node", "references": [...], "total", "safe_to_delete", "note"}.
func find_node_references(params: Dictionary) -> Variant:
	var bad: Errors.McpError = _check_keys(params, ["path", "scene", "project", "include_children", "limit"], "find_node_references")
	if bad != null:
		return bad
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var project: Variant = Params.optional_bool(params, "project", false)
	if project is Errors.McpError:
		return project
	var include_children: Variant = Params.optional_bool(params, "include_children", true)
	if include_children is Errors.McpError:
		return include_children
	var limit: Variant = _limit(params, FIND_LIMIT_DEFAULT)
	if limit is Errors.McpError:
		return limit
	var root: Node = null
	var scene_label: Variant = null
	if params.get("scene") != null:
		var checked: Variant = SceneAccess.existing_scene_path(str(params["scene"]), "scene")
		if checked is Errors.McpError:
			return checked
		root = SceneAccess.find_open_root(str(checked))
		if root == null:
			return Errors.invalid_params("%s is not open; find_node_references reads the live scene." % str(checked), "Open it with open_scene first.")
	else:
		root = SceneAccess.edited_root()
		if root == null:
			return Errors.no_scene_open("No scene is open.", "Open the scene that holds the node with open_scene.")
	scene_label = SceneAccess.path_or_null(root)
	var resolved: Variant = SceneAccess.resolve(root, str(path_param), "path")
	if resolved is Errors.McpError:
		return resolved
	var node: Node = resolved
	var node_label: String = SceneAccess.node_path(root, node)
	var targets: Dictionary = {node: true}
	if include_children == true:
		for inner: Node in _live_nodes(root, node):
			targets[inner] = true
	var references: Array = []
	# NodePaths, animation tracks and mixer settings, found where rename_node
	# and move_node fix them.
	for found: Dictionary in NodeReferences.find(root, targets):
		var from_node: String = found["from"]
		# References held inside the subtree go away with it.
		if from_node == node_label or include_children == true and _inside(from_node, node_label):
			continue
		var entry: Dictionary = {"kind": found["kind"], "scene": scene_label, "from": from_node, "property": found["property"], "target": found["target"]}
		if found.has("in_file"):
			entry["file"] = found["in_file"]
		references.append(entry)
	# Saved signal connections.
	for inner: Node in _live_nodes(root, root):
		var inner_label: String = SceneAccess.node_path(root, inner)
		for signal_info: Dictionary in inner.get_signal_list():
			for connection: Dictionary in inner.get_signal_connection_list(str(signal_info["name"])):
				var flags: int = connection["flags"]
				if (flags & CONNECT_PERSIST) == 0:
					continue
				var callable: Callable = connection["callable"]
				var target_object: Object = callable.get_object()
				if not target_object is Node:
					continue
				var target_node: Node = target_object
				var target_label: String = SceneAccess.node_path(root, target_node)
				var source_in: bool = targets.has(inner)
				var target_in: bool = targets.has(target_node)
				if source_in and target_in:
					continue
				if source_in:
					references.append({"kind": "signal_source", "scene": scene_label, "from": target_label, "property": "%s -> %s" % [str(signal_info["name"]), str(callable.get_method())], "target": inner_label})
				elif target_in:
					references.append({"kind": "signal_target", "scene": scene_label, "from": inner_label, "property": "%s -> %s" % [str(signal_info["name"]), str(callable.get_method())], "target": target_label})
	# Scripts of the scene's nodes: $Path, %Name, get_node("...") relative to
	# the script's node, and group lookups by name.
	var group_names: Array = []
	for group: StringName in node.get_groups():
		if not str(group).begins_with("_"):
			group_names.append(str(group))
	var scripts_seen: Dictionary = {}
	for inner: Node in _live_nodes(root, root):
		var script_path: Variant = NodeRules.script_path(inner)
		if script_path == null or targets.has(inner) and _inside(SceneAccess.node_path(root, inner), node_label):
			continue
		var scanned: Dictionary = _index.script(str(script_path))
		if scanned.has("error"):
			continue
		var inner_label: String = SceneAccess.node_path(root, inner)
		for ref: Dictionary in scanned.get("node_refs", []):
			var ref_path: String = ref["path"]
			var hit: Node = null
			var kind: String = "script_get_node"
			if ref_path.begins_with("%") and not ref_path.contains("/"):
				kind = "unique_name"
				hit = root.get_node_or_null(NodePath(ref_path))
				if hit == null:
					hit = inner.get_node_or_null(NodePath(ref_path))
			else:
				hit = inner.get_node_or_null(NodePath(ref_path))
			if hit != null and targets.has(hit):
				references.append({"kind": kind, "scene": scene_label, "from": inner_label, "file": script_path, "line": ref["line"], "text": ref["text"], "target": SceneAccess.node_path(root, hit)})
		scripts_seen[str(script_path)] = true
	if not group_names.is_empty():
		for file: String in _index.files():
			if not ProjectIndex.is_script(file):
				continue
			for use: Dictionary in _index.script(file).get("group_uses", []):
				if group_names.has(str(use["group"])):
					references.append({"kind": "group_use", "scene": null, "from": null, "file": file, "line": use["line"], "text": use["text"], "target": node_label, "property": "group %s" % str(use["group"])})
	# Other scenes that instance this one and reach the node.
	var with_children: bool = include_children == true
	if project == true and root.scene_file_path != "":
		var relative: String = node_label
		for scene_path: String in _scene_files():
			if scene_path == root.scene_file_path:
				continue
			_instance_references(scene_path, root.scene_file_path, relative, with_children, references)
	var total: int = references.size()
	var listed: Array = references.slice(0, _int(limit))
	return {
		"node": node_label,
		"scene": scene_label,
		"references": listed,
		"total": total,
		"truncated": total > listed.size(),
		"safe_to_delete": total == 0,
		"note": "Script lines are found by text ($Path, %Name, get_node(\"...\"), group names) relative to the script's node. " + STATIC_NOTE + ("" if project == true else " Other scenes that instance this one are searched with project: true."),
	}


static func _keys(value: Variant) -> Array:
	if value is Dictionary:
		var dict: Dictionary = value
		return dict.keys()
	return []


static func _inside(path: String, ancestor: String) -> bool:
	return path == ancestor or path.begins_with(ancestor + "/")


## References in scene_path to the node at node_path of instanced_scene:
## through instances of that scene (editable children, overrides, NodePaths
## and connections pointing into the instance).
func _instance_references(scene_path: String, instanced_scene: String, node_path: String, with_children: bool, out: Array) -> void:
	var parsed: Dictionary = _index.scene(scene_path)
	if parsed.has("error"):
		return
	var ext: Dictionary = parsed["ext"]
	var instance_paths: Array = []
	for entry: Dictionary in parsed["nodes"]:
		var instance_id: String = entry["instance"]
		if instance_id.is_empty() or not ext.has(instance_id):
			continue
		var ext_entry: Dictionary = ext[instance_id]
		if ProjectIndex.ext_path(ext_entry) == instanced_scene:
			instance_paths.append(str(entry["path"]))
	for instance_path: String in instance_paths:
		var reached: String = instance_path if node_path == "." else ("%s/%s" % [instance_path, node_path] if instance_path != "." else node_path)
		if node_path == ".":
			# The instance root itself is a node of that scene; it is not
			# removed when the node is deleted in its own scene.
			continue
		for editable_path: Variant in parsed["editable"]:
			if str(editable_path) == instance_path:
				out.append({"kind": "instance_override", "scene": scene_path, "from": instance_path, "property": "editable children", "target": reached})
		for entry: Dictionary in parsed["nodes"]:
			var entry_path: String = entry["path"]
			if (entry_path == reached or with_children and entry_path.begins_with(reached + "/")) and str(entry["type"]).is_empty() and str(entry["instance"]).is_empty():
				out.append({"kind": "instance_override", "scene": scene_path, "from": entry_path, "property": "overridden properties: %s" % ", ".join(PackedStringArray(_keys(entry["props"]))), "target": entry_path})
			var props: Dictionary = entry["props"]
			for key: Variant in props:
				var read: Dictionary = SceneText.read_value(str(props[key]))
				if not read["ok"] or not read["value"] is NodePath:
					continue
				var held: NodePath = read["value"]
				var resolved: String = _resolve_relative(entry_path, str(held).get_slice(":", 0))
				if resolved == reached or with_children and resolved.begins_with(reached + "/"):
					out.append({"kind": "node_path_property", "scene": scene_path, "from": entry_path, "property": str(key), "target": resolved})
		for connection: Dictionary in parsed["connections"]:
			var from_path: String = connection["from"]
			var to_path: String = connection["to"]
			if from_path == reached or with_children and from_path.begins_with(reached + "/"):
				out.append({"kind": "signal_source", "scene": scene_path, "from": to_path, "property": "%s -> %s" % [connection["signal"], connection["method"]], "target": from_path})
			elif to_path == reached or with_children and to_path.begins_with(reached + "/"):
				out.append({"kind": "signal_target", "scene": scene_path, "from": from_path, "property": "%s -> %s" % [connection["signal"], connection["method"]], "target": to_path})


## The scene-relative path a NodePath held by the node at holder reaches
## ("" when it leaves the scene).
static func _resolve_relative(holder: String, held: String) -> String:
	if held.begins_with("/"):
		return ""
	var parts: PackedStringArray = PackedStringArray() if holder == "." else holder.split("/")
	for part: String in held.split("/", false):
		if part == ".":
			continue
		if part == "..":
			if parts.is_empty():
				return ""
			parts.remove_at(parts.size() - 1)
		else:
			parts.append(part)
	return "." if parts.is_empty() else "/".join(parts)


# --- get_scene_dependencies ------------------------------------------------------------


## Returns {"path", "dependencies": [...], "total", "truncated", "missing",
## "by_type", "dependents"?}.
func get_scene_dependencies(params: Dictionary) -> Variant:
	var bad: Errors.McpError = _check_keys(params, ["scene", "depth", "reverse", "include_builtin", "limit"], "get_scene_dependencies")
	if bad != null:
		return bad
	var depth: Variant = Params.optional_int(params, "depth", 0, 0, 64)
	if depth is Errors.McpError:
		return depth
	var reverse: Variant = Params.optional_bool(params, "reverse", false)
	if reverse is Errors.McpError:
		return reverse
	var include_builtin: Variant = Params.optional_bool(params, "include_builtin", false)
	if include_builtin is Errors.McpError:
		return include_builtin
	var limit: Variant = _limit(params, 1000)
	if limit is Errors.McpError:
		return limit
	var path: String = ""
	if params.get("scene") != null:
		var normalized: Variant = Paths.normalize(str(params["scene"]))
		if normalized is Errors.McpError:
			return normalized
		path = ProjectIndex.resolve_path(str(normalized)) if str(normalized).begins_with("uid://") else str(normalized)
		if not Paths.file_exists(path):
			return Paths.not_found(path, "file")
	else:
		var root: Node = SceneAccess.edited_root()
		if root == null or root.scene_file_path.is_empty():
			return Errors.no_scene_open("No saved scene is open.", "Pass scene (any res:// path of a scene, resource or script).")
		path = root.scene_file_path
	var max_depth: int = depth
	if max_depth <= 0:
		max_depth = 64
	var classes: Dictionary = ProjectIndex.global_classes()
	var dependencies: Array = []
	var missing: Array = []
	var by_type: Dictionary = {}
	var seen: Dictionary = {path: true}
	var queue: Array = [[path, [], 0]]
	while not queue.is_empty():
		var item: Array = queue.pop_front()
		var from: String = item[0]
		var via: Array = item[1]
		var level: int = item[2]
		if level >= max_depth:
			continue
		if include_builtin == true:
			for sub: Dictionary in _index.built_in(from):
				dependencies.append({"path": "%s::%s" % [from, str(sub["id"])], "type": sub["type"], "exists": true, "kind": "built_in", "via": via + [from], "bytes": sub["bytes"]})
		for edge: Dictionary in _index.edges_of(from, classes):
			var to: String = edge["to"]
			if to.is_empty() or seen.has(to):
				continue
			seen[to] = true
			var exists: bool = ProjectIndex.exists(to)
			var type: String = str(edge.get("type", ""))
			if exists:
				var recorded: String = EditorFiles.file_type(to)
				if not recorded.is_empty():
					type = recorded
			var entry: Dictionary = {"path": to, "type": type, "exists": exists, "kind": _dependency_kind(edge, type), "via": via + [from], "depth": level + 1}
			var uid: String = str(edge.get("uid", ""))
			if uid.is_empty() and exists:
				uid = ProjectIndex.uid_of(to)
			if not uid.is_empty():
				entry["uid"] = uid
			dependencies.append(entry)
			by_type[type] = _int(by_type.get(type, 0)) + 1
			if not exists:
				missing.append({"path": to, "from": from, "line": edge.get("line", 0)})
				continue
			queue.append([to, via + [from], level + 1])
	var total: int = dependencies.size()
	var out: Dictionary = {
		"path": path, "dependencies": dependencies.slice(0, _int(limit)), "total": total, "truncated": total > _int(limit),
		"missing": missing, "by_type": by_type, "note": STATIC_NOTE,
	}
	if reverse == true:
		out["dependents"] = _dependents(path, max_depth, classes, _int(limit))
	return out


static func _dependency_kind(edge: Dictionary, type: String) -> String:
	var kind: String = edge["kind"]
	if kind in ["instance", "script", "preload", "load", "string", "extends", "class", "include"]:
		return kind
	if type.contains("Texture") or type == "Image":
		return "texture"
	if type.contains("Material"):
		return "material"
	if type.contains("Shader"):
		return "shader"
	if type.contains("Audio"):
		return "audio"
	if type.contains("Font"):
		return "font"
	if type == "PackedScene":
		return "scene"
	if type.contains("Mesh"):
		return "mesh"
	if type == "Theme" or type.contains("StyleBox"):
		return "theme"
	return "resource"


## The files that depend on path, up to max_depth levels: [{"path", "kind",
## "via", "depth", "line"?}].
func _dependents(path: String, max_depth: int, classes: Dictionary, limit: int) -> Array:
	var incoming: Dictionary = {}
	for file: String in _index.files():
		for edge: Dictionary in _index.edges_of(file, classes):
			var to: String = edge["to"]
			if not incoming.has(to):
				incoming[to] = []
			var list: Array = incoming[to]
			list.append({"from": file, "kind": edge["kind"], "line": edge.get("line", 0)})
	var out: Array = []
	var seen: Dictionary = {path: true}
	var queue: Array = [[path, [], 0]]
	while not queue.is_empty() and out.size() < limit:
		var item: Array = queue.pop_front()
		var current: String = item[0]
		var via: Array = item[1]
		var level: int = item[2]
		if level >= max_depth:
			continue
		for edge: Dictionary in incoming.get(current, []):
			var from: String = edge["from"]
			if seen.has(from):
				continue
			seen[from] = true
			out.append({"path": from, "kind": edge["kind"], "via": [current] + via, "depth": level + 1, "line": edge["line"]})
			queue.append([from, [current] + via, level + 1])
	return out


# --- cross_scene_set_property ------------------------------------------------------------


## Sets properties on matching nodes in many scene files, by editing the
## files as text (decision of question 3 of the M7b spec):
## - Opening every scene in the editor would be visible and slow, and
##   loading and re-saving a PackedScene runs @tool code and rewrites the
##   whole file; editing the property lines changes only those lines.
## - A node is changed in the file that defines it: an entry with a type, or
##   the root of a scene that is not inherited. Instance roots and nodes
##   inherited from a base scene are changed in their own scene file (when
##   it is among the scenes); existing overrides of the same property in
##   instancing or inheriting scenes hide the new value and are listed in
##   overrides_left, not changed.
## - A scene open in the editor with unsaved changes is skipped (its file is
##   not written), so nothing the user did is lost. An open scene without
##   unsaved changes is written and reloaded in its tab (its undo history
##   starts again); open scenes that instance a changed file are reloaded the
##   same way when they have no unsaved changes, else listed in
##   open_scenes_not_reloaded.
## - File writes are not in the editor's undo history; each change reports
##   its old value so the call can be reversed.
## Only plain values are written (numbers, strings, vectors, colours, ...);
## a resource value is refused.
func cross_scene_set_property(params: Dictionary) -> Variant:
	var bad: Errors.McpError = _check_keys(params, ["scenes", "type", "group", "name_pattern", "where", "exact", "property", "value", "properties", "dry_run", "confirm", "limit"], "cross_scene_set_property")
	if bad != null:
		return bad
	var values: Variant = _property_values(params)
	if values is Errors.McpError:
		return values
	var wanted: Dictionary = values
	var dry_run: Variant = Params.optional_bool(params, "dry_run", true)
	if dry_run is Errors.McpError:
		return dry_run
	var confirm: Variant = Params.optional_bool(params, "confirm", false)
	if confirm is Errors.McpError:
		return confirm
	var limit: Variant = _limit(params, SET_LIMIT_DEFAULT)
	if limit is Errors.McpError:
		return limit
	var classes: Dictionary = ProjectIndex.global_classes()
	var selector_raw: Dictionary = {}
	for key: String in ["type", "group", "name_pattern", "where", "exact"]:
		if params.get(key) != null:
			selector_raw[key] = params[key]
	var prepared: Variant = NodeQuery.prepare_selector(selector_raw, classes, "selector")
	if prepared is Errors.McpError:
		return prepared
	var selector: Dictionary = prepared
	var scenes: Variant = _scene_list(params.get("scenes"))
	if scenes is Errors.McpError:
		return scenes
	var scene_paths: PackedStringArray = scenes
	var open_tabs: Dictionary = {}
	for tab: Dictionary in SceneAccess.tabs():
		open_tabs[str(tab["path"])] = tab["unsaved"]
	var files: Array = []
	var plans: Array = []
	var nodes_changed: int = 0
	var matched_total: int = 0
	var changed_paths: Dictionary = {}
	for scene_path: String in scene_paths:
		if not SceneText.is_text_scene(scene_path):
			continue
		var parsed: Dictionary = _index.scene(scene_path)
		if parsed.has("error"):
			files.append({"scene": scene_path, "nodes": [], "skipped_reason": str(parsed["error"])})
			continue
		var read: Dictionary = _index.scene_nodes(scene_path)
		var file_nodes: Array = []
		var edits: Array = []
		var problem: String = ""
		for record: Dictionary in read["nodes"]:
			if not record["defines"]:
				continue
			if selector["type"] != null:
				var selector_type: Dictionary = selector["type"]
				var selector_exact: bool = selector["exact"]
				if not NodeQuery.record_type_matches(_index, record, selector_type, selector_exact, classes):
					continue
			var groups: Array = record["groups"]
			if not str(selector["group"]).is_empty() and not groups.has(str(selector["group"])):
				continue
			if selector["name_re"] != null:
				var name_re: RegEx = selector["name_re"]
				if name_re.search(str(record["name"])) == null:
					continue
			if not NodeQuery.record_where(record, selector["where"])["ok"]:
				continue
			matched_total += 1
			var node_changes: Array = []
			var line_values: Dictionary = {}
			for property: Variant in wanted:
				var planned: Variant = _plan_text_value(record, str(property), wanted[property], classes)
				if planned is Errors.McpError:
					var plan_error: Errors.McpError = planned
					problem = "%s: %s" % [str(record["path"]), plan_error.message]
					break
				var plan: Dictionary = planned
				var change: Dictionary = {"property": str(property), "old_value": plan["old_value"], "value": plan["value"]}
				if plan["unchanged"]:
					change["unchanged"] = true
				else:
					line_values[str(property)] = plan["text"]
				node_changes.append(change)
			if not problem.is_empty():
				break
			if line_values.is_empty():
				continue
			file_nodes.append({"path": record["path"], "changes": node_changes})
			edits.append([str(record["path"]), line_values])
		var file_entry: Dictionary = {"scene": scene_path, "nodes": file_nodes}
		if not problem.is_empty():
			return Errors.invalid_params("%s: %s" % [scene_path, problem], "Nothing was written. Check the property and value for the matched nodes.")
		if file_nodes.is_empty():
			continue
		if open_tabs.has(scene_path) and open_tabs[scene_path] == true:
			file_entry["skipped_reason"] = "open in the editor with unsaved changes; save or close it first, or change it there with batch_set_property"
		else:
			plans.append([scene_path, edits])
			nodes_changed += file_nodes.size()
			changed_paths[scene_path] = true
		files.append(file_entry)
	if matched_total > _int(limit):
		return Errors.invalid_params("The selector matches %d nodes in the scenes, more than limit (%d)." % [matched_total, _int(limit)], "Narrow the selector, or raise limit.", {"matched": matched_total})
	var overrides: Array = _overrides_left(changed_paths, wanted, files)
	var out: Dictionary = {
		"dry_run": dry_run == true, "files": files, "files_changed": plans.size(), "nodes_changed": nodes_changed, "matched": matched_total,
		"overrides_left": overrides,
		"undo": "File writes to scenes are not in the editor's undo history; every change lists its old_value, so calling cross_scene_set_property again with those values reverses it.",
	}
	if dry_run == true:
		return out
	if plans.size() > CONFIRM_FILES and confirm != true:
		return Errors.invalid_params(
			"The call would write %d scene files; more than %d needs confirm: true." % [plans.size(), CONFIRM_FILES],
			"Look at the dry run first (dry_run: true is the default), then call again with dry_run: false and confirm: true.",
			{"files": plans.size()}
		)
	var written: Array = []
	for plan: Array in plans:
		var scene_path: String = plan[0]
		var edits: Array = plan[1]
		var text: String = FileAccess.get_file_as_string(scene_path)
		for edit: Array in edits:
			# Parse again after each node: earlier edits move the lines.
			var parsed_now: Dictionary = SceneText.parse(text)
			for entry: Dictionary in parsed_now["nodes"]:
				if str(entry["path"]) == str(edit[0]):
					var line_values: Dictionary = edit[1]
					text = SceneText.set_node_properties(text, entry, line_values)
					break
		var write_error: Errors.McpError = ScriptFiles.write_atomic(scene_path, text.to_utf8_buffer())
		if write_error != null:
			write_error.data = {"written": written}
			return write_error
		await EditorFiles.file_written(scene_path)
		written.append(scene_path)
	for file_entry: Dictionary in files:
		if written.has(str(file_entry["scene"])):
			file_entry["saved"] = true
	var reloaded: Array = []
	var not_reloaded: Array = []
	for tab_path: Variant in open_tabs:
		var path_text: String = str(tab_path)
		var affected: bool = written.has(path_text) or _instances_any(path_text, written)
		if not affected:
			continue
		if open_tabs[tab_path] == true:
			not_reloaded.append(path_text)
			continue
		EditorInterface.reload_scene_from_path(path_text)
		reloaded.append(path_text)
		# One reload per frame: the editor finishes a reload with deferred
		# calls, and a second reload in the same frame can undo the first
		# (Godot 4.5 kept the old scene then).
		await (Engine.get_main_loop() as SceneTree).process_frame
	out["reloaded_open_scenes"] = reloaded
	out["open_scenes_not_reloaded"] = not_reloaded
	return out


## True when the scene at path instances (or inherits) any of files, at any depth.
func _instances_any(path: String, files: Array) -> bool:
	var seen: Dictionary = {}
	var queue: Array = [path]
	var classes: Dictionary = {}
	while not queue.is_empty():
		var current: String = queue.pop_front()
		if seen.has(current):
			continue
		seen[current] = true
		for edge: Dictionary in _index.edges_of(current, classes):
			if str(edge["kind"]) != "instance":
				continue
			var to: String = edge["to"]
			if files.has(to):
				return true
			queue.append(to)
	return false


## The scenes a call covers: every scene (null), a list of paths, or a glob.
func _scene_list(raw: Variant) -> Variant:
	var all: PackedStringArray = _scene_files()
	if raw == null:
		return all
	var out: PackedStringArray = PackedStringArray()
	if raw is String:
		var re: RegEx = Paths.glob_to_regex(str(raw).trim_prefix("res://"))
		if re == null:
			return Errors.invalid_params("scenes is not a valid glob.")
		for path: String in all:
			if re.search(Paths.relative(path)) != null:
				out.append(path)
		if out.is_empty():
			return Errors.not_found("No scene file matches %s." % str(raw), "Globs match paths relative to res://, for example \"levels/**/*.tscn\".")
		return out
	if raw is Array:
		for item: Variant in raw:
			var checked: Variant = SceneAccess.existing_scene_path(str(item), "scenes")
			if checked is Errors.McpError:
				return checked
			out.append(str(checked))
		if out.is_empty():
			return Errors.invalid_params("scenes is an empty list.")
		return out
	return Errors.invalid_params("scenes must be a list of scene paths or a glob.")


## The text a property of a file node gets. Returns {"text", "value",
## "old_value", "unchanged"} or an error.
func _plan_text_value(record: Dictionary, property: String, raw: Variant, classes: Dictionary) -> Variant:
	if property in ["name", "script", "owner"]:
		return Errors.invalid_params("%s cannot be set across scenes." % property)
	var type: String = record["type"]
	var info: Dictionary = {}
	if ClassDB.class_exists(type):
		info = NodeQuery.class_property(type, property)
	if info.is_empty():
		info = _theme_override_info(type, property)
	if info.is_empty():
		info = _script_property(str(record["script"]), property, classes)
	if info.is_empty():
		return Errors.invalid_params("%s (%s) has no property %s that can be read from the files." % [str(record["path"]), type, property], "Engine properties and script variables declared with a type (var speed: float) can be set.")
	var info_type: int = info.get("type", TYPE_NIL)
	if info_type == TYPE_OBJECT or info_type == TYPE_NIL:
		return Errors.invalid_params("%s is a %s property; cross_scene_set_property writes plain values only." % [property, "resource" if info_type == TYPE_OBJECT else "Variant"], "Open the scenes and use batch_set_property for resource values.")
	var parsed: Dictionary = ValueParser.parse_property(raw, info, property)
	if not parsed["ok"]:
		return ValueParser.to_error(parsed, property)
	var value: Variant = parsed["value"]
	var old: Variant = NodeQuery.record_value(record, property)
	var old_known: bool = not (old is String and str(old) == NodeQuery.UNKNOWN)
	var unchanged: bool = old_known and PropertyAccess.same_value(old, value)
	return {
		"text": SceneText.write_value(value),
		"value": VariantCodec.encode(value),
		"old_value": VariantCodec.encode(old) if old_known else null,
		"unchanged": unchanged,
	}


## The property info of a theme override ("theme_override_font_sizes/font_size")
## of a Control or Window class whose default theme has that item; {} when
## it has not. Fonts, styles and icons are resources (TYPE_OBJECT).
static func _theme_override_info(type: String, property: String) -> Dictionary:
	if not property.begins_with("theme_override_") or not property.contains("/") or not ClassDB.class_exists(type):
		return {}
	if not (type == "Control" or type == "Window" or ClassDB.is_parent_class(type, "Control") or ClassDB.is_parent_class(type, "Window")):
		return {}
	var kind: String = property.get_slice("/", 0).trim_prefix("theme_override_")
	var item: String = property.get_slice("/", 1)
	var data_type: int = -1
	var value_type: int = TYPE_NIL
	match kind:
		"font_sizes":
			data_type = Theme.DATA_TYPE_FONT_SIZE
			value_type = TYPE_INT
		"constants":
			data_type = Theme.DATA_TYPE_CONSTANT
			value_type = TYPE_INT
		"colors":
			data_type = Theme.DATA_TYPE_COLOR
			value_type = TYPE_COLOR
		"fonts":
			data_type = Theme.DATA_TYPE_FONT
			value_type = TYPE_OBJECT
		"styles":
			data_type = Theme.DATA_TYPE_STYLEBOX
			value_type = TYPE_OBJECT
		"icons":
			data_type = Theme.DATA_TYPE_ICON
			value_type = TYPE_OBJECT
		_:
			return {}
	var theme: Theme = ThemeDB.get_default_theme()
	var current: String = type
	for i: int in 32:
		if current.is_empty():
			break
		if theme.has_theme_item(data_type as Theme.DataType, item, current):
			return {"name": property, "type": value_type, "hint": PROPERTY_HINT_NONE, "hint_string": ""}
		current = ClassDB.get_parent_class(current)
	return {}


## The property info of a script variable declared with a built-in type
## ("var speed: float"), read from the script text; {} when unknown.
func _script_property(script_path: String, property: String, classes: Dictionary) -> Dictionary:
	if script_path.is_empty() or script_path.contains("::"):
		return {}
	var pattern: RegEx = RegEx.new()
	pattern.compile("^\\s*(?:@[\\w]+(?:\\([^)]*\\))?\\s+)*var\\s+%s\\s*:\\s*([A-Za-z_]\\w*)" % property)
	for chained: String in _index.script_chain(script_path, classes):
		var text: String = FileAccess.get_file_as_string(chained)
		for line: String in text.split("\n"):
			var m: RegExMatch = pattern.search(line)
			if m != null:
				var type: int = ValueParser.type_from_name(m.get_string(1))
				if type < 0:
					return {}
				return {"name": property, "type": type, "hint": PROPERTY_HINT_NONE, "hint_string": ""}
	return {}


## Overrides of the changed properties in other scenes that hide the new
## value: on an instance of a changed scene root, on a node reached through
## editable children of an instance, or on a node of an inherited scene.
## [{"scene", "path", "property", "value", "hides"}] (hides: "<scene> <path>").
func _overrides_left(changed_paths: Dictionary, wanted: Dictionary, files: Array) -> Array:
	var out: Array = []
	if changed_paths.is_empty():
		return out
	var changed_nodes: Dictionary = {}
	for file_entry: Dictionary in files:
		if not changed_paths.has(str(file_entry["scene"])):
			continue
		for node: Dictionary in file_entry["nodes"]:
			changed_nodes["%s|%s" % [str(file_entry["scene"]), str(node["path"])]] = true
	for scene_path: String in _scene_files():
		var parsed: Dictionary = _index.scene(scene_path)
		if parsed.has("error"):
			continue
		var ext: Dictionary = parsed["ext"]
		# Instance nodes of this file: path -> instanced scene.
		var instances: Dictionary = {}
		var inherits: String = ""
		for entry: Dictionary in parsed["nodes"]:
			var instance_id: String = entry["instance"]
			if instance_id.is_empty() or not ext.has(instance_id):
				continue
			var ext_entry: Dictionary = ext[instance_id]
			if str(entry["path"]) == "." and entry["parent"] == null:
				inherits = ProjectIndex.ext_path(ext_entry)
			else:
				instances[str(entry["path"])] = ProjectIndex.ext_path(ext_entry)
		for entry: Dictionary in parsed["nodes"]:
			var props: Dictionary = entry["props"]
			var entry_path: String = entry["path"]
			var target: String = ""
			if instances.has(entry_path):
				target = "%s|." % str(instances[entry_path])
			elif str(entry["type"]).is_empty():
				var best: String = ""
				for instance_path: Variant in instances:
					var prefix: String = str(instance_path) + "/"
					if (str(instance_path) == "." or entry_path.begins_with(prefix)) and str(instance_path).length() > best.length():
						best = str(instance_path)
				if not best.is_empty():
					target = "%s|%s" % [str(instances[best]), entry_path.trim_prefix(best + "/") if best != "." else entry_path]
				elif not inherits.is_empty():
					target = "%s|%s" % [inherits, entry_path]
			if target.is_empty() or not changed_nodes.has(target):
				continue
			for property: Variant in wanted:
				if props.has(property):
					out.append({"scene": scene_path, "path": entry_path, "property": str(property), "value": props[property], "hides": target.replace("|", " ")})
	return out
