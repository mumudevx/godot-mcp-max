@tool
extends RefCounted
## Remembers what the scene files of the open scenes held when the editor
## last loaded or saved them, so reload_project can tell which open scenes
## changed on disk since.
##
## The editor keeps such a record itself (a modification time per edited
## scene) but does not expose it, and compares only when its window gets
## focus, which a headless editor never does. Here the SHA-256 of the file
## is recorded when a scene is first seen open and whenever it is saved;
## a hash is used rather than the modification time because file times have
## whole-second resolution.

const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")

var _hashes: Dictionary[String, String] = {}


## Records every open scene that has no record yet.
func observe() -> void:
	for path: Variant in SceneAccess.open_scene_paths():
		var text: String = str(path)
		if not _hashes.has(text):
			record(text)


## Records the current file content of path.
func record(path: String) -> void:
	if path.is_empty():
		return
	_hashes[path] = FileAccess.get_sha256(path) if FileAccess.file_exists(path) else ""


## True when the file of path differs from what was recorded. A path that
## was never recorded counts as unchanged (and is recorded now).
func changed(path: String) -> bool:
	if not _hashes.has(path):
		record(path)
		return false
	var now: String = FileAccess.get_sha256(path) if FileAccess.file_exists(path) else ""
	return now != _hashes[path]


func forget(path: String) -> void:
	_hashes.erase(path)
