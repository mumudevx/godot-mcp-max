@tool
extends RefCounted
## The project as the batch and analysis tools see it, read from the files
## without loading them: scenes and resources parsed as text
## (core/scene_text.gd), scripts scanned as text (core/script_scan.gd),
## shaders read for #include lines, and the paths the project settings and
## export presets name.
##
## Parsed files are cached in this object (one per editor session), keyed by
## path, modification time and length. A file changed within the last
## RECENT_SECONDS is always read again, because modification times have a
## resolution of one second.
##
## Dependency edges (edges_of()) are {"to", "kind", "via", "line"?}: kind is
## "instance" (a scene instancing or inheriting another), "script" (a node or
## resource using a script), "ext" (any other external resource of a scene or
## resource file, with the ext_resource's type), "preload" / "load" /
## "string" (a path literal in a script), "extends" (a script extending
## another by path or class_name), "class" (a script using another's
## class_name), "include" (a shader #include).

const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")
const SceneText := preload("res://addons/godot_mcp_max/core/scene_text.gd")
const ScriptScan := preload("res://addons/godot_mcp_max/core/script_scan.gd")

const OWN_ADDON: String = "res://addons/godot_mcp_max"
const ADDONS: String = "res://addons"
const RECENT_SECONDS: int = 3
const SHADER_EXTENSIONS: PackedStringArray = ["gdshader", "gdshaderinc"]
const SCRIPT_EXTENSIONS: PackedStringArray = ["gd"]
const EXPORT_PRESETS: String = "res://export_presets.cfg"

## path -> {"key": String, "data": Dictionary}
var _cache: Dictionary = {}
var hits: int = 0
var misses: int = 0

static var _include_re: RegEx = _compile("^\\s*#include\\s+\"([^\"]+)\"")
static var _word_re: RegEx = _compile("[A-Za-z_]\\w*")


static func _compile(pattern: String) -> RegEx:
	var re: RegEx = RegEx.new()
	re.compile(pattern)
	return re


# --- files ---------------------------------------------------------------------


## Every project file (res:// paths, sorted), without .godot, hidden
## entries, folders with .gdignore and *.import / *.uid sidecars. The
## plugin's own folder is left out unless include_own is true.
func files(include_own: bool = false) -> PackedStringArray:
	var skip: PackedStringArray = PackedStringArray([Paths.PROJECT_DATA_DIR])
	if not include_own:
		skip.append(OWN_ADDON)
	return Paths.collect_files(Paths.ROOT, false, false, skip)


static func is_scene(path: String) -> bool:
	return SceneText.is_text_scene(path) or path.get_extension().to_lower() == "scn"


static func is_script(path: String) -> bool:
	return SCRIPT_EXTENSIONS.has(path.get_extension().to_lower())


static func is_shader(path: String) -> bool:
	return SHADER_EXTENSIONS.has(path.get_extension().to_lower())


## Paths filtered by include and exclude globs (matched against the path
## relative to res://; a list that is empty includes everything).
static func filter(paths: PackedStringArray, include: Array[RegEx], exclude: Array[RegEx]) -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	for path: String in paths:
		var relative: String = Paths.relative(path)
		if not include.is_empty() and not _any_match(include, relative):
			continue
		if _any_match(exclude, relative):
			continue
		out.append(path)
	return out


static func _any_match(patterns: Array[RegEx], text: String) -> bool:
	for re: RegEx in patterns:
		if re.search(text) != null:
			return true
	return false


# --- cached reads ------------------------------------------------------------------


## The parsed text of a scene or text resource (SceneText.parse), with
## "path" and "size". A binary file or one that cannot be read gives
## {"error": ...}.
func scene(path: String) -> Dictionary:
	return _cached(path, "scene")


## The scan of a GDScript file (ScriptScan.scan) with "path" and "size".
func script(path: String) -> Dictionary:
	return _cached(path, "script")


## {"includes": [{"path", "line"}], "lines", "size"} of a shader file.
func shader(path: String) -> Dictionary:
	return _cached(path, "shader")


func _cached(path: String, kind: String) -> Dictionary:
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if file == null:
		return {"path": path, "error": "cannot be read: %s" % error_string(FileAccess.get_open_error())}
	var modified: int = FileAccess.get_modified_time(path)
	var length: int = file.get_length()
	var key: String = "%s:%d:%d" % [kind, modified, length]
	var recent: bool = int(Time.get_unix_time_from_system()) - modified < RECENT_SECONDS
	if not recent and _cache.has(path):
		var entry: Dictionary = _cache[path]
		if entry["key"] == key:
			hits += 1
			return entry["data"]
	misses += 1
	var bytes: PackedByteArray = file.get_buffer(length)
	file.close()
	var text: String = bytes.get_string_from_utf8()
	var data: Dictionary = {}
	if kind == "scene":
		if path.get_extension().to_lower() in ["scn", "res"]:
			data = {"error": "a binary file; only text scenes and resources are read"}
		else:
			data = SceneText.parse(text)
	elif kind == "script":
		data = ScriptScan.scan(text)
	else:
		data = _scan_shader(text)
	data["path"] = path
	data["size"] = length
	_cache[path] = {"key": key, "data": data}
	return data


static func _scan_shader(text: String) -> Dictionary:
	var includes: Array = []
	var lines: PackedStringArray = text.split("\n")
	for i: int in lines.size():
		var m: RegExMatch = _include_re.search(lines[i])
		if m != null:
			includes.append({"path": m.get_string(1), "line": i + 1})
	return {"includes": includes, "lines": lines.size()}


## Forgets every cached file.
func clear() -> void:
	_cache.clear()
	hits = 0
	misses = 0


# --- paths -----------------------------------------------------------------------------


## The project path of an ext_resource entry: its UID's current path when
## the UID is known (as the engine resolves it), else its path.
static func ext_path(entry: Dictionary) -> String:
	var uid_text: String = str(entry.get("uid", ""))
	if uid_text.begins_with("uid://"):
		var id: int = ResourceUID.text_to_id(uid_text)
		if id != ResourceUID.INVALID_ID and ResourceUID.has_id(id):
			return ResourceUID.get_id_path(id)
	return str(entry.get("path", ""))


## A res:// path for text naming a file: a res:// path, a uid:// text, or a
## path relative to base_dir ("" when it cannot be resolved).
static func resolve_path(text: String, base_dir: String = "") -> String:
	if text.begins_with("uid://"):
		var id: int = ResourceUID.text_to_id(text)
		if id != ResourceUID.INVALID_ID and ResourceUID.has_id(id):
			return ResourceUID.get_id_path(id)
		return ""
	if text.begins_with("res://"):
		return text.simplify_path()
	if not base_dir.is_empty() and not text.contains("://") and not text.is_empty():
		return base_dir.path_join(text).simplify_path()
	return ""


## The uid:// text of a file, or "" (read from its .uid or import file;
## nothing is loaded).
static func uid_of(path: String) -> String:
	var id: int = ResourceLoader.get_resource_uid(path)
	if id == ResourceUID.INVALID_ID:
		return ""
	return ResourceUID.id_to_text(id)


static func exists(path: String) -> bool:
	return not path.is_empty() and FileAccess.file_exists(path)


# --- classes -------------------------------------------------------------------------


## {class_name: {"path", "base"}} of the project's global script classes.
static func global_classes() -> Dictionary:
	var out: Dictionary = {}
	for entry: Dictionary in ProjectSettings.get_global_class_list():
		out[str(entry["class"])] = {"path": str(entry["path"]), "base": str(entry["base"])}
	return out


## The engine class a script class finally extends ("" when unknown).
static func native_base(class_text: String, classes: Dictionary) -> String:
	var current: String = class_text
	for i: int in 32:
		if ClassDB.class_exists(current):
			return current
		if not classes.has(current):
			return ""
		var entry: Dictionary = classes[current]
		current = str(entry["base"])
	return ""


## True when the script class (or engine class) type is wanted or inherits it.
static func class_inherits(type: String, wanted: String, classes: Dictionary) -> bool:
	var current: String = type
	for i: int in 32:
		if current.is_empty():
			return false
		if current == wanted:
			return true
		if ClassDB.class_exists(current):
			return ClassDB.class_exists(wanted) and ClassDB.is_parent_class(current, wanted)
		if not classes.has(current):
			return false
		var entry: Dictionary = classes[current]
		current = str(entry["base"])
	return false


## The class_name of a script path ("" when it has none).
func class_of_script(path: String, classes: Dictionary) -> String:
	if path.is_empty():
		return ""
	for class_text: Variant in classes:
		var entry: Dictionary = classes[class_text]
		if str(entry["path"]) == path:
			return str(class_text)
	if is_script(path) and exists(path):
		return str(script(path).get("class_name", ""))
	return ""


## The engine class a script extends, following extends by path and by
## class name ("" when it cannot be read).
func script_native_base(path: String, classes: Dictionary) -> String:
	var current: String = path
	for i: int in 32:
		if not is_script(current) or not exists(current):
			return ""
		var scanned: Dictionary = script(current)
		var base: String = str(scanned.get("extends", ""))
		if base.is_empty():
			return "RefCounted"
		if base.begins_with("res://") or base.begins_with("uid://") or base.ends_with(".gd"):
			current = resolve_path(base, current.get_base_dir())
			continue
		if ClassDB.class_exists(base):
			return base
		if classes.has(base):
			var entry: Dictionary = classes[base]
			current = str(entry["path"])
			continue
		return ""
	return ""


## Script paths from path up its extends chain (path first).
func script_chain(path: String, classes: Dictionary) -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	var current: String = path
	for i: int in 32:
		if not is_script(current) or not exists(current) or out.has(current):
			break
		out.append(current)
		var base: String = str(script(current).get("extends", ""))
		if base.begins_with("res://") or base.begins_with("uid://") or base.ends_with(".gd"):
			current = resolve_path(base, current.get_base_dir())
		elif classes.has(base):
			var entry: Dictionary = classes[base]
			current = str(entry["path"])
		else:
			break
	return out


# --- scenes ----------------------------------------------------------------------------


## The nodes of a scene file as the scene has them, inheritance resolved:
## [{"path", "name", "type", "script", "instance_of", "groups", "props",
## "defined_in", "own" (an entry of this file), "defines" (this file
## defines the node: an entry with a type, or the root of a scene that is
## not inherited), "unique"}]. An instanced scene contributes its root
## (with the instanced scene's type and script); its other nodes are not
## listed. Returns {"nodes", "inherits", "error"?}.
func scene_nodes(path: String, depth: int = 0) -> Dictionary:
	var parsed: Dictionary = scene(path)
	if parsed.has("error"):
		return {"nodes": [], "inherits": "", "error": parsed["error"]}
	var ext: Dictionary = parsed.get("ext", {})
	var by_path: Dictionary = {}
	var order: Array = []
	var inherits: String = ""
	var nodes: Array = parsed.get("nodes", [])
	for entry: Dictionary in nodes:
		var node_path: String = entry["path"]
		var props: Dictionary = entry["props"]
		var record: Dictionary = {}
		if by_path.has(node_path):
			record = by_path[node_path]
		else:
			record = {"path": node_path, "name": entry["name"], "type": "", "script": "", "instance_of": "", "groups": [], "props": {}, "defined_in": path, "own": true, "defines": false, "unique": false}
		var instance_id: String = entry["instance"]
		if not instance_id.is_empty() and ext.has(instance_id):
			var instance_entry: Dictionary = ext[instance_id]
			var instanced: String = ext_path(instance_entry)
			if node_path == "." and entry["parent"] == null:
				inherits = instanced
				if depth < 16 and exists(instanced):
					var base: Dictionary = scene_nodes(instanced, depth + 1)
					for base_node: Dictionary in base["nodes"]:
						var copy: Dictionary = base_node.duplicate(true)
						copy["own"] = false
						copy["defines"] = false
						by_path[str(copy["path"])] = copy
						order.append(str(copy["path"]))
					if by_path.has("."):
						record = by_path["."]
						record["own"] = true
						record["name"] = entry["name"]
			else:
				record["instance_of"] = instanced
				if depth < 16 and exists(instanced):
					var inner: Dictionary = scene_nodes(instanced, depth + 1)
					for inner_node: Dictionary in inner["nodes"]:
						if str(inner_node["path"]) == ".":
							record["type"] = inner_node["type"]
							record["script"] = inner_node["script"]
							var inner_props: Dictionary = inner_node["props"]
							var merged: Dictionary = inner_props.duplicate()
							record["props"] = merged
							var inner_groups: Array = inner_node["groups"]
							record["groups"] = inner_groups.duplicate()
		var type: String = entry["type"]
		if not type.is_empty():
			record["type"] = type
			record["defines"] = true
			record["defined_in"] = path
		elif node_path == "." and inherits.is_empty() and instance_id.is_empty():
			record["defines"] = true
		var record_props: Dictionary = record["props"]
		for key: Variant in props:
			record_props[key] = props[key]
		if props.has("script"):
			var script_id: String = SceneText.ext_id(str(props["script"]))
			if not script_id.is_empty() and ext.has(script_id):
				var script_entry: Dictionary = ext[script_id]
				record["script"] = ext_path(script_entry)
			elif not SceneText.sub_id(str(props["script"])).is_empty():
				record["script"] = "%s::%s" % [path, SceneText.sub_id(str(props["script"]))]
			else:
				record["script"] = ""
		if str(props.get("unique_name_in_owner", "")) == "true":
			record["unique"] = true
		var groups: Array = record["groups"]
		for group: Variant in entry["groups"]:
			if not groups.has(group):
				groups.append(group)
		record["own"] = true
		if not by_path.has(node_path):
			order.append(node_path)
		by_path[node_path] = record
	var out: Array = []
	for node_path: Variant in order:
		if by_path.has(node_path):
			out.append(by_path[node_path])
			by_path.erase(node_path)
	return {"nodes": out, "inherits": inherits}


# --- dependencies -------------------------------------------------------------------------


## The files one file refers to directly: [{"to", "kind", "type", "line"?,
## "text"?}]. Built-in resources are not listed (see built_in()).
func edges_of(path: String, classes: Dictionary) -> Array:
	var out: Array = []
	if is_scene(path) or SceneText.is_text_resource(path):
		var parsed: Dictionary = scene(path)
		if parsed.has("error"):
			return out
		var ext: Dictionary = parsed["ext"]
		var instance_ids: Dictionary = {}
		var script_ids: Dictionary = {}
		for node: Dictionary in parsed["nodes"]:
			if not str(node["instance"]).is_empty():
				instance_ids[node["instance"]] = true
			var node_props: Dictionary = node["props"]
			if node_props.has("script"):
				script_ids[SceneText.ext_id(str(node_props["script"]))] = true
		var resource_props: Dictionary = parsed["resource"]
		if resource_props.has("script"):
			script_ids[SceneText.ext_id(str(resource_props["script"]))] = true
		for id: Variant in ext:
			var entry: Dictionary = ext[id]
			var kind: String = "ext"
			if instance_ids.has(id):
				kind = "instance"
			elif script_ids.has(id) or str(entry["type"]) == "Script":
				kind = "script"
			var ext_line: int = entry["line"]
			out.append({"to": ext_path(entry), "kind": kind, "type": str(entry["type"]), "uid": str(entry["uid"]), "line": ext_line + 1})
	elif is_script(path):
		var scanned: Dictionary = script(path)
		if scanned.has("error"):
			return out
		var base_dir: String = path.get_base_dir()
		var extends_text: String = scanned["extends"]
		if extends_text.begins_with("res://") or extends_text.begins_with("uid://") or extends_text.ends_with(".gd"):
			out.append({"to": resolve_path(extends_text, base_dir), "kind": "extends", "type": "Script", "line": 0})
		elif classes.has(extends_text):
			var base_entry: Dictionary = classes[extends_text]
			out.append({"to": str(base_entry["path"]), "kind": "extends", "type": "Script", "line": 0, "class_name": extends_text})
		for file_ref: Dictionary in scanned["files"]:
			var target: String = resolve_path(str(file_ref["path"]), base_dir)
			if target.is_empty():
				continue
			out.append({"to": target, "kind": file_ref["kind"], "type": EditorFiles.file_type(target), "line": file_ref["line"], "text": file_ref["text"]})
		for use: Dictionary in class_uses(path, classes):
			out.append(use)
	elif is_shader(path):
		var shader_data: Dictionary = shader(path)
		if shader_data.has("error"):
			return out
		for include: Dictionary in shader_data["includes"]:
			out.append({"to": resolve_path(str(include["path"]), path.get_base_dir()), "kind": "include", "type": "ShaderInclude", "line": include["line"]})
	return out


## Uses of other scripts' class names in a script (not its own, not the
## class it extends, which is an "extends" edge): [{"to", "kind": "class",
## "class_name", "line"}], one per class.
func class_uses(path: String, classes: Dictionary) -> Array:
	var out: Array = []
	if classes.is_empty():
		return out
	var scanned: Dictionary = script(path)
	var own: String = scanned.get("class_name", "")
	var extends_text: String = scanned.get("extends", "")
	var seen: Dictionary = {}
	var bare: PackedStringArray = scanned.get("bare", PackedStringArray())
	for i: int in bare.size():
		var line: String = bare[i]
		if line.strip_edges().begins_with("extends ") or line.strip_edges().begins_with("class_name "):
			continue
		for m: RegExMatch in _word_re.search_all(line):
			var word: String = m.get_string()
			if word == own or seen.has(word) or not classes.has(word):
				continue
			if word == extends_text:
				continue
			seen[word] = true
			var entry: Dictionary = classes[word]
			out.append({"to": str(entry["path"]), "kind": "class", "type": "Script", "class_name": word, "line": i + 1})
	return out


## Built-in (sub) resources of a scene or resource file: [{"id", "type",
## "bytes", "lines"}].
func built_in(path: String) -> Array:
	var out: Array = []
	var parsed: Dictionary = scene(path)
	if parsed.has("error"):
		return out
	var subs: Dictionary = parsed["subs"]
	for id: Variant in subs:
		var sub: Dictionary = subs[id]
		out.append({"id": str(id), "type": sub["type"], "bytes": sub["bytes"], "lines": sub["lines"]})
	return out


# --- roots -----------------------------------------------------------------------------


## What the project uses by its settings and export presets: [{"path",
## "from"}] (from: the setting name, "autoload <Name>" or "export preset
## <name>"). Only paths of existing files.
static func roots() -> Array:
	var out: Array = []
	var seen: Dictionary = {}
	for info: Dictionary in ProjectSettings.get_property_list():
		var name: String = info["name"]
		if name.begins_with("input/") or name.begins_with("editor_plugins/"):
			continue
		var value: Variant = ProjectSettings.get_setting(name)
		var texts: PackedStringArray = PackedStringArray()
		if value is String or value is StringName:
			texts.append(str(value))
		elif value is PackedStringArray:
			texts = value
		elif value is Array:
			for item: Variant in value:
				if item is String:
					texts.append(str(item))
		for text: String in texts:
			var clean: String = text.trim_prefix("*")
			if not (clean.begins_with("res://") or clean.begins_with("uid://")):
				continue
			var path: String = resolve_path(clean)
			if path.is_empty() or not exists(path) or seen.has(path):
				continue
			seen[path] = true
			var from: String = name
			if name.begins_with("autoload/"):
				from = "autoload %s" % name.trim_prefix("autoload/")
			out.append({"path": path, "from": from})
	if FileAccess.file_exists(EXPORT_PRESETS):
		var presets: ConfigFile = ConfigFile.new()
		if presets.load(EXPORT_PRESETS) == OK:
			for section: String in presets.get_sections():
				if not section.begins_with("preset.") or section.ends_with(".options"):
					continue
				var preset_name: String = str(presets.get_value(section, "name", section))
				var listed: Variant = presets.get_value(section, "export_files", PackedStringArray())
				if listed is PackedStringArray or listed is Array:
					for item: Variant in listed:
						var file_path: String = resolve_path(str(item))
						if exists(file_path) and not seen.has(file_path):
							seen[file_path] = true
							out.append({"path": file_path, "from": "export preset %s" % preset_name})
	return out


## Include filters of export presets ("*.json, *.txt"): files that match
## are exported whatever refers to them.
static func export_include_patterns() -> Array[RegEx]:
	var out: Array[RegEx] = []
	if not FileAccess.file_exists(EXPORT_PRESETS):
		return out
	var presets: ConfigFile = ConfigFile.new()
	if presets.load(EXPORT_PRESETS) != OK:
		return out
	for section: String in presets.get_sections():
		if not section.begins_with("preset.") or section.ends_with(".options"):
			continue
		var filter_text: String = str(presets.get_value(section, "include_filter", ""))
		for part: String in filter_text.split(",", false):
			var glob: String = part.strip_edges()
			if glob.is_empty():
				continue
			if not glob.contains("/"):
				glob = "**/" + glob
			var re: RegEx = Paths.glob_to_regex(glob)
			if re != null:
				out.append(re)
	return out
