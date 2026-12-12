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
## How many scans file_written() asks for until the index has a new folder.
const NEW_FOLDER_SCANS: int = 3

## Set once the editor's first scan has ended (wait_for_startup).
static var _started: bool = false


static func filesystem() -> EditorFileSystem:
	return EditorInterface.get_resource_filesystem()


## True while the editor scans or imports. EditorFileSystem.is_importing()
## came with Godot 4.7; before it an import runs inside the scan, so
## is_scanning() alone is the best this version can tell.
static func is_busy(efs: EditorFileSystem) -> bool:
	if efs.is_scanning():
		return true
	if efs.has_method("is_importing"):
		return efs.call("is_importing") == true
	return false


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


## Waits until the editor has finished starting: its first file system scan
## is done, and with it the restore of the scenes of the last session (the
## editor opens them, or the main scene, in the frame the first scan ends,
## and makes one of them current). A scene opened before that is pushed
## aside by the restore (seen on Godot 4.7.2 when the first scan is slow), so
## every tool that opens or targets a scene waits here first. Returns null,
## or editor_busy after SCAN_WAIT_SECONDS.
static func wait_for_startup() -> Errors.McpError:
	if _started:
		return null
	var busy: Errors.McpError = await wait_until_ready()
	if busy != null:
		return busy
	# The restore runs in the handler of the scan's last signal; one more
	# frame lets deferred calls it made run too.
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	await tree.process_frame
	_started = true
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


## Tells the editor about a file a tool wrote or deleted: updates the
## EditorFileSystem entry and keeps ResourceUID in step. For a new file
## EditorFileSystem.update_file() alone does not register the UID written in
## the file (verified on Godot 4.7.2), so uid:// lookups (uid_to_project_path,
## autoloads stored as UIDs) would fail until the next full scan. A coroutine:
## a file in a new folder waits for a scan.
static func file_written(res_path: String) -> void:
	var efs: EditorFileSystem = filesystem()
	if efs != null:
		if efs.get_filesystem_path(res_path.get_base_dir()) == null:
			# update_file() ignores files in folders the index does not know
			# yet; a scan adds the new folders and the file in them. No
			# update_file() after it: the end of a scan updates the script
			# classes and their documentation in steps that run the main loop,
			# and update_file() from a coroutine resumed in such a step starts
			# the same task again, which the engine logs as "Task
			# 'update_scripts_classes' already exists" (seen in a windowed
			# editor on Godot 4.7.2).
			# scan() does nothing while another scan runs, and a scan that
			# started before the folder was written may miss it (a shader
			# created in a new folder had no UID, seen once on Linux with
			# Godot 4.5). So scan again until the index has the folder.
			var dir: String = res_path.get_base_dir()
			for attempt: int in NEW_FOLDER_SCANS:
				efs.scan()
				await wait_until_ready()
				if efs.get_filesystem_path(dir) != null:
					break
			if efs.get_filesystem_path(dir) != null and efs.get_file_type(res_path).is_empty():
				# The folder is known but the file not (written while the
				# scan ran); leave the scan's last step first (see above).
				var tree: SceneTree = Engine.get_main_loop() as SceneTree
				await tree.process_frame
				efs.update_file(res_path)
		else:
			efs.update_file(res_path)
	var uid: int = ResourceLoader.get_resource_uid(res_path)
	if uid == ResourceUID.INVALID_ID:
		return
	if ResourceUID.has_id(uid):
		ResourceUID.set_id(uid, res_path)
	else:
		ResourceUID.add_id(uid, res_path)


## The UID of a file before it is deleted, to pass to file_deleted().
static func uid_of(res_path: String) -> int:
	return ResourceLoader.get_resource_uid(res_path)


static func file_deleted(res_path: String, uid: int) -> void:
	var efs: EditorFileSystem = filesystem()
	if efs != null:
		efs.update_file(res_path)
	if uid != ResourceUID.INVALID_ID and ResourceUID.has_id(uid) and ResourceUID.get_id_path(uid) == res_path:
		ResourceUID.remove_id(uid)
