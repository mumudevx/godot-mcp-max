@tool
extends RefCounted
## Class reference descriptions for the running editor's exact version.
##
## ClassDB has signatures but no descriptions. The engine prints its whole API
## with descriptions with `--dump-extension-api-with-docs`; the plugin runs
## its own executable that way once (headless, about one second on Godot
## 4.7.2) with --path pointing at an empty cache folder, which makes the
## engine write extension_api.json there. The folder is
## .godot/mcp_max/class_docs/<full version>/ and is reused by later editor
## sessions. The file is parsed once per session (about 0.2 s) into an index
## of descriptions; the rest of the dump is dropped.
##
## Covered: engine classes (brief, description, methods, properties, signals,
## constants, enum values) and built-in types such as Vector2 (their methods,
## members, constants and enums come only from the dump). Not covered: theme
## item descriptions (not in the dump), descriptions of project scripts.

const CACHE_ROOT: String = "res://.godot/mcp_max/class_docs"
const FILE_NAME: String = "extension_api.json"
const GENERATE_TIMEOUT_MS: int = 120000

var _index: Dictionary = {}
var _builtins: Dictionary = {}
var _ready: bool = false
var _failed_reason: String = ""
var _loading: bool = false


static func version_folder() -> String:
	var info: Dictionary = Engine.get_version_info()
	var text: String = "%s.%s" % [str(info.get("string", "unknown")), str(info.get("hash", "")).substr(0, 9)]
	return CACHE_ROOT.path_join(text.validate_filename())


## Loads the descriptions, generating the dump on first use. Returns true
## when descriptions are available.
func ensure() -> bool:
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	while _loading:
		await tree.process_frame
	if _ready:
		return true
	if not _failed_reason.is_empty():
		return false
	_loading = true
	var folder: String = version_folder()
	var file_path: String = folder.path_join(FILE_NAME)
	if not FileAccess.file_exists(file_path):
		await _generate(folder)
	if FileAccess.file_exists(file_path):
		_load(file_path)
	elif _failed_reason.is_empty():
		_failed_reason = "The engine did not write %s." % file_path
	_loading = false
	return _ready


func failed_reason() -> String:
	return _failed_reason


func _generate(folder: String) -> void:
	var absolute: String = ProjectSettings.globalize_path(folder)
	var err: Error = DirAccess.make_dir_recursive_absolute(absolute)
	if err != OK:
		_failed_reason = "Could not create %s: %s." % [folder, error_string(err)]
		return
	var pid: int = OS.create_process(OS.get_executable_path(), ["--headless", "--path", absolute, "--dump-extension-api-with-docs"])
	if pid <= 0:
		_failed_reason = "Could not start %s to dump the class reference." % OS.get_executable_path()
		return
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	var deadline: int = Time.get_ticks_msec() + GENERATE_TIMEOUT_MS
	while OS.is_process_running(pid):
		if Time.get_ticks_msec() > deadline:
			OS.kill(pid)
			_failed_reason = "Dumping the class reference took longer than %d ms." % GENERATE_TIMEOUT_MS
			return
		await tree.create_timer(0.05, true, false, true).timeout


func _load(file_path: String) -> void:
	var json: JSON = JSON.new()
	if json.parse(FileAccess.get_file_as_string(file_path)) != OK or not json.data is Dictionary:
		_failed_reason = "Could not parse %s: %s." % [file_path, json.get_error_message()]
		DirAccess.remove_absolute(file_path)
		return
	var data: Dictionary = json.data
	for entry: Variant in data.get("classes", []):
		if entry is Dictionary:
			var cls: Dictionary = entry
			_index[str(cls.get("name", ""))] = _class_docs(cls)
	for entry: Variant in data.get("builtin_classes", []):
		if entry is Dictionary:
			var cls: Dictionary = entry
			var name: String = str(cls.get("name", ""))
			_index[name] = _class_docs(cls)
			_builtins[name] = cls
	_ready = true


static func _class_docs(cls: Dictionary) -> Dictionary:
	var members: Dictionary = {}
	for section: String in ["methods", "properties", "members", "signals", "constants"]:
		for item: Variant in cls.get(section, []):
			if item is Dictionary:
				var member: Dictionary = item
				if member.has("description"):
					var key: String = "properties" if section == "members" else section
					members["%s:%s" % [key, str(member.get("name", ""))]] = str(member["description"])
	for item: Variant in cls.get("enums", []):
		if item is Dictionary:
			var enum_info: Dictionary = item
			if enum_info.has("description"):
				members["enums:%s" % str(enum_info.get("name", ""))] = str(enum_info["description"])
			for value: Variant in enum_info.get("values", []):
				if not value is Dictionary:
					continue
				var value_info: Dictionary = value
				if value_info.has("description"):
					members["constants:%s" % str(value_info.get("name", ""))] = str(value_info["description"])
	return {
		"brief": str(cls.get("brief_description", "")),
		"description": str(cls.get("description", "")),
		"members": members,
	}


func has_class(name: String) -> bool:
	return _index.has(name)


## {"brief", "description"} of a class, or {}.
func class_info(class_text_in: String) -> Dictionary:
	var entry: Variant = _index.get(class_text_in)
	if entry is Dictionary:
		var docs: Dictionary = entry
		return {"brief": docs["brief"], "description": docs["description"]}
	return {}


## The description of a member ("methods", "properties", "signals",
## "constants", "enums"), or "".
func member_text(class_text_in: String, section: String, name: String) -> String:
	var entry: Variant = _index.get(class_text_in)
	if not entry is Dictionary:
		return ""
	var docs: Dictionary = entry
	var members: Dictionary = docs["members"]
	return str(members.get("%s:%s" % [section, name], ""))


func is_builtin(class_text_in: String) -> bool:
	return _builtins.has(class_text_in)


func builtin_names() -> PackedStringArray:
	return PackedStringArray(_builtins.keys())


## The dump entry of a built-in type (Vector2, String, ...), or {}.
func builtin(class_text_in: String) -> Dictionary:
	var entry: Variant = _builtins.get(class_text_in)
	return entry if entry is Dictionary else {}
