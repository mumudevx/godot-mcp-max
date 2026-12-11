@tool
extends RefCounted
## Theme tools: create_theme, set_theme_color, set_theme_constant,
## set_theme_font_size, set_theme_stylebox and get_theme_info.
##
## A theme file follows the file-resource rules (core/resource_files.gd):
## the editor's loaded copy is shared by every open scene that uses it, so
## an edit shows in those scenes at once; each edit is one step in the
## editor's global history whose do and undo call the Theme's own setters
## and save the file. A per-control override (theme_override_<kind>/<name>)
## is a property of a scene node: one step in the scene's history.
## Item lookup and sources: core/theme_data.gd.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const Undo := preload("res://addons/godot_mcp_max/core/undo.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")
const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")
const ResourceFiles := preload("res://addons/godot_mcp_max/core/resource_files.gd")
const ThemeData := preload("res://addons/godot_mcp_max/core/theme_data.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")

const MAX_ITEMS: int = 200
const PRESETS: PackedStringArray = ["dark", "light"]

var _log_buffer: LogBuffer = null


func _init(log_buffer: LogBuffer) -> void:
	_log_buffer = log_buffer


func register(router: CommandRouter) -> void:
	router.register("create_theme", create_theme)
	router.register("set_theme_color", func(params: Dictionary) -> Variant: return await _set_items("colors", params))
	router.register("set_theme_constant", func(params: Dictionary) -> Variant: return await _set_items("constants", params))
	router.register("set_theme_font_size", func(params: Dictionary) -> Variant: return await _set_items("font_sizes", params))
	router.register("set_theme_stylebox", func(params: Dictionary) -> Variant: return await _set_items("styleboxes", params))
	router.register("get_theme_info", get_theme_info)


static func _finish(result: Dictionary, fields: Variant, flags: Variant) -> Dictionary:
	if fields is Dictionary:
		var field_values: Dictionary = fields
		result.merge(field_values)
	if flags is Dictionary:
		var flag_fields: Dictionary = flags
		result.merge(flag_fields)
	return result


## Loads a theme file for editing. Returns [path, Theme] or an error.
static func _theme_file(raw: Variant, key: String) -> Variant:
	if not raw is String or str(raw).is_empty():
		return Errors.invalid_params("%s must be the res:// path of a theme file (.tres)." % key)
	var checked: Variant = ResourceFiles.existing_path(str(raw), false)
	if checked is Errors.McpError:
		var err: Errors.McpError = checked
		if err.code == "not_found":
			err.hint = "Create it with create_theme."
		return err
	var path: String = checked
	var loaded: Resource = ResourceLoader.load(path)
	if not loaded is Theme:
		return Errors.invalid_params("%s is a %s, not a Theme." % [path, loaded.get_class() if loaded != null else "file Godot cannot load"])
	return [path, loaded]


# --- set_theme_color / constant / font_size / stylebox ------------------------------


## The requested items: [{"type", "name", "value", "remove", "key"}] or an
## error.
static func _requests(kind: String, params: Dictionary) -> Variant:
	var remove_all: Variant = Params.optional_bool(params, "remove", false)
	if remove_all is Errors.McpError:
		return remove_all
	var out: Array = []
	var type: String = str(params.get("type", "")) if params.get("type") is String else ""
	if params.get("type") != null and not params.get("type") is String:
		return Errors.invalid_params("type must be a string: a Control class or a type variation.")
	if params.get("items") != null:
		if params.get("name") != null or params.get("states") != null:
			return Errors.invalid_params("Pass items, or name with value, not both.")
		if not params["items"] is Array or str(params["items"]) == "[]":
			return Errors.invalid_params("items must be a non-empty list of {\"type\", \"name\", \"value\"} (or \"remove\": true).")
		var list: Array = params["items"]
		if list.size() > MAX_ITEMS:
			return Errors.invalid_params("items may hold at most %d entries." % MAX_ITEMS)
		for i: int in list.size():
			if not list[i] is Dictionary:
				return Errors.invalid_params("items[%d] must be {\"type\", \"name\", \"value\"}." % i)
			var item: Dictionary = list[i]
			var item_remove: bool = item.get("remove") == true or remove_all == true
			if not item.get("name") is String:
				return Errors.invalid_params("items[%d].name is required." % i)
			if not item_remove and not item.has("value"):
				return Errors.invalid_params("items[%d].value is required (or \"remove\": true)." % i)
			out.append({"type": str(item.get("type", type)), "name": str(item["name"]), "value": item.get("value"), "remove": item_remove, "key": "items[%d]" % i})
		return out
	if params.get("states") != null:
		if kind != "styleboxes":
			return Errors.invalid_params("states is a set_theme_stylebox input.")
		if not params["states"] is Dictionary or str(params["states"]) == "{}":
			return Errors.invalid_params("states must be {\"normal\": {...}, \"hover\": {...}, ...}: stylebox names and values.")
		var states: Dictionary = params["states"]
		for state: Variant in states:
			out.append({"type": type, "name": str(state), "value": states[state], "remove": remove_all == true or states[state] == null, "key": "states.%s" % str(state)})
		return out
	if not params.get("name") is String or str(params["name"]).is_empty():
		return Errors.invalid_params("name is required (or items, or states for styleboxes).")
	if remove_all != true and not params.has("value"):
		return Errors.invalid_params("value is required (or remove: true).")
	out.append({"type": type, "name": str(params["name"]), "value": params.get("value"), "remove": remove_all == true, "key": "value"})
	return out


func _set_items(kind: String, params: Dictionary) -> Variant:
	var has_theme: bool = params.get("theme") != null
	var has_path: bool = params.get("path") != null
	if has_theme == has_path:
		return Errors.invalid_params(
			"Pass either theme (a theme file: change the theme) or path (a Control in the open scene: a per-control override).",
			"For example {\"theme\": \"res://ui/main_theme.tres\", \"type\": \"Button\", \"name\": \"font_color\", \"value\": \"#ffffff\"}."
		)
	var allow_new: Variant = Params.optional_bool(params, "allow_new", false)
	if allow_new is Errors.McpError:
		return allow_new
	var requested: Variant = _requests(kind, params)
	if requested is Errors.McpError:
		return requested
	var requests: Array = requested
	var new_names: bool = allow_new == true
	if has_theme:
		return await _set_in_file(kind, params, requests, new_names)
	return await _set_override(kind, params, requests, new_names)


func _set_in_file(kind: String, params: Dictionary, requests: Array, allow_new: bool) -> Variant:
	var base_type: String = ""
	if params.get("base_type") != null:
		if not params["base_type"] is String or str(params["base_type"]).is_empty():
			return Errors.invalid_params("base_type must be the type a variation builds on, for example \"Label\".")
		base_type = str(params["base_type"])
	var loaded: Variant = _theme_file(params["theme"], "theme")
	if loaded is Errors.McpError:
		return loaded
	var pair: Array = loaded
	var path: String = pair[0]
	var theme: Theme = pair[1]
	var writable: Variant = Paths.check_writable(path)
	if writable is Errors.McpError:
		return writable
	if ResourceFiles.is_imported(path):
		return Errors.invalid_params("%s is an imported asset; edits would be lost on the next import." % path)
	if not base_type.is_empty():
		for request: Dictionary in requests:
			if ThemeData.is_theme_class(str(request["type"])):
				return Errors.invalid_params("base_type declares a type variation, but %s is a class." % str(request["type"]), "Use a new type name (for example \"HeaderLabel\") with base_type.")
	var plans: Array = []
	# Styleboxes set earlier in this call, for copy_from.
	var pending: Dictionary = {}
	for request: Dictionary in requests:
		var type: String = request["type"]
		var name: String = request["name"]
		var key: String = request["key"]
		var removing: bool = request["remove"] == true
		var bad: Errors.McpError = ThemeData.check_name(theme, kind, type, name, base_type, allow_new or removing, key)
		if bad != null:
			return bad
		var old: Variant = ThemeData.theme_get(theme, kind, name, type)
		var value: Variant = null
		if request["remove"] != true:
			var lookup: Callable = func(copy_type: String, copy_name: String) -> Variant:
				var from_type: String = copy_type if not copy_type.is_empty() else type
				if pending.has(from_type + "/" + copy_name):
					return pending[from_type + "/" + copy_name]
				if theme.has_stylebox(copy_name, from_type):
					return theme.get_stylebox(copy_name, from_type)
				return ThemeDB.get_default_theme().get_stylebox(copy_name, from_type) if ThemeDB.get_default_theme().has_stylebox(copy_name, from_type) else null
			value = ThemeData.parse_value(kind, request["value"], key, lookup)
			if value is Errors.McpError:
				return value
		pending[type + "/" + name] = value
		plans.append({"type": type, "name": name, "old": old, "new": value, "remove": request["remove"] == true})
	var variations: Array = []
	if not base_type.is_empty():
		var seen: Dictionary = {}
		for plan: Dictionary in plans:
			var type_name: String = plan["type"]
			if seen.has(type_name):
				continue
			seen[type_name] = true
			var old_base: String = str(theme.get_type_variation_base(type_name))
			if old_base != base_type:
				variations.append([type_name, old_base])
	var changed: Array = []
	for plan: Dictionary in plans:
		if plan["remove"]:
			if plan["old"] != null:
				changed.append(plan)
		elif not _same(plan["old"], plan["new"]):
			changed.append(plan)
	var undo_action: Variant = null
	var saved: bool = false
	if not changed.is_empty() or not variations.is_empty():
		var label: String = "%s %s" % [str(changed[0]["type"]), str(changed[0]["name"])] if changed.size() == 1 else "%d theme items" % changed.size()
		if changed.is_empty():
			label = "type variation"
		var action: String = "Set %s on %s" % [label, path.get_file()]
		var manager: EditorUndoRedoManager = EditorInterface.get_editor_undo_redo()
		var saver: ResourceFiles.Saver = ResourceFiles.Saver.new()
		var data_type: int = ThemeData.data_type(kind)
		manager.create_action(action, UndoRedo.MERGE_DISABLE, theme)
		for variation: Array in variations:
			manager.add_do_method(theme, "set_type_variation", variation[0], base_type)
			if str(variation[1]).is_empty():
				manager.add_undo_method(theme, "clear_type_variation", variation[0])
			else:
				manager.add_undo_method(theme, "set_type_variation", variation[0], variation[1])
		for plan: Dictionary in changed:
			if plan["remove"]:
				manager.add_do_method(theme, "clear_theme_item", data_type, plan["name"], plan["type"])
			else:
				manager.add_do_method(theme, "set_theme_item", data_type, plan["name"], plan["type"], plan["new"])
			if plan["old"] == null:
				manager.add_undo_method(theme, "clear_theme_item", data_type, plan["name"], plan["type"])
			else:
				manager.add_undo_method(theme, "set_theme_item", data_type, plan["name"], plan["type"], plan["old"])
		# Types the call adds go away on undo (clearing an item keeps its
		# type in the theme's type list).
		var known_types: PackedStringArray = theme.get_type_list()
		var new_types: Dictionary = {}
		for plan: Dictionary in changed:
			if not known_types.has(str(plan["type"])):
				new_types[str(plan["type"])] = true
		for variation: Array in variations:
			if not known_types.has(str(variation[0])):
				new_types[str(variation[0])] = true
		# remove_type also drops the variations based on the type; they are
		# declared again.
		for type_name: Variant in new_types:
			manager.add_undo_method(theme, "remove_type", type_name)
			for based: StringName in theme.get_type_variation_list(StringName(str(type_name))):
				manager.add_undo_method(theme, "set_type_variation", based, type_name)
		manager.add_do_method(saver, "save", theme, path)
		manager.add_undo_method(saver, "save", theme, path)
		manager.commit_action()
		undo_action = action
		if saver.last_error != OK:
			return Errors.internal(
				"%s was changed in the editor but could not be saved: %s." % [path, error_string(saver.last_error)],
				"Check that the file is writable; the change is on the undo history.",
				{"theme": path, "undo_action": action}
			)
		saved = true
		await EditorFiles.file_written(path)
	var changes: Array = []
	for plan: Dictionary in plans:
		var entry: Dictionary = {
			"type": plan["type"],
			"name": plan["name"],
			"old_value": ThemeData.value_json(kind, plan["old"]),
			"value": ThemeData.value_json(kind, ThemeData.theme_get(theme, kind, str(plan["name"]), str(plan["type"]))),
		}
		if not changed.has(plan):
			entry["unchanged"] = true
		changes.append(entry)
	var out: Dictionary = {"theme": path, "changes": changes, "saved": saved, "undo_action": undo_action, "used_by_open_scenes": ResourceFiles.open_scenes_using(theme)}
	if not variations.is_empty():
		var declared: Array = []
		for variation: Array in variations:
			declared.append({"type": variation[0], "base_type": base_type})
		out["variations"] = declared
	return out


static func _same(a: Variant, b: Variant) -> bool:
	if a is Object or b is Object:
		return a == b
	return typeof(a) == typeof(b) and a == b


func _set_override(kind: String, params: Dictionary, requests: Array, allow_new: bool) -> Variant:
	if params.get("base_type") != null:
		return Errors.invalid_params("base_type declares a type variation in a theme file; it does not apply to a per-control override.")
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var resolved: Variant = SceneAccess.resolve(root, str(params["path"]), "path")
	if resolved is Errors.McpError:
		return resolved
	var node: Node = resolved
	var label: String = SceneAccess.node_path(root, node)
	if not node is Control:
		return Errors.invalid_params(
			"%s is a %s; theme overrides belong to Control nodes." % [label, node.get_class()],
			"Pass the path of a Control, or change a theme file with theme."
		)
	var control: Control = node
	var themes: Array = []
	for pair: Array in ThemeData.theme_owners(control):
		themes.append(pair[1])
	var names: PackedStringArray = ThemeData.control_names(control, kind, themes)
	var plans: Array = []
	for request: Dictionary in requests:
		var name: String = request["name"]
		var key: String = request["key"]
		if not allow_new and request["remove"] != true and not names.has(name):
			return Errors.invalid_params(
				"%s (%s) has no %s named %s." % [label, control.get_class(), ThemeData.singular(kind), name],
				"Its %s: %s. Pass allow_new: true to set it anyway." % [kind, ", ".join(names)],
				{"names": Array(names)}
			)
		var property: String = ThemeData.override_property(kind, name)
		var old: Variant = control.get(property)
		var value: Variant = null
		if request["remove"] != true:
			var lookup: Callable = func(copy_type: String, copy_name: String) -> Variant:
				if copy_type.is_empty():
					return control.get_theme_stylebox(copy_name)
				return control.get_theme_stylebox(copy_name, copy_type)
			value = ThemeData.parse_value(kind, request["value"], key, lookup)
			if value is Errors.McpError:
				return value
		plans.append({"name": name, "property": property, "old": old, "new": value})
	var changed: Array = []
	for plan: Dictionary in plans:
		if not _same(plan["old"], plan["new"]):
			changed.append(plan)
	var fields: Dictionary = {"scene": SceneAccess.path_or_null(root), "unsaved": SceneAccess.is_unsaved(root), "undo_action": null}
	if not changed.is_empty():
		var what: String = "%s override" % str(changed[0]["name"]) if changed.size() == 1 else "%d theme overrides" % changed.size()
		var step: Undo.Step = Undo.begin("Set %s on %s" % [what, str(control.name)], root)
		for plan: Dictionary in changed:
			var property_name: StringName = StringName(str(plan["property"]))
			step.manager.add_do_property(control, property_name, plan["new"])
			step.manager.add_undo_property(control, property_name, plan["old"])
		fields = step.commit()
	var changes: Array = []
	for plan: Dictionary in plans:
		var entry: Dictionary = {
			"type": str(control.theme_type_variation) if not str(control.theme_type_variation).is_empty() else control.get_class(),
			"name": plan["name"],
			"property": plan["property"],
			"old_value": ThemeData.value_json(kind, plan["old"]),
			"value": ThemeData.value_json(kind, control.get(str(plan["property"]))),
		}
		if not changed.has(plan):
			entry["unchanged"] = true
		changes.append(entry)
	return _finish({"path": label, "changes": changes}, fields, info["flags"])


# --- create_theme ---------------------------------------------------------------------


## Returns {"path", "uid", "created", "overwritten", "types", "items",
## "assigned_to"?, "project_theme"?} plus the edit fields of assign_to.
func create_theme(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	for key: String in ["overwrite", "set_as_project_theme", "allow_new"]:
		var flag: Variant = Params.optional_bool(params, key, false)
		if flag is Errors.McpError:
			return flag
	var preset: Variant = Params.optional_enum(params, "preset", "", PRESETS)
	if preset is Errors.McpError:
		return preset
	var writable: Variant = Paths.check_writable(str(path_param))
	if writable is Errors.McpError:
		return writable
	var path: String = writable
	if Paths.dir_exists(path):
		return Errors.invalid_params("%s is a folder." % path, "Name a theme file, for example %s/main_theme.tres." % path)
	if path.get_extension().is_empty():
		path += ".tres"
	if not path.get_extension().to_lower() in ["tres", "res"]:
		return Errors.invalid_params("A theme is saved as .tres (text) or .res (binary); got %s." % path)
	var exists: bool = Paths.file_exists(path)
	if exists and params.get("overwrite") != true:
		return Errors.already_exists("%s already exists." % path, "Pass overwrite: true to replace it, or change it with set_theme_color and the other setters.", {"path": path})
	var theme: Theme = Theme.new()
	if not str(preset).is_empty():
		ThemeData.apply_preset(theme, str(preset))
	if params.get("base_font") != null:
		var font: Variant = ThemeData.load_file(params["base_font"], "Font", "base_font", "a font file")
		if font is Errors.McpError:
			return font
		theme.default_font = font
	if params.get("base_font_size") != null:
		var size: Variant = Params.optional_int(params, "base_font_size", 16, 1, 4096)
		if size is Errors.McpError:
			return size
		theme.default_font_size = Params.whole(size)
	if params.get("base_scale") != null:
		if not (params["base_scale"] is float or params["base_scale"] is int) or Params.num(params["base_scale"]) <= 0.0:
			return Errors.invalid_params("base_scale must be a number above 0.")
		theme.default_base_scale = Params.num(params["base_scale"])
	if params.get("variations") != null:
		if not params["variations"] is Dictionary:
			return Errors.invalid_params("variations must be {\"<new type>\": \"<base type>\"}, for example {\"HeaderLabel\": \"Label\"}.")
		var declared: Dictionary = params["variations"]
		for variation: Variant in declared:
			if ThemeData.is_theme_class(str(variation)) or not declared[variation] is String or str(declared[variation]).is_empty():
				return Errors.invalid_params("variations.%s: a variation is a new type name mapped to the type it builds on, for example {\"HeaderLabel\": \"Label\"}." % str(variation))
			theme.set_type_variation(str(variation), str(declared[variation]))
	var allow_new: bool = params.get("allow_new") == true
	for kind: Variant in ThemeData.KINDS:
		var raw: Variant = params.get(str(kind))
		if raw == null:
			continue
		if not raw is Dictionary:
			return Errors.invalid_params("%s must be {\"<Type>\": {\"<name>\": value}}." % str(kind))
		var per_type: Dictionary = raw
		for type: Variant in per_type:
			if not per_type[type] is Dictionary:
				return Errors.invalid_params("%s.%s must be {\"<name>\": value}." % [str(kind), str(type)])
			var items: Dictionary = per_type[type]
			for name: Variant in items:
				var key: String = "%s.%s.%s" % [str(kind), str(type), str(name)]
				var bad: Errors.McpError = ThemeData.check_name(theme, str(kind), str(type), str(name), "", allow_new, key)
				if bad != null:
					return bad
				var type_text: String = str(type)
				var lookup: Callable = func(copy_type: String, copy_name: String) -> Variant:
					var from_type: String = copy_type if not copy_type.is_empty() else type_text
					if theme.has_stylebox(copy_name, from_type):
						return theme.get_stylebox(copy_name, from_type)
					return ThemeDB.get_default_theme().get_stylebox(copy_name, from_type) if ThemeDB.get_default_theme().has_stylebox(copy_name, from_type) else null
				var value: Variant = ThemeData.parse_value(str(kind), items[name], key, lookup)
				if value is Errors.McpError:
					return value
				theme.set_theme_item(ThemeData.data_type(str(kind)), str(name), type_text, value)
	# The control to assign to, checked before anything is written.
	var assign_root: Node = null
	var assign_control: Control = null
	var flags: Dictionary = {}
	if params.get("assign_to") != null:
		if not params["assign_to"] is String:
			return Errors.invalid_params("assign_to must be the path of a Control in the scene.")
		var target: Variant = await SceneAccess.target(params, _log_buffer)
		if target is Errors.McpError:
			return target
		var info: Dictionary = target
		assign_root = info["root"]
		flags = info["flags"]
		var resolved: Variant = SceneAccess.resolve(assign_root, str(params["assign_to"]), "assign_to")
		if resolved is Errors.McpError:
			return resolved
		if not resolved is Control:
			var other: Node = resolved
			return Errors.invalid_params("assign_to: %s is a %s; a theme goes on a Control (or Window)." % [SceneAccess.node_path(assign_root, other), other.get_class()])
		assign_control = resolved
	var dir_error: Error = DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	if dir_error != OK:
		return Errors.internal("Could not create the folder %s: %s." % [path.get_base_dir(), error_string(dir_error)])
	var err: Error = ResourceSaver.save(theme, path)
	if err != OK:
		return Errors.internal("Could not save %s: %s." % [path, error_string(err)])
	await EditorFiles.file_written(path)
	var saved_theme: Theme = theme
	if exists and ResourceLoader.has_cached(path):
		var cached: Resource = ResourceLoader.load(path)
		if cached is Theme and cached != theme:
			saved_theme = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)
	else:
		saved_theme = ResourceLoader.load(path)
	var types: Array = Array(saved_theme.get_type_list())
	types.sort()
	var out: Dictionary = {
		"path": path,
		"uid": ResourceFiles.uid_text(path),
		"created": true,
		"overwritten": exists,
		"types": types,
		"items": ThemeData.item_counts(saved_theme),
	}
	var fields: Dictionary = {}
	if assign_control != null:
		var step: Undo.Step = Undo.begin("Set theme of %s" % str(assign_control.name), assign_root)
		step.manager.add_do_property(assign_control, "theme", saved_theme)
		step.manager.add_undo_property(assign_control, "theme", assign_control.theme)
		fields = step.commit()
		out["assigned_to"] = SceneAccess.node_path(assign_root, assign_control)
	if params.get("set_as_project_theme") == true:
		var old_value: Variant = ProjectSettings.get_setting(ThemeData.PROJECT_THEME_SETTING, "")
		ProjectSettings.set_setting(ThemeData.PROJECT_THEME_SETTING, path)
		var save_error: Error = ProjectSettings.save()
		if save_error != OK:
			ProjectSettings.set_setting(ThemeData.PROJECT_THEME_SETTING, old_value)
			return Errors.internal("The theme was saved, but project.godot could not be saved: %s." % error_string(save_error), "", out)
		EditorUi.refresh_project_settings()
		out["project_theme"] = {
			"setting": ThemeData.PROJECT_THEME_SETTING,
			"value": path,
			"old_value": old_value,
			"note": "The game uses the project theme at once; the editor applies a changed gui/theme/custom to its 2D view after a restart (the setting needs one).",
		}
	return _finish(out, fields, flags)


# --- get_theme_info ---------------------------------------------------------------------


## A theme file: {"theme", "default_font", "default_font_size",
## "default_base_scale", "types", "used_by"}. A control: {"path", "class",
## "theme_type_variation", "items": [{"kind", "name", "value", "source"}]}.
func get_theme_info(params: Dictionary) -> Variant:
	var include_default: Variant = Params.optional_bool(params, "include_default", false)
	if include_default is Errors.McpError:
		return include_default
	var type_filter: Variant = Params.optional_string(params, "type", "")
	if type_filter is Errors.McpError:
		return type_filter
	var kind_filter: Variant = Params.optional_enum(params, "kind", "", PackedStringArray(ThemeData.KINDS.keys()))
	if kind_filter is Errors.McpError:
		return kind_filter
	if params.get("theme") != null and params.get("path") != null:
		return Errors.invalid_params("Pass theme (a theme file) or path (a Control), not both.")
	if params.get("path") != null:
		var with_default: bool = include_default == true
		return await _control_info(params, with_default, str(kind_filter))
	var file_raw: Variant = params.get("theme")
	if file_raw == null:
		var project_path: String = ThemeData.project_theme_path()
		if project_path.is_empty():
			return Errors.invalid_params(
				"Pass theme (a theme file) or path (a Control); the project has no project theme (gui/theme/custom) to show instead.",
				"Make a theme with create_theme."
			)
		file_raw = project_path
	var loaded: Variant = _theme_file(file_raw, "theme")
	if loaded is Errors.McpError:
		return loaded
	var pair: Array = loaded
	var path: String = pair[0]
	var theme: Theme = pair[1]
	var types: Array = []
	var type_names: Array = Array(theme.get_type_list())
	type_names.sort()
	if not str(type_filter).is_empty():
		if not type_names.has(str(type_filter)) and include_default != true:
			return Errors.not_found("%s defines nothing for %s." % [path, str(type_filter)], "Its types: %s." % ", ".join(PackedStringArray(type_names)), {"types": type_names})
		type_names = [str(type_filter)]
	for type: Variant in type_names:
		var entry: Dictionary = {"type": type}
		var base: String = str(theme.get_type_variation_base(str(type)))
		if not base.is_empty():
			entry["base_type"] = base
		entry.merge(ThemeData.type_items(theme, str(type)))
		if include_default == true and ThemeData.is_theme_class(str(type)):
			entry["defaults"] = ThemeData.type_items(ThemeDB.get_default_theme(), str(type))
		types.append(entry)
	var out: Dictionary = {
		"theme": path,
		"default_font": VariantCodec.encode(theme.default_font) if theme.default_font != null else null,
		"default_font_size": null,
		"default_base_scale": null,
		"types": types,
		"used_by": _used_by(theme, path),
	}
	if theme.has_default_font_size():
		out["default_font_size"] = theme.default_font_size
	if theme.has_default_base_scale():
		out["default_base_scale"] = theme.default_base_scale
	return out


## Open-scene controls whose theme is this file, and the project setting.
static func _used_by(theme: Theme, path: String) -> Array:
	var out: Array = []
	for scene_path: Variant in SceneAccess.open_scene_paths():
		var root: Node = SceneAccess.find_open_root(str(scene_path))
		if root == null:
			continue
		var stack: Array[Node] = [root]
		while not stack.is_empty():
			var node: Node = stack.pop_back()
			if (node is Control or node is Window) and node.get("theme") == theme:
				out.append({"scene": scene_path, "path": SceneAccess.node_path(root, node)})
			for child: Node in node.get_children():
				if child.owner != null or child == root:
					stack.append(child)
	if ThemeData.project_theme_path() == path:
		out.append({"project_setting": ThemeData.PROJECT_THEME_SETTING})
	return out


func _control_info(params: Dictionary, include_default: bool, kind_filter: String) -> Variant:
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var resolved: Variant = SceneAccess.resolve(root, str(params["path"]), "path")
	if resolved is Errors.McpError:
		return resolved
	var node: Node = resolved
	if not node is Control:
		return Errors.invalid_params("%s is a %s, not a Control." % [SceneAccess.node_path(root, node), node.get_class()])
	var control: Control = node
	var themes: Array = []
	for pair: Array in ThemeData.theme_owners(control):
		themes.append(pair[1])
	var project: Theme = ThemeData.project_theme()
	if project != null:
		themes.append(project)
	var items: Array = []
	for kind: Variant in ThemeData.KINDS:
		if not kind_filter.is_empty() and str(kind) != kind_filter:
			continue
		var names: Dictionary = {}
		for name: String in ThemeData.control_names(control, str(kind), themes):
			names[name] = true
		for name: Variant in _override_names(control, str(kind)):
			names[name] = true
		var sorted: Array = names.keys()
		sorted.sort()
		for name: Variant in sorted:
			var source: String = ThemeData.item_source(root, control, str(kind), str(name))
			if not include_default and (source == "default theme" or source == "none"):
				continue
			# The editor applies a changed project theme after a restart, so
			# its values are read from the theme itself.
			var value: Variant = ThemeData.control_value(control, str(kind), str(name))
			if source == "project theme":
				for type: String in ThemeData.control_types(control, themes):
					if project.has_theme_item(ThemeData.data_type(str(kind)), str(name), type):
						value = project.get_theme_item(ThemeData.data_type(str(kind)), str(name), type)
						break
			items.append({
				"kind": kind,
				"name": name,
				"value": ThemeData.value_json(str(kind), value),
				"source": source,
			})
	var out: Dictionary = {
		"path": SceneAccess.node_path(root, control),
		"class": control.get_class(),
		"theme_type_variation": str(control.theme_type_variation),
		"types": Array(ThemeData.control_types(control, themes)),
		"theme_owners": _owners_json(root, control),
		"project_theme": null,
		"items": items,
	}
	if project != null:
		out["project_theme"] = project.resource_path
	return _finish(out, {}, info["flags"])


static func _override_names(control: Control, kind: String) -> Array:
	var prefix: String = ThemeData.override_property(kind, "")
	var out: Array = []
	for property: Dictionary in control.get_property_list():
		var name: String = property["name"]
		if name.begins_with(prefix) and control.get(name) != null:
			out.append(name.trim_prefix(prefix))
	return out


static func _owners_json(root: Node, control: Control) -> Array:
	var out: Array = []
	for pair: Array in ThemeData.theme_owners(control):
		var owner_node: Node = pair[0]
		var theme: Theme = pair[1]
		var file: String = theme.resource_path
		var entry: Dictionary = {"path": SceneAccess.node_path(root, owner_node), "theme": null}
		if not file.is_empty() and not file.contains("::"):
			entry["theme"] = file
		out.append(entry)
	return out
