@tool
extends RefCounted
## Checking tools: validate_script, lint_gdscript, get_class_reference.
##
## Diagnostics come from core/gd_diagnostics.gd (the editor's GDScript
## language server, or a throwaway compile when it is not available). Class
## reference text comes from ClassDB and core/class_docs.gd.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const NodeRules := preload("res://addons/godot_mcp_max/core/node_rules.gd")
const ScriptText := preload("res://addons/godot_mcp_max/core/script_text.gd")
const ScriptFiles := preload("res://addons/godot_mcp_max/core/script_files.gd")
const GdDiagnostics := preload("res://addons/godot_mcp_max/core/gd_diagnostics.gd")
const ClassDocs := preload("res://addons/godot_mcp_max/core/class_docs.gd")
const ProjectCommands := preload("res://addons/godot_mcp_max/commands/project_commands.gd")

const MAX_CODE_BYTES: int = 1024 * 1024
const LINT_FILE_NAME: String = "__mcp_max_lint__.gd"
const SECTIONS: PackedStringArray = ["methods", "properties", "signals", "constants", "enums", "theme_items"]
const MAX_SECTION_LIMIT: int = 1000
const MAX_CLASS_SUGGESTIONS: int = 5
const MAX_INHERIT_DEPTH: int = 64

var _diagnostics: GdDiagnostics = null
var _docs: ClassDocs = null


func _init(diagnostics: GdDiagnostics, docs: ClassDocs) -> void:
	_diagnostics = diagnostics
	_docs = docs


func register(router: CommandRouter) -> void:
	router.register("validate_script", validate_script)
	router.register("lint_gdscript", lint_gdscript)
	router.register("get_class_reference", get_class_reference)


# --- validate_script ---------------------------------------------------------


## Returns {"path", "valid", "errors": [{"line", "column"?, "message"}],
## "diagnostics"}. valid is null with a reason when the engine cannot decide.
func validate_script(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var path: Variant = ScriptFiles.script_path(str(path_param), false)
	if path is Errors.McpError:
		return path
	var file: Variant = ScriptFiles.read(str(path))
	if file is Errors.McpError:
		return file
	var info: Dictionary = file
	var diagnosis: Dictionary = await _diagnostics.diagnose(str(path), str(info["text"]))
	var result: Dictionary = {"path": path, "valid": diagnosis["valid"], "errors": diagnosis["errors"], "diagnostics": diagnosis["backend"]}
	if diagnosis.has("fallback_reason"):
		result["fallback_reason"] = diagnosis["fallback_reason"]
	return result


# --- lint_gdscript -----------------------------------------------------------


## Returns {"path"?, "valid", "errors", "warnings", "indentation",
## "diagnostics", "warnings_checked"?}.
func lint_gdscript(params: Dictionary) -> Variant:
	var path_given: bool = params.get("path") != null
	var code_given: bool = params.get("code") != null
	if path_given == code_given:
		return Errors.invalid_params(
			"Pass exactly one of path and code.",
			"path checks a file on disk; code checks text that is not written anywhere."
		)
	var text: String = ""
	var check_path: String = ""
	var result: Dictionary = {}
	if path_given:
		if params.get("base_path") != null:
			return Errors.invalid_params("base_path only applies to code.", "A file on disk resolves its preloads from its own folder.")
		var path_param: Variant = Params.required_string(params, "path")
		if path_param is Errors.McpError:
			return path_param
		var path: Variant = ScriptFiles.script_path(str(path_param), false)
		if path is Errors.McpError:
			return path
		var file: Variant = ScriptFiles.read(str(path))
		if file is Errors.McpError:
			return file
		var info: Dictionary = file
		text = info["text"]
		check_path = path
		result["path"] = path
	else:
		if not params.get("code") is String:
			return Errors.invalid_params("code must be a string.")
		text = params["code"]
		if text.to_utf8_buffer().size() > MAX_CODE_BYTES:
			return Errors.invalid_params("code may be at most %d bytes." % MAX_CODE_BYTES)
		var base: Variant = _lint_path(params.get("base_path"))
		if base is Errors.McpError:
			return base
		check_path = base
	var diagnosis: Dictionary = await _diagnostics.diagnose(check_path, text)
	result["valid"] = diagnosis["valid"]
	result["errors"] = diagnosis["errors"]
	result["warnings"] = diagnosis["warnings"]
	result["diagnostics"] = diagnosis["backend"]
	if diagnosis.get("warnings_checked") != true:
		result["warnings_checked"] = false
	if diagnosis.has("fallback_reason"):
		result["fallback_reason"] = diagnosis["fallback_reason"]
	var settings: EditorSettings = EditorInterface.get_editor_settings()
	var indent_type: int = settings.get_setting("text_editor/behavior/indent/type")
	var indent_setting: int = settings.get_setting("text_editor/behavior/indent/size")
	var use_spaces: bool = indent_type == 1
	var indent_size: int = maxi(1, indent_setting)
	result["indentation"] = ScriptText.indentation(text, use_spaces, indent_size)
	return result


## The path code is checked as: base_path when it names a .gd file, a file in
## base_path when it names a folder, or a file in res:// by default.
static func _lint_path(raw: Variant) -> Variant:
	if raw == null:
		return Paths.join(Paths.ROOT, LINT_FILE_NAME)
	if not raw is String or str(raw).is_empty():
		return Errors.invalid_params("base_path must be a non-empty string.")
	var normalized: Variant = Paths.normalize(str(raw))
	if normalized is Errors.McpError:
		return normalized
	var path: String = normalized
	if path.get_extension().to_lower() == ScriptFiles.SCRIPT_EXTENSION:
		return path
	if Paths.file_exists(path):
		return Errors.invalid_params("base_path %s is neither a folder nor a .gd file." % path)
	return Paths.join(path, LINT_FILE_NAME)


# --- get_class_reference -----------------------------------------------------


## Returns {"class", "kind", "inherits", "brief"?, "description"?, <sections>,
## "totals", "truncated", "descriptions", "godot_version"}.
func get_class_reference(params: Dictionary) -> Variant:
	var class_param: Variant = Params.required_string(params, "class")
	if class_param is Errors.McpError:
		return class_param
	var member_param: Variant = Params.optional_string(params, "member", "")
	if member_param is Errors.McpError:
		return member_param
	var sections_param: Variant = Params.optional_string_array(params, "sections", SECTIONS, SECTIONS.size())
	if sections_param is Errors.McpError:
		return sections_param
	var sections: PackedStringArray = sections_param
	if sections.is_empty():
		return Errors.invalid_params("sections must name at least one of %s; leave it out for all." % ", ".join(SECTIONS))
	for section: String in sections:
		if not SECTIONS.has(section):
			return Errors.invalid_params("Unknown section %s; sections are %s." % [section, ", ".join(SECTIONS)], "", {"allowed": Array(SECTIONS)})
	var inherited: Variant = Params.optional_bool(params, "include_inherited", false)
	if inherited is Errors.McpError:
		return inherited
	var limit: Variant = Params.optional_int(params, "limit", 100, 1, MAX_SECTION_LIMIT)
	if limit is Errors.McpError:
		return limit
	var class_text: String = str(class_param).strip_edges()
	var have_docs: bool = await _docs.ensure()
	var include_inherited: bool = inherited
	var filter: String = str(member_param).to_lower()
	var class_ref: Dictionary = {}
	if ClassDB.class_exists(class_text):
		class_ref = _engine_reference(class_text, sections, include_inherited, filter, have_docs)
	elif have_docs and _docs.is_builtin(class_text):
		class_ref = _builtin_reference(class_text, sections, filter)
	elif not NodeRules.global_class(class_text).is_empty():
		var script_ref: Variant = _script_reference(class_text, sections, include_inherited, filter, have_docs)
		if script_ref is Errors.McpError:
			return script_ref
		class_ref = script_ref
	else:
		var suggestions: Array = _suggest(class_text, have_docs)
		var hint: String = "Use an engine class (Node2D), a built-in type (Vector2) or a class_name of the project."
		if not suggestions.is_empty():
			hint = "Did you mean %s?" % ", ".join(PackedStringArray(suggestions))
		return Errors.not_found("There is no class named %s." % class_text, hint, {"class": class_text, "suggestions": suggestions})
	var max_items: int = limit
	var totals: Dictionary = {}
	var truncated: bool = false
	for section: String in sections:
		var items: Array = class_ref.get(section, [])
		totals[section] = items.size()
		if items.size() > max_items:
			class_ref[section] = items.slice(0, max_items)
			truncated = true
	class_ref["totals"] = totals
	class_ref["truncated"] = truncated
	class_ref["godot_version"] = ProjectCommands.godot_version_string()
	if not class_ref.has("descriptions"):
		class_ref["descriptions"] = false
	if class_ref.get("descriptions") == false and not have_docs:
		class_ref["descriptions_unavailable"] = _docs.failed_reason()
	return class_ref


func _suggest(text: String, have_docs: bool) -> Array:
	var candidates: PackedStringArray = ClassDB.get_class_list()
	for entry: Dictionary in ProjectSettings.get_global_class_list():
		candidates.append(str(entry.get("class", "")))
	if have_docs:
		candidates.append_array(_docs.builtin_names())
	var wanted: String = text.to_lower()
	var scored: Array = []
	for candidate: String in candidates:
		var score: float = wanted.similarity(candidate.to_lower())
		if score > 0.3:
			scored.append([score, candidate])
	scored.sort_custom(func(a: Array, b: Array) -> bool:
		var sa: float = a[0]
		var sb: float = b[0]
		if sa != sb:
			return sa > sb
		var na: String = a[1]
		var nb: String = b[1]
		return na < nb)
	var out: Array = []
	for item: Array in scored.slice(0, MAX_CLASS_SUGGESTIONS):
		out.append(item[1])
	return out


static func _matches(name: String, filter: String) -> bool:
	return filter.is_empty() or name.to_lower().contains(filter)


## Engine class chain from class_text up (inclusive).
static func _engine_chain(class_text: String) -> PackedStringArray:
	var chain: PackedStringArray = PackedStringArray()
	var current: String = class_text
	while not current.is_empty() and chain.size() < MAX_INHERIT_DEPTH:
		chain.append(current)
		current = str(ClassDB.get_parent_class(current))
	return chain


func _engine_reference(class_text: String, sections: PackedStringArray, inherited: bool, filter: String, have_docs: bool) -> Dictionary:
	var chain: PackedStringArray = _engine_chain(class_text)
	var out: Dictionary = {"class": class_text, "kind": "engine", "inherits": Array(chain.slice(1))}
	if ClassDB.class_get_api_type(class_text) != ClassDB.API_CORE:
		out["editor_only"] = true
	if have_docs and _docs.has_class(class_text):
		var text: Dictionary = _docs.class_info(class_text)
		out["brief"] = text["brief"]
		out["description"] = text["description"]
		out["descriptions"] = true
	var owners: PackedStringArray = chain if inherited else PackedStringArray([class_text])
	for section: String in sections:
		var items: Array = []
		for owner: String in owners:
			items.append_array(_engine_section(owner, section, filter, have_docs, inherited))
		out[section] = items
	return out


func _engine_section(owner: String, section: String, filter: String, have_docs: bool, mark_owner: bool) -> Array:
	var items: Array = []
	match section:
		"methods":
			for method: Dictionary in ClassDB.class_get_method_list(owner, true):
				var name: String = str(method["name"])
				if _matches(name, filter):
					items.append(_method_entry(method))
		"properties":
			for prop: Dictionary in ClassDB.class_get_property_list(owner, true):
				var usage: int = prop["usage"]
				if usage & (PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP) != 0:
					continue
				var name: String = str(prop["name"])
				if _matches(name, filter):
					var entry: Dictionary = {"name": name, "type": _type_name(prop)}
					var setter: String = str(ClassDB.class_get_property_setter(owner, name))
					var getter: String = str(ClassDB.class_get_property_getter(owner, name))
					if not setter.is_empty():
						entry["setter"] = setter
					if not getter.is_empty():
						entry["getter"] = getter
					var default_value: Variant = ClassDB.class_get_property_default_value(owner, name)
					if default_value != null:
						entry["default"] = var_to_str(default_value)
					var hint: int = prop["hint"]
					if hint != PROPERTY_HINT_NONE and not str(prop["hint_string"]).is_empty():
						entry["hint_string"] = str(prop["hint_string"])
					items.append(entry)
		"signals":
			for sig: Dictionary in ClassDB.class_get_signal_list(owner, true):
				var name: String = str(sig["name"])
				if _matches(name, filter):
					items.append({"name": name, "signature": "%s(%s)" % [name, _arguments_text(_array(sig["args"]), [])]})
		"constants":
			for name: String in ClassDB.class_get_integer_constant_list(owner, true):
				if _matches(name, filter):
					var entry: Dictionary = {"name": name, "value": ClassDB.class_get_integer_constant(owner, name)}
					var enum_name: String = str(ClassDB.class_get_integer_constant_enum(owner, name, true))
					if not enum_name.is_empty():
						entry["enum"] = enum_name
					items.append(entry)
		"enums":
			for enum_name: String in ClassDB.class_get_enum_list(owner, true):
				var values: Dictionary = {}
				var any_match: bool = _matches(enum_name, filter)
				for constant: String in ClassDB.class_get_enum_constants(owner, enum_name, true):
					values[constant] = ClassDB.class_get_integer_constant(owner, constant)
					any_match = any_match or _matches(constant, filter)
				if any_match:
					items.append({"name": enum_name, "values": values, "bitfield": ClassDB.is_class_enum_bitfield(owner, enum_name, true)})
		"theme_items":
			items = _theme_items(owner, filter)
	for item: Dictionary in items:
		if mark_owner:
			item["class"] = owner
		if have_docs and section != "theme_items":
			var text: String = _docs.member_text(owner, section, str(item["name"]))
			if not text.is_empty():
				item["description"] = text
	return items


## Theme items the default theme defines for a Control or Window class.
static func _theme_items(owner: String, filter: String) -> Array:
	var items: Array = []
	var theme: Theme = ThemeDB.get_default_theme()
	if theme == null:
		return items
	var kinds: Dictionary = {
		"color": theme.get_color_list(owner),
		"constant": theme.get_constant_list(owner),
		"font": theme.get_font_list(owner),
		"font_size": theme.get_font_size_list(owner),
		"icon": theme.get_icon_list(owner),
		"style": theme.get_stylebox_list(owner),
	}
	for kind: String in kinds:
		var names: PackedStringArray = kinds[kind]
		for name: String in names:
			if _matches(name, filter):
				items.append({"name": name, "data_type": kind})
	items.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return str(a["name"]) < str(b["name"]))
	return items


static func _method_entry(method: Dictionary) -> Dictionary:
	var flags: int = method["flags"]
	var name: String = str(method["name"])
	var return_info: Dictionary = method["return"]
	var return_type: String = _type_name(return_info, true)
	var signature: String = "%s(%s)" % [name, _arguments_text(_array(method["args"]), _array(method["default_args"]))]
	var args: Array = method["args"]
	if flags & METHOD_FLAG_VARARG:
		signature = signature.trim_suffix(")") + (", ..." if not args.is_empty() else "...") + ")"
	signature += " -> " + return_type
	var flag_names: Array = []
	if flags & METHOD_FLAG_CONST:
		flag_names.append("const")
	if flags & METHOD_FLAG_VIRTUAL:
		flag_names.append("virtual")
	if flags & METHOD_FLAG_STATIC:
		flag_names.append("static")
	if flags & METHOD_FLAG_VARARG:
		flag_names.append("vararg")
	return {"name": name, "signature": signature, "return": return_type, "flags": flag_names}


static func _array(value: Variant) -> Array:
	if value is Array:
		var out: Array = value
		return out
	return []


static func _arguments_text(args: Array, defaults: Array) -> String:
	var parts: PackedStringArray = PackedStringArray()
	var first_default: int = args.size() - defaults.size()
	for i: int in args.size():
		var arg: Dictionary = args[i]
		var text: String = "%s: %s" % [str(arg["name"]), _type_name(arg)]
		if i >= first_default and i - first_default < defaults.size():
			text += " = " + var_to_str(defaults[i - first_default])
		parts.append(text)
	return ", ".join(parts)


## The GDScript spelling of a property or argument type.
static func _type_name(info: Dictionary, is_return: bool = false) -> String:
	var type: int = info.get("type", TYPE_NIL)
	var class_text: String = str(info.get("class_name", ""))
	var usage: int = info.get("usage", 0)
	if type == TYPE_NIL:
		if usage & PROPERTY_USAGE_NIL_IS_VARIANT or not is_return:
			return "Variant"
		return "void"
	if not class_text.is_empty():
		return class_text
	var hint: int = info.get("hint", 0)
	if type == TYPE_ARRAY and hint == PROPERTY_HINT_ARRAY_TYPE and not str(info.get("hint_string", "")).is_empty():
		return "Array[%s]" % str(info["hint_string"])
	return type_string(type)


func _builtin_reference(class_text: String, sections: PackedStringArray, filter: String) -> Dictionary:
	var data: Dictionary = _docs.builtin(class_text)
	var out: Dictionary = {
		"class": class_text,
		"kind": "builtin",
		"inherits": [],
		"brief": str(data.get("brief_description", "")),
		"description": str(data.get("description", "")),
		"descriptions": true,
	}
	for section: String in sections:
		var items: Array = []
		match section:
			"methods":
				for item: Variant in data.get("methods", []):
					var method: Dictionary = item
					var name: String = str(method.get("name", ""))
					if not _matches(name, filter):
						continue
					var parts: PackedStringArray = PackedStringArray()
					for arg_item: Variant in method.get("arguments", []):
						var arg: Dictionary = arg_item
						var text: String = "%s: %s" % [str(arg.get("name", "")), str(arg.get("type", "Variant"))]
						if arg.has("default_value"):
							text += " = " + str(arg["default_value"])
						parts.append(text)
					var return_type: String = str(method.get("return_type", "void"))
					var flag_names: Array = []
					if method.get("is_const") == true:
						flag_names.append("const")
					if method.get("is_static") == true:
						flag_names.append("static")
					if method.get("is_vararg") == true:
						flag_names.append("vararg")
					var entry: Dictionary = {"name": name, "signature": "%s(%s) -> %s" % [name, ", ".join(parts), return_type], "return": return_type, "flags": flag_names}
					if method.has("description"):
						entry["description"] = str(method["description"])
					items.append(entry)
			"properties":
				for item: Variant in data.get("members", []):
					var member: Dictionary = item
					var name: String = str(member.get("name", ""))
					if _matches(name, filter):
						var entry: Dictionary = {"name": name, "type": str(member.get("type", ""))}
						if member.has("description"):
							entry["description"] = str(member["description"])
						items.append(entry)
			"constants":
				for item: Variant in data.get("constants", []):
					var constant: Dictionary = item
					var name: String = str(constant.get("name", ""))
					if _matches(name, filter):
						var entry: Dictionary = {"name": name, "type": str(constant.get("type", "")), "value": str(constant.get("value", ""))}
						if constant.has("description"):
							entry["description"] = str(constant["description"])
						items.append(entry)
			"enums":
				for item: Variant in data.get("enums", []):
					var enum_info: Dictionary = item
					var values: Dictionary = {}
					var any_match: bool = _matches(str(enum_info.get("name", "")), filter)
					for value_item: Variant in enum_info.get("values", []):
						var value: Dictionary = value_item
						values[str(value.get("name", ""))] = value.get("value")
						any_match = any_match or _matches(str(value.get("name", "")), filter)
					if any_match:
						items.append({"name": str(enum_info.get("name", "")), "values": values, "bitfield": false})
		out[section] = items
	return out


func _script_reference(class_text: String, sections: PackedStringArray, inherited: bool, filter: String, have_docs: bool) -> Variant:
	var entry: Dictionary = NodeRules.global_class(class_text)
	var path: String = str(entry.get("path", ""))
	var script: Script = ResourceLoader.load(path) as Script
	if script == null:
		return Errors.invalid_params("The script %s of the class %s could not be loaded." % [path, class_text], "Check it with validate_script.")
	var inherits: Array = []
	var scripts: Array[Script] = [script]
	var base: Script = script.get_base_script()
	while base != null and scripts.size() < MAX_INHERIT_DEPTH:
		scripts.append(base)
		var base_name: String = str(base.get_global_name())
		inherits.append(base_name if not base_name.is_empty() else base.resource_path)
		base = base.get_base_script()
	var native: String = str(script.get_instance_base_type())
	var native_chain: PackedStringArray = _engine_chain(native)
	inherits.append_array(Array(native_chain))
	var out: Dictionary = {"class": class_text, "kind": "script", "path": path, "inherits": inherits, "descriptions": false}
	var owners: Array[Script] = scripts if inherited else ([script] as Array[Script])
	for section: String in sections:
		var items: Array = []
		for owner: Script in owners:
			var owner_name: String = str(owner.get_global_name()) if not str(owner.get_global_name()).is_empty() else owner.resource_path
			for item: Dictionary in _script_section(owner, section, filter):
				if inherited:
					item["class"] = owner_name
				items.append(item)
		if inherited and section != "theme_items":
			for owner_native: String in native_chain:
				items.append_array(_engine_section(owner_native, section, filter, have_docs, true))
		elif section == "theme_items":
			for owner_native: String in native_chain:
				items.append_array(_theme_items(owner_native, filter))
		out[section] = items
	return out


## Members a script declares itself (not its base scripts).
static func _script_section(script: Script, section: String, filter: String) -> Array:
	var items: Array = []
	var base: Script = script.get_base_script()
	match section:
		"methods":
			var inherited_names: Dictionary = {}
			if base != null:
				for method: Dictionary in base.get_script_method_list():
					inherited_names[str(method["name"])] = true
			for method: Dictionary in script.get_script_method_list():
				var name: String = str(method["name"])
				if name.begins_with("@") or inherited_names.has(name) or not _matches(name, filter):
					continue
				items.append(_method_entry(method))
		"properties":
			var inherited_props: Dictionary = {}
			if base != null:
				for prop: Dictionary in base.get_script_property_list():
					inherited_props[str(prop["name"])] = true
			for prop: Dictionary in script.get_script_property_list():
				var usage: int = prop["usage"]
				var name: String = str(prop["name"])
				if usage & (PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP) != 0 or inherited_props.has(name) or not _matches(name, filter):
					continue
				var entry: Dictionary = {"name": name, "type": _type_name(prop), "exported": usage & PROPERTY_USAGE_EDITOR != 0}
				var default_value: Variant = script.get_property_default_value(name)
				if default_value != null:
					entry["default"] = var_to_str(default_value)
				items.append(entry)
		"signals":
			var inherited_signals: Dictionary = {}
			if base != null:
				for sig: Dictionary in base.get_script_signal_list():
					inherited_signals[str(sig["name"])] = true
			for sig: Dictionary in script.get_script_signal_list():
				var name: String = str(sig["name"])
				if not inherited_signals.has(name) and _matches(name, filter):
					items.append({"name": name, "signature": "%s(%s)" % [name, _arguments_text(_array(sig["args"]), [])]})
		"constants", "enums":
			var constants: Dictionary = script.get_script_constant_map()
			var inherited_constants: Dictionary = base.get_script_constant_map() if base != null else {}
			for name: String in constants:
				if inherited_constants.has(name) or not _matches(name, filter):
					continue
				var value: Variant = constants[name]
				var is_enum: bool = value is Dictionary
				if section == "enums" and is_enum:
					items.append({"name": name, "values": value, "bitfield": false})
				elif section == "constants" and not is_enum and not value is Object:
					items.append({"name": name, "value": var_to_str(value)})
				elif section == "constants" and value is Script:
					var script_value: Script = value
					if script_value.resource_path.is_empty():
						items.append({"name": name, "value": "class %s" % name})
					else:
						items.append({"name": name, "value": "preload(\"%s\")" % script_value.resource_path})
	return items
