@tool
extends RefCounted
## Script files on disk: which paths the script tools accept, reading,
## atomic writing, per-file locks, and keeping the editor's copy of a script
## in step after a write.
##
## A write goes to a hidden temp file in the same folder and is renamed over
## the target, so a reader never sees half a file. The file is read back and
## compared before a tool reports success. Calls that write the same file
## take its lock first, so two calls never interleave.
##
## After a write the editor learns about the file (EditorFileSystem, UID,
## class_name registry), and a script resource the editor has loaded gets
## the new source and is reloaded, the way the script editor reloads a script
## changed on disk. A script open in the script editor is handled by
## core/script_tabs.gd.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")
const ScriptText := preload("res://addons/godot_mcp_max/core/script_text.gd")

const SCRIPT_EXTENSION: String = "gd"
## How long to wait for a new class_name to appear in the global class list
## (a time, not frames: on a loaded machine the editor's scan takes longer
## while its frames stay short).
const CLASS_WAIT_MS: int = 10000

static var _locked: Dictionary[String, bool] = {}


## Checks that input names a GDScript file. Returns the normalised res:// path
## or invalid_params with a hint for C#, shaders and scenes. With writable,
## the write policy of core/paths.gd applies too.
static func script_path(input: String, writable: bool, key: String = "path") -> Variant:
	var normalized: Variant = Paths.check_writable(input) if writable else Paths.normalize(input)
	if normalized is Errors.McpError:
		return normalized
	var path: String = normalized
	var extension: String = path.get_extension().to_lower()
	match extension:
		SCRIPT_EXTENSION:
			return path
		"cs":
			return Errors.invalid_params(
				"%s is a C# script; C# is not supported yet." % path,
				"Only GDScript (.gd) files are supported by the script tools for now."
			)
		"gdshader", "gdshaderinc", "shader":
			return Errors.invalid_params(
				"%s is a shader, not a script." % path,
				"Use read_shader, create_shader and edit_shader for shaders; the script tools handle .gd files only."
			)
		"tscn", "scn", "escn":
			return Errors.invalid_params(
				"%s is a scene, not a script." % path,
				"Use get_scene_file_content to read a scene and the scene and node tools to change it; %s must name a .gd file." % key
			)
		"":
			return Errors.invalid_params(
				"%s has no file extension; %s must name a .gd file." % [path, key],
				"Add the .gd extension, for example %s.gd." % path
			)
	return Errors.invalid_params(
		"%s is not a GDScript file (.%s); %s must name a .gd file." % [path, extension, key],
		"The script tools handle .gd files only."
	)


## Reads an existing script (or another text file the text tools handle;
## what names it in a not_found error). Returns {"path", "bytes", "text", "bom",
## "revision"} or an error (not_found with suggestions, invalid_params for a
## file that is not UTF-8).
static func read(path: String, what: String = "script") -> Variant:
	if not Paths.file_exists(path):
		return Paths.not_found(path, what)
	var bytes: PackedByteArray = FileAccess.get_file_as_bytes(path)
	if bytes.is_empty() and FileAccess.get_open_error() != OK:
		return Errors.internal("Could not read %s: %s." % [path, error_string(FileAccess.get_open_error())])
	var decoded: Variant = ScriptText.decode(bytes, path)
	if decoded is Errors.McpError:
		return decoded
	var info: Dictionary = decoded
	info["path"] = path
	info["bytes"] = bytes
	info["revision"] = ScriptText.revision(bytes)
	return info


## Writes bytes to path through a temp file and a rename, creating parent
## folders, then reads the file back. Returns null or an internal error;
## after an error the target is unchanged.
static func write_atomic(path: String, bytes: PackedByteArray) -> Errors.McpError:
	var dir: String = path.get_base_dir()
	var dir_error: Error = DirAccess.make_dir_recursive_absolute(dir)
	if dir_error != OK:
		return Errors.internal("Could not create the folder %s: %s." % [dir, error_string(dir_error)])
	var tmp: String = Paths.join(dir, ".%s.%d.mcp_max_tmp" % [path.get_file(), OS.get_process_id()])
	var file: FileAccess = FileAccess.open(tmp, FileAccess.WRITE)
	if file == null:
		return Errors.internal("Could not write %s: %s." % [tmp, error_string(FileAccess.get_open_error())], "Check that the folder is writable.")
	file.store_buffer(bytes)
	var store_error: Error = file.get_error()
	file.close()
	if store_error != OK:
		DirAccess.remove_absolute(tmp)
		return Errors.internal("Could not write %s: %s." % [tmp, error_string(store_error)])
	var rename_error: Error = DirAccess.rename_absolute(tmp, path)
	if rename_error != OK:
		DirAccess.remove_absolute(tmp)
		return Errors.internal("Could not move the new content into %s: %s." % [path, error_string(rename_error)])
	if FileAccess.get_file_as_bytes(path) != bytes:
		return Errors.internal(
			"%s does not contain the written bytes after the write." % path,
			"Another program may be writing the same file; read it again with read_script."
		)
	return null


## Waits until no other call holds the lock of path, then takes it. Every
## lock() must be paired with unlock().
static func lock(path: String) -> void:
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	while _locked.has(path):
		await tree.process_frame
	_locked[path] = true


static func unlock(path: String) -> void:
	_locked.erase(path)


## Tells the editor about a written script and refreshes a loaded copy of it:
## its source_code becomes text (the script editor opens tabs from it), and
## it is recompiled when recompile is true. Returns {"resource_reloaded":
## bool}.
static func after_write(path: String, text: String, recompile: bool) -> Dictionary:
	await EditorFiles.file_written(path)
	var reloaded: bool = false
	for script: Script in _loaded_copies(path):
		if script.source_code != text:
			script.source_code = text
			if recompile:
				script.reload(true)
				reloaded = true
	return {"resource_reloaded": reloaded}


## The loaded script resources of path: the one in the resource cache and
## the ones the script editor's tabs edit. These are usually one object, but
## the cache does not always list it: on a loaded machine with Godot 4.7.2,
## the script of an open tab was missing from the resource cache
## (has_cached false) while ResourceLoader.load still returned it through
## GDScript's own cache, so its tab reopened with the old text. A script that
## is in neither is not loaded, and is left alone (loading broken text would
## log its errors).
static func _loaded_copies(path: String) -> Array[Script]:
	var out: Array[Script] = []
	if ResourceLoader.has_cached(path):
		var cached: Script = ResourceLoader.load(path) as Script
		if cached != null:
			out.append(cached)
	var se: ScriptEditor = EditorInterface.get_script_editor()
	if se != null:
		for open: Script in se.get_open_scripts():
			if open != null and open.resource_path == path and not out.has(open):
				out.append(open)
	return out


## Waits until a class_name declared in a written script is in the global
## class list, so add_node and other scripts can use it. Returns true when it
## is registered.
static func wait_for_class(class_text: String, path: String) -> bool:
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	var deadline: int = Time.get_ticks_msec() + CLASS_WAIT_MS
	while Time.get_ticks_msec() < deadline:
		if _class_registered(class_text, path):
			return true
		await tree.process_frame
	return _class_registered(class_text, path)


static func _class_registered(class_text: String, path: String) -> bool:
	for entry: Dictionary in ProjectSettings.get_global_class_list():
		if str(entry.get("class", "")) == class_text and str(entry.get("path", "")) == path:
			return true
	return false


## The UID of a file as text ("uid://..."), or null when it has none.
static func uid_text(path: String) -> Variant:
	var uid: int = ResourceLoader.get_resource_uid(path)
	if uid == ResourceUID.INVALID_ID:
		return null
	return ResourceUID.id_to_text(uid)


# --- header parsing ----------------------------------------------------------


## The declarations at the top of a script, read from its text without
## loading it: {"class_name"?, "extends", "tool"}. extends is the base class
## name or the quoted base script path without quotes; "RefCounted" (the
## default base) when the script has no extends line.
static func header(text: String) -> Dictionary:
	var out: Dictionary = {"tool": false}
	var annotation_re: RegEx = RegEx.create_from_string("^@([A-Za-z_][A-Za-z0-9_]*)\\s*(\\([^)]*\\))?\\s*")
	var class_re: RegEx = RegEx.create_from_string("^class_name\\s+([A-Za-z_][A-Za-z0-9_]*)\\s*(.*)$")
	var extends_re: RegEx = RegEx.create_from_string("^extends\\s+(\"[^\"]*\"|'[^']*'|[A-Za-z_][A-Za-z0-9_.]*)")
	for raw: String in text.split("\n"):
		if raw.begins_with(" ") or raw.begins_with("\t"):
			continue
		var rest: String = raw.strip_edges()
		if rest.is_empty() or rest.begins_with("#"):
			continue
		var annotation: RegExMatch = annotation_re.search(rest)
		while annotation != null:
			if annotation.get_string(1) == "tool":
				out["tool"] = true
			rest = rest.substr(annotation.get_end())
			annotation = annotation_re.search(rest)
		if rest.is_empty() or rest.begins_with("#"):
			continue
		var class_match: RegExMatch = class_re.search(rest)
		if class_match != null:
			out["class_name"] = class_match.get_string(1)
			rest = class_match.get_string(2).strip_edges()
			if rest.is_empty() or rest.begins_with("#"):
				continue
		var extends_match: RegExMatch = extends_re.search(rest)
		if extends_match != null:
			var base: String = extends_match.get_string(1)
			if base.begins_with("\"") or base.begins_with("'"):
				base = base.substr(1, base.length() - 2)
			out["extends"] = base
			continue
		# The first statement that is no declaration ends the header.
		break
	if not out.has("extends"):
		out["extends"] = "RefCounted"
	return out
