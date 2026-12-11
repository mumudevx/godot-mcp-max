@tool
extends RefCounted
## Project write methods: set_project_setting, add_autoload, remove_autoload.
##
## Each change is written to ProjectSettings, saved to project.godot at once,
## and pushed to the editor UI (core/editor_ui.gd) so the editor shows it
## without a restart. None of these methods creates or deletes files.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")
const ReservedNames := preload("res://addons/godot_mcp_max/core/reserved_names.gd")
const ProjectCommands := preload("res://addons/godot_mcp_max/commands/project_commands.gd")

const AUTOLOAD_PREFIX: String = "autoload/"
const EDITOR_PLUGINS_PREFIX: String = "editor_plugins/"
const AUTOLOAD_EXTENSIONS: PackedStringArray = ["gd", "cs", "tscn", "scn"]

## section/key: at least two segments of letters, digits, "_", "-" and ".",
## none empty.
static var _setting_name_re: RegEx = _compile("^[A-Za-z0-9_][A-Za-z0-9_.\\-]*(?:/[A-Za-z0-9_][A-Za-z0-9_.\\-]*)+$")


static func _compile(pattern: String) -> RegEx:
	var re: RegEx = RegEx.new()
	re.compile(pattern)
	return re


func register(router: CommandRouter) -> void:
	router.register("set_project_setting", set_project_setting)
	router.register("add_autoload", add_autoload)
	router.register("remove_autoload", remove_autoload)


# --- set_project_setting ---------------------------------------------------


## Sets or resets one project setting and saves project.godot. Returns
## {"name", "old_value", "old_type", "value", "type", "default"?, "changed",
## "saved", "restart_required", "unchanged"?, "removed"?}.
func set_project_setting(params: Dictionary) -> Variant:
	var name_param: Variant = Params.required_string(params, "name")
	if name_param is Errors.McpError:
		return name_param
	var name_text: String = name_param
	var name: String = name_text.strip_edges()
	var refused: Errors.McpError = _refuse_setting_name(name)
	if refused != null:
		return refused
	var reset_param: Variant = Params.optional_bool(params, "reset", false)
	if reset_param is Errors.McpError:
		return reset_param
	var reset: bool = reset_param
	var has_value: bool = params.get("value") != null
	if has_value == reset:
		return Errors.invalid_params(
			"Pass exactly one of value and reset: true.",
			"Send {\"name\": ..., \"value\": ...} to set a setting, or {\"name\": ..., \"reset\": true} to restore its default. null is not a setting value."
		)

	var exists: bool = ProjectSettings.has_setting(name)
	if reset and not exists:
		return Errors.not_found(
			"There is no project setting named %s." % name,
			"Check the name with get_project_settings (use changed_only: false to list defaults).",
			{"name": name}
		)
	var property: Dictionary = _property_info(name)
	var old_value: Variant = ProjectSettings.get_setting(name) if exists else null
	var default_value: Variant = ProjectCommands.setting_default(name) if exists else null
	var usage: int = property.get("usage", 0)
	var restart_required: bool = (usage & PROPERTY_USAGE_RESTART_IF_CHANGED) != 0
	var property_type: int = property.get("type", TYPE_NIL)

	var new_value: Variant = null
	var remove: bool = false
	if reset:
		if default_value == null:
			# A custom setting has no engine default: reset removes it.
			remove = true
		else:
			new_value = default_value
	else:
		var parsed: Dictionary = {}
		if exists and property_type != TYPE_NIL:
			parsed = ValueParser.parse_property(params["value"], property, "value")
		else:
			parsed = ValueParser.parse(params["value"], TYPE_NIL, PROPERTY_HINT_NONE, "", "value")
		if not parsed["ok"]:
			return ValueParser.to_error(parsed, "the setting %s" % name)
		new_value = parsed["value"]

	var stored: Dictionary = ProjectCommands.stored_setting_names()
	var unchanged: bool = false
	if exists and not remove:
		unchanged = typeof(old_value) == typeof(new_value) and old_value == new_value
		# A reset must also drop an entry that equals the default but is
		# still written in project.godot.
		if reset and stored.has(name):
			unchanged = false

	if not unchanged:
		if remove:
			ProjectSettings.clear(name)
		else:
			ProjectSettings.set_setting(name, new_value)
		var err: Error = ProjectSettings.save()
		if err != OK:
			return Errors.internal(
				"The setting was changed in the editor but project.godot could not be saved: %s." % error_string(err),
				"Check that project.godot is writable."
			)
		EditorUi.refresh_project_settings()

	var result: Dictionary = {
		"name": name,
		"old_value": VariantCodec.encode(old_value),
		"old_type": VariantCodec.type_name(old_value),
	}
	if remove:
		result["value"] = null
		result["type"] = VariantCodec.type_name(null)
		result["changed"] = false
		result["removed"] = true
	else:
		var current: Variant = ProjectSettings.get_setting(name)
		result["value"] = VariantCodec.encode(current)
		result["type"] = VariantCodec.type_name(current)
		if default_value != null:
			result["default"] = VariantCodec.encode(default_value)
		result["changed"] = ProjectCommands.setting_changed(name, ProjectCommands.stored_setting_names())
	result["saved"] = true
	result["restart_required"] = restart_required
	if unchanged:
		result["unchanged"] = true
	return result


## invalid_params for names this tool must not touch, or null.
static func _refuse_setting_name(name: String) -> Errors.McpError:
	if _setting_name_re.search(name) == null:
		return Errors.invalid_params(
			"%s is not a valid setting name." % name,
			"Setting names are paths of at least two parts, such as \"display/window/size/viewport_width\" or \"my_game/difficulty\": letters, digits, _, - and . separated by /."
		)
	if name.begins_with(AUTOLOAD_PREFIX):
		return Errors.invalid_params(
			"Autoloads cannot be changed with set_project_setting.",
			"Use add_autoload and remove_autoload; they also update the editor's Autoload tab and script globals."
		)
	if name.begins_with(EDITOR_PLUGINS_PREFIX):
		return Errors.invalid_params(
			"Editor plugin settings cannot be changed with set_project_setting.",
			"Enable or disable plugins in Project > Project Settings > Plugins; changing editor_plugins/enabled directly could disable this plugin while it is running."
		)
	return null


## The property-info dictionary of a setting, or {} when it does not exist.
static func _property_info(name: String) -> Dictionary:
	for prop: Dictionary in ProjectSettings.get_property_list():
		if str(prop["name"]) == name:
			return prop
	return {}


# --- add_autoload ----------------------------------------------------------


## Registers an autoload (last in order, or in place with replace) and saves
## project.godot. Returns {"name", "path", "singleton", "order", "replaced"}.
func add_autoload(params: Dictionary) -> Variant:
	var name_param: Variant = Params.required_string(params, "name")
	if name_param is Errors.McpError:
		return name_param
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var singleton_param: Variant = Params.optional_bool(params, "singleton", true)
	if singleton_param is Errors.McpError:
		return singleton_param
	var replace_param: Variant = Params.optional_bool(params, "replace", false)
	if replace_param is Errors.McpError:
		return replace_param
	var name: String = name_param
	var singleton: bool = singleton_param
	var replace: bool = replace_param

	var problem: String = autoload_name_problem(name)
	if not problem.is_empty():
		return Errors.invalid_params(
			"%s cannot be an autoload name: %s" % [name, problem],
			"Choose another name, for example %s." % _suggest_name(name)
		)
	var raw_path: String = path_param
	var normalized: Variant = Paths.normalize(raw_path)
	if normalized is Errors.McpError:
		return normalized
	var path: String = normalized
	var extension: String = path.get_extension().to_lower()
	if not AUTOLOAD_EXTENSIONS.has(extension):
		return Errors.invalid_params(
			"%s cannot be an autoload; autoloads are scripts (.gd, .cs) or scenes (.tscn, .scn)." % path,
			"Pass the path of a script that extends Node or of a scene."
		)
	if not Paths.file_exists(path):
		return Paths.not_found(path, "file")
	var not_node: Errors.McpError = _check_autoload_target(path, extension)
	if not_node != null:
		return not_node

	var key: String = AUTOLOAD_PREFIX + name
	var existed: bool = ProjectSettings.has_setting(key)
	if existed and not replace:
		var current: Dictionary = _autoload_entry(name)
		return Errors.already_exists(
			"An autoload named %s already exists (%s)." % [name, current.get("path", "")],
			"Pass replace: true to point it at the new file, or remove it first with remove_autoload.",
			current
		)
	ProjectSettings.set_setting(key, ("*" if singleton else "") + path)
	var err: Error = ProjectSettings.save()
	EditorUi.refresh_autoloads()
	EditorUi.refresh_project_settings()
	if err != OK:
		return Errors.internal(
			"The autoload was registered in the editor but project.godot could not be saved: %s." % error_string(err),
			"Check that project.godot is writable."
		)
	return {
		"name": name,
		"path": path,
		"singleton": singleton,
		"order": _autoload_index(name),
		"replaced": existed,
	}


## Why name cannot be an autoload, or "" when it can. The same rules as the
## editor's Autoload tab: a valid identifier that is not an engine class, a
## global script class, a built-in type, a global constant or a keyword.
static func autoload_name_problem(name: String) -> String:
	if not name.is_valid_ascii_identifier():
		return "it is not a valid identifier (letters, digits and _, not starting with a digit)."
	if ClassDB.class_exists(name):
		return "it is the name of an engine class."
	for entry: Dictionary in ProjectSettings.get_global_class_list():
		if str(entry.get("class", "")) == name:
			return "it is the name of a global script class (%s)." % str(entry.get("path", ""))
	if name == "Variant" or (ValueParser.type_from_name(name) >= 0 and name != ""):
		return "it is the name of a built-in type."
	if ReservedNames.GLOBAL_CONSTANTS.has(name):
		return "it is the name of a global constant."
	if ReservedNames.GDSCRIPT_RESERVED.has(name):
		return "it is a GDScript keyword or built-in constant."
	return ""


static func _suggest_name(name: String) -> String:
	var base: String = ""
	for c: String in name:
		if (c >= "a" and c <= "z") or (c >= "A" and c <= "Z") or (c >= "0" and c <= "9") or c == "_":
			base += c
	if base.is_empty() or (base[0] >= "0" and base[0] <= "9"):
		base = "My" + base
	var candidate: String = base + "Autoload"
	if autoload_name_problem(candidate).is_empty():
		return candidate
	return "MyAutoload"


## invalid_params when the file cannot be autoloaded, or null. Scripts must
## extend Node; C# scripts cannot be inspected without the .NET editor and
## are accepted as they are.
static func _check_autoload_target(path: String, extension: String) -> Errors.McpError:
	if extension == "cs":
		return null
	var loaded: Resource = ResourceLoader.load(path)
	if extension == "tscn" or extension == "scn":
		var scene: PackedScene = loaded as PackedScene
		if scene == null or not scene.can_instantiate():
			return Errors.invalid_params("%s could not be loaded as a scene." % path, "Open the scene in the editor to see what is wrong with it.")
		return null
	var script: Script = loaded as Script
	if script == null:
		return Errors.invalid_params("%s could not be loaded as a script." % path, "Fix the script's errors first; validate it in the script editor.")
	var base: String = str(script.get_instance_base_type())
	if base.is_empty():
		return Errors.invalid_params("%s has errors, so its base class is unknown." % path, "Fix the script's errors first; validate it in the script editor.")
	if base != "Node" and not ClassDB.is_parent_class(base, "Node"):
		return Errors.invalid_params(
			"%s extends %s, which is not a Node; Godot can only autoload nodes." % [path, base],
			"Make the script extend Node (or a Node subclass), or autoload a scene."
		)
	return null


# --- remove_autoload -------------------------------------------------------


## Removes an autoload and saves project.godot. Returns {"name", "path",
## "singleton", "removed": true}.
func remove_autoload(params: Dictionary) -> Variant:
	var name_param: Variant = Params.required_string(params, "name")
	if name_param is Errors.McpError:
		return name_param
	var name: String = name_param
	var key: String = AUTOLOAD_PREFIX + name
	if not ProjectSettings.has_setting(key):
		var names: Array = []
		for entry: Dictionary in ProjectCommands.autoloads():
			names.append(entry["name"])
		var hint: String = "The project has no autoloads."
		if not names.is_empty():
			hint = "Existing autoloads: %s." % ", ".join(PackedStringArray(names))
		return Errors.not_found("There is no autoload named %s." % name, hint, {"name": name, "autoloads": names})
	var entry: Dictionary = _autoload_entry(name)
	ProjectSettings.clear(key)
	var err: Error = ProjectSettings.save()
	EditorUi.refresh_autoloads()
	EditorUi.refresh_project_settings()
	if err != OK:
		return Errors.internal(
			"The autoload was removed in the editor but project.godot could not be saved: %s." % error_string(err),
			"Check that project.godot is writable."
		)
	return {"name": name, "path": entry.get("path", ""), "singleton": entry.get("singleton", false), "removed": true}


## {"name", "path", "singleton"} of an autoload, or {} when there is none.
static func _autoload_entry(name: String) -> Dictionary:
	for entry: Dictionary in ProjectCommands.autoloads():
		if str(entry["name"]) == name:
			return entry
	return {}


## Position of an autoload in the project's autoload order (0 is first), or
## -1.
static func _autoload_index(name: String) -> int:
	var list: Array = ProjectCommands.autoloads()
	for i: int in list.size():
		var entry: Dictionary = list[i]
		if str(entry["name"]) == name:
			return i
	return -1
