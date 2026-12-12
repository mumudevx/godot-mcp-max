@tool
extends RefCounted
## Resource tools: read_resource, create_resource, edit_resource,
## get_resource_preview, wait_for_import.
##
## Resources are read and changed through the editor's loaded copy
## (ResourceLoader's cache), the object every open scene that uses the file
## shares, so a change shows in those scenes at once and unsaved changes are
## visible to read_resource. edit_resource is one step of the editor's global
## history; with save (the default) the step also writes the file, after its
## do operations and after its undo operations (core/resource_files.gd).
##
## Property paths are those of the node tools (core/property_access.gd):
## "albedo_color", "gradient:colors", "surface_0/material:roughness".

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")
const NodeRules := preload("res://addons/godot_mcp_max/core/node_rules.gd")
const PropertyAccess := preload("res://addons/godot_mcp_max/core/property_access.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const ResourceFiles := preload("res://addons/godot_mcp_max/core/resource_files.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const NodePropertyCommands := preload("res://addons/godot_mcp_max/commands/node_property_commands.gd")
const ScreenshotCommands := preload("res://addons/godot_mcp_max/commands/screenshot_commands.gd")

const MAX_PROPERTIES_PER_CALL: int = 100
## Properties read_resource does not list: the resource's own path and
## sub-resource id, which the editor manages.
const MANAGED_LISTED: PackedStringArray = ["resource_path", "resource_scene_unique_id"]
const MAX_DEPTH: int = 4
const SUB_RESOURCE_PROPERTY_LIMIT: int = 50
const PREVIEW_DEFAULT_SIZE: int = 256
const PREVIEW_MAX_SIZE: int = 1024
const PREVIEW_WAIT_MS: int = 10000
const IMPORT_DEFAULT_TIMEOUT_MS: int = 30000
const IMPORT_MAX_TIMEOUT_MS: int = 300000
## How long a file may wait while the editor is idle before wait_for_import
## scans again, and how often it does.
const IMPORT_IDLE_RESCAN_MS: int = 1000
const IMPORT_IDLE_RESCANS: int = 3
const MAX_IMPORT_PATHS: int = 500
## Resource properties no tool may set: the editor manages them.
const MANAGED_PROPERTIES: Dictionary[String, String] = {
	"resource_path": "The file path of a resource is where it is saved; move or rename the file instead.",
	"resource_scene_unique_id": "Sub-resource ids are managed by the editor.",
	"script": "Changing the script of a resource file is not supported; create a resource of the other class with create_resource.",
}
## Classes create_resource refuses, with the tool to use instead.
const OTHER_TOOLS: Dictionary[String, String] = {
	"PackedScene": "Use create_scene to create a scene.",
	"Script": "Use create_script to create a script.",
	"Shader": "Use create_shader to create a shader.",
	"ShaderInclude": "Use create_shader with a .gdshaderinc path and content to create a shader include.",
}
## Extensions of files the editor imports (their .import file is written by
## the first import). Others are loaded directly and never imported.
const IMPORTABLE_EXTENSIONS: PackedStringArray = [
	"png", "jpg", "jpeg", "webp", "svg", "svgz", "tga", "bmp", "hdr", "exr", "dds", "ktx", "ktx2", "astc",
	"glb", "gltf", "blend", "fbx", "obj", "dae",
	"wav", "ogg", "mp3", "oggstr",
	"ttf", "otf", "ttc", "otc", "woff", "woff2", "pfb", "pfm", "fnt", "font",
	"csv", "translation",
]

var _log_buffer: LogBuffer = null


func _init(log_buffer: LogBuffer) -> void:
	_log_buffer = log_buffer


func register(router: CommandRouter) -> void:
	router.register("read_resource", read_resource)
	router.register("create_resource", create_resource)
	router.register("edit_resource", edit_resource)
	router.register("get_resource_preview", get_resource_preview)
	router.register("wait_for_import", wait_for_import)


## Loads the editor's copy of a resource, or returns an error with what the
## engine logged.
func _load(path: String) -> Variant:
	var since: int = SceneAccess.latest_log_seq(_log_buffer)
	var resource: Resource = ResourceLoader.load(path)
	if resource == null:
		var errors: Array = SceneAccess.log_errors_since(_log_buffer, since)
		return Errors.invalid_params(
			"%s could not be loaded%s" % [path, ": " + str(errors[0]) if not errors.is_empty() else "."],
			"Check the file; for an imported asset, wait_for_import tells whether its import failed.",
			{"path": path, "errors": errors}
		)
	return resource


# --- read_resource -------------------------------------------------------------


## Returns {"path", "uid", "type", "script"?, "properties", "total",
## "truncated", "sub_resources", "used_by", "imported", "unsaved"}.
func read_resource(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var names: Variant = Params.optional_string_array(params, "names", PackedStringArray(), 200)
	if names is Errors.McpError:
		return names
	var changed_only: Variant = Params.optional_bool(params, "changed_only", true)
	if changed_only is Errors.McpError:
		return changed_only
	var depth: Variant = Params.optional_int(params, "depth", 1, 0, MAX_DEPTH)
	if depth is Errors.McpError:
		return depth
	var limit: Variant = Params.optional_int(params, "limit", NodePropertyCommands.LIMIT_DEFAULT, NodePropertyCommands.LIMIT_MIN, NodePropertyCommands.LIMIT_MAX)
	if limit is Errors.McpError:
		return limit
	var checked: Variant = ResourceFiles.existing_path(str(path_param))
	if checked is Errors.McpError:
		return checked
	var path: String = checked
	var not_ready: Errors.McpError = await EditorFiles.wait_until_ready()
	if not_ready != null:
		return not_ready
	var unsaved: bool = ResourceFiles.has_unsaved_changes(path)
	var loaded: Variant = _load(path)
	if loaded is Errors.McpError:
		return loaded
	var resource: Resource = loaded
	var name_list: PackedStringArray = names
	var changed_flag: bool = changed_only
	var read: Variant = NodePropertyCommands.describe_properties(resource, name_list, changed_flag, "", Params.whole(limit), MANAGED_LISTED)
	if read is Errors.McpError:
		return read
	var described: Dictionary = read
	var result: Dictionary = {"path": path, "uid": ResourceFiles.uid_text(path), "type": resource.get_class()}
	var script: Variant = NodeRules.script_path(resource)
	if script != null:
		result["script"] = script
		var class_text: String = NodeRules.script_class_name(resource)
		if not class_text.is_empty():
			result["script_class"] = class_text
	result.merge(described)
	result["sub_resources"] = _sub_resources(resource, path, 1, Params.whole(depth), {})
	result["used_by"] = ResourceFiles.used_by(path, _log_buffer)
	result["imported"] = ResourceFiles.is_imported(path)
	result["unsaved"] = unsaved
	return result


## The resources a resource holds: [{"property", "class", "path"? (a
## resource of another file), "properties"? (changed ones), "sub_resources"?,
## "sub_resources_omitted"?}]. Built-in ones are described down to depth.
func _sub_resources(object: Object, file: String, level: int, depth: int, seen: Dictionary) -> Array:
	var out: Array = []
	if depth < level:
		return out
	for info: Dictionary in object.get_property_list():
		var usage: int = info["usage"]
		if (usage & PROPERTY_USAGE_STORAGE) == 0:
			continue
		var name: String = str(info["name"])
		if name == "script":
			continue
		var value: Variant = object.get(name)
		if value is Resource:
			var held: Resource = value
			out.append(_describe_sub(name, held, file, level, depth, seen))
		elif value is Array:
			var list: Array = value
			for i: int in list.size():
				var item: Variant = list[i]
				if item is Resource:
					var held_item: Resource = item
					out.append(_describe_sub("%s[%d]" % [name, i], held_item, file, level, depth, seen))
	return out


func _describe_sub(property: String, resource: Resource, file: String, level: int, depth: int, seen: Dictionary) -> Dictionary:
	var entry: Dictionary = {"property": property, "class": resource.get_class()}
	if not ResourceFiles.built_into_file(resource, file):
		entry["path"] = resource.resource_path
		return entry
	if seen.has(resource.get_instance_id()):
		entry["repeated"] = true
		return entry
	seen[resource.get_instance_id()] = true
	var read: Variant = NodePropertyCommands.describe_properties(resource, PackedStringArray(), true, "", SUB_RESOURCE_PROPERTY_LIMIT, MANAGED_LISTED)
	if read is Dictionary:
		var described: Dictionary = read
		entry["properties"] = described["properties"]
	if level < depth:
		entry["sub_resources"] = _sub_resources(resource, file, level + 1, depth, seen)
	else:
		var nested: int = _sub_resources(resource, file, level + 1, level + 1, seen.duplicate()).size()
		if nested > 0:
			entry["sub_resources_omitted"] = nested
	return entry


# --- create_resource -----------------------------------------------------------


## Returns {"path", "uid", "type", "created", "overwritten"}.
func create_resource(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var type_param: Variant = Params.required_string(params, "type")
	if type_param is Errors.McpError:
		return type_param
	var overwrite: Variant = Params.optional_bool(params, "overwrite", false)
	if overwrite is Errors.McpError:
		return overwrite
	var properties_param: Variant = params.get("properties")
	if properties_param != null and not properties_param is Dictionary:
		return Errors.invalid_params("properties must be an object of property name to value.")
	var writable: Variant = Paths.check_writable(str(path_param))
	if writable is Errors.McpError:
		return writable
	var path: String = writable
	if Paths.dir_exists(path):
		return Errors.invalid_params("%s is a folder." % path, "Name a resource file, for example %s/new.tres." % path)
	if path.get_extension().is_empty():
		path += ".tres"
	var refused: Errors.McpError = ResourceFiles.refuse_kind(path, true)
	if refused != null:
		return refused
	var type_text: String = type_param
	for other: String in OTHER_TOOLS:
		if type_text == other or (ClassDB.class_exists(type_text) and ClassDB.is_parent_class(type_text, other)):
			return Errors.invalid_params("create_resource does not create %s resources." % type_text, OTHER_TOOLS[other])
	var resolved: Variant = NodeRules.resolve_class(type_text, "Resource")
	if resolved is Errors.McpError:
		return resolved
	var class_info: Dictionary = resolved
	var created: Object = NodeRules.instantiate(class_info)
	if not created is Resource:
		return Errors.internal("Could not create a %s." % type_text)
	var resource: Resource = created
	var extension: String = path.get_extension().to_lower()
	var recognized: PackedStringArray = ResourceSaver.get_recognized_extensions(resource)
	if not recognized.has(extension):
		return Errors.invalid_params(
			"A %s cannot be saved as .%s." % [type_text, extension],
			"Use one of: %s (.tres is text, .res binary)." % ", ".join(recognized),
			{"extensions": Array(recognized)}
		)
	var exists: bool = Paths.file_exists(path)
	if exists and overwrite != true:
		return Errors.already_exists(
			"%s already exists." % path,
			"Pass overwrite: true to replace it, or use edit_resource to change it.",
			{"path": path}
		)
	if properties_param is Dictionary:
		var values: Dictionary = properties_param
		if values.size() > MAX_PROPERTIES_PER_CALL:
			return Errors.invalid_params("properties may hold at most %d entries." % MAX_PROPERTIES_PER_CALL)
		var plans: Array = []
		for key: Variant in values:
			var planned: Variant = _plan(resource, "", str(key), values[key], "properties.%s" % key)
			if planned is Errors.McpError:
				return planned
			plans.append(planned)
		for plan: Dictionary in plans:
			_apply(plan)
	var dir_error: Error = DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	if dir_error != OK:
		return Errors.internal("Could not create the folder %s: %s." % [path.get_base_dir(), error_string(dir_error)])
	var err: Error = ResourceSaver.save(resource, path)
	if err != OK:
		return Errors.internal("Could not save %s: %s." % [path, error_string(err)])
	await EditorFiles.file_written(path)
	# The editor's loaded copy of a replaced file takes the new values, so
	# scenes using it see them; a copy of another class stays as it was
	# until the scenes are reopened.
	if exists and ResourceLoader.has_cached(path):
		var cached: Resource = ResourceLoader.load(path)
		if cached != null and cached != resource and cached.get_class() == resource.get_class():
			ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)
	return {
		"path": path,
		"uid": ResourceFiles.uid_text(path),
		"type": class_info["class"],
		"created": true,
		"overwritten": exists,
	}


## Checks and parses one assignment on a resource. Returns {"object",
## "property", "sub", "indexed", "property_path", "old", "old_whole", "new",
## "unchanged"} or an error. file is the resource's own file ("" for a new
## resource); a path through a resource of another file is refused.
static func _plan(resource: Resource, file: String, path_text: String, raw_value: Variant, value_label: String) -> Variant:
	var text: String = path_text.strip_edges()
	var top_name: String = text.get_slice(":", 0)
	if MANAGED_PROPERTIES.has(top_name) and not text.contains(":"):
		return Errors.invalid_params("%s cannot be set." % top_name, MANAGED_PROPERTIES[top_name], {"property": text})
	var access: Variant = PropertyAccess.resolve(resource, text)
	if access is Errors.McpError:
		var err: Errors.McpError = access
		if err.hint == "List the properties with get_node_properties.":
			err.hint = "List the properties with read_resource."
		return err
	var found: Dictionary = access
	var top_info: Dictionary = found["top_info"]
	var reason: String = PropertyAccess.not_writable_reason(top_info, text)
	if not reason.is_empty():
		return Errors.invalid_params("%s cannot be set: %s." % [text, reason], "Read the resource's properties with read_resource.", {"property": text})
	var other_file: String = _other_file_on_path(resource, file, found)
	if not other_file.is_empty():
		return Errors.invalid_params(
			"%s goes through a resource saved in another file (%s); change that file instead." % [text, other_file],
			"Call edit_resource on %s." % other_file,
			{"property": text, "resource": other_file}
		)
	var info: Dictionary = found["info"]
	var parsed: Dictionary = ValueParser.parse_property(raw_value, info, value_label)
	if not parsed["ok"]:
		return ValueParser.to_error(parsed, "the property %s" % text)
	var object: Object = found["object"]
	var property: String = found["property"]
	var sub: String = found["sub"]
	var old_value: Variant = found["value"]
	var new_value: Variant = parsed["value"]
	return {
		"object": object,
		"property": property,
		"sub": sub,
		"indexed": property if sub.is_empty() else property + ":" + sub,
		"property_path": text,
		"old": old_value,
		"old_whole": object.get(property),
		"new": new_value,
		"unchanged": PropertyAccess.same_value(old_value, new_value),
	}


## The file of the first resource on the path that belongs to another file,
## or "".
static func _other_file_on_path(resource: Resource, file: String, found: Dictionary) -> String:
	var walked: String = found["resource_path"]
	if walked.is_empty():
		return ""
	var object: Object = resource
	for part: String in walked.split(":"):
		var value: Variant = object.get(part)
		if not value is Resource:
			return ""
		var held: Resource = value
		if not file.is_empty() and not ResourceFiles.built_into_file(held, file):
			return held.resource_path.get_slice("::", 0)
		if file.is_empty() and not held.resource_path.is_empty():
			return held.resource_path.get_slice("::", 0)
		object = held
	return ""


static func _apply(plan: Dictionary) -> void:
	var object: Object = plan["object"]
	if str(plan["sub"]).is_empty():
		object.set(str(plan["property"]), plan["new"])
	else:
		object.set_indexed(NodePath(str(plan["indexed"])), plan["new"])


# --- edit_resource ---------------------------------------------------------------


## Returns {"path", "changes": [{"property", "old_value", "value", "type",
## "unchanged"?}], "saved", "used_by_open_scenes", "undo_action"}.
func edit_resource(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var save: Variant = Params.optional_bool(params, "save", true)
	if save is Errors.McpError:
		return save
	var has_single: bool = params.get("property") != null
	var has_many: bool = params.get("properties") != null
	if has_single == has_many:
		return Errors.invalid_params(
			"Pass either property and value, or properties (an object of property name to value).",
			"For example {\"path\": \"res://red.tres\", \"property\": \"albedo_color\", \"value\": \"#00ff00\"}."
		)
	var requested: Array = []
	if has_single:
		var property_param: Variant = Params.required_string(params, "property")
		if property_param is Errors.McpError:
			return property_param
		if not params.has("value"):
			return Errors.invalid_params("value is required with property (null clears an object property).")
		requested.append([str(property_param), params["value"]])
	else:
		var raw: Variant = params["properties"]
		if not raw is Dictionary:
			return Errors.invalid_params("properties must be an object of property name to value.")
		var dict: Dictionary = raw
		if dict.is_empty():
			return Errors.invalid_params("properties must not be empty.")
		if dict.size() > MAX_PROPERTIES_PER_CALL:
			return Errors.invalid_params("properties may hold at most %d entries." % MAX_PROPERTIES_PER_CALL)
		for key: Variant in dict:
			requested.append([str(key), dict[key]])
	var checked: Variant = ResourceFiles.existing_path(str(path_param), false)
	if checked is Errors.McpError:
		return checked
	var path: String = checked
	var writable: Variant = Paths.check_writable(path)
	if writable is Errors.McpError:
		return writable
	if ResourceFiles.is_imported(path):
		return Errors.invalid_params(
			"%s is an imported asset; its resource is made from the source file by the importer, so edits to it would be lost on the next import." % path,
			"Change how it is imported in its import settings (the Import dock, or the [params] of %s.import) and reimport it, or edit the source file." % path.get_file(),
			{"path": path, "imported": true}
		)
	var not_ready: Errors.McpError = await EditorFiles.wait_until_ready()
	if not_ready != null:
		return not_ready
	var loaded: Variant = _load(path)
	if loaded is Errors.McpError:
		return loaded
	var resource: Resource = loaded
	var plans: Array[Dictionary] = []
	for item: Array in requested:
		var planned: Variant = _plan(resource, path, str(item[0]), item[1], "value" if has_single else "properties.%s" % item[0])
		if planned is Errors.McpError:
			return planned
		plans.append(planned)
	var changed: Array[Dictionary] = []
	for plan: Dictionary in plans:
		if not plan["unchanged"]:
			changed.append(plan)
	var undo_action: Variant = null
	var saved: bool = false
	if not changed.is_empty():
		var label: String = str(changed[0]["property_path"]) if changed.size() == 1 else "%d properties" % changed.size()
		var action: String = "Set %s on %s" % [label, path.get_file()]
		var manager: EditorUndoRedoManager = EditorInterface.get_editor_undo_redo()
		var saver: ResourceFiles.Saver = ResourceFiles.Saver.new()
		manager.create_action(action, UndoRedo.MERGE_DISABLE, resource)
		for plan: Dictionary in changed:
			NodePropertyCommands.record_set(manager, plan)
		if save == true:
			manager.add_do_method(saver, "save", resource, path)
			manager.add_undo_method(saver, "save", resource, path)
		manager.commit_action()
		undo_action = action
		if save == true:
			if saver.last_error != OK:
				return Errors.internal(
					"%s was changed in the editor but could not be saved: %s." % [path, error_string(saver.last_error)],
					"Check that the file is writable; the change is on the undo history.",
					{"path": path, "undo_action": action}
				)
			saved = true
	var changes: Array = []
	for plan: Dictionary in plans:
		var object: Object = plan["object"]
		var now: Variant = object.get_indexed(NodePath(str(plan["indexed"])))
		var entry: Dictionary = {
			"property": plan["property_path"],
			"old_value": VariantCodec.encode(plan["old"]),
			"value": VariantCodec.encode(now),
			"type": VariantCodec.type_name(now),
		}
		if plan["unchanged"]:
			entry["unchanged"] = true
		changes.append(entry)
	return {
		"path": path,
		"changes": changes,
		"saved": saved,
		"used_by_open_scenes": ResourceFiles.open_scenes_using(resource),
		"undo_action": undo_action,
	}


# --- get_resource_preview ----------------------------------------------------------


## Receives one preview from EditorResourcePreview.
class PreviewReceiver:
	extends RefCounted

	var done: bool = false
	var texture: Texture2D = null

	func receive(_path: String, preview: Texture2D, _thumbnail: Texture2D, _userdata: Variant) -> void:
		texture = preview
		done = true


## Returns {"path" (the PNG written), "absolute_path", "width", "height",
## "original_width", "original_height", "resource", "type", "source"}.
func get_resource_preview(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var size: Variant = Params.optional_int(params, "size", PREVIEW_DEFAULT_SIZE, 1, PREVIEW_MAX_SIZE)
	if size is Errors.McpError:
		return size
	var normalized: Variant = Paths.normalize(str(path_param))
	if normalized is Errors.McpError:
		return normalized
	var path: String = normalized
	if not Paths.file_exists(path):
		return Paths.not_found(path, "file")
	if DisplayServer.get_name() == "headless":
		return Errors.make(
			Errors.HEADLESS_EDITOR,
			"Resource previews need a windowed editor; this editor runs headless, where the editor makes no previews (they are rendered, and the dummy renderer draws nothing).",
			"Open the project in a normal Godot editor window and call the tool again.",
			{"display_server": DisplayServer.get_name()}
		)
	var not_ready: Errors.McpError = await EditorFiles.wait_until_ready()
	if not_ready != null:
		return not_ready
	var type: String = EditorFiles.file_type(path)
	var image: Image = null
	var source: String = "editor_preview"
	if EditorFiles.type_matches(type, "Texture2D"):
		var texture: Texture2D = ResourceLoader.load(path) as Texture2D
		if texture != null:
			image = texture.get_image()
			if image != null and image.is_compressed():
				image.decompress()
			source = "texture"
	if image == null or image.is_empty():
		image = await _editor_preview(path)
		source = "editor_preview"
	if image == null or image.is_empty():
		return Errors.invalid_params(
			"The editor makes no preview for %s (%s)." % [path, type if not type.is_empty() else "unknown type"],
			"Previews exist for textures, materials, meshes, gradients and other visual resources. A scene's preview is made when it is saved in a windowed editor.",
			{"path": path, "type": type}
		)
	var original: Vector2i = image.get_size()
	var result: Variant = await ScreenshotCommands.finish(image, Params.whole(size), "", "preview")
	if result is Errors.McpError:
		return result
	var out: Dictionary = result
	out["original_width"] = original.x
	out["original_height"] = original.y
	out["resource"] = path
	out["type"] = type
	out["source"] = source
	return out


## The editor's preview of the file: of the editor's loaded copy when it is
## loaded (so unsaved changes show), else of the file. Null when the editor
## makes none.
func _editor_preview(path: String) -> Image:
	var previewer: EditorResourcePreview = EditorInterface.get_resource_previewer()
	var receiver: PreviewReceiver = PreviewReceiver.new()
	if ResourceLoader.has_cached(path):
		var resource: Resource = ResourceLoader.load(path)
		previewer.queue_edited_resource_preview(resource, receiver, "receive", null)
	else:
		previewer.queue_resource_preview(path, receiver, "receive", null)
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	var deadline: int = Time.get_ticks_msec() + PREVIEW_WAIT_MS
	while not receiver.done and Time.get_ticks_msec() < deadline:
		await tree.process_frame
	if receiver.texture == null:
		return null
	return receiver.texture.get_image()


# --- wait_for_import -------------------------------------------------------------


## Returns {"done", "files": [{"path", "state", "type"?, "error"?}],
## "waited_ms"}.
func wait_for_import(params: Dictionary) -> Variant:
	var paths_param: Variant = Params.optional_string_array(params, "paths", PackedStringArray(), MAX_IMPORT_PATHS)
	if paths_param is Errors.McpError:
		return paths_param
	var timeout: Variant = Params.optional_int(params, "timeout_ms", IMPORT_DEFAULT_TIMEOUT_MS, 0, IMPORT_MAX_TIMEOUT_MS)
	if timeout is Errors.McpError:
		return timeout
	var rescan: Variant = Params.optional_bool(params, "rescan", true)
	if rescan is Errors.McpError:
		return rescan
	var wanted: PackedStringArray = PackedStringArray()
	for raw: String in paths_param:
		var normalized: Variant = Paths.normalize(raw)
		if normalized is Errors.McpError:
			return normalized
		if not wanted.has(str(normalized)):
			wanted.append(str(normalized))
	var efs: EditorFileSystem = EditorInterface.get_resource_filesystem()
	var started: int = Time.get_ticks_msec()
	var deadline: int = started + Params.whole(timeout)
	var since: int = SceneAccess.latest_log_seq(_log_buffer)
	var imported_now: Dictionary[String, bool] = {}
	var on_imported: Callable = func(reimported: PackedStringArray) -> void:
		for file: String in reimported:
			imported_now[file] = true
	efs.resources_reimported.connect(on_imported)
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	var unimported: PackedStringArray = _unimported_on_disk() if wanted.is_empty() else PackedStringArray()
	if rescan == true:
		# A scan that is already running (the editor's first scan, or one
		# started before the files were copied in) may have passed their
		# folder; scan() does nothing until it ends (seen on macOS with Godot
		# 4.6: the files stayed pending until the timeout). So wait for it,
		# then scan.
		while efs.is_scanning() and Time.get_ticks_msec() < deadline:
			await tree.process_frame
		await _start_scan(efs)
	var rescans_left: int = IMPORT_IDLE_RESCANS
	var idle_since: int = -1
	var files: Array = []
	var done: bool = false
	while true:
		var busy: bool = EditorFiles.is_busy(efs)
		var targets: PackedStringArray = wanted if not wanted.is_empty() else _default_targets(unimported, imported_now)
		files = []
		var pending: bool = busy
		var unknown_pending: bool = false
		for file: String in targets:
			var state: Dictionary = _import_state(file, busy, since)
			if state["state"] == "pending":
				pending = true
				if not busy:
					unknown_pending = true
			files.append(state)
		if not pending:
			done = true
			break
		if Time.get_ticks_msec() >= deadline:
			break
		# A file still waits while the editor does nothing: no scan has seen
		# it yet. Scan again (a few times at most).
		if rescan == true and unknown_pending and rescans_left > 0:
			if idle_since < 0:
				idle_since = Time.get_ticks_msec()
			elif Time.get_ticks_msec() - idle_since >= IMPORT_IDLE_RESCAN_MS:
				rescans_left -= 1
				idle_since = -1
				await _start_scan(efs)
		else:
			idle_since = -1
		await tree.process_frame
	efs.resources_reimported.disconnect(on_imported)
	return {"done": done, "files": files, "waited_ms": Time.get_ticks_msec() - started}


## Asks for a scan and waits (a few frames at most) until it has started.
static func _start_scan(efs: EditorFileSystem) -> void:
	efs.scan()
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	var scan_started: int = Time.get_ticks_msec()
	while not efs.is_scanning() and Time.get_ticks_msec() - scan_started < 250:
		await tree.process_frame


## Without paths: the importable files that had no import yet when the wait
## began, and every file imported during the wait.
static func _default_targets(unimported: PackedStringArray, imported_now: Dictionary[String, bool]) -> PackedStringArray:
	var out: PackedStringArray = unimported.duplicate()
	for file: String in imported_now:
		if not out.has(file):
			out.append(file)
	out.sort()
	return out


## Importable files of the project without a .import file, read from disk
## (the editor's file system does not know files copied in until it scans).
static func _unimported_on_disk() -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	for file: String in Paths.collect_files(Paths.ROOT, false, false, PackedStringArray([Paths.PLUGIN_DIR])):
		if IMPORTABLE_EXTENSIONS.has(file.get_extension().to_lower()) and not FileAccess.file_exists(file + ".import"):
			out.append(file)
	return out


## {"path", "state", "type"?, "error"?} of one file. While the editor scans
## or imports, a file that is not imported yet is pending.
func _import_state(path: String, busy: bool, since: int) -> Dictionary:
	var out: Dictionary = {"path": path}
	if not FileAccess.file_exists(path):
		out["state"] = "not_found"
		return out
	var has_import: bool = FileAccess.file_exists(path + ".import")
	if not has_import and not IMPORTABLE_EXTENSIONS.has(path.get_extension().to_lower()):
		out["state"] = "not_importable"
		var type: String = EditorFiles.file_type(path)
		if not type.is_empty():
			out["type"] = type
		return out
	if not has_import:
		out["state"] = "pending"
		return out
	var config: ConfigFile = ConfigFile.new()
	if config.load(path + ".import") != OK:
		out["state"] = "pending" if busy else "failed"
		if not busy:
			out["error"] = "The import file %s.import could not be read." % path
		return out
	var type_text: String = str(config.get_value("remap", "type", ""))
	if config.get_value("remap", "valid", true) == false:
		out["state"] = "failed"
		out["error"] = _import_error(path, since)
		if not type_text.is_empty():
			out["type"] = type_text
		return out
	if busy and EditorFiles.file_type(path).is_empty():
		out["state"] = "pending"
		return out
	var dests: Variant = config.get_value("deps", "dest_files", [])
	var dest_list: Array = dests if dests is Array else []
	for dest: Variant in dest_list:
		if not FileAccess.file_exists(str(dest)):
			out["state"] = "pending" if busy else "failed"
			if not busy:
				out["error"] = "The imported data %s is missing; reimport the file." % dest
			return out
	out["state"] = "imported"
	if not type_text.is_empty():
		out["type"] = type_text
	return out


## The error text of a failed import: what the engine logged about the file
## since the wait began, or a general note when the import failed earlier.
func _import_error(path: String, since: int) -> String:
	var texts: PackedStringArray = PackedStringArray()
	if _log_buffer != null:
		var entries: Array = _log_buffer.get_since(since)["entries"]
		for entry: Dictionary in entries:
			var kind: String = str(entry.get("kind", ""))
			var text: String = str(entry.get("text", ""))
			if (kind == "error" or kind == "warning") and (text.contains(path) or text.contains(path.get_file())):
				if not texts.has(text):
					texts.append(text)
	if texts.is_empty():
		return "The import of %s failed (its .import file says valid=false); the error was logged before this call (get_editor_errors)." % path
	return " ".join(texts)
