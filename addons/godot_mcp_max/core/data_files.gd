@tool
extends RefCounted
## Text files the playtest tools read and write: input recordings
## (stop_recording, replay_recording) and test reports (get_test_report).
##
## A file is a res:// path that check_writable() accepts, or a user:// path
## (the project's user data folder, which the editor and the game share).
## Files the tools keep by themselves go below res://.godot/mcp_max/.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")

const USER_ROOT: String = "user://"
const MAX_READ_BYTES: int = 64 * 1024 * 1024


## A user:// path made simple, or an error when it leaves user://.
static func _user_path(text: String, key: String) -> Variant:
	for part: String in text.substr(USER_ROOT.length()).split("/", false):
		if part == "..":
			return Errors.invalid_params("%s %s leaves user://." % [key, text])
	var simplified: String = text.simplify_path()
	if not simplified.begins_with(USER_ROOT) or simplified == USER_ROOT:
		return Errors.invalid_params("%s %s is not a file inside user://." % [key, text])
	for part: String in simplified.substr(USER_ROOT.length()).split("/", false):
		if part == "..":
			return Errors.invalid_params("%s %s leaves user://." % [key, text])
	return simplified


## The save path param (key) with one of extensions, as a res:// or user://
## path; "" when not given; or an error.
static func save_path_param(params: Dictionary, key: String, extensions: PackedStringArray) -> Variant:
	var raw: Variant = Params.optional_string(params, key, "")
	if raw is Errors.McpError:
		return raw
	var text: String = str(raw).strip_edges()
	if text.is_empty():
		return ""
	var path: String = ""
	if text.begins_with(USER_ROOT):
		var user: Variant = _user_path(text, key)
		if user is Errors.McpError:
			return user
		path = user
	else:
		var checked: Variant = Paths.check_writable(text)
		if checked is Errors.McpError:
			return checked
		path = checked
		if Paths.dir_exists(path):
			return Errors.invalid_params("%s %s is a folder." % [key, path], "Name a file.")
	if not extensions.has(path.get_extension().to_lower()):
		return Errors.invalid_params("%s must end in .%s; got %s." % [key, " or .".join(extensions), path])
	return path


## A file to read: res:// (also below .godot/) or user://. Returns the
## normalised path or an error.
static func read_path(text: String, key: String) -> Variant:
	var path: String = ""
	if text.strip_edges().begins_with(USER_ROOT):
		var user: Variant = _user_path(text.strip_edges(), key)
		if user is Errors.McpError:
			return user
		path = user
	else:
		var normalized: Variant = Paths.normalize(text)
		if normalized is Errors.McpError:
			return normalized
		path = normalized
	if not FileAccess.file_exists(path):
		return Errors.not_found("%s %s does not exist." % [key, path])
	return path


## Writes text to path (creating its folder). Returns null or an error. A
## coroutine: a project file is announced to the editor's file system.
static func write_text(path: String, text: String) -> Errors.McpError:
	var folder: String = ProjectSettings.globalize_path(path.get_base_dir())
	var made: Error = DirAccess.make_dir_recursive_absolute(folder)
	if made != OK:
		return Errors.internal("Could not create %s: %s." % [path.get_base_dir(), error_string(made)])
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return Errors.internal("Could not write %s: %s." % [path, error_string(FileAccess.get_open_error())])
	file.store_string(text)
	file.close()
	if path.begins_with(Paths.ROOT) and not Paths.is_inside(path, Paths.PROJECT_DATA_DIR):
		await EditorFiles.file_written(path)
	return null


## The text of a file, or an error.
static func read_text(path: String) -> Variant:
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if file == null:
		return Errors.internal("Could not read %s: %s." % [path, error_string(FileAccess.get_open_error())])
	if file.get_length() > MAX_READ_BYTES:
		return Errors.invalid_params("%s is larger than %d MB." % [path, MAX_READ_BYTES >> 20])
	return file.get_as_text()


## Removes all but the newest keep files of dir (by name, which starts with a
## time stamp).
static func prune_files(dir: String, keep: int) -> void:
	var absolute: String = ProjectSettings.globalize_path(dir)
	if not DirAccess.dir_exists_absolute(absolute):
		return
	var names: Array = Array(DirAccess.get_files_at(absolute))
	names.sort_custom(func(a: String, b: String) -> bool: return a.naturalnocasecmp_to(b) < 0)
	for i: int in maxi(0, names.size() - keep):
		DirAccess.remove_absolute(absolute.path_join(str(names[i])))
