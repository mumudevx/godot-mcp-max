@tool
extends RefCounted
## Access to the editor's file system index (EditorFileSystem).
##
## Right after the editor starts, EditorFileSystem is still scanning and its
## index is empty: every file reports an empty type and UIDs may be unknown.
## Tools that report types or UIDs first wait for the scan to finish.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")

## How long a request waits for a running scan before giving up.
const SCAN_WAIT_SECONDS: float = 20.0


static func filesystem() -> EditorFileSystem:
	return EditorInterface.get_resource_filesystem()


## Waits until the editor is not scanning. Returns null when the index is
## ready, or an editor_busy error after SCAN_WAIT_SECONDS.
static func wait_until_ready() -> Errors.McpError:
	var efs: EditorFileSystem = filesystem()
	if efs == null:
		return Errors.internal("The editor file system is not available.")
	if not efs.is_scanning():
		return null
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	var deadline: int = Time.get_ticks_msec() + int(SCAN_WAIT_SECONDS * 1000.0)
	while efs.is_scanning():
		if Time.get_ticks_msec() > deadline:
			return Errors.make(
				Errors.EDITOR_BUSY,
				"The editor is still scanning the project files (%d%%)." % int(efs.get_scanning_progress() * 100.0),
				"Try again in a moment; large projects take a while to scan after the editor starts."
			)
		await tree.process_frame
	return null


## The resource type the editor recorded for a file (for example
## "PackedScene", "GDScript", "CompressedTexture2D", "TextFile"), or "" when
## the editor does not track the file.
static func file_type(res_path: String) -> String:
	var efs: EditorFileSystem = filesystem()
	if efs == null:
		return ""
	return efs.get_file_type(res_path)


## True when type is the wanted type or a class that inherits it.
static func type_matches(type: String, wanted: String) -> bool:
	if type.is_empty():
		return false
	if type == wanted:
		return true
	return ClassDB.class_exists(type) and ClassDB.class_exists(wanted) and ClassDB.is_parent_class(type, wanted)
