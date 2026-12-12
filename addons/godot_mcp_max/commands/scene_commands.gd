@tool
extends RefCounted
## Scene file and editing tools: create_scene, open_scene, delete_scene,
## save_scene, add_scene_instance.
##
## Dialogs (verified on Godot 4.7.2, headless editor): opening a scene with a
## missing dependency shows DependencyErrorDialog and a broken file an
## AcceptDialog, and the scene is not opened; saving a never-saved scene
## opens a file dialog. These tools check for those conditions first and
## return an error instead, and close any dialog that still appears during a
## call (reported as editor_busy). Saving over an existing file, closing a
## scene with unsaved changes and save_scene_as() raise no dialog.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const Undo := preload("res://addons/godot_mcp_max/core/undo.gd")
const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const ProjectCommands := preload("res://addons/godot_mcp_max/commands/project_commands.gd")

const MAX_CLASS_SUGGESTIONS: int = 5
const SAVE_AS_EXTENSIONS: PackedStringArray = ["tscn", "scn"]
## Files whose dependencies delete_scene reads to find scenes' dependents.
const DEPENDENT_EXTENSIONS: PackedStringArray = ["tscn", "scn", "escn", "tres", "res", "gd"]
const TEXT_DEPENDENT_EXTENSIONS: PackedStringArray = ["tscn", "escn", "tres", "gd"]
const MAIN_SCENE_SETTING: String = "application/run/main_scene"
## Set by internal.set_trash_failure in tests: makes the trash look
## unavailable.
static var simulate_trash_failure: bool = false

var _log_buffer: LogBuffer = null


func _init(log_buffer: LogBuffer) -> void:
	_log_buffer = log_buffer


func register(router: CommandRouter) -> void:
	router.register("create_scene", create_scene)
	router.register("open_scene", open_scene)
	router.register("delete_scene", delete_scene)
	router.register("save_scene", save_scene)
	router.register("add_scene_instance", add_scene_instance)


# --- create_scene ----------------------------------------------------------


## Returns {"path", "uid", "root": {"name", "type"}, "opened", "overwritten"}.
func create_scene(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var root_type_param: Variant = Params.optional_string(params, "root_type", "")
	if root_type_param is Errors.McpError:
		return root_type_param
	var inherits_param: Variant = Params.optional_string(params, "inherits", "")
	if inherits_param is Errors.McpError:
		return inherits_param
	var root_name_param: Variant = Params.optional_string(params, "root_name", "")
	if root_name_param is Errors.McpError:
		return root_name_param
	var open_param: Variant = Params.optional_bool(params, "open", true)
	if open_param is Errors.McpError:
		return open_param
	var overwrite_param: Variant = Params.optional_bool(params, "overwrite", false)
	if overwrite_param is Errors.McpError:
		return overwrite_param
	var root_type: String = root_type_param
	var inherits: String = inherits_param
	var open: bool = open_param
	var overwrite: bool = overwrite_param

	var path_text: String = path_param
	var writable: Variant = Paths.check_writable(path_text)
	if writable is Errors.McpError:
		return writable
	var path: String = writable
	if path.get_extension().to_lower() != "tscn":
		return Errors.invalid_params(
			"create_scene writes text scenes; the path must end in .tscn, got %s." % path,
			"Use a path such as res://scenes/level.tscn."
		)
	if root_type.is_empty() == inherits.is_empty():
		return Errors.invalid_params(
			"Pass exactly one of root_type and inherits.",
			"root_type creates a new scene with a root of that class (for example \"Node2D\"); inherits creates an inherited scene from another scene file."
		)
	var root_name: String = root_name_param
	if root_name.is_empty():
		root_name = path.get_file().get_basename().to_pascal_case()
		if root_name.validate_node_name().is_empty() or root_name.validate_node_name() != root_name:
			root_name = "Root"
	elif root_name.validate_node_name() != root_name:
		return Errors.invalid_params(
			"%s is not a valid node name." % root_name,
			"Node names may not contain . : @ / \" %%; for example %s." % root_name.validate_node_name()
		)
	var exists: bool = Paths.file_exists(path)
	if exists and not overwrite:
		return Errors.already_exists(
			"%s already exists." % path,
			"Pass overwrite: true to replace it, or choose another path.",
			{"path": path}
		)
	if Paths.dir_exists(path):
		return Errors.invalid_params("%s is a folder." % path, "Name a .tscn file.")

	var root_class: String = ""
	if not root_type.is_empty():
		var problem: Errors.McpError = _check_root_class(root_type)
		if problem != null:
			return problem
		root_class = root_type
	var base_path: String = ""
	if not inherits.is_empty():
		var base: Variant = SceneAccess.existing_scene_path(inherits, "inherits")
		if base is Errors.McpError:
			return base
		base_path = base
		if base_path == path:
			return Errors.invalid_params("A scene cannot inherit from itself.", "Choose another base scene or another path.")
		var loaded: Variant = SceneAccess.load_packed_scene(base_path, _log_buffer)
		if loaded is Errors.McpError:
			return loaded
		var base_scene: PackedScene = loaded
		root_class = _state_root_type(base_scene.get_state())

	var open_root: Node = SceneAccess.find_open_root(path) if exists else null
	var dir_error: Error = DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	if dir_error != OK:
		return Errors.internal("Could not create the folder %s: %s." % [path.get_base_dir(), error_string(dir_error)])
	var write_error: Error = OK
	if base_path.is_empty():
		write_error = _write_new_scene(path, root_class, root_name)
	else:
		write_error = _write_inherited_scene(path, base_path, root_name)
	if write_error != OK:
		return Errors.internal("Could not write %s: %s." % [path, error_string(write_error)], "Check that the folder is writable.")
	await EditorFiles.file_written(path)
	if open_root != null:
		# The editor still shows the old content of a file it has open.
		EditorInterface.reload_scene_from_path(path)

	var opened: bool = false
	if open:
		var result: Variant = await SceneAccess.open(path, _log_buffer)
		if result is Errors.McpError:
			return result
		opened = true
	var uid: int = ResourceLoader.get_resource_uid(path)
	var uid_text: Variant = null
	if uid != ResourceUID.INVALID_ID:
		uid_text = ResourceUID.id_to_text(uid)
	return {
		"path": path,
		"uid": uid_text,
		"root": {"name": root_name, "type": root_class},
		"opened": opened,
		"overwritten": exists,
	}


## invalid_params with close class names when class_text cannot be a scene
## root, or null.
static func _check_root_class(class_text: String) -> Errors.McpError:
	var reason: String = ""
	if not ClassDB.class_exists(class_text):
		reason = "there is no engine class named %s" % class_text
	elif class_text != "Node" and not ClassDB.is_parent_class(class_text, "Node"):
		reason = "%s is not a Node class" % class_text
	elif not ClassDB.can_instantiate(class_text):
		reason = "%s is abstract and cannot be instanced" % class_text
	elif ClassDB.class_get_api_type(class_text) != ClassDB.API_CORE:
		reason = "%s is an editor class and does not exist in a running game" % class_text
	if reason.is_empty():
		return null
	var suggestions: Array = suggest_node_classes(class_text)
	var hint: String = "Use a class such as Node, Node2D, Node3D or Control."
	if not suggestions.is_empty():
		hint = "Did you mean %s?" % ", ".join(PackedStringArray(suggestions))
	return Errors.invalid_params(
		"root_type must be an instantiable Node class: %s." % reason,
		hint,
		{"root_type": class_text, "suggestions": suggestions}
	)


## Up to five instantiable Node classes whose names look like text.
static func suggest_node_classes(text: String) -> Array:
	var wanted: String = text.to_lower()
	var scored: Array = []
	for name: StringName in ClassDB.get_inheriters_from_class("Node"):
		var class_text: String = str(name)
		if not ClassDB.can_instantiate(class_text) or ClassDB.class_get_api_type(class_text) != ClassDB.API_CORE:
			continue
		var score: float = wanted.similarity(class_text.to_lower())
		if score > 0.0:
			scored.append([score, class_text])
	scored.append([wanted.similarity("node"), "Node"])
	scored.sort_custom(func(a: Array, b: Array) -> bool:
		var sa: float = a[0]
		var sb: float = b[0]
		if sa != sb:
			return sa > sb
		var na: String = a[1]
		var nb: String = b[1]
		return na < nb)
	var out: Array = []
	for item: Array in scored:
		if out.size() >= MAX_CLASS_SUGGESTIONS:
			break
		var score: float = item[0]
		if score > 0.0 and not out.has(item[1]):
			out.append(item[1])
	return out


## Engine class of the root of a scene, following instanced and inherited
## roots.
static func _state_root_type(state: SceneState, depth: int = 0) -> String:
	if state == null or state.get_node_count() == 0 or depth > 32:
		return ""
	var type: String = str(state.get_node_type(0))
	if not type.is_empty():
		return type
	var instance: PackedScene = state.get_node_instance(0)
	if instance != null:
		return _state_root_type(instance.get_state(), depth + 1)
	return _state_root_type(state.get_base_scene_state(), depth + 1)


static func _write_new_scene(path: String, class_text: String, root_name: String) -> Error:
	var instance: Variant = ClassDB.instantiate(class_text)
	if not instance is Node:
		return ERR_CANT_CREATE
	var node: Node = instance
	node.name = root_name
	var packed: PackedScene = PackedScene.new()
	var err: Error = packed.pack(node)
	node.free()
	if err != OK:
		return err
	return ResourceSaver.save(packed, path)


## Inherited scenes are written as text: the engine's API cannot set a
## node's inherited scene state from a script (set_scene_inherited_state is
## not exposed), so packing an instance flattens it.
static func _write_inherited_scene(path: String, base_path: String, root_name: String) -> Error:
	var existing: int = ResourceLoader.get_resource_uid(path)
	var uid: int = existing if existing != ResourceUID.INVALID_ID else ResourceUID.create_id()
	var base_uid: int = ResourceLoader.get_resource_uid(base_path)
	var base_uid_attr: String = ""
	if base_uid != ResourceUID.INVALID_ID:
		base_uid_attr = " uid=\"%s\"" % ResourceUID.id_to_text(base_uid)
	var text: String = "[gd_scene format=3 uid=\"%s\"]\n\n" % ResourceUID.id_to_text(uid)
	text += "[ext_resource type=\"PackedScene\"%s path=\"%s\" id=\"1_base\"]\n\n" % [base_uid_attr, base_path.c_escape()]
	text += "[node name=\"%s\" instance=ExtResource(\"1_base\")]\n" % root_name.c_escape()
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_string(text)
	file.close()
	return OK


# --- open_scene ------------------------------------------------------------


## Returns {"path", "root": {"name", "type"}, "already_open", "open_scenes",
## "node_count"} once the scene is the current edited scene.
func open_scene(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var path_text: String = path_param
	var checked: Variant = SceneAccess.existing_scene_path(path_text)
	if checked is Errors.McpError:
		return checked
	var path: String = checked
	var opened: Variant = await SceneAccess.open(path, _log_buffer)
	if opened is Errors.McpError:
		return opened
	var info: Dictionary = opened
	var root: Node = info["root"]
	return {
		"path": path,
		"root": {"name": str(root.name), "type": root.get_class()},
		"already_open": info["already_open"],
		"open_scenes": SceneAccess.open_scene_paths(),
		"node_count": SceneAccess.count_nodes(root, root),
	}


# --- delete_scene ----------------------------------------------------------


## Returns {"path", "deleted": true, "trashed", "was_open", "dependents"}.
func delete_scene(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var force_param: Variant = Params.optional_bool(params, "force", false)
	if force_param is Errors.McpError:
		return force_param
	var permanent_param: Variant = Params.optional_bool(params, "permanent", false)
	if permanent_param is Errors.McpError:
		return permanent_param
	var force: bool = force_param
	var permanent: bool = permanent_param
	var path_text: String = path_param
	var writable: Variant = Paths.check_writable(path_text)
	if writable is Errors.McpError:
		return writable
	var writable_path: String = writable
	var checked: Variant = SceneAccess.existing_scene_path(writable_path)
	if checked is Errors.McpError:
		return checked
	var scene_path: String = checked
	var not_ready: Errors.McpError = await EditorFiles.wait_until_ready()
	if not_ready != null:
		return not_ready

	var is_main: bool = main_scene_path() == scene_path
	var dependents: Array = find_dependents(scene_path)
	if (is_main or not dependents.is_empty()) and not force:
		var reasons: PackedStringArray = PackedStringArray()
		if is_main:
			reasons.append("it is the project's main scene")
		if not dependents.is_empty():
			reasons.append("%d file(s) depend on it: %s" % [dependents.size(), ", ".join(PackedStringArray(dependents))])
		var consequences: PackedStringArray = PackedStringArray()
		if is_main:
			consequences.append("the project will have no valid main scene")
		if not dependents.is_empty():
			consequences.append("the dependents will have a missing dependency")
		return Errors.invalid_params(
			"%s was not deleted: %s." % [scene_path, "; ".join(reasons)],
			"Pass force: true to delete it anyway; %s." % " and ".join(consequences),
			{"path": scene_path, "main_scene": is_main, "dependents": dependents}
		)
	var open_root: Node = SceneAccess.find_open_root(scene_path)
	var was_open: bool = open_root != null
	if was_open and SceneAccess.is_unsaved(open_root) and not force:
		return Errors.invalid_params(
			"%s is open in the editor with unsaved changes." % scene_path,
			"Save it with save_scene first, or pass force: true to discard the changes and delete it.",
			{"path": scene_path}
		)
	var absolute: String = ProjectSettings.globalize_path(scene_path)
	var uid: int = EditorFiles.uid_of(scene_path)
	if not permanent and simulate_trash_failure:
		return _trash_unavailable(scene_path, "the trash was made unavailable for a test")
	if was_open:
		var closed: Errors.McpError = await _close_scene(scene_path)
		if closed != null:
			return closed
	var trashed: bool = false
	if permanent:
		var err: Error = DirAccess.remove_absolute(absolute)
		if err != OK:
			return Errors.internal("Could not delete %s: %s." % [scene_path, error_string(err)], "Check that the file is writable.")
	else:
		var err: Error = OS.move_to_trash(absolute)
		if err != OK:
			return _trash_unavailable(scene_path, error_string(err))
		trashed = true
	EditorFiles.file_deleted(scene_path, uid)
	return {"path": scene_path, "deleted": true, "trashed": trashed, "was_open": was_open, "dependents": dependents}


static func _trash_unavailable(path: String, reason: String) -> Errors.McpError:
	return Errors.make(
		Errors.INTERNAL,
		"%s was not deleted: the system trash is not available (%s)." % [path, reason],
		"Pass permanent: true to delete the file without the trash.",
		{"path": path, "trash_available": false}
	)


## Closes the open scene at path. The scene that was current before stays
## current when it is another one.
func _close_scene(path: String) -> Errors.McpError:
	var previous: Node = SceneAccess.edited_root()
	var previous_path: String = previous.scene_file_path if previous != null else ""
	var opened: Variant = await SceneAccess.open(path, _log_buffer)
	if opened is Errors.McpError:
		return opened
	var dialogs_before: Array[Window] = EditorUi.visible_dialogs()
	var err: Error = await SceneAccess.close_current()
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	await tree.process_frame
	var dialogs: Array = EditorUi.close_new_dialogs(dialogs_before)
	if not dialogs.is_empty():
		return SceneAccess.dialog_error("Closing %s raised an editor dialog." % path, dialogs)
	if err != OK or SceneAccess.find_open_root(path) != null:
		return Errors.internal("The editor did not close %s (%s)." % [path, error_string(err)])
	if not previous_path.is_empty() and previous_path != path and SceneAccess.find_open_root(previous_path) != null:
		var back: Variant = await SceneAccess.open(previous_path, _log_buffer)
		if back is Errors.McpError:
			return back
	return null


## The project's main scene as a res:// path, or "".
static func main_scene_path() -> String:
	var raw: String = str(ProjectSettings.get_setting(MAIN_SCENE_SETTING, ""))
	if raw.begins_with("uid://"):
		var id: int = ResourceUID.text_to_id(raw)
		return ResourceUID.get_id_path(id) if ResourceUID.has_id(id) else ""
	return raw


## Project files that depend on the file at path: scenes, resources and
## scripts that reference it, and project.godot when an autoload uses it,
## sorted. Text files are searched for the path or the UID, which logs nothing for
## files that do not parse; binary files are asked for their dependencies.
static func find_dependents(path: String) -> Array:
	var out: Array = []
	var uid: int = ResourceLoader.get_resource_uid(path)
	var uid_text: String = ResourceUID.id_to_text(uid) if uid != ResourceUID.INVALID_ID else ""
	for file: String in Paths.collect_files(Paths.ROOT, false, false, PackedStringArray([Paths.PLUGIN_DIR])):
		var extension: String = file.get_extension().to_lower()
		if file == path or not DEPENDENT_EXTENSIONS.has(extension):
			continue
		if TEXT_DEPENDENT_EXTENSIONS.has(extension):
			var text: String = FileAccess.get_file_as_string(file)
			if _quotes(text, path) or (not uid_text.is_empty() and _quotes(text, uid_text)):
				out.append(file)
			continue
		for dep: String in ResourceLoader.get_dependencies(file):
			if SceneAccess.dependency_path(dep) == path:
				out.append(file)
				break
	for entry: Dictionary in ProjectCommands.autoloads():
		if str(entry.get("path", "")) == path:
			out.append("res://project.godot")
			break
	out.sort()
	return out


## True when text holds value as a quoted string literal.
static func _quotes(text: String, value: String) -> bool:
	return text.contains("\"%s\"" % value) or text.contains("'%s'" % value)


# --- save_scene ------------------------------------------------------------


## Returns {"path", "saved": true, "was_unsaved", "saved_as"?} plus the scene
## targeting flags.
func save_scene(params: Dictionary) -> Variant:
	var save_as_param: Variant = Params.optional_string(params, "save_as", "")
	if save_as_param is Errors.McpError:
		return save_as_param
	var overwrite_param: Variant = Params.optional_bool(params, "overwrite", false)
	if overwrite_param is Errors.McpError:
		return overwrite_param
	var save_as_text: String = save_as_param
	var overwrite: bool = overwrite_param
	var save_as: String = ""
	if not save_as_text.is_empty():
		var writable: Variant = Paths.check_writable(save_as_text)
		if writable is Errors.McpError:
			return writable
		save_as = writable
		if not SAVE_AS_EXTENSIONS.has(save_as.get_extension().to_lower()):
			return Errors.invalid_params(
				"save_as must end in .tscn or .scn; got %s." % save_as,
				"Use a path such as res://scenes/level_copy.tscn."
			)
		if Paths.dir_exists(save_as):
			return Errors.invalid_params("%s is a folder." % save_as, "Name a .tscn file.")
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var target_info: Dictionary = target
	var root: Node = target_info["root"]
	var current_path: String = root.scene_file_path
	var destination: String = current_path
	var exists_before: bool = false
	if not save_as.is_empty():
		destination = save_as
		exists_before = Paths.file_exists(save_as)
		if save_as != current_path:
			var other: Node = SceneAccess.find_open_root(save_as)
			if other != null:
				return Errors.invalid_params(
					"%s is open in another editor tab." % save_as,
					"Choose another path; saving over a scene that is open would leave two tabs for one file."
				)
			if exists_before and not overwrite:
				return Errors.already_exists(
					"%s already exists." % save_as,
					"Pass overwrite: true to replace it, or choose another path.",
					{"path": save_as}
				)
	elif current_path.is_empty():
		return Errors.invalid_params(
			"The scene has never been saved, so it has no path.",
			"Pass save_as: \"res://scenes/name.tscn\" to choose where to save it."
		)
	var was_unsaved: bool = SceneAccess.is_unsaved(root)
	var saved: Variant = await save_current(destination)
	if saved is Errors.McpError:
		return saved
	if destination != current_path or not exists_before:
		await EditorFiles.file_written(destination)
	var result: Dictionary = {"path": destination, "saved": true, "was_unsaved": was_unsaved}
	if not save_as.is_empty():
		result["saved_as"] = save_as
	var flags: Dictionary = target_info["flags"]
	result.merge(flags)
	return result


## Saves the current edited scene to path through the editor, so the editor
## clears its unsaved flag. Thumbnails are skipped in a headless editor: the
## dummy renderer has no texture to make them from and logs an error.
static func save_current(path: String) -> Variant:
	var root: Node = SceneAccess.edited_root()
	if root == null:
		return Errors.no_scene_open("No scene is open in the editor.")
	var dir_error: Error = DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	if dir_error != OK:
		return Errors.internal("Could not create the folder %s: %s." % [path.get_base_dir(), error_string(dir_error)])
	var dialogs_before: Array[Window] = EditorUi.visible_dialogs()
	var with_preview: bool = DisplayServer.get_name() != "headless"
	EditorInterface.save_scene_as(path, with_preview)
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	await tree.process_frame
	var dialogs: Array = EditorUi.close_new_dialogs(dialogs_before)
	if not dialogs.is_empty():
		return SceneAccess.dialog_error("Saving %s raised an editor dialog." % path, dialogs)
	root = SceneAccess.edited_root()
	if root == null or root.scene_file_path != path or not Paths.file_exists(path):
		return Errors.internal("The editor did not save the scene to %s." % path, "Check that the folder is writable.")
	if SceneAccess.is_unsaved(root):
		return Errors.internal("The editor saved %s but still reports unsaved changes." % path)
	return path


# --- add_scene_instance ----------------------------------------------------


## Instances a scene under a parent node in one undo step. Returns {"path",
## "name", "type", "instance", "parent", "index", "scene", "unsaved",
## "undo_action"} plus the scene targeting flags.
func add_scene_instance(params: Dictionary) -> Variant:
	var instance_param: Variant = Params.required_string(params, "instance")
	if instance_param is Errors.McpError:
		return instance_param
	var parent_param: Variant = Params.optional_string(params, "parent", ".")
	if parent_param is Errors.McpError:
		return parent_param
	var name_param: Variant = Params.optional_string(params, "name", "")
	if name_param is Errors.McpError:
		return name_param
	var properties_param: Variant = params.get("properties")
	if properties_param != null and not properties_param is Dictionary:
		return Errors.invalid_params("properties must be an object of property name to value.")
	var index_raw: Variant = params.get("index")
	var name_text: String = name_param
	if not name_text.is_empty() and name_text.validate_node_name() != name_text:
		return Errors.invalid_params(
			"%s is not a valid node name." % name_text,
			"Node names may not contain . : @ / \" %%; for example %s." % name_text.validate_node_name()
		)
	var instance_text: String = instance_param
	var instance_checked: Variant = SceneAccess.existing_scene_path(instance_text, "instance")
	if instance_checked is Errors.McpError:
		return instance_checked
	var instance_path: String = instance_checked
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var target_info: Dictionary = target
	var root: Node = target_info["root"]
	var scene_path: String = root.scene_file_path
	var parent_text: String = parent_param
	var parent_result: Variant = SceneAccess.resolve(root, parent_text, "parent")
	if parent_result is Errors.McpError:
		return parent_result
	var parent: Node = parent_result
	var index: int = parent.get_child_count()
	if index_raw != null:
		var index_value: Variant = Params.optional_int(params, "index", index, 0, parent.get_child_count())
		if index_value is Errors.McpError:
			return index_value
		index = index_value

	var cycle: Errors.McpError = _check_cycle(instance_path, scene_path)
	if cycle != null:
		return cycle
	var loaded: Variant = SceneAccess.load_packed_scene(instance_path, _log_buffer)
	if loaded is Errors.McpError:
		return loaded
	var packed: PackedScene = loaded
	if not packed.can_instantiate():
		return Errors.invalid_params("%s cannot be instanced." % instance_path, "Open it with open_scene to see what is wrong with it.")
	var node: Node = packed.instantiate(PackedScene.GEN_EDIT_STATE_INSTANCE)
	if node == null:
		return Errors.internal("Instancing %s failed." % instance_path, "Open it with open_scene to see what is wrong with it.")
	if not name_text.is_empty():
		node.name = name_text

	var properties: Dictionary = properties_param if properties_param is Dictionary else {}
	var parsed: Variant = _parse_properties(node, properties)
	if parsed is Errors.McpError:
		node.free()
		return parsed
	var values: Dictionary = parsed
	for key: String in values:
		node.set(key, values[key])

	var step: Undo.Step = Undo.begin("Add instance of %s" % instance_path.get_file(), root)
	step.manager.add_do_method(parent, "add_child", node, true)
	if index != parent.get_child_count():
		step.manager.add_do_method(parent, "move_child", node, index)
	step.manager.add_do_method(node, "set_owner", root)
	step.manager.add_do_reference(node)
	step.manager.add_undo_method(parent, "remove_child", node)
	var fields: Dictionary = step.commit()

	var result: Dictionary = {
		"path": SceneAccess.node_path(root, node),
		"name": str(node.name),
		"type": node.get_class(),
		"instance": instance_path,
		"parent": SceneAccess.node_path(root, parent),
		"index": node.get_index(),
	}
	result.merge(fields)
	var flags: Dictionary = target_info["flags"]
	result.merge(flags)
	return result


## invalid_params when instancing instance_path into the scene saved at
## scene_path would make a scene contain itself, or null.
static func _check_cycle(instance_path: String, scene_path: String) -> Errors.McpError:
	if scene_path.is_empty():
		return null
	if instance_path == scene_path:
		return Errors.invalid_params(
			"A scene cannot be instanced into itself (%s)." % scene_path,
			"Instance another scene, or create a new scene that instances this one."
		)
	var chain: Array = _dependency_chain(instance_path, scene_path, {}, 0)
	if not chain.is_empty():
		return Errors.invalid_params(
			"%s already contains %s (%s), so instancing it there would make the scene contain itself." % [instance_path, scene_path, " -> ".join(PackedStringArray(chain))],
			"Instance a scene that does not depend on %s." % scene_path,
			{"chain": chain}
		)
	return null


## The chain of files from path to wanted through dependencies, or [] when
## path does not depend on wanted.
static func _dependency_chain(path: String, wanted: String, seen: Dictionary, depth: int) -> Array:
	if depth > 64 or seen.has(path):
		return []
	seen[path] = true
	for dep: String in ResourceLoader.get_dependencies(path):
		var dep_path: String = SceneAccess.dependency_path(dep)
		if dep_path == wanted:
			return [path, wanted]
		if SceneAccess.SCENE_EXTENSIONS.has(dep_path.get_extension().to_lower()):
			var rest: Array = _dependency_chain(dep_path, wanted, seen, depth + 1)
			if not rest.is_empty():
				return [path] + rest
	return []


## Parses every property for node through the value parser. Returns {name:
## typed value} or the first error; nothing is applied here.
static func _parse_properties(node: Node, properties: Dictionary) -> Variant:
	var infos: Dictionary = {}
	for prop: Dictionary in node.get_property_list():
		var usage: int = prop["usage"]
		if (usage & (PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP)) != 0:
			continue
		infos[str(prop["name"])] = prop
	var out: Dictionary = {}
	for key: Variant in properties:
		var name: String = str(key)
		if not infos.has(name):
			var suggestions: Array = _suggest_property(name, infos.keys())
			var hint: String = "Check the property name; nothing was changed."
			if not suggestions.is_empty():
				hint = "Did you mean %s? Nothing was changed." % ", ".join(PackedStringArray(suggestions))
			return Errors.invalid_params(
				"%s has no property %s." % [node.get_class(), name],
				hint,
				{"property": name, "suggestions": suggestions}
			)
		var info: Dictionary = infos[name]
		var parsed: Dictionary = ValueParser.parse_property(properties[key], info, "properties.%s" % name)
		if not parsed["ok"]:
			return ValueParser.to_error(parsed, "the property %s" % name)
		out[name] = parsed["value"]
	return out


static func _suggest_property(name: String, names: Array) -> Array:
	var scored: Array = []
	for candidate: Variant in names:
		var text: String = str(candidate)
		var score: float = name.to_lower().similarity(text.to_lower())
		if score > 0.3:
			scored.append([score, text])
	scored.sort_custom(func(a: Array, b: Array) -> bool:
		var sa: float = a[0]
		var sb: float = b[0]
		return sa > sb if sa != sb else str(a[1]) < str(b[1]))
	var out: Array = []
	for item: Array in scored.slice(0, 5):
		out.append(item[1])
	return out
