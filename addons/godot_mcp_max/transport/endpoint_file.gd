@tool
extends RefCounted
## Writes and removes <project>/.godot/mcp_max/endpoint.json.
##
## The MCP server reads this file to learn the port and token of the running
## editor. It is written atomically: first to a temp file, then renamed.
## It holds the session token, so on Unix the folder is made private (0700)
## before anything is written into it, and the file is made owner-only
## (0600) before it is renamed into place. Godot writes files through a
## temporary file of its own and only creates the target on close, so the
## permissions cannot be set any earlier; the private folder covers that
## window.

const JsonSafe := preload("res://addons/godot_mcp_max/core/json_safe.gd")

const DIR_PATH: String = "res://.godot/mcp_max"
const FILE_NAME: String = "endpoint.json"

const DIR_MODE: int = FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER | FileAccess.UNIX_EXECUTE_OWNER
const FILE_MODE: int = FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER

var _written_token: String = ""


static func file_path() -> String:
	return ProjectSettings.globalize_path(DIR_PATH).path_join(FILE_NAME)


## Writes the endpoint file. Returns OK or the failing error code.
func write(data: Dictionary) -> Error:
	var dir_abs: String = ProjectSettings.globalize_path(DIR_PATH)
	var err: Error = DirAccess.make_dir_recursive_absolute(dir_abs)
	if err != OK:
		push_error("[godot-mcp-max] Cannot create %s: %s" % [dir_abs, error_string(err)])
		return err
	var unix: bool = _is_unix()
	if unix:
		err = FileAccess.set_unix_permissions(dir_abs, DIR_MODE)
		if err != OK:
			push_warning("[godot-mcp-max] Cannot restrict the permissions of %s: %s" % [dir_abs, error_string(err)])
	var final_path: String = dir_abs.path_join(FILE_NAME)
	var tmp_path: String = "%s.%d.tmp" % [final_path, OS.get_process_id()]
	var file: FileAccess = FileAccess.open(tmp_path, FileAccess.WRITE)
	if file == null:
		err = FileAccess.get_open_error()
		push_error("[godot-mcp-max] Cannot write %s: %s" % [tmp_path, error_string(err)])
		return err
	file.store_string(JsonSafe.encode(data))
	file.close()
	if unix:
		err = FileAccess.set_unix_permissions(tmp_path, FILE_MODE)
		if err != OK:
			DirAccess.remove_absolute(tmp_path)
			push_error("[godot-mcp-max] Cannot make %s private: %s" % [tmp_path, error_string(err)])
			return err
	err = DirAccess.rename_absolute(tmp_path, final_path)
	if err != OK:
		DirAccess.remove_absolute(tmp_path)
		push_error("[godot-mcp-max] Cannot move %s into place: %s" % [final_path, error_string(err)])
		return err
	_written_token = str(data.get("token", ""))
	return OK


## Removes the endpoint file, but only if it is still the one this editor
## wrote. Another editor on the same project may have replaced it.
func remove() -> void:
	if _written_token.is_empty():
		return
	var path: String = file_path()
	if FileAccess.file_exists(path):
		var current: Dictionary = JsonSafe.decode(FileAccess.get_file_as_string(path))
		var value: Variant = current.get("value")
		if current.get("ok", false) and value is Dictionary:
			var on_disk: Dictionary = value
			if str(on_disk.get("token", "")) == _written_token:
				DirAccess.remove_absolute(path)
	_written_token = ""


static func _is_unix() -> bool:
	return OS.get_name() != "Windows"
