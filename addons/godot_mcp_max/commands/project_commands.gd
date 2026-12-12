@tool
extends RefCounted
## Project-level methods: get_project_info, get_project_settings,
## uid_to_project_path, project_path_to_uid.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")

const AUTOLOAD_PREFIX: String = "autoload/"
const PROJECT_FILE: String = "res://project.godot"
const SETTINGS_MAX_LIMIT: int = 2000
const SETTINGS_DEFAULT_LIMIT: int = 300
const UID_PREFIX: String = "uid://"
const UID_MAX_DIGITS: int = 13


func register(router: CommandRouter) -> void:
	router.register("get_project_info", get_project_info)
	router.register("get_project_settings", get_project_settings)
	router.register("uid_to_project_path", uid_to_project_path)
	router.register("project_path_to_uid", project_path_to_uid)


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
		var resolved: Variant = resolve_uid(main_scene_raw)
		if resolved == null:
			# Right after the editor starts, the UIDs of the project's files
			# may not be known until its first scan ends (seen on a loaded
			# machine with Godot 4.5: main_scene null).
			await EditorFiles.wait_for_startup()
			resolved = resolve_uid(main_scene_raw)
		info["main_scene"] = resolved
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
			var resolved: Variant = resolve_uid(path)
			if resolved != null:
				path = resolved
		out.append({
			"name": key.substr(AUTOLOAD_PREFIX.length()),
			"path": path,
			"singleton": singleton,
		})
	return out


## Returns the res:// path for a uid:// text, or null when it is unknown.
static func resolve_uid(uid_text: String) -> Variant:
	var id: int = ResourceUID.text_to_id(uid_text)
	if id == ResourceUID.INVALID_ID or not ResourceUID.has_id(id):
		return null
	return ResourceUID.get_id_path(id)


## Returns {"settings": {name: {"value", "type", "default"?, "changed"}},
## "total", "truncated", "missing"?}. Names in keys are always returned when
## they exist; prefix matches and the full listing honour changed_only.
func get_project_settings(params: Dictionary) -> Variant:
	var prefix_param: Variant = Params.optional_string(params, "prefix", "")
	if prefix_param is Errors.McpError:
		return prefix_param
	var keys_param: Variant = Params.optional_string_array(params, "keys", PackedStringArray(), SETTINGS_MAX_LIMIT)
	if keys_param is Errors.McpError:
		return keys_param
	var changed_param: Variant = Params.optional_bool(params, "changed_only", true)
	if changed_param is Errors.McpError:
		return changed_param
	var limit_param: Variant = Params.optional_int(params, "limit", SETTINGS_DEFAULT_LIMIT, 1, SETTINGS_MAX_LIMIT)
	if limit_param is Errors.McpError:
		return limit_param
	var prefix: String = prefix_param
	prefix = prefix.strip_edges().trim_suffix("/")
	var keys: PackedStringArray = keys_param
	var changed_only: bool = changed_param
	var limit: int = limit_param

	var stored: Dictionary = stored_setting_names()
	var selected: Dictionary = {}
	var missing: Array = []
	for key: String in keys:
		if ProjectSettings.has_setting(key):
			selected[key] = true
		elif not missing.has(key):
			missing.append(key)
	if not prefix.is_empty() or keys.is_empty():
		for prop: Dictionary in ProjectSettings.get_property_list():
			var name: String = prop["name"]
			if selected.has(name) or not ProjectSettings.has_setting(name):
				continue
			if not prefix.is_empty() and name != prefix and not name.begins_with(prefix + "/"):
				continue
			if changed_only and not setting_changed(name, stored):
				continue
			selected[name] = true

	var names: PackedStringArray = PackedStringArray(selected.keys())
	names.sort()
	var settings: Dictionary = {}
	for i: int in mini(limit, names.size()):
		var name: String = names[i]
		var value: Variant = ProjectSettings.get_setting(name)
		var entry: Dictionary = {"value": VariantCodec.encode(value), "type": VariantCodec.type_name(value)}
		var default_value: Variant = setting_default(name)
		if default_value != null:
			entry["default"] = VariantCodec.encode(default_value)
		entry["changed"] = setting_changed(name, stored)
		settings[name] = entry
	var out: Dictionary = {"settings": settings, "total": names.size(), "truncated": names.size() > limit}
	if not missing.is_empty():
		out["missing"] = missing
	return out


## Names of the settings written in project.godot, as a set.
static func stored_setting_names() -> Dictionary:
	var out: Dictionary = {}
	var cfg: ConfigFile = ConfigFile.new()
	if cfg.load(PROJECT_FILE) != OK:
		return out
	for section: String in cfg.get_sections():
		for key: String in cfg.get_section_keys(section):
			out[key if section.is_empty() else section + "/" + key] = true
	return out


## The engine default of a setting, or null when the engine knows none.
static func setting_default(name: String) -> Variant:
	if not ProjectSettings.property_can_revert(name):
		return null
	return ProjectSettings.property_get_revert(name)


static func setting_changed(name: String, stored: Dictionary) -> bool:
	if stored.has(name):
		return true
	var default_value: Variant = setting_default(name)
	if default_value == null:
		return false
	return not same_value(ProjectSettings.get_setting(name), default_value)


static func same_value(a: Variant, b: Variant) -> bool:
	var ta: int = typeof(a)
	var tb: int = typeof(b)
	if (ta == TYPE_INT or ta == TYPE_FLOAT) and (tb == TYPE_INT or tb == TYPE_FLOAT):
		var fa: float = a
		var fb: float = b
		return fa == fb
	if ta != tb:
		return false
	return a == b


## Returns {"uid", "path"} for a uid:// text.
func uid_to_project_path(params: Dictionary) -> Variant:
	var raw: Variant = Params.required_string(params, "uid")
	if raw is Errors.McpError:
		return raw
	var uid: String = raw
	uid = uid.strip_edges()
	var id: int = ResourceUID.text_to_id(uid) if _well_formed_uid(uid) else ResourceUID.INVALID_ID
	if id == ResourceUID.INVALID_ID:
		return Errors.invalid_params(
			"%s is not a valid UID." % raw,
			"A UID looks like uid://b8mcpmaxmain1: \"uid://\" followed by lower-case letters and digits."
		)
	var not_ready: Errors.McpError = await EditorFiles.wait_until_ready()
	if not_ready != null:
		return not_ready
	if not ResourceUID.has_id(id):
		return Errors.not_found("No file has the UID %s." % uid, "Find the file with search_files, then read its UID with project_path_to_uid.", {"uid": uid})
	var path: String = ResourceUID.get_id_path(id)
	if not Paths.file_exists(path):
		return Errors.not_found(
			"The UID %s points to %s, which no longer exists." % [uid, path],
			"The file was moved or deleted outside the editor.",
			{"uid": uid, "path": path}
		)
	return {"uid": uid, "path": path}


## "uid://" plus 1 to 13 characters from a-z and 0-9: the form
## ResourceUID.id_to_text() writes for a 63-bit id.
static func _well_formed_uid(text: String) -> bool:
	if not text.begins_with(UID_PREFIX):
		return false
	var body: String = text.substr(UID_PREFIX.length())
	if body.is_empty() or body.length() > UID_MAX_DIGITS:
		return false
	for c: String in body:
		if not ((c >= "a" and c <= "z") or (c >= "0" and c <= "9")):
			return false
	return true


## Returns {"path", "uid"}; uid is null, with a reason, for files that have
## no UID.
func project_path_to_uid(params: Dictionary) -> Variant:
	var raw: Variant = Params.required_string(params, "path")
	if raw is Errors.McpError:
		return raw
	var raw_path: String = raw
	var normalized: Variant = Paths.normalize(raw_path)
	if normalized is Errors.McpError:
		return normalized
	var path: String = normalized
	if Paths.dir_exists(path):
		return Errors.invalid_params("%s is a folder; folders have no UID." % path, "Pass the path of a file.")
	if not Paths.file_exists(path):
		return Paths.not_found(path, "file")
	var not_ready: Errors.McpError = await EditorFiles.wait_until_ready()
	if not_ready != null:
		return not_ready
	var id: int = ResourceLoader.get_resource_uid(path)
	if id == ResourceUID.INVALID_ID:
		var type: String = EditorFiles.file_type(path)
		var reason: String = "Godot assigns no UID to this file"
		if type.is_empty():
			reason += "; the editor does not track it as a resource."
		else:
			reason += " (type %s); only resources with a UID in their file, .import or .uid file have one." % type
		return {"path": path, "uid": null, "reason": reason}
	return {"path": path, "uid": ResourceUID.id_to_text(id)}
