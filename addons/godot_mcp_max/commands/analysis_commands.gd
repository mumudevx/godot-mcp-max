@tool
extends RefCounted
## Analysis tools: find_unused_resources, analyze_signal_flow,
## analyze_scene_complexity, find_script_references,
## detect_circular_dependencies and get_project_statistics.
##
## Every tool here only reads. Scene, resource and script files are read as
## text through core/project_index.gd (nothing is opened, loaded, compiled or
## run, so @tool scripts do not run and the resource cache is not touched);
## project settings are read from ProjectSettings. Binary scenes and
## imported models are followed with ResourceLoader.get_dependencies(),
## which reads the dependency list without loading the file.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const SceneText := preload("res://addons/godot_mcp_max/core/scene_text.gd")
const ProjectIndex := preload("res://addons/godot_mcp_max/core/project_index.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")
const BatchCommands := preload("res://addons/godot_mcp_max/commands/batch_commands.gd")

const LIMIT_MAX: int = 10000
## Internal input the MCP server adds: the export presets it read.
const EXPORT_PRESETS_KEY: String = "export_presets"
const LIMIT_DEFAULT: int = 200
const RUNTIME_NOTE: String = "Paths built at run time (string formatting, variables, paths read from data files, load() of a computed path) are not seen, so a file listed here may still be used that way. Check before deleting."
const TEXTURE_EXTENSIONS: PackedStringArray = ["png", "jpg", "jpeg", "webp", "svg", "bmp", "tga", "exr", "hdr", "ktx", "dds"]
const AUDIO_EXTENSIONS: PackedStringArray = ["wav", "ogg", "mp3"]
const MODEL_EXTENSIONS: PackedStringArray = ["glb", "gltf", "blend", "fbx", "obj", "dae"]
const BINARY_RESOURCE_EXTENSIONS: PackedStringArray = ["scn", "res"]
## Files that are part of the project's setup, never "unused".
const NOT_RESOURCES: PackedStringArray = ["godot", "cfg", "import", "uid", "md", "txt", "gitignore", "gitattributes", "editorconfig"]

## Default thresholds of analyze_scene_complexity.
const THRESHOLDS: Dictionary = {
	"max_depth": 12,
	"nodes": 1000,
	"built_in_bytes": 65536,
	"built_in_materials": 8,
	"shadow_lights": 4,
	"particles_amount": 5000,
	"repeated_subtree_nodes": 3,
	"repeated_subtree_count": 3,
}

var _index: ProjectIndex = null
var _batch: BatchCommands = null


func _init(index: ProjectIndex, batch: BatchCommands) -> void:
	_index = index
	_batch = batch


func register(router: CommandRouter) -> void:
	router.register("find_unused_resources", find_unused_resources)
	router.register("analyze_signal_flow", analyze_signal_flow)
	router.register("analyze_scene_complexity", analyze_scene_complexity)
	router.register("find_script_references", find_script_references)
	router.register("detect_circular_dependencies", detect_circular_dependencies)
	router.register("get_project_statistics", get_project_statistics)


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


## Compiled include / exclude globs from params[key] (a string or a list).
static func _globs(params: Dictionary, key: String) -> Variant:
	var raw: Variant = params.get(key)
	var out: Array[RegEx] = []
	if raw == null:
		return out
	var list: Array = []
	if raw is String:
		list = [raw]
	elif raw is Array:
		list = raw
	else:
		return Errors.invalid_params("%s must be a glob or a list of globs." % key)
	for item: Variant in list:
		var glob: String = str(item).trim_prefix("res://")
		var re: RegEx = Paths.glob_to_regex(glob)
		if re == null:
			return Errors.invalid_params("%s: %s is not a valid glob." % [key, str(item)])
		out.append(re)
	return out


static func _matches_any(patterns: Array[RegEx], path: String) -> bool:
	var relative: String = Paths.relative(path)
	for re: RegEx in patterns:
		if re.search(relative) != null:
			return true
	return false


## Appends value to the list dict[key] (made when missing).
static func _push(dict: Dictionary, key: Variant, value: Variant) -> void:
	if not dict.has(key):
		dict[key] = []
	var list: Array = dict[key]
	list.append(value)


static func _size(value: Variant) -> int:
	if value is Array:
		var list: Array = value
		return list.size()
	return 0


static func _list(value: Variant) -> Array:
	if value is Array:
		return value
	return []


static func _in_addons(path: String) -> bool:
	return path.begins_with(ProjectIndex.ADDONS + "/")


## Edges of a file, with binary scenes and imported models followed by
## their dependency list (read without loading).
func _edges(path: String, classes: Dictionary) -> Array:
	var extension: String = path.get_extension().to_lower()
	if BINARY_RESOURCE_EXTENSIONS.has(extension) or MODEL_EXTENSIONS.has(extension):
		var out: Array = []
		for dep: String in ResourceLoader.get_dependencies(path):
			var dep_path: String = SceneAccess.dependency_path(dep)
			if not dep_path.is_empty():
				out.append({"to": dep_path, "kind": "ext", "type": "", "line": 0})
		return out
	return _index.edges_of(path, classes)


## The export presets the MCP server read from export_presets.cfg and sent
## as the internal input export_presets ([{"name", "export_files",
## "include_filter"}]); [] when it sent none.
static func _export_presets(params: Dictionary) -> Variant:
	var value: Variant = params.get(EXPORT_PRESETS_KEY)
	if value == null:
		return []
	if not value is Array:
		return Errors.invalid_params("%s must be a list of presets." % EXPORT_PRESETS_KEY)
	return value


## params without the inputs the MCP server adds on its own.
static func _without_internal(params: Dictionary) -> Dictionary:
	var out: Dictionary = params.duplicate()
	out.erase(EXPORT_PRESETS_KEY)
	return out


static func _check_keys(params: Dictionary, known: PackedStringArray, tool: String) -> Errors.McpError:
	for key: Variant in params:
		if not known.has(str(key)):
			return Errors.invalid_params("%s has no input %s." % [tool, str(key)], "Its inputs: %s." % ", ".join(known))
	return null


static func _file_size(path: String) -> int:
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if file == null:
		return 0
	var length: int = file.get_length()
	file.close()
	return length


static func _sorted_counts(counts: Dictionary, top: int) -> Dictionary:
	var keys: Array = counts.keys()
	keys.sort_custom(func(a: Variant, b: Variant) -> bool:
		var count_a: int = counts[a]
		var count_b: int = counts[b]
		return count_a > count_b or count_a == count_b and str(a) < str(b))
	var out: Dictionary = {}
	for i: int in mini(top, keys.size()):
		out[keys[i]] = counts[keys[i]]
	return out


# --- find_unused_resources -------------------------------------------------------------


## Returns {"unused": [{"path", "type", "size_bytes"}], "total", "total_bytes",
## "truncated", "roots", "referenced_only_by_text", "note"}.
func find_unused_resources(params: Dictionary) -> Variant:
	var export_presets: Variant = _export_presets(params)
	if export_presets is Errors.McpError:
		return export_presets
	var bad: Errors.McpError = _check_keys(_without_internal(params), ["types", "include", "exclude", "limit"], "find_unused_resources")
	if bad != null:
		return bad
	var include: Variant = _globs(params, "include")
	if include is Errors.McpError:
		return include
	var exclude: Variant = _globs(params, "exclude")
	if exclude is Errors.McpError:
		return exclude
	var limit: Variant = Params.optional_int(params, "limit", LIMIT_DEFAULT, 1, LIMIT_MAX)
	if limit is Errors.McpError:
		return limit
	var types: PackedStringArray = PackedStringArray()
	if params.get("types") != null:
		var type_list: Array = params["types"] if params["types"] is Array else []
		if type_list.is_empty():
			return Errors.invalid_params("types must be a non-empty list of extensions (\"png\") or resource classes (\"Texture2D\").")
		for item: Variant in params["types"]:
			types.append(str(item).trim_prefix(".").trim_prefix("*."))
	var include_list: Array[RegEx] = include
	var exclude_list: Array[RegEx] = exclude
	var classes: Dictionary = ProjectIndex.global_classes()
	var all_files: PackedStringArray = _index.files()
	# What counts as used to begin with.
	var presets: Array = export_presets
	var roots: Array = ProjectIndex.roots(presets)
	var export_patterns: Array[RegEx] = ProjectIndex.export_include_patterns(presets)
	for path: String in all_files:
		if not export_patterns.is_empty() and _matches_any(export_patterns, path):
			roots.append({"path": path, "from": "export include filter"})
	var used: Dictionary = {}
	var by_text: Dictionary = {}
	var queue: Array = []
	for root: Dictionary in roots:
		var root_path: String = root["path"]
		if not used.has(root_path):
			used[root_path] = true
			queue.append(root_path)
	# Enabled editor plugins use their own folders; addons are not
	# candidates by default, but what they reference outside is used.
	for path: String in all_files:
		if _in_addons(path) and not used.has(path):
			used[path] = true
			queue.append(path)
	while not queue.is_empty():
		var current: String = queue.pop_front()
		for edge: Dictionary in _edges(current, classes):
			var to: String = edge["to"]
			if to.is_empty() or not ProjectIndex.exists(to):
				continue
			if str(edge["kind"]) == "string":
				if not used.has(to) and not by_text.has(to):
					by_text[to] = {"path": to, "file": current, "line": edge.get("line", 0), "text": edge.get("text", "")}
				continue
			if not used.has(to):
				used[to] = true
				queue.append(to)
	# Files reached only by string literals are used too; follow them so
	# what they use is not reported.
	var text_queue: Array = []
	for path: Variant in by_text:
		if not used.has(path):
			text_queue.append(path)
	var text_reached: Dictionary = {}
	while not text_queue.is_empty():
		var current: String = text_queue.pop_front()
		if text_reached.has(current):
			continue
		text_reached[current] = true
		for edge: Dictionary in _edges(current, classes):
			var to: String = edge["to"]
			if not to.is_empty() and ProjectIndex.exists(to) and not used.has(to) and not text_reached.has(to):
				text_queue.append(to)
	var unused: Array = []
	var total_bytes: int = 0
	for path: String in all_files:
		if used.has(path) or text_reached.has(path):
			continue
		if _in_addons(path) and include_list.is_empty():
			continue
		if not include_list.is_empty() and not _matches_any(include_list, path):
			continue
		if _matches_any(exclude_list, path):
			continue
		var extension: String = path.get_extension().to_lower()
		if NOT_RESOURCES.has(extension) or path.get_file().begins_with("."):
			continue
		var type: String = EditorFiles.file_type(path)
		if type.is_empty() or type == "TextFile":
			continue
		if not types.is_empty() and not _type_wanted(path, type, types):
			continue
		var size: int = _file_size(path)
		total_bytes += size
		unused.append({"path": path, "type": type, "size_bytes": size})
	var text_list: Array = []
	for path: Variant in by_text:
		if not used.has(path):
			text_list.append(by_text[path])
	return {
		"unused": unused.slice(0, _int(limit)),
		"total": unused.size(),
		"total_bytes": total_bytes,
		"truncated": unused.size() > _int(limit),
		"roots": roots,
		"referenced_only_by_text": text_list,
		"note": "Used means reachable from the roots (main scene, autoloads, paths in project settings, export presets) through scenes, resources, scripts (preload, load and res:// strings, extends, class_name uses) and shader includes; the addons folder is left out unless include names it. " + RUNTIME_NOTE,
	}


static func _type_wanted(path: String, type: String, types: PackedStringArray) -> bool:
	var extension: String = path.get_extension().to_lower()
	for wanted: String in types:
		if wanted.to_lower() == extension:
			return true
		if EditorFiles.type_matches(type, wanted):
			return true
	return false


# --- analyze_signal_flow ---------------------------------------------------------------


## Returns {"signals": [{"signal", "declared_in", "emitted_in",
## "connections"}], "problems", "graph": {"nodes", "edges"}, "mermaid"?}.
func analyze_signal_flow(params: Dictionary) -> Variant:
	var bad: Errors.McpError = _check_keys(params, ["scene", "project", "signal", "node", "format", "limit"], "analyze_signal_flow")
	if bad != null:
		return bad
	var format: Variant = Params.optional_string(params, "format", "json")
	if format is Errors.McpError:
		return format
	if not str(format) in ["json", "mermaid"]:
		return Errors.invalid_params("format must be \"json\" or \"mermaid\".")
	var limit: Variant = Params.optional_int(params, "limit", LIMIT_DEFAULT, 1, LIMIT_MAX)
	if limit is Errors.McpError:
		return limit
	var wanted_signal: String = str(params["signal"]) if params.get("signal") != null else ""
	var wanted_node: String = str(params["node"]) if params.get("node") != null else ""
	var project: bool = params.get("project") == true
	var connection_params: Dictionary = {"include_code": true, "limit": LIMIT_MAX}
	if project:
		connection_params["project"] = true
	elif params.get("scene") != null:
		connection_params["scene"] = params["scene"]
	var found: Variant = _batch.find_signal_connections(connection_params)
	if found is Errors.McpError:
		return found
	var scoped: Dictionary = found
	# Every connection and emit in the project, for the problems.
	var everywhere: Dictionary = scoped if project else _batch.find_signal_connections({"project": true, "include_code": true, "limit": LIMIT_MAX})
	var scripts: PackedStringArray = PackedStringArray()
	for path: String in _index.files():
		if ProjectIndex.is_script(path):
			scripts.append(path)
	var declared: Dictionary = {}
	var emitted: Dictionary = {}
	for path: String in scripts:
		var scanned: Dictionary = _index.script(path)
		for item: Dictionary in scanned.get("signals", []):
			var name: String = item["name"]
			if not declared.has(name):
				declared[name] = []
			_push(declared, name, {"file": path, "line": item["line"]})
		for item: Dictionary in scanned.get("emits", []):
			var emit_name: String = item["signal"]
			if not emitted.has(emit_name):
				emitted[emit_name] = []
			_push(emitted, emit_name, {"file": path, "line": item["line"], "source": item["source"], "text": item["text"]})
	# The signals the scope shows: those its connections use, plus those its
	# scripts declare.
	var scope_scripts: Dictionary = {}
	if project:
		for path: String in scripts:
			scope_scripts[path] = true
	else:
		for connection: Dictionary in scoped["connections"]:
			if connection.has("file"):
				scope_scripts[str(connection["file"])] = true
		for path: String in _scene_scripts(params):
			scope_scripts[path] = true
	var by_signal: Dictionary = {}
	for connection: Dictionary in scoped["connections"]:
		if not wanted_node.is_empty() and str(connection["source"]) != wanted_node and str(connection["target"]) != wanted_node and str(connection.get("source_path", "")) != wanted_node:
			continue
		var name: String = connection["signal"]
		if not by_signal.has(name):
			by_signal[name] = []
		_push(by_signal, name, connection)
	if wanted_node.is_empty():
		for name: Variant in declared:
			for item: Dictionary in declared[name]:
				if scope_scripts.has(str(item["file"])) and not by_signal.has(name):
					by_signal[name] = []
	var names: Array = by_signal.keys()
	names.sort()
	var signals: Array = []
	var nodes: Dictionary = {}
	var edges: Array = []
	for name: Variant in names:
		if not wanted_signal.is_empty() and str(name) != wanted_signal:
			continue
		var emits_here: Array = []
		for item: Dictionary in emitted.get(name, []):
			emits_here.append({"file": item["file"], "line": item["line"], "text": item["text"]})
		var declared_in: Variant = declared.get(name, [])
		var connections: Array = by_signal[name]
		if _size(declared_in) == 0:
			declared_in = _engine_declarer(connections)
		signals.append({"signal": name, "declared_in": declared_in, "emitted_in": emits_here, "connections": connections})
		var signal_id: String = "signal:%s" % str(name)
		nodes[signal_id] = {"id": signal_id, "kind": "signal", "label": str(name)}
		for item: Dictionary in emits_here:
			var emitter_id: String = "script:%s" % str(item["file"])
			nodes[emitter_id] = {"id": emitter_id, "kind": "script", "label": str(item["file"]).get_file()}
			edges.append({"from": emitter_id, "to": signal_id, "kind": "emits", "line": item["line"]})
		for connection: Dictionary in connections:
			var source_label: String = str(connection.get("source_path", connection["source"]))
			var target_label: String = str(connection["target"])
			# Where the connection lives: its scene, or for a script attached
			# nowhere, the script file.
			var place: String = str(connection["scene"]) if connection["scene"] != null else str(connection.get("file", ""))
			var place_name: String = place.get_file()
			var source_id: String = "node:%s:%s" % [place, source_label]
			nodes[source_id] = {"id": source_id, "kind": "node", "label": "%s %s" % [place_name, _node_label(source_label)], "scene": connection["scene"]}
			var handler_id: String = "handler:%s:%s.%s" % [place, target_label, str(connection["method"])]
			nodes[handler_id] = {"id": handler_id, "kind": "handler", "label": "%s %s.%s" % [place_name, _node_label(target_label), str(connection["method"])], "scene": connection["scene"]}
			edges.append({"from": source_id, "to": signal_id, "kind": "has"})
			var edge: Dictionary = {"from": signal_id, "to": handler_id, "kind": "connects"}
			if connection.get("in_code") == true:
				edge["in_code"] = true
			edges.append(edge)
	var problems: Array = _signal_problems(signals, declared, emitted, everywhere, scoped, wanted_signal)
	var unique_edges: Array = []
	var edge_seen: Dictionary = {}
	for edge: Dictionary in edges:
		var key: String = "%s>%s>%s" % [edge["from"], edge["to"], edge["kind"]]
		if not edge_seen.has(key):
			edge_seen[key] = true
			unique_edges.append(edge)
	var total: int = signals.size()
	var out: Dictionary = {
		"signals": signals.slice(0, _int(limit)), "total": total, "truncated": total > _int(limit), "problems": problems,
		"graph": {"nodes": nodes.values(), "edges": unique_edges},
		"note": BatchCommands.STATIC_NOTE,
	}
	if str(format) == "mermaid":
		out["mermaid"] = _mermaid(nodes, unique_edges)
	return out


static func _node_label(path: String) -> String:
	if path == "." or path == "self":
		return "(root)" if path == "." else "(self)"
	return path


## The scripts attached to the nodes of the scene a scene-scope call reads
## (and the scripts they extend).
func _scene_scripts(params: Dictionary) -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	var classes: Dictionary = ProjectIndex.global_classes()
	var root: Node = null
	var path: String = ""
	if params.get("scene") != null:
		path = str(params["scene"])
		root = SceneAccess.find_open_root(path)
	else:
		root = SceneAccess.edited_root()
	var attached: PackedStringArray = PackedStringArray()
	if root != null:
		for node: Node in BatchCommands._live_nodes(root, root):
			var attached_script: Variant = node.get_script()
			var script: Script = attached_script if attached_script is Script else null
			if script != null and not script.resource_path.is_empty() and not script.resource_path.contains("::"):
				attached.append(script.resource_path)
	elif not path.is_empty():
		for record: Dictionary in _index.scene_nodes(path)["nodes"]:
			if not str(record["script"]).is_empty():
				attached.append(str(record["script"]))
	for script_path: String in attached:
		for chained: String in _index.script_chain(script_path, classes):
			if not out.has(chained):
				out.append(chained)
	return out


## [{"class": <engine class>}] when the sources of connections are engine
## nodes whose class has the signal.
static func _engine_declarer(connections: Array) -> Array:
	var out: Array = []
	var seen: Dictionary = {}
	for connection: Dictionary in connections:
		var source_type: String = str(connection.get("source_type", ""))
		if not source_type.is_empty() and not seen.has(source_type):
			seen[source_type] = true
			out.append({"class": source_type})
	return out


func _signal_problems(signals: Array, declared: Dictionary, emitted: Dictionary, everywhere: Dictionary, scoped: Dictionary, wanted_signal: String) -> Array:
	var problems: Array = []
	var connected_names: Dictionary = {}
	for connection: Dictionary in everywhere["connections"]:
		connected_names[str(connection["signal"])] = true
	for entry: Dictionary in signals:
		var name: String = entry["signal"]
		if declared.has(name) and not emitted.has(name):
			for item: Dictionary in declared[name]:
				problems.append({"kind": "never_emitted", "signal": name, "file": item["file"], "line": item["line"], "problem": "%s is declared in %s but no script emits it" % [name, str(item["file"])]})
		if declared.has(name) and emitted.has(name) and not connected_names.has(name):
			var emits_of: Array = emitted[name]
			var first: Dictionary = emits_of[0]
			problems.append({"kind": "never_connected", "signal": name, "file": first["file"], "line": first["line"], "problem": "%s is emitted but nothing connects to it (in scenes or in code)" % name})
	for problem: Dictionary in scoped["problems"]:
		if not wanted_signal.is_empty() and str(problem["signal"]) != wanted_signal:
			continue
		var copy: Dictionary = problem.duplicate()
		copy["kind"] = "missing_method" if str(problem["problem"]).contains("no method") else "missing_signal_or_node"
		problems.append(copy)
	# The same signal of the same node connected twice to the same method.
	var seen: Dictionary = {}
	for connection: Dictionary in scoped["connections"]:
		if not wanted_signal.is_empty() and str(connection["signal"]) != wanted_signal:
			continue
		var source_label: String = str(connection.get("source_path", connection["source"]))
		if connection.get("in_code") == true and not connection.has("source_path"):
			continue
		var key: String = "%s|%s|%s|%s|%s" % [str(connection["scene"]), source_label, str(connection["signal"]), str(connection["target"]), str(connection["method"])]
		if seen.has(key):
			problems.append({
				"kind": "connected_twice", "scene": connection["scene"], "source": source_label, "signal": connection["signal"],
				"target": connection["target"], "method": connection["method"],
				"problem": "%s.%s is connected to %s.%s twice (%s); the second connect() fails or the handler runs twice" % [source_label, str(connection["signal"]), str(connection["target"]), str(connection["method"]), "in the scene and in code" if seen[key] != connection.get("in_code", false) else "twice in the same place"],
			})
		else:
			seen[key] = connection.get("in_code", false)
	return problems


static func _mermaid(nodes: Dictionary, edges: Array) -> String:
	var ids: Dictionary = {}
	var lines: PackedStringArray = PackedStringArray(["flowchart LR"])
	var i: int = 0
	for id: Variant in nodes:
		var node: Dictionary = nodes[id]
		var short: String = "n%d" % i
		i += 1
		ids[id] = short
		var label: String = str(node["label"]).replace("\"", "'")
		match str(node["kind"]):
			"signal":
				lines.append("  %s{{\"%s\"}}" % [short, label])
			"script":
				lines.append("  %s[/\"%s\"/]" % [short, label])
			"handler":
				lines.append("  %s([\"%s\"])" % [short, label])
			_:
				lines.append("  %s[\"%s\"]" % [short, label])
	for edge: Dictionary in edges:
		var arrow: String = "-->"
		match str(edge["kind"]):
			"emits":
				arrow = "-. emits .->"
			"has":
				arrow = "---"
		lines.append("  %s %s %s" % [ids[edge["from"]], arrow, ids[edge["to"]]])
	return "\n".join(lines)


# --- analyze_scene_complexity ----------------------------------------------------------


## Returns the measures and findings of one scene, or {"scenes": [...]} (a
## ranking) with project: true.
func analyze_scene_complexity(params: Dictionary) -> Variant:
	var bad: Errors.McpError = _check_keys(params, ["scene", "project", "thresholds", "limit"], "analyze_scene_complexity")
	if bad != null:
		return bad
	var limit: Variant = Params.optional_int(params, "limit", LIMIT_DEFAULT, 1, LIMIT_MAX)
	if limit is Errors.McpError:
		return limit
	var thresholds: Dictionary = THRESHOLDS.duplicate()
	if params.get("thresholds") != null:
		if not params["thresholds"] is Dictionary:
			return Errors.invalid_params("thresholds must be an object; its keys: %s." % ", ".join(PackedStringArray(THRESHOLDS.keys())))
		var given: Dictionary = params["thresholds"]
		for key: Variant in given:
			if not THRESHOLDS.has(key):
				return Errors.invalid_params("thresholds has no key %s." % str(key), "Its keys: %s." % ", ".join(PackedStringArray(THRESHOLDS.keys())))
			var value: Variant = given[key]
			if not (value is int or value is float) or _float(value) < 1.0:
				return Errors.invalid_params("thresholds.%s must be a number of at least 1." % str(key))
			thresholds[key] = _int(value)
	if params.get("project") == true:
		if params.get("scene") != null:
			return Errors.invalid_params("Pass scene or project: true, not both.")
		var ranking: Array = []
		for path: String in _index.files():
			if not SceneText.is_text_scene(path):
				continue
			var measured: Dictionary = _complexity(path, thresholds)
			if measured.has("error"):
				continue
			ranking.append({
				"scene": path, "nodes": measured["nodes"], "max_depth": measured["max_depth"], "instances": measured["instances"],
				"file_size_bytes": measured["file_size_bytes"], "findings": _size(measured["findings"]),
				"warnings": _count_severity(_list(measured["findings"]), "warning"),
			})
		ranking.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			var nodes_a: int = a["nodes"]
			var nodes_b: int = b["nodes"]
			return nodes_a > nodes_b or nodes_a == nodes_b and str(a["scene"]) < str(b["scene"]))
		return {"scenes": ranking.slice(0, _int(limit)), "total": ranking.size(), "truncated": ranking.size() > _int(limit), "thresholds": thresholds}
	var path: String = ""
	var note: String = ""
	if params.get("scene") != null:
		var checked: Variant = SceneAccess.existing_scene_path(str(params["scene"]), "scene")
		if checked is Errors.McpError:
			return checked
		path = checked
	else:
		var root: Node = SceneAccess.edited_root()
		if root == null:
			return Errors.no_scene_open("No scene is open.", "Pass scene (a .tscn path) or project: true.")
		if root.scene_file_path.is_empty():
			return Errors.invalid_params("The open scene has not been saved; analyze_scene_complexity reads the scene file.", "Save it with save_scene first.")
		path = root.scene_file_path
	if not SceneText.is_text_scene(path):
		return Errors.invalid_params("%s is a binary scene; only text scenes (.tscn) can be analysed." % path)
	var open_root: Node = SceneAccess.find_open_root(path)
	if open_root != null and SceneAccess.is_unsaved(open_root):
		note = "Read from the file; the unsaved changes of the open scene are not included."
	var out: Dictionary = _complexity(path, thresholds)
	if out.has("error"):
		return Errors.invalid_params("%s cannot be read: %s" % [path, str(out["error"])])
	out["thresholds"] = thresholds
	if not note.is_empty():
		out["note"] = note
	return out


static func _count_severity(findings: Array, severity: String) -> int:
	var count: int = 0
	for finding: Dictionary in findings:
		if str(finding["severity"]) == severity:
			count += 1
	return count


func _complexity(path: String, thresholds: Dictionary) -> Dictionary:
	var parsed: Dictionary = _index.scene(path)
	if parsed.has("error"):
		return {"error": parsed["error"]}
	var read: Dictionary = _index.scene_nodes(path)
	var records: Array = read["nodes"]
	var by_type: Dictionary = {}
	var scripts: Dictionary = {}
	var instances: int = 0
	var max_depth: int = 0
	var children: Dictionary = {}
	var by_path: Dictionary = {}
	for record: Dictionary in records:
		var node_path: String = record["path"]
		by_path[node_path] = record
		var type: String = record["type"]
		if type.is_empty():
			type = "<unknown>"
		by_type[type] = _int(by_type.get(type, 0)) + 1
		if not str(record["script"]).is_empty():
			scripts[str(record["script"])] = true
		if node_path != "." and not str(record["instance_of"]).is_empty():
			instances += 1
		var depth: int = 0 if node_path == "." else node_path.count("/") + 1
		max_depth = maxi(max_depth, depth)
		if node_path != ".":
			var parent: String = "." if not node_path.contains("/") else node_path.get_base_dir()
			if not children.has(parent):
				children[parent] = []
			_push(children, parent, node_path)
	var ext: Dictionary = parsed["ext"]
	var external: int = 0
	for id: Variant in ext:
		var entry: Dictionary = ext[id]
		if not str(entry["type"]) in ["Script", "PackedScene"]:
			external += 1
	var subs: Dictionary = parsed["subs"]
	var findings: Array = []
	# Subtree sizes.
	var sizes: Dictionary = {}
	for record: Dictionary in records:
		var node_path: String = record["path"]
		var cursor: String = node_path
		while true:
			sizes[cursor] = _int(sizes.get(cursor, 0)) + 1
			if cursor == ".":
				break
			cursor = "." if not cursor.contains("/") else cursor.get_base_dir()
	var heaviest: Array = []
	for node_path: Variant in sizes:
		if str(node_path) == "." or _int(sizes[node_path]) < 2:
			continue
		heaviest.append({"path": node_path, "nodes": sizes[node_path]})
	heaviest.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var size_a: int = a["nodes"]
		var size_b: int = b["nodes"]
		return size_a > size_b or size_a == size_b and str(a["path"]) < str(b["path"]))
	heaviest = heaviest.slice(0, 5)
	var max_depth_limit: int = thresholds["max_depth"]
	if max_depth > max_depth_limit:
		findings.append(_finding("warning", "The tree is %d levels deep." % max_depth, _deepest(records), "Flatten it or move deep branches into their own scenes.", "max_depth", max_depth_limit))
	var nodes_limit: int = thresholds["nodes"]
	if records.size() > nodes_limit:
		findings.append(_finding("warning", "The scene has %d nodes." % records.size(), ".", "Split it into instanced scenes, or build repeated parts at run time.", "nodes", nodes_limit))
	# Built-in resources.
	var bytes_limit: int = thresholds["built_in_bytes"]
	var materials: Array = []
	var material_bodies: Dictionary = {}
	for id: Variant in subs:
		var sub: Dictionary = subs[id]
		var sub_type: String = sub["type"]
		var sub_bytes: int = sub["bytes"]
		if sub_bytes > bytes_limit:
			findings.append(_finding("warning", "The built-in %s %s takes %d bytes of the scene file." % [sub_type, str(id), sub_bytes], "%s::%s" % [path, str(id)], "Save it as its own resource file (.res or .tres) so the scene stays small and the data can be shared.", "built_in_bytes", bytes_limit))
		if sub_type.contains("Material"):
			materials.append(str(id))
			var body: String = JSON.stringify(sub["props"], "", true)
			var key: String = "%s|%s" % [sub_type, body]
			if not material_bodies.has(key):
				material_bodies[key] = []
			_push(material_bodies, key, str(id))
	var materials_limit: int = thresholds["built_in_materials"]
	if materials.size() > materials_limit:
		findings.append(_finding("info", "The scene stores %d built-in materials." % materials.size(), path, "Save shared materials as .tres files and use them from every node that looks the same.", "built_in_materials", materials_limit))
	for key: Variant in material_bodies:
		var same: Array = material_bodies[key]
		if same.size() > 1:
			findings.append(_finding("info", "%d built-in materials are identical (%s)." % [same.size(), ", ".join(PackedStringArray(same))], path, "Keep one and use it everywhere: identical materials are separate draw states.", "identical materials", 2))
	# Lights with shadows and particles.
	var shadow_lights: Array = []
	var particle_limit: int = thresholds["particles_amount"]
	for record: Dictionary in records:
		var type: String = record["type"]
		if not ClassDB.class_exists(type):
			continue
		var props: Dictionary = record["props"]
		if (ClassDB.is_parent_class(type, "Light3D") or ClassDB.is_parent_class(type, "Light2D")) and str(props.get("shadow_enabled", "false")) == "true":
			shadow_lights.append(str(record["path"]))
		if ClassDB.is_parent_class(type, "GPUParticles2D") or ClassDB.is_parent_class(type, "GPUParticles3D") or ClassDB.is_parent_class(type, "CPUParticles2D") or ClassDB.is_parent_class(type, "CPUParticles3D"):
			var amount: int = str(props.get("amount", "8")).to_int()
			if amount > particle_limit:
				findings.append(_finding("warning", "%s emits %d particles." % [str(record["path"]), amount], record["path"], "Lower amount, or use fewer, larger particles.", "particles_amount", particle_limit))
	var lights_limit: int = thresholds["shadow_lights"]
	if shadow_lights.size() > lights_limit:
		findings.append(_finding("warning", "%d lights cast shadows." % shadow_lights.size(), ", ".join(PackedStringArray(shadow_lights)), "Turn shadows off on lights that do not need them; each shadowed light renders the scene again.", "shadow_lights", lights_limit))
	# Physics bodies without shapes (instances keep their shapes inside).
	for record: Dictionary in records:
		var type: String = record["type"]
		if not ClassDB.class_exists(type) or not str(record["instance_of"]).is_empty() and str(record["path"]) != ".":
			continue
		if not (ClassDB.is_parent_class(type, "CollisionObject2D") or ClassDB.is_parent_class(type, "CollisionObject3D")):
			continue
		var has_shape: bool = false
		for child_path: String in children.get(str(record["path"]), []):
			var child: Dictionary = by_path[child_path]
			var child_type: String = child["type"]
			if child_type in ["CollisionShape2D", "CollisionPolygon2D", "CollisionShape3D", "CollisionPolygon3D"] or not str(child["instance_of"]).is_empty():
				has_shape = true
		if not has_shape and type != "PhysicalBone3D":
			findings.append(_finding("warning", "%s (%s) has no collision shape child." % [str(record["path"]), type], record["path"], "Add a CollisionShape or CollisionPolygon child; without one the body collides with nothing.", "a shape child", 1))
	# Identical subtrees that could be a scene.
	var repeated_nodes: int = thresholds["repeated_subtree_nodes"]
	var repeated_count: int = thresholds["repeated_subtree_count"]
	var signatures: Dictionary = {}
	for node_path: Variant in sizes:
		if str(node_path) == "." or _int(sizes[node_path]) < repeated_nodes:
			continue
		var signature: String = _signature(str(node_path), by_path, children)
		if not signatures.has(signature):
			signatures[signature] = []
		_push(signatures, signature, str(node_path))
	for signature: Variant in signatures:
		var same_paths: Array = signatures[signature]
		# Only the outermost copies: skip lists whose paths sit inside another repeated subtree.
		if same_paths.size() >= repeated_count:
			findings.append(_finding("info", "%d subtrees of %d nodes are built the same way." % [same_paths.size(), _int(sizes[same_paths[0]])], ", ".join(PackedStringArray(same_paths.slice(0, 10))), "Save one as its own scene (the editor's Save Branch as Scene) and instance it.", "repeated_subtree_count", repeated_count))
	return {
		"scene": path,
		"nodes": records.size(),
		"max_depth": max_depth,
		"by_type": _sorted_counts(by_type, by_type.size()),
		"scripts": scripts.size(),
		"instances": instances,
		"resources": {"built_in": subs.size(), "external": external},
		"file_size_bytes": parsed["size"],
		"heaviest": heaviest,
		"findings": findings,
	}


static func _finding(severity: String, what: String, where: Variant, suggestion: String, threshold_name: String, threshold: int) -> Dictionary:
	return {"severity": severity, "what": what, "where": where, "suggestion": suggestion, "threshold": {"name": threshold_name, "value": threshold}}


static func _deepest(records: Array) -> String:
	var best: String = "."
	var best_depth: int = -1
	for record: Dictionary in records:
		var node_path: String = record["path"]
		var depth: int = node_path.count("/")
		if node_path != "." and depth > best_depth:
			best_depth = depth
			best = node_path
	return best


## The shape of a subtree: types and child shapes, without names.
static func _signature(node_path: String, by_path: Dictionary, children: Dictionary) -> String:
	var record: Dictionary = by_path[node_path]
	var parts: PackedStringArray = PackedStringArray()
	for child: String in children.get(node_path, []):
		parts.append(_signature(child, by_path, children))
	parts.sort()
	return "%s|%s|%s(%s)" % [record["type"], record["script"], record["instance_of"], ",".join(parts)]


# --- find_script_references ------------------------------------------------------------


## Returns {"script", "class_name"?, "references": [...], "total",
## "truncated", "safe_to_delete", "note"}.
func find_script_references(params: Dictionary) -> Variant:
	var export_presets: Variant = _export_presets(params)
	if export_presets is Errors.McpError:
		return export_presets
	var bad: Errors.McpError = _check_keys(_without_internal(params), ["script", "symbol", "limit"], "find_script_references")
	if bad != null:
		return bad
	var script_param: Variant = Params.required_string(params, "script")
	if script_param is Errors.McpError:
		return script_param
	var limit: Variant = Params.optional_int(params, "limit", LIMIT_DEFAULT, 1, LIMIT_MAX)
	if limit is Errors.McpError:
		return limit
	var classes: Dictionary = ProjectIndex.global_classes()
	var text: String = str(script_param)
	var path: String = ""
	if text.begins_with("res://") or text.begins_with("uid://"):
		path = ProjectIndex.resolve_path(text)
		if path.is_empty() or not ProjectIndex.exists(path):
			return Paths.not_found(text, "script")
	elif classes.has(text):
		var entry: Dictionary = classes[text]
		path = entry["path"]
	else:
		return Errors.not_found("No script and no class_name %s." % text, "Pass a res:// path or the class_name of a project script.")
	if not ProjectIndex.is_script(path):
		return Errors.invalid_params("%s is not a GDScript file." % path)
	var class_text: String = _index.class_of_script(path, classes)
	var symbol: String = str(params["symbol"]) if params.get("symbol") != null else ""
	if not symbol.is_empty() and not _declares(path, symbol):
		return Errors.not_found("%s declares no function, signal, variable or constant %s." % [path, symbol], "Check the name; inherited members are found from the script that declares them.")
	var references: Array = []
	if symbol.is_empty():
		var presets: Array = export_presets
		_script_file_references(path, class_text, classes, presets, references)
	else:
		_symbol_references(path, symbol, classes, references)
	var total: int = references.size()
	var out: Dictionary = {
		"script": path,
		"references": references.slice(0, _int(limit)),
		"total": total,
		"truncated": total > _int(limit),
		"safe_to_delete": total == 0,
		"note": "Found by reading scenes, resources, scripts and project settings as text. " + RUNTIME_NOTE,
	}
	if not class_text.is_empty():
		out["class_name"] = class_text
	if not symbol.is_empty():
		out["symbol"] = symbol
		out["note"] = "Uses of %s are found by name: in scripts that use this script (by path, class name, or a node it is attached to) and in signal connections of scenes whose nodes use it; a call through an untyped variable in another script is found only when the name is unique enough to match. %s" % [symbol, RUNTIME_NOTE]
	return out


## True when the script declares symbol (a function, signal, variable,
## constant or enum).
func _declares(path: String, symbol: String) -> bool:
	var scanned: Dictionary = _index.script(path)
	for list: String in ["functions", "signals"]:
		for item: Dictionary in scanned.get(list, []):
			if str(item["name"]) == symbol:
				return true
	var re: RegEx = RegEx.new()
	re.compile("^\\s*(?:@[\\w]+(?:\\([^)]*\\))?\\s+)*(?:static\\s+)?(?:var|const|enum)\\s+%s\\b" % symbol)
	for line: String in scanned.get("bare", PackedStringArray()):
		if re.search(line) != null:
			return true
	return false


func _script_file_references(path: String, class_text: String, classes: Dictionary, export_presets: Array, out: Array) -> void:
	for file: String in _index.files():
		if file == path:
			continue
		if SceneText.is_text_scene(file) or SceneText.is_text_resource(file):
			var parsed: Dictionary = _index.scene(file)
			if parsed.has("error"):
				continue
			var ids: Dictionary = {}
			var ext: Dictionary = parsed["ext"]
			for id: Variant in ext:
				var entry: Dictionary = ext[id]
				if ProjectIndex.ext_path(entry) == path:
					ids[str(id)] = entry
			if ids.is_empty():
				continue
			var noted: bool = false
			for node: Dictionary in parsed["nodes"]:
				var props: Dictionary = node["props"]
				if props.has("script") and ids.has(SceneText.ext_id(str(props["script"]))):
					var lines: Dictionary = node["prop_lines"]
					var line_range: Array = lines.get("script", [node["line"], node["line"]])
					var first_line: int = line_range[0]
					out.append({"kind": "scene_node", "file": file, "node": node["path"], "line": first_line + 1})
					noted = true
			var subs: Dictionary = parsed["subs"]
			for id: Variant in subs:
				var sub: Dictionary = subs[id]
				var sub_props: Dictionary = sub["props"]
				if sub_props.has("script") and ids.has(SceneText.ext_id(str(sub_props["script"]))):
					var sub_line: int = sub["line"]
					out.append({"kind": "resource_script", "file": file, "node": "%s::%s" % [file, str(id)], "line": sub_line + 1})
					noted = true
			var resource_props: Dictionary = parsed["resource"]
			if resource_props.has("script") and ids.has(SceneText.ext_id(str(resource_props["script"]))):
				out.append({"kind": "resource_script", "file": file})
				noted = true
			if not noted:
				for id: Variant in ids:
					var ext_entry: Dictionary = ids[id]
					var ext_line: int = ext_entry["line"]
					out.append({"kind": "load", "file": file, "line": ext_line + 1, "text": "ext_resource %s" % str(id)})
		elif ProjectIndex.is_script(file):
			for edge: Dictionary in _index.edges_of(file, classes):
				if str(edge["to"]) != path:
					continue
				var kind: String = edge["kind"]
				match kind:
					"extends":
						out.append({"kind": "extends", "file": file, "line": _extends_line(file)})
					"preload":
						out.append({"kind": "preload", "file": file, "line": edge["line"], "text": edge.get("text", "")})
					"load", "string":
						out.append({"kind": "load", "file": file, "line": edge["line"], "text": edge.get("text", "")})
					"class":
						for line_ref: Dictionary in _class_lines(file, class_text):
							out.append({"kind": "type_use", "file": file, "line": line_ref["line"], "text": line_ref["text"]})
	var autoload_names: PackedStringArray = PackedStringArray()
	for root: Dictionary in ProjectIndex.roots(export_presets):
		if str(root["path"]) == path:
			var from: String = root["from"]
			var source_file: String = "res://export_presets.cfg" if from.begins_with("export preset ") else "res://project.godot"
			out.append({"kind": "autoload" if from.begins_with("autoload ") else "project_setting", "file": source_file, "text": from})
			if from.begins_with("autoload "):
				autoload_names.append(from.trim_prefix("autoload "))
	# Scripts that use the autoload by its name.
	for autoload_name: String in autoload_names:
		for file: String in _index.files():
			if file == path or not ProjectIndex.is_script(file):
				continue
			for line_ref: Dictionary in _class_lines(file, autoload_name):
				out.append({"kind": "autoload", "file": file, "line": line_ref["line"], "text": line_ref["text"]})


## The line a script's extends is on.
func _extends_line(file: String) -> int:
	var bare: PackedStringArray = _index.script(file).get("bare", PackedStringArray())
	for i: int in bare.size():
		var line: String = bare[i].strip_edges()
		if line.begins_with("extends ") or line.begins_with("class_name ") and line.contains(" extends "):
			return i + 1
	return 0


## Lines of file that use the word class_text (not in comments or strings).
func _class_lines(file: String, class_text: String) -> Array:
	var out: Array = []
	if class_text.is_empty():
		return out
	var re: RegEx = RegEx.new()
	re.compile("\\b%s\\b" % class_text)
	var bare: PackedStringArray = _index.script(file).get("bare", PackedStringArray())
	var lines: PackedStringArray = FileAccess.get_file_as_string(file).split("\n")
	for i: int in bare.size():
		var line: String = bare[i]
		if line.strip_edges().begins_with("extends "):
			continue
		if re.search(line) != null:
			out.append({"line": i + 1, "text": lines[i].strip_edges().left(200) if i < lines.size() else ""})
	return out


func _symbol_references(path: String, symbol: String, classes: Dictionary, out: Array) -> void:
	var re: RegEx = RegEx.new()
	re.compile("\\b%s\\b" % symbol)
	var declaration: RegEx = RegEx.new()
	declaration.compile("^\\s*(?:@[\\w]+(?:\\([^)]*\\))?\\s+)*(?:static\\s+)?(?:func|signal|var|const|enum)\\s+%s\\b" % symbol)
	# Scripts that can reach the symbol: the script itself, scripts that
	# extend it (at any depth), and scripts that name it (path or class).
	var users: Dictionary = {path: true}
	var attached_scenes: Dictionary = {}
	for file: String in _index.files():
		if ProjectIndex.is_script(file):
			if _index.script_chain(file, classes).has(path):
				users[file] = true
				continue
			for edge: Dictionary in _index.edges_of(file, classes):
				if str(edge["to"]) == path:
					users[file] = true
		elif SceneText.is_text_scene(file):
			for record: Dictionary in _index.scene_nodes(file)["nodes"]:
				var record_script: String = record["script"]
				if not record_script.is_empty() and not record_script.contains("::") and _index.script_chain(record_script, classes).has(path):
					if not attached_scenes.has(file):
						attached_scenes[file] = []
					_push(attached_scenes, file, str(record["path"]))
	# Scripts attached to nodes of those scenes reach the nodes by path.
	for scene_path: Variant in attached_scenes:
		for record: Dictionary in _index.scene_nodes(str(scene_path))["nodes"]:
			var other: String = record["script"]
			if not other.is_empty() and not other.contains("::"):
				users[other] = true
	var user_list: Array = users.keys()
	user_list.sort()
	for file: Variant in user_list:
		var bare: PackedStringArray = _index.script(str(file)).get("bare", PackedStringArray())
		var lines: PackedStringArray = FileAccess.get_file_as_string(str(file)).split("\n")
		for i: int in bare.size():
			var line: String = bare[i]
			if re.search(line) == null:
				continue
			if str(file) == path and declaration.search(line) != null:
				continue
			out.append({"kind": "symbol_use", "file": file, "line": i + 1, "text": lines[i].strip_edges().left(200) if i < lines.size() else ""})
	# Signal connections saved in scenes: the symbol as the method of a
	# target or the signal of a source that uses the script.
	for scene_path: Variant in attached_scenes:
		var nodes_with_script: Array = attached_scenes[scene_path]
		var parsed: Dictionary = _index.scene(str(scene_path))
		for connection: Dictionary in parsed.get("connections", []):
			var connection_line: int = connection["line"]
			if str(connection["method"]) == symbol and nodes_with_script.has(str(connection["to"])):
				out.append({"kind": "symbol_use", "file": scene_path, "node": connection["to"], "line": connection_line + 1, "text": "[connection signal=\"%s\" from=\"%s\" method=\"%s\"]" % [connection["signal"], connection["from"], symbol]})
			elif str(connection["signal"]) == symbol and nodes_with_script.has(str(connection["from"])):
				out.append({"kind": "symbol_use", "file": scene_path, "node": connection["from"], "line": connection_line + 1, "text": "[connection signal=\"%s\" to=\"%s\" method=\"%s\"]" % [symbol, connection["to"], connection["method"]]})


# --- detect_circular_dependencies ------------------------------------------------------


## Returns {"cycles": [{"kind", "files", "edges", "severity", "why"}], "total"}.
func detect_circular_dependencies(params: Dictionary) -> Variant:
	var bad: Errors.McpError = _check_keys(params, ["scope", "include", "exclude", "limit"], "detect_circular_dependencies")
	if bad != null:
		return bad
	var scope: Variant = Params.optional_string(params, "scope", "all")
	if scope is Errors.McpError:
		return scope
	if not str(scope) in ["scenes", "scripts", "resources", "all"]:
		return Errors.invalid_params("scope must be \"scenes\", \"scripts\", \"resources\" or \"all\".")
	var include: Variant = _globs(params, "include")
	if include is Errors.McpError:
		return include
	var exclude: Variant = _globs(params, "exclude")
	if exclude is Errors.McpError:
		return exclude
	var limit: Variant = Params.optional_int(params, "limit", LIMIT_DEFAULT, 1, LIMIT_MAX)
	if limit is Errors.McpError:
		return limit
	var include_list: Array[RegEx] = include
	var exclude_list: Array[RegEx] = exclude
	var classes: Dictionary = ProjectIndex.global_classes()
	var graph: Dictionary = {}
	for file: String in _index.files():
		if not include_list.is_empty() and not _matches_any(include_list, file):
			continue
		if _matches_any(exclude_list, file):
			continue
		var out_edges: Array = []
		for edge: Dictionary in _index.edges_of(file, classes):
			var kind: String = edge["kind"]
			var to: String = edge["to"]
			if to.is_empty() or to == file and kind != "instance":
				continue
			if not _edge_in_scope(file, to, kind, str(scope)):
				continue
			out_edges.append({"to": to, "via": kind, "line": edge.get("line", 0)})
		graph[file] = out_edges
	var cycles: Array = []
	for component: Array in _strongly_connected(graph):
		var cycle: Array = _cycle_in(component, graph)
		if cycle.is_empty():
			continue
		cycles.append(_describe_cycle(cycle))
	cycles.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var rank_a: int = 0 if a["severity"] == "error" else 1
		var rank_b: int = 0 if b["severity"] == "error" else 1
		var files_a: Array = a["files"]
		var files_b: Array = b["files"]
		return rank_a < rank_b or rank_a == rank_b and str(files_a[0]) < str(files_b[0]))
	return {
		"cycles": cycles.slice(0, _int(limit)), "total": cycles.size(), "truncated": cycles.size() > _int(limit), "scope": scope,
		"note": "Edges: scene instancing and inheritance, ext_resource references of scenes and resources, and preload() and extends between scripts. load() at run time and uses of a class_name are not cycles the engine refuses, so they are not followed.",
	}


static func _edge_in_scope(from: String, to: String, kind: String, scope: String) -> bool:
	var from_scene: bool = ProjectIndex.is_scene(from)
	var to_scene: bool = ProjectIndex.is_scene(to)
	var from_script: bool = ProjectIndex.is_script(from)
	var to_script: bool = ProjectIndex.is_script(to)
	match scope:
		"scenes":
			return kind == "instance" and from_scene and to_scene
		"scripts":
			return from_script and to_script and kind in ["preload", "extends"]
		"resources":
			return kind == "ext" and not from_script and not to_script
	if from_script:
		return kind in ["preload", "extends"]
	return kind in ["instance", "ext", "script"]


## Tarjan's strongly connected components (iterative), as lists of files.
static func _strongly_connected(graph: Dictionary) -> Array:
	var index_of: Dictionary = {}
	var low: Dictionary = {}
	var on_stack: Dictionary = {}
	var stack: Array = []
	var out: Array = []
	var counter: int = 0
	var nodes: Array = graph.keys()
	nodes.sort()
	for start: Variant in nodes:
		if index_of.has(start):
			continue
		var work: Array = [[start, 0]]
		while not work.is_empty():
			var frame: Array = work.back()
			var node: String = frame[0]
			var next: int = frame[1]
			if next == 0 and not index_of.has(node):
				index_of[node] = counter
				low[node] = counter
				counter += 1
				stack.append(node)
				on_stack[node] = true
			var edges: Array = graph.get(node, [])
			if next < edges.size():
				frame[1] = next + 1
				var next_edge: Dictionary = edges[next]
				var to: String = next_edge["to"]
				if not graph.has(to):
					continue
				if not index_of.has(to):
					work.append([to, 0])
				elif on_stack.has(to):
					low[node] = mini(_int(low[node]), _int(index_of[to]))
				continue
			work.pop_back()
			if not work.is_empty():
				var parent_frame: Array = work.back()
				var parent: String = parent_frame[0]
				low[parent] = mini(_int(low[parent]), _int(low[node]))
			if _int(low[node]) == _int(index_of[node]):
				var component: Array = []
				while true:
					var member: String = stack.pop_back()
					on_stack.erase(member)
					component.append(member)
					if member == node:
						break
				if component.size() > 1 or _self_loop(graph, node):
					component.sort()
					out.append(component)
	return out


static func _self_loop(graph: Dictionary, node: String) -> bool:
	for edge: Dictionary in graph.get(node, []):
		if str(edge["to"]) == node:
			return true
	return false


## One cycle through a component: [[file, edge to next], ...] starting at
## its first file.
static func _cycle_in(component: Array, graph: Dictionary) -> Array:
	var members: Dictionary = {}
	for member: Variant in component:
		members[member] = true
	var start: String = component[0]
	# Breadth-first from start back to start inside the component.
	var came_from: Dictionary = {}
	var queue: Array = [start]
	var seen: Dictionary = {start: true}
	while not queue.is_empty():
		var current: String = queue.pop_front()
		for edge: Dictionary in graph.get(current, []):
			var to: String = edge["to"]
			if not members.has(to):
				continue
			if to == start:
				var path: Array = [[current, edge]]
				var cursor: String = current
				while cursor != start:
					var step: Array = came_from[cursor]
					path.push_front(step)
					cursor = step[0]
				return path
			if not seen.has(to):
				seen[to] = true
				came_from[to] = [current, edge]
				queue.append(to)
	return []


static func _describe_cycle(cycle: Array) -> Dictionary:
	var files: Array = []
	var edges: Array = []
	var kinds: Dictionary = {}
	for step: Array in cycle:
		var from: String = step[0]
		var edge: Dictionary = step[1]
		files.append(from)
		edges.append({"from": from, "to": edge["to"], "via": edge["via"], "line": edge["line"]})
		kinds[str(edge["via"])] = true
	var kind: String = "mixed"
	var severity: String = "warning"
	var why: String = ""
	if kinds.size() == 1 and kinds.has("instance"):
		kind = "scene"
		severity = "error"
		why = "A scene that instances or inherits itself through this chain cannot be loaded: the engine refuses it (and the editor will not open it)."
	elif kinds.size() == 1 and kinds.has("extends"):
		kind = "script"
		severity = "error"
		why = "Scripts that extend each other cannot compile."
	elif not kinds.has("instance") and not kinds.has("ext") and not kinds.has("script"):
		kind = "script"
		why = "Scripts that preload each other. Godot 4 allows most such cycles; it can still fail when a constant or a static initialiser of one script needs the other to be ready."
	elif not kinds.has("preload") and not kinds.has("extends") and not kinds.has("instance"):
		kind = "resource"
		why = "Resources that refer to each other through external references. Loading one loads the others; such a cycle usually fails to load or to save cleanly. Make one of the references built-in, or break the chain."
	else:
		why = "A chain of different kinds of references that comes back to where it started; check that each step is meant."
	return {"kind": kind, "files": files, "edges": edges, "severity": severity, "why": why}


# --- get_project_statistics ------------------------------------------------------------


func get_project_statistics(params: Dictionary) -> Variant:
	var bad: Errors.McpError = _check_keys(params, ["include", "exclude", "top"], "get_project_statistics")
	if bad != null:
		return bad
	var started: int = Time.get_ticks_msec()
	var include: Variant = _globs(params, "include")
	if include is Errors.McpError:
		return include
	var exclude: Variant = _globs(params, "exclude")
	if exclude is Errors.McpError:
		return exclude
	var top: Variant = Params.optional_int(params, "top", 10, 1, 1000)
	if top is Errors.McpError:
		return top
	var include_list: Array[RegEx] = include
	var exclude_list: Array[RegEx] = exclude
	var top_n: int = top
	var by_extension: Dictionary = {}
	var file_total: int = 0
	var bytes_total: int = 0
	var scenes: Array = []
	var scripts: Array = []
	var resource_types: Dictionary = {}
	var resource_count: int = 0
	var node_types: Dictionary = {}
	var nodes_total: int = 0
	var assets: Dictionary = {"textures": 0, "audio": 0, "models": 0, "bytes": 0}
	var script_totals: Dictionary = {"lines": 0, "code_lines": 0, "comment_lines": 0, "blank_lines": 0, "functions": 0, "classes": 0, "inner_classes": 0, "typed": 0, "declarations": 0}
	for file: String in _index.files():
		if _in_addons(file) and include_list.is_empty():
			continue
		if not include_list.is_empty() and not _matches_any(include_list, file):
			continue
		if _matches_any(exclude_list, file):
			continue
		var extension: String = file.get_extension().to_lower()
		var size: int = _file_size(file)
		file_total += 1
		bytes_total += size
		var ext_key: String = extension if not extension.is_empty() else "<none>"
		if not by_extension.has(ext_key):
			by_extension[ext_key] = {"count": 0, "bytes": 0}
		var bucket: Dictionary = by_extension[ext_key]
		bucket["count"] = _int(bucket["count"]) + 1
		bucket["bytes"] = _int(bucket["bytes"]) + size
		if TEXTURE_EXTENSIONS.has(extension):
			assets["textures"] = _int(assets["textures"]) + 1
			assets["bytes"] = _int(assets["bytes"]) + size
		elif AUDIO_EXTENSIONS.has(extension):
			assets["audio"] = _int(assets["audio"]) + 1
			assets["bytes"] = _int(assets["bytes"]) + size
		elif MODEL_EXTENSIONS.has(extension):
			assets["models"] = _int(assets["models"]) + 1
			assets["bytes"] = _int(assets["bytes"]) + size
		if SceneText.is_text_scene(file):
			var records: Array = _index.scene_nodes(file)["nodes"]
			nodes_total += records.size()
			for record: Dictionary in records:
				var type: String = record["type"]
				if not type.is_empty():
					node_types[type] = _int(node_types.get(type, 0)) + 1
			scenes.append({"path": file, "nodes": records.size(), "bytes": size})
		elif extension == "scn":
			scenes.append({"path": file, "nodes": null, "bytes": size})
		elif ProjectIndex.is_script(file):
			var scanned: Dictionary = _index.script(file)
			for key: String in ["lines", "code_lines", "comment_lines", "blank_lines", "inner_classes", "typed", "declarations"]:
				script_totals[key] = _int(script_totals[key]) + _int(scanned.get(key, 0))
			var function_count: int = _size(scanned.get("functions", []))
			script_totals["functions"] = _int(script_totals["functions"]) + function_count
			if not str(scanned.get("class_name", "")).is_empty():
				script_totals["classes"] = _int(script_totals["classes"]) + 1
			scripts.append({"path": file, "lines": scanned.get("lines", 0), "functions": function_count})
		elif SceneText.is_text_resource(file) or extension == "res":
			resource_count += 1
			var type_name: String = EditorFiles.file_type(file)
			if type_name.is_empty():
				type_name = str(_index.scene(file).get("type", "")) if extension == "tres" else "Resource"
			resource_types[type_name] = _int(resource_types.get(type_name, 0)) + 1
	scenes.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var nodes_a: int = a["nodes"] if a["nodes"] != null else -1
		var nodes_b: int = b["nodes"] if b["nodes"] != null else -1
		return nodes_a > nodes_b or nodes_a == nodes_b and str(a["path"]) < str(b["path"]))
	scripts.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var lines_a: int = a["lines"]
		var lines_b: int = b["lines"]
		return lines_a > lines_b or lines_a == lines_b and str(a["path"]) < str(b["path"]))
	var script_section: Dictionary = {
		"count": scripts.size(), "lines": script_totals["lines"], "code_lines": script_totals["code_lines"],
		"comment_lines": script_totals["comment_lines"], "blank_lines": script_totals["blank_lines"],
		"functions": script_totals["functions"], "classes": script_totals["classes"], "inner_classes": script_totals["inner_classes"],
		"largest": scripts.slice(0, top_n),
	}
	var declarations: int = script_totals["declarations"]
	if declarations > 0:
		var typed: int = script_totals["typed"]
		script_section["typed_ratio"] = snappedf(_float(typed) / _float(declarations), 0.001)
	var sorted_extensions: Dictionary = {}
	var extension_keys: Array = by_extension.keys()
	extension_keys.sort()
	for key: Variant in extension_keys:
		sorted_extensions[key] = by_extension[key]
	var out: Dictionary = {
		"files": {"total": file_total, "bytes": bytes_total, "by_type": sorted_extensions},
		"scenes": {"count": scenes.size(), "nodes_total": nodes_total, "largest": scenes.slice(0, top_n)},
		"scripts": script_section,
		"resources": {"count": resource_count, "by_type": _sorted_counts(resource_types, top_n)},
		"assets": assets,
		"node_types": _sorted_counts(node_types, top_n),
		"node_types_total": node_types.size(),
		"autoloads": _autoloads(),
		"input_actions": _input_actions(),
		"addons": _addons(),
		"settings": _settings(),
		"time_ms": Time.get_ticks_msec() - started,
	}
	if include_list.is_empty():
		out["excluded"] = "res://addons/** (listed under addons)"
	return out


static func _autoloads() -> Array:
	var out: Array = []
	for info: Dictionary in ProjectSettings.get_property_list():
		var name: String = info["name"]
		if not name.begins_with("autoload/"):
			continue
		var value: String = str(ProjectSettings.get_setting(name))
		var path: String = value.trim_prefix("*")
		if path.begins_with("uid://"):
			var resolved: String = ProjectIndex.resolve_path(path)
			if not resolved.is_empty():
				path = resolved
		out.append({"name": name.trim_prefix("autoload/"), "path": path, "singleton": value.begins_with("*")})
	return out


## {"count", "custom": [names]}: the project's own actions (built-in ui_*
## actions are counted only when the project changed them).
static func _input_actions() -> Dictionary:
	var custom: Array = []
	for info: Dictionary in ProjectSettings.get_property_list():
		var name: String = info["name"]
		if not name.begins_with("input/"):
			continue
		var action: String = name.trim_prefix("input/")
		if action.begins_with("ui_") and ProjectSettings.property_get_revert(name) == ProjectSettings.get_setting(name):
			continue
		custom.append(action)
	custom.sort()
	return {"count": custom.size(), "custom": custom}


static func _addons() -> Array:
	var out: Array = []
	var enabled: PackedStringArray = ProjectSettings.get_setting("editor_plugins/enabled", PackedStringArray())
	var listing: Dictionary = Paths.list_dir(ProjectIndex.ADDONS, false)
	var dirs: PackedStringArray = listing.get("dirs", PackedStringArray())
	for name: String in dirs:
		var dir: String = ProjectIndex.ADDONS.path_join(name)
		var entry: Dictionary = {"path": dir}
		var cfg_path: String = dir.path_join("plugin.cfg")
		if FileAccess.file_exists(cfg_path):
			var cfg: ConfigFile = ConfigFile.new()
			if cfg.load(cfg_path) == OK:
				entry["name"] = str(cfg.get_value("plugin", "name", name))
				entry["version"] = str(cfg.get_value("plugin", "version", ""))
			entry["enabled"] = enabled.has(cfg_path)
		var files: PackedStringArray = Paths.collect_files(dir, false, false)
		var bytes: int = 0
		for file: String in files:
			bytes += _file_size(file)
		entry["files"] = files.size()
		entry["bytes"] = bytes
		out.append(entry)
	return out


static func _settings() -> Dictionary:
	var main_scene: String = str(ProjectSettings.get_setting("application/run/main_scene", ""))
	if main_scene.begins_with("uid://"):
		var resolved: String = ProjectIndex.resolve_path(main_scene)
		if not resolved.is_empty():
			main_scene = resolved
	return {
		"name": ProjectSettings.get_setting("application/config/name", ""),
		"renderer": ProjectSettings.get_setting("rendering/renderer/rendering_method", ""),
		"main_scene": main_scene,
		"viewport": {
			"width": ProjectSettings.get_setting("display/window/size/viewport_width", 0),
			"height": ProjectSettings.get_setting("display/window/size/viewport_height", 0),
			"stretch_mode": ProjectSettings.get_setting("display/window/stretch/mode", ""),
			"stretch_aspect": ProjectSettings.get_setting("display/window/stretch/aspect", ""),
		},
		"physics_engine_2d": ProjectSettings.get_setting("physics/2d/physics_engine", ""),
		"physics_engine_3d": ProjectSettings.get_setting("physics/3d/physics_engine", ""),
	}
