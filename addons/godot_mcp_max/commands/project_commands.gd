@tool
extends RefCounted
## Project-level methods: get_project_info.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")

const AUTOLOAD_PREFIX: String = "autoload/"


func register(router: CommandRouter) -> void:
	router.register("get_project_info", get_project_info)


## Returns name, version, paths, features, display settings, autoloads and
## enabled plugins of the open project.
func get_project_info(_params: Dictionary) -> Variant:
	var info: Dictionary = {}
	info["name"] = str(ProjectSettings.get_setting("application/config/name", ""))
	info["description"] = str(ProjectSettings.get_setting("application/config/description", ""))
	info["version"] = str(ProjectSettings.get_setting("application/config/version", ""))
	info["project_path"] = project_path()
	info["godot_version"] = godot_version()

	var main_scene_raw: String = str(ProjectSettings.get_setting("application/run/main_scene", ""))
	if main_scene_raw.is_empty():
		info["main_scene"] = null
		info["main_scene_uid"] = null
	elif main_scene_raw.begins_with("uid://"):
		info["main_scene"] = _resolve_uid(main_scene_raw)
		info["main_scene_uid"] = main_scene_raw
	else:
		info["main_scene"] = main_scene_raw
		info["main_scene_uid"] = null

	var features: PackedStringArray = ProjectSettings.get_setting("application/config/features", PackedStringArray())
	info["features"] = Array(features)
	info["rendering_method"] = str(ProjectSettings.get_setting("rendering/renderer/rendering_method", ""))
	var width: int = ProjectSettings.get_setting("display/window/size/viewport_width", 0)
	var height: int = ProjectSettings.get_setting("display/window/size/viewport_height", 0)
	info["viewport"] = {
		"width": width,
		"height": height,
		"stretch_mode": str(ProjectSettings.get_setting("display/window/stretch/mode", "")),
		"stretch_aspect": str(ProjectSettings.get_setting("display/window/stretch/aspect", "")),
	}
	info["autoloads"] = autoloads()
	var plugins: PackedStringArray = ProjectSettings.get_setting("editor_plugins/enabled", PackedStringArray())
	info["enabled_plugins"] = Array(plugins)
	info["headless"] = DisplayServer.get_name() == "headless"
	return info


## Absolute project folder without a trailing slash.
static func project_path() -> String:
	var path: String = ProjectSettings.globalize_path("res://")
	if path.length() > 1 and path.ends_with("/"):
		path = path.substr(0, path.length() - 1)
	return path


## Version as "major.minor.patch-status", for example "4.7.2-stable".
static func godot_version_string() -> String:
	var v: Dictionary = godot_version()
	return v["string"]


static func godot_version() -> Dictionary:
	var info: Dictionary = Engine.get_version_info()
	var major: int = info["major"]
	var minor: int = info["minor"]
	var patch: int = info["patch"]
	var status: String = info["status"]
	return {
		"string": "%d.%d.%d-%s" % [major, minor, patch, status],
		"major": major,
		"minor": minor,
		"patch": patch,
		"status": status,
	}


## Autoloads in project settings order. A leading "*" in the stored path
## marks a global singleton.
static func autoloads() -> Array:
	var out: Array = []
	for prop: Dictionary in ProjectSettings.get_property_list():
		var key: String = prop["name"]
		if not key.begins_with(AUTOLOAD_PREFIX):
			continue
		var raw: String = str(ProjectSettings.get_setting(key, ""))
		var singleton: bool = raw.begins_with("*")
		var path: String = raw.substr(1) if singleton else raw
		if path.begins_with("uid://"):
			var resolved: Variant = _resolve_uid(path)
			if resolved != null:
				path = resolved
		out.append({
			"name": key.substr(AUTOLOAD_PREFIX.length()),
			"path": path,
			"singleton": singleton,
		})
	return out


## Returns the res:// path for a uid:// text, or null when it is unknown.
static func _resolve_uid(uid_text: String) -> Variant:
	var id: int = ResourceUID.text_to_id(uid_text)
	if id == ResourceUID.INVALID_ID or not ResourceUID.has_id(id):
		return null
	return ResourceUID.get_id_path(id)
