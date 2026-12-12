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
## Godot 4.5 on macOS often crashes during that dump ("Pure virtual function
## called" in EditorExportPlatformAppleEmbedded::_check_for_changes_poll_thread:
## generating the docs creates and at once deletes the iOS export platform,
## whose device poll thread then calls into the half-deleted object; seen on
## CI and, under load, in most runs). There the plugin dumps without
## descriptions (--dump-extension-api, which does not create those objects)
## and takes the descriptions from the editor's own help cache
## (editor_doc_cache-<major>.<minor>.res in the editor's cache folder, which
## the editor writes when it starts).
##
## Covered: engine classes (brief, description, methods, properties, signals,
## constants, enum values) and built-in types such as Vector2 (their methods,
## members, constants and enums come only from the dump). Not covered: theme
## item descriptions (not in the dump), descriptions of project scripts.

const CACHE_ROOT: String = "res://.godot/mcp_max/class_docs"
const FILE_NAME: String = "extension_api.json"
const GENERATE_TIMEOUT_MS: int = 120000
const GENERATE_ATTEMPTS: int = 2
## How long to wait for the editor's help cache (see above).
const HELP_CACHE_WAIT_MS: int = 60000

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
		if _ready and descriptions_from_help_cache():
			await _load_help_cache()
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
	# Twice at most, as a second run is cheap. A failure keeps the exit code
	# and the end of the output in failed_reason().
	for attempt: int in GENERATE_ATTEMPTS:
		_failed_reason = await _run_dump(absolute, not descriptions_from_help_cache())
		if _failed_reason.is_empty() and FileAccess.file_exists(folder.path_join(FILE_NAME)):
			return
		if _failed_reason.is_empty():
			_failed_reason = "The engine did not write %s." % folder.path_join(FILE_NAME)


## Runs the dump once into absolute. Returns "" when the process ended in
## time, else why not; a process that ended without the file is reported
## with its exit code and the end of its output.
func _run_dump(absolute: String, with_docs: bool) -> String:
	var executable: String = OS.get_executable_path()
	var flag: String = "--dump-extension-api-with-docs" if with_docs else "--dump-extension-api"
	var started: Dictionary = OS.execute_with_pipe(executable, ["--headless", "--path", absolute, flag], false)
	if started.is_empty():
		return "Could not start %s to dump the class reference." % executable
	var pid: int = started["pid"]
	var stdio: FileAccess = started["stdio"]
	var stderr: FileAccess = started["stderr"]
	var output: PackedByteArray = PackedByteArray()
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	var deadline: int = Time.get_ticks_msec() + GENERATE_TIMEOUT_MS
	while OS.is_process_running(pid):
		output.append_array(_drain(stdio))
		output.append_array(_drain(stderr))
		if Time.get_ticks_msec() > deadline:
			OS.kill(pid)
			return "Dumping the class reference took longer than %d ms." % GENERATE_TIMEOUT_MS
		await tree.create_timer(0.05, true, false, true).timeout
	output.append_array(_drain(stdio))
	output.append_array(_drain(stderr))
	stdio.close()
	stderr.close()
	if FileAccess.file_exists(absolute.path_join(FILE_NAME)):
		return ""
	var text: String = output.get_string_from_utf8().strip_edges()
	return "%s %s ended with exit code %d without writing %s. Its output ended with: %s" % [
		executable, flag, OS.get_process_exit_code(pid), FILE_NAME, text.right(600)
	]


## True where the dump with descriptions is not used (Godot before 4.6 on
## macOS, see above).
static func descriptions_from_help_cache() -> bool:
	var info: Dictionary = Engine.get_version_info()
	var major: int = info["major"]
	var minor: int = info["minor"]
	return OS.get_name() == "macOS" and major == 4 and minor < 6


## The editor's help cache file (written by the editor at startup).
static func help_cache_path() -> String:
	var info: Dictionary = Engine.get_version_info()
	return EditorInterface.get_editor_paths().get_cache_dir().path_join("editor_doc_cache-%d.%d.res" % [info["major"], info["minor"]])


## Replaces the index with the descriptions of the editor's help cache,
## waiting for the editor to write it. The built-in types keep their dump
## entries (their methods and members).
func _load_help_cache() -> void:
	var file: String = help_cache_path()
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	var deadline: int = Time.get_ticks_msec() + HELP_CACHE_WAIT_MS
	var classes: Array = []
	while true:
		if FileAccess.file_exists(file):
			var cache: Resource = ResourceLoader.load(file, "", ResourceLoader.CACHE_MODE_IGNORE)
			if cache != null:
				var value: Variant = cache.get_meta("classes", [])
				if value is Array:
					classes = value
			if not classes.is_empty():
				break
		if Time.get_ticks_msec() > deadline:
			_ready = false
			_failed_reason = "The editor's help cache %s was not there within %d ms (on Godot 4.5 on macOS the descriptions come from it)." % [file, HELP_CACHE_WAIT_MS]
			return
		await tree.create_timer(0.25, true, false, true).timeout
	for entry: Variant in classes:
		if entry is Dictionary:
			var cls: Dictionary = entry
			var name: String = str(cls.get("name", ""))
			var docs: Dictionary = _class_docs_from_help(cls)
			_index[name] = docs
			if _builtins.has(name):
				var builtin_entry: Dictionary = _builtins[name]
				_describe_builtin(builtin_entry, docs)


## Writes the descriptions into a built-in type's dump entry, where the dump
## with descriptions has them (the class reference reads them from there).
static func _describe_builtin(entry: Dictionary, docs: Dictionary) -> void:
	var members: Dictionary = docs["members"]
	entry["brief_description"] = docs["brief"]
	entry["description"] = docs["description"]
	for pair: Array in [["methods", "methods"], ["members", "properties"], ["constants", "constants"]]:
		for item: Variant in entry.get(pair[0], []):
			if item is Dictionary:
				var member: Dictionary = item
				var key: String = "%s:%s" % [pair[1], str(member.get("name", ""))]
				if members.has(key):
					member["description"] = members[key]
	for item: Variant in entry.get("enums", []):
		if not item is Dictionary:
			continue
		var enum_info: Dictionary = item
		var enum_key: String = "enums:%s" % str(enum_info.get("name", ""))
		if members.has(enum_key):
			enum_info["description"] = members[enum_key]
		for value: Variant in enum_info.get("values", []):
			if value is Dictionary:
				var value_info: Dictionary = value
				var value_key: String = "constants:%s" % str(value_info.get("name", ""))
				if members.has(value_key):
					value_info["description"] = members[value_key]


## Like _class_docs, from a class of the help cache (DocData::ClassDoc as a
## Dictionary), with the descriptions cleaned as the dump cleans them.
static func _class_docs_from_help(cls: Dictionary) -> Dictionary:
	var members: Dictionary = {}
	for section: String in ["methods", "properties", "signals", "constants"]:
		for item: Variant in cls.get(section, []):
			if item is Dictionary:
				var member: Dictionary = item
				var text: String = _clean(str(member.get("description", "")))
				if not text.is_empty():
					members["%s:%s" % [section, str(member.get("name", ""))]] = text
	var enums: Variant = cls.get("enums", {})
	if enums is Dictionary:
		var by_name: Dictionary = enums
		for enum_name: Variant in by_name:
			var enum_info: Variant = by_name[enum_name]
			if enum_info is Dictionary:
				var enum_dict: Dictionary = enum_info
				var text: String = _clean(str(enum_dict.get("description", "")))
				if not text.is_empty():
					members["enums:%s" % str(enum_name)] = text
	return {
		"brief": _clean(str(cls.get("brief_description", ""))),
		"description": _clean(str(cls.get("description", ""))),
		"members": members,
	}


static func _clean(text: String) -> String:
	return text.dedent().replace("\t", "").replace("\r", "").strip_edges()


## What a non-blocking pipe has now (at most 64 KiB per call).
static func _drain(pipe: FileAccess) -> PackedByteArray:
	if pipe == null or not pipe.is_open():
		return PackedByteArray()
	return pipe.get_buffer(65536)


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
