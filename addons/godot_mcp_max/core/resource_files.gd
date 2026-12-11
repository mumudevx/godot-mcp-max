@tool
extends RefCounted
## Resource files in the editor: which files the resource tools accept, the
## saver used inside undo steps, the files that depend on a resource, and
## whether the editor's loaded copy differs from the file.
##
## A resource saved in its own file is loaded once and shared: every open
## scene that uses it holds the same object, so a change to that object is
## seen everywhere at once. Edits of such a resource are steps of the
## editor's global history (EditorUndoRedoManager files them there because
## the resource is not built into a scene), not of a scene's history.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")

const SCENE_EXTENSIONS: PackedStringArray = ["tscn", "scn", "escn"]
const SCRIPT_EXTENSIONS: PackedStringArray = ["gd", "cs"]
const SHADER_EXTENSIONS: PackedStringArray = ["gdshader", "gdshaderinc"]
## Files whose dependencies used_by() reads.
const DEPENDENT_EXTENSIONS: PackedStringArray = ["tscn", "scn", "tres", "res", "material", "gdshader", "gdshaderinc"]
const MAX_USED_BY: int = 50
## How deep the comparison and the usage search go into nested resources.
const MAX_NESTING: int = 8


## Saves a resource to its file inside an undo step: the step calls save()
## after its do operations and again after its undo operations, so the file
## follows the editor's copy both ways. The UndoRedo keeps the saver alive.
class Saver:
	extends RefCounted

	var last_error: Error = OK

	func save(resource: Resource, path: String) -> void:
		last_error = ResourceSaver.save(resource, path)
		var efs: EditorFileSystem = EditorInterface.get_resource_filesystem()
		if efs != null:
			efs.update_file(path)


## Checks that input names an existing file the resource tools can load.
## Returns the res:// path or an error naming the right tool for scenes,
## scripts and (with shaders false) shaders.
static func existing_path(input: String, shaders: bool = true) -> Variant:
	var normalized: Variant = Paths.normalize(input)
	if normalized is Errors.McpError:
		return normalized
	var path: String = normalized
	if Paths.dir_exists(path):
		return Errors.invalid_params("%s is a folder; path must name a resource file." % path)
	var refused: Errors.McpError = refuse_kind(path, shaders)
	if refused != null:
		return refused
	if not Paths.file_exists(path):
		return Paths.not_found(path, "resource file")
	if not ResourceLoader.exists(path):
		return Errors.invalid_params(
			"%s is not a resource Godot can load (no loader or importer handles .%s files)." % [path, path.get_extension()],
			"Read plain files with search_in_files or get_filesystem_tree."
		)
	return path


## invalid_params for file kinds other tools handle, or null.
static func refuse_kind(path: String, shaders: bool) -> Errors.McpError:
	var extension: String = path.get_extension().to_lower()
	if SCENE_EXTENSIONS.has(extension):
		return Errors.invalid_params(
			"%s is a scene; the resource tools do not handle scenes." % path,
			"Use get_scene_tree or get_scene_file_content to read it, and the scene and node tools to change it."
		)
	if SCRIPT_EXTENSIONS.has(extension):
		return Errors.invalid_params("%s is a script." % path, "Use read_script and edit_script for scripts.")
	if not shaders and SHADER_EXTENSIONS.has(extension):
		return Errors.invalid_params("%s is a shader." % path, "Use edit_shader to change a shader's code.")
	return null


## True when the file is an imported asset (it has a .import file next to it).
static func is_imported(path: String) -> bool:
	return FileAccess.file_exists(path + ".import")


## The UID of a file as text, or null.
static func uid_text(path: String) -> Variant:
	var uid: int = ResourceLoader.get_resource_uid(path)
	if uid == ResourceUID.INVALID_ID:
		return null
	return ResourceUID.id_to_text(uid)


## The file a resource is saved in when it is not built into the scene of
## root ("" when it is built in, or new).
static func own_file(resource: Resource, root: Node) -> String:
	var file: String = resource.resource_path.get_slice("::", 0)
	if file.is_empty() or (root != null and file == root.scene_file_path):
		return ""
	return file


## Checks that a resource saved in file (what names it in messages, for
## example "material") can be changed and saved there. Returns the resource
## to save (the file's own resource) or an error for resources built into
## another scene and for parts of imported assets.
static func file_owner(resource: Resource, file: String, what: String, override_hint: String) -> Variant:
	if not resource.resource_path.contains("::"):
		return resource
	var extension: String = file.get_extension().to_lower()
	if SCENE_EXTENSIONS.has(extension):
		return Errors.invalid_params(
			"The %s is built into the scene %s; change it there." % [what, file],
			"Open %s and address the %s through its node." % [file, what],
			{"resource": file}
		)
	if is_imported(file):
		return Errors.invalid_params(
			"The %s is part of the imported asset %s; its changes would be lost on the next import." % [what, file],
			"Extract the %s to its own file in the asset's import settings, or %s." % [what, override_hint],
			{"resource": file}
		)
	var owner: Resource = ResourceLoader.load(file)
	if owner == null:
		return Errors.internal("Could not load %s, the file the %s is saved in." % [file, what])
	return owner


## True when a resource is built into the file at file (or into nothing yet).
static func built_into_file(resource: Resource, file: String) -> bool:
	var path: String = resource.resource_path
	return path.is_empty() or (path.contains("::") and path.get_slice("::", 0) == file)


## Files of the project that depend on path (scenes, resources, shaders), up
## to MAX_USED_BY, sorted. Errors that reading broken files logs are kept out
## of the log.
static func used_by(path: String, log_buffer: LogBuffer) -> Array:
	var out: Array = []
	var efs: EditorFileSystem = EditorInterface.get_resource_filesystem()
	if efs == null or efs.get_filesystem() == null:
		return out
	var files: PackedStringArray = PackedStringArray()
	_collect(efs.get_filesystem(), files)
	var uid: Variant = uid_text(path)
	if log_buffer != null:
		log_buffer.begin_capture()
	for file: String in files:
		if file == path or Paths.is_inside(file, Paths.PLUGIN_DIR):
			continue
		for dependency: String in ResourceLoader.get_dependencies(file):
			var dependency_path: String = SceneAccess.dependency_path(dependency)
			if dependency_path == path or (uid != null and dependency.contains(str(uid))):
				out.append(file)
				break
		if out.size() >= MAX_USED_BY:
			break
	if log_buffer != null:
		log_buffer.end_capture()
	out.sort()
	return out


static func _collect(dir: EditorFileSystemDirectory, out: PackedStringArray) -> void:
	for i: int in dir.get_file_count():
		var file: String = dir.get_file_path(i)
		if DEPENDENT_EXTENSIONS.has(file.get_extension().to_lower()):
			out.append(file)
	for i: int in dir.get_subdir_count():
		_collect(dir.get_subdir(i), out)


## Paths of the open scenes that use resource (the object itself, through
## their nodes' properties and the resources built into them).
static func open_scenes_using(resource: Resource) -> Array:
	var out: Array = []
	for tab: Dictionary in SceneAccess.tabs():
		var root: Node = tab["root"]
		if _node_uses(root, root, resource):
			var path: String = tab["path"]
			out.append(path if not path.is_empty() else str(root.name))
	return out


static func _node_uses(root: Node, node: Node, resource: Resource) -> bool:
	var seen: Dictionary[int, bool] = {}
	if _object_uses(node, resource, 0, seen):
		return true
	for child: Node in node.get_children():
		if child.owner == null and child != root:
			continue
		if _node_uses(root, child, resource):
			return true
	return false


static func _object_uses(object: Object, resource: Resource, depth: int, seen: Dictionary[int, bool]) -> bool:
	if depth > MAX_NESTING:
		return false
	for info: Dictionary in object.get_property_list():
		var usage: int = info["usage"]
		if (usage & PROPERTY_USAGE_STORAGE) == 0:
			continue
		var type: int = info["type"]
		if type != TYPE_OBJECT and type != TYPE_ARRAY and type != TYPE_DICTIONARY:
			continue
		var value: Variant = object.get(str(info["name"]))
		if _value_uses(value, resource, depth, seen):
			return true
	return false


static func _value_uses(value: Variant, resource: Resource, depth: int, seen: Dictionary[int, bool]) -> bool:
	if value is Resource:
		var held: Resource = value
		if held == resource:
			return true
		if seen.has(held.get_instance_id()) or held is Script:
			return false
		seen[held.get_instance_id()] = true
		return _object_uses(held, resource, depth + 1, seen)
	if value is Array:
		var list: Array = value
		for item: Variant in list:
			if _value_uses(item, resource, depth, seen):
				return true
	elif value is Dictionary:
		var dict: Dictionary = value
		for item: Variant in dict.values():
			if _value_uses(item, resource, depth, seen):
				return true
	return false


## True when the editor's loaded copy of the resource at path differs from
## the file: compared property by property, built-in sub-resources included.
## False for resources the editor has not loaded and for imported assets.
static func has_unsaved_changes(path: String) -> bool:
	if is_imported(path) or not ResourceLoader.has_cached(path):
		return false
	var loaded: Resource = ResourceLoader.load(path)
	var on_disk: Resource = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	if loaded == null or on_disk == null:
		return false
	return snapshot(loaded, path, 0) != snapshot(on_disk, path, 0)


## The stored state of a resource as plain data: stored properties encoded,
## built-in sub-resources expanded, other resources by path.
static func snapshot(resource: Resource, file: String, depth: int) -> Dictionary:
	var out: Dictionary = {"$class": resource.get_class()}
	for info: Dictionary in resource.get_property_list():
		var usage: int = info["usage"]
		if (usage & PROPERTY_USAGE_STORAGE) == 0:
			continue
		var name: String = str(info["name"])
		if name == "resource_scene_unique_id" or name == "resource_path":
			continue
		out[name] = _snapshot_value(resource.get(name), file, depth)
	return out


static func _snapshot_value(value: Variant, file: String, depth: int) -> Variant:
	if value is Resource:
		var held: Resource = value
		if built_into_file(held, file) and depth < MAX_NESTING:
			return snapshot(held, file, depth + 1)
		return {"$resource": held.resource_path}
	if value is Array:
		var list: Array = value
		var items: Array = []
		for item: Variant in list:
			items.append(_snapshot_value(item, file, depth))
		return items
	return VariantCodec.encode(value)
