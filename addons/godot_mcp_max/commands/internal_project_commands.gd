@tool
extends RefCounted
## Test-support methods for the value parser and the project write tools.
## Registered only when the editor runs with GODOT_MCP_MAX_TEST=1.
##
## - internal.parse_value runs the value parser on one value.
## - internal.value_round_trip encodes a table of values, sends each through
##   JSON text and parses it back with its type.
## - internal.check_writable applies the write-target policy to a path.
## - internal.validate_script compiles GDScript source (used to check that a
##   script using an autoload singleton by name compiles).
## - internal.autoload_tab reads the rows of the editor's Autoload tab.
## - internal.settings_dialog reads what the Project Settings dialog shows
##   for one setting, opening the dialog through the editor's own menu.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const JsonSafe := preload("res://addons/godot_mcp_max/core/json_safe.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")

const HINTS: Dictionary[String, int] = {
	"none": PROPERTY_HINT_NONE,
	"enum": PROPERTY_HINT_ENUM,
	"enum_suggestion": PROPERTY_HINT_ENUM_SUGGESTION,
	"flags": PROPERTY_HINT_FLAGS,
	"resource_type": PROPERTY_HINT_RESOURCE_TYPE,
	"array_type": PROPERTY_HINT_ARRAY_TYPE,
	"dictionary_type": PROPERTY_HINT_DICTIONARY_TYPE,
}
const MENU_ITEM_PREFIX: String = "Project Settings"
const MAX_UI_FRAMES: int = 60


func register(router: CommandRouter) -> void:
	router.register("internal.parse_value", parse_value)
	router.register("internal.value_round_trip", value_round_trip)
	router.register("internal.check_writable", check_writable)
	router.register("internal.validate_script", validate_script)
	router.register("internal.autoload_tab", autoload_tab)
	router.register("internal.settings_dialog", settings_dialog)


## {value, type, hint?, hint_string?} -> {"value": encoded, "type": type name,
## "text": var_to_str of the parsed value}, or the parser's invalid_params.
## type is a type name ("Vector2i", "Variant" for untyped) or a number; hint
## a name from HINTS or a number.
func parse_value(params: Dictionary) -> Variant:
	if not params.has("value"):
		return Errors.invalid_params("internal.parse_value needs a value.")
	var type: int = -1
	var raw_type: Variant = params.get("type", "Variant")
	if raw_type is String:
		var type_text: String = raw_type
		type = ValueParser.type_from_name(type_text)
	elif raw_type is float or raw_type is int:
		var type_number: float = raw_type
		type = int(type_number)
	if type < 0 or type >= TYPE_MAX:
		return Errors.invalid_params("Unknown type %s." % str(raw_type))
	var hint: int = PROPERTY_HINT_NONE
	var raw_hint: Variant = params.get("hint", "none")
	if raw_hint is String:
		if not HINTS.has(raw_hint):
			return Errors.invalid_params("Unknown hint %s." % str(raw_hint))
		hint = HINTS[raw_hint]
	elif raw_hint is float or raw_hint is int:
		var hint_number: float = raw_hint
		hint = int(hint_number)
	var hint_string: String = str(params.get("hint_string", ""))
	var result: Dictionary = ValueParser.parse(params["value"], type, hint, hint_string, "value")
	if not result["ok"]:
		return ValueParser.to_error(result, "value")
	var parsed: Variant = result["value"]
	return {"value": VariantCodec.encode(parsed), "type": VariantCodec.type_name(parsed), "text": var_to_str(parsed)}


## Encodes each value of a table, sends it through JSON text as the wire
## would, parses it back with its type and compares. Returns {"cases":
## [{"name", "type", "encoded", "parsed_type", "equal", "error"?}]}.
func value_round_trip(_params: Dictionary) -> Variant:
	var cases: Array = []
	for row: Array in _round_trip_table():
		var name: String = row[0]
		var value: Variant = row[1]
		var type: int = row[2]
		var hint: int = row[3]
		var hint_string: String = row[4]
		var encoded: Variant = VariantCodec.encode(value)
		var wire: Dictionary = JsonSafe.decode(JsonSafe.encode(encoded))
		var entry: Dictionary = {"name": name, "type": VariantCodec.type_name(value), "encoded": encoded}
		var parsed: Dictionary = ValueParser.parse(wire["value"], type, hint, hint_string, "value")
		if parsed["ok"]:
			var back: Variant = parsed["value"]
			entry["parsed_type"] = VariantCodec.type_name(back)
			entry["equal"] = _same(value, back)
			if not entry["equal"]:
				entry["error"] = "parsed back as %s" % var_to_str(back)
		else:
			entry["equal"] = false
			entry["error"] = parsed["message"]
		cases.append(entry)
	return {"cases": cases}


## True when a and b have the same type name and value. Floats that are both
## NaN count as equal, also inside math types.
static func _same(a: Variant, b: Variant) -> bool:
	if VariantCodec.type_name(a) != VariantCodec.type_name(b):
		return false
	if typeof(a) == TYPE_OBJECT:
		return is_same(a, b)
	if typeof(a) == TYPE_FLOAT:
		var fa: float = a
		var fb: float = b
		return fa == fb or (is_nan(fa) and is_nan(fb))
	if a == b:
		return true
	# NaN components make == false; the printed forms then decide.
	return var_to_str(a) == var_to_str(b)


static func _round_trip_table() -> Array:
	var none: int = PROPERTY_HINT_NONE
	var rows: Array = []
	rows.append(["bool_true", true, TYPE_BOOL, none, ""])
	rows.append(["bool_false", false, TYPE_BOOL, none, ""])
	rows.append(["int_zero", 0, TYPE_INT, none, ""])
	rows.append(["int_negative", -42, TYPE_INT, none, ""])
	rows.append(["int_max_safe", 9007199254740991, TYPE_INT, none, ""])
	rows.append(["int_min_safe", -9007199254740991, TYPE_INT, none, ""])
	rows.append(["float_zero", 0.0, TYPE_FLOAT, none, ""])
	rows.append(["float_negative", -1.5, TYPE_FLOAT, none, ""])
	rows.append(["float_tenth", 0.1, TYPE_FLOAT, none, ""])
	rows.append(["float_large", 1.7976931348623157e308, TYPE_FLOAT, none, ""])
	rows.append(["float_tiny", 1e-300, TYPE_FLOAT, none, ""])
	rows.append(["float_third", 1.0 / 3.0, TYPE_FLOAT, none, ""])
	rows.append(["string_empty", "", TYPE_STRING, none, ""])
	rows.append(["string_text", "Vector2(1, 2) is \"text\" here", TYPE_STRING, none, ""])
	rows.append(["string_unicode", "名前 ✓ \u001b", TYPE_STRING, none, ""])
	rows.append(["string_name", &"a_name", TYPE_STRING_NAME, none, ""])
	rows.append(["node_path", NodePath("Parent/Child:position:x"), TYPE_NODE_PATH, none, ""])
	rows.append(["vector2", Vector2(1.5, -2.25), TYPE_VECTOR2, none, ""])
	rows.append(["vector2_zero", Vector2.ZERO, TYPE_VECTOR2, none, ""])
	rows.append(["vector2_magnitudes", Vector2(1e-30, 3.4e38), TYPE_VECTOR2, none, ""])
	rows.append(["vector2_denormal", Vector2(1e-45, -1e-45), TYPE_VECTOR2, none, ""])
	rows.append(["vector2_non_finite", Vector2(INF, NAN), TYPE_VECTOR2, none, ""])
	rows.append(["vector2_negative_inf", Vector2(-INF, -0.5), TYPE_VECTOR2, none, ""])
	rows.append(["vector2i", Vector2i(-2147483648, 2147483647), TYPE_VECTOR2I, none, ""])
	rows.append(["vector3", Vector3(0.1, -0.2, 1e10), TYPE_VECTOR3, none, ""])
	rows.append(["vector3i", Vector3i(-1, 0, 7), TYPE_VECTOR3I, none, ""])
	rows.append(["vector4", Vector4(1.0 / 3.0, -2, 3e-20, NAN), TYPE_VECTOR4, none, ""])
	rows.append(["vector4i", Vector4i(1, -2, 3, -4), TYPE_VECTOR4I, none, ""])
	rows.append(["rect2", Rect2(-1.5, 2, 10, 0.25), TYPE_RECT2, none, ""])
	rows.append(["rect2i", Rect2i(-1, 2, 10, 20), TYPE_RECT2I, none, ""])
	rows.append(["color", Color(0.1, 0.2, 0.3, 0.4), TYPE_COLOR, none, ""])
	rows.append(["color_hdr", Color(2.5, -0.5, 0, 1), TYPE_COLOR, none, ""])
	rows.append(["quaternion", Quaternion(0.1, -0.2, 0.3, 0.9), TYPE_QUATERNION, none, ""])
	rows.append(["plane", Plane(0, -1, 0, 2.5), TYPE_PLANE, none, ""])
	rows.append(["aabb", AABB(Vector3(-1, -2, -3), Vector3(4, 5, 6.5)), TYPE_AABB, none, ""])
	rows.append(["basis", Basis(Vector3(1, 2, 3), Vector3(4, 5, 6), Vector3(7, 8, 9)), TYPE_BASIS, none, ""])
	rows.append(["basis_rotated", Basis(Vector3.UP, 0.5), TYPE_BASIS, none, ""])
	rows.append(["transform2d", Transform2D(Vector2(1, 2), Vector2(3, 4), Vector2(5, 6)), TYPE_TRANSFORM2D, none, ""])
	rows.append(["transform3d", Transform3D(Basis(Vector3(1, 2, 3), Vector3(4, 5, 6), Vector3(7, 8, 9)), Vector3(10, -11, 12)), TYPE_TRANSFORM3D, none, ""])
	rows.append(["projection", Projection(Vector4(1, 2, 3, 4), Vector4(5, 6, 7, 8), Vector4(9, 10, 11, 12), Vector4(-13, 14, -15, 16)), TYPE_PROJECTION, none, ""])
	rows.append(["projection_inf", Projection(Vector4(INF, 0, 0, 0), Vector4(0, -INF, 0, 0), Vector4(0, 0, 1, 0), Vector4(0, 0, 0, 1)), TYPE_PROJECTION, none, ""])
	rows.append(["array", [1, "two", [true, null], {"k": -3}], TYPE_ARRAY, none, ""])
	var typed_ints: Array[int] = [1, -2, 3]
	rows.append(["array_typed_int", typed_ints, TYPE_ARRAY, PROPERTY_HINT_ARRAY_TYPE, "int"])
	var typed_vectors: Array[Vector2] = [Vector2(1, 2), Vector2(-0.5, 0)]
	rows.append(["array_typed_vector2", typed_vectors, TYPE_ARRAY, PROPERTY_HINT_ARRAY_TYPE, "Vector2"])
	var typed_strings: Array[String] = ["a", "Vector2(1, 2)"]
	rows.append(["array_typed_string", typed_strings, TYPE_ARRAY, PROPERTY_HINT_ARRAY_TYPE, "String"])
	rows.append(["packed_byte_array", PackedByteArray([0, 1, 127, 255]), TYPE_PACKED_BYTE_ARRAY, none, ""])
	rows.append(["packed_int32_array", PackedInt32Array([-2147483648, 0, 2147483647]), TYPE_PACKED_INT32_ARRAY, none, ""])
	rows.append(["packed_int64_array", PackedInt64Array([-9007199254740991, 9007199254740991]), TYPE_PACKED_INT64_ARRAY, none, ""])
	rows.append(["packed_float32_array", PackedFloat32Array([0.1, -2.5, 3.4e38, 1e-38]), TYPE_PACKED_FLOAT32_ARRAY, none, ""])
	rows.append(["packed_float64_array", PackedFloat64Array([0.1, -1e300, 1e-300]), TYPE_PACKED_FLOAT64_ARRAY, none, ""])
	rows.append(["packed_string_array", PackedStringArray(["a", "", "Color(1, 0, 0, 1)"]), TYPE_PACKED_STRING_ARRAY, none, ""])
	rows.append(["packed_vector2_array", PackedVector2Array([Vector2(1, 2), Vector2(INF, -0.5)]), TYPE_PACKED_VECTOR2_ARRAY, none, ""])
	rows.append(["packed_vector3_array", PackedVector3Array([Vector3(1, 2, 3)]), TYPE_PACKED_VECTOR3_ARRAY, none, ""])
	rows.append(["packed_vector4_array", PackedVector4Array([Vector4(1, 2, 3, 4)]), TYPE_PACKED_VECTOR4_ARRAY, none, ""])
	rows.append(["packed_color_array", PackedColorArray([Color(1, 0, 0, 1), Color(0.5, 0.25, 0, 0.75)]), TYPE_PACKED_COLOR_ARRAY, none, ""])
	rows.append(["dictionary", {"a": 1, "b": [1.5, "x"], "c": {"d": null}}, TYPE_DICTIONARY, none, ""])
	var typed_dict: Dictionary[String, int] = {"a": 1, "b": -2}
	rows.append(["dictionary_typed", typed_dict, TYPE_DICTIONARY, PROPERTY_HINT_DICTIONARY_TYPE, "String;int"])
	var vector_keys: Dictionary[Vector2i, String] = {Vector2i(1, 2): "a", Vector2i(-3, 4): "b"}
	rows.append(["dictionary_vector_keys", vector_keys, TYPE_DICTIONARY, PROPERTY_HINT_DICTIONARY_TYPE, "Vector2i;String"])
	rows.append(["untyped_int", 7, TYPE_NIL, none, ""])
	rows.append(["untyped_string", "plain text", TYPE_NIL, none, ""])
	rows.append(["untyped_vector3", Vector3(1, -2, 3.5), TYPE_NIL, none, ""])
	rows.append(["untyped_color", Color(1, 0.5, 0, 1), TYPE_NIL, none, ""])
	rows.append(["untyped_transform3d", Transform3D.IDENTITY.translated(Vector3(1, 2, 3)), TYPE_NIL, none, ""])
	rows.append(["untyped_array_of_vectors", [Vector2(1, 2), Vector2i(3, 4)], TYPE_NIL, none, ""])
	rows.append(["resource", load("res://resources/materials/red.tres"), TYPE_OBJECT, PROPERTY_HINT_RESOURCE_TYPE, "Material"])
	return rows


## {path} -> {"path": normalised path} when tools may write there, or the
## policy's invalid_params.
func check_writable(params: Dictionary) -> Variant:
	var raw: Variant = params.get("path")
	if not raw is String:
		return Errors.invalid_params("internal.check_writable needs a path.")
	var path: String = raw
	var result: Variant = Paths.check_writable(path)
	if result is Errors.McpError:
		return result
	return {"path": result}


## {source} -> {"ok", "error": error code, "error_name"}. Compiles the source
## as a GDScript (parse, analyze, compile); errors are also logged by the
## engine.
func validate_script(params: Dictionary) -> Variant:
	var raw: Variant = params.get("source")
	if not raw is String:
		return Errors.invalid_params("internal.validate_script needs source.")
	var script: GDScript = GDScript.new()
	script.source_code = raw
	var err: Error = script.reload()
	return {"ok": err == OK, "error": err, "error_name": error_string(err)}


## {"found", "rows": [{"name", "path", "singleton"}]} from the Tree of the
## editor's Autoload tab, as a user would see it.
func autoload_tab(_params: Dictionary) -> Variant:
	var tab: Node = EditorUi.autoload_settings()
	if tab == null:
		return {"found": false, "rows": []}
	var tree: Tree = _autoload_tree(tab)
	var rows: Array = []
	if tree != null and tree.get_root() != null:
		var item: TreeItem = tree.get_root().get_first_child()
		while item != null:
			rows.append({"name": item.get_text(0), "path": item.get_text(1), "singleton": item.is_checked(2)})
			item = item.get_next()
	return {"found": true, "rows": rows}


## The tab's list of autoloads: the first Tree with name, path and
## singleton columns outside the tab's dialogs (Godot 4.5 has a file dialog
## with its own Tree inside the tab, found first by a plain search).
static func _autoload_tree(node: Node) -> Tree:
	if node is Tree:
		var tree: Tree = node
		if tree.columns >= 3:
			return tree
	for child: Node in node.get_children(true):
		if child is Window:
			continue
		var found: Tree = _autoload_tree(child)
		if found != null:
			return found
	return null


## {name, open?, close?} -> what the Project Settings dialog shows for the
## setting: {"visible", "advanced", "section_listed", "property_found",
## "editor", "widgets": {"numbers", "texts", "checks", "colors",
## "options"}}. open: true opens the dialog through Project > Project
## Settings... when it is closed. The dialog is switched to Advanced so
## custom settings are listed.
func settings_dialog(params: Dictionary) -> Variant:
	var raw_name: Variant = params.get("name")
	if not raw_name is String:
		return Errors.invalid_params("internal.settings_dialog needs a name.")
	var name: String = raw_name
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	var dialog: Window = EditorUi.project_settings_editor() as Window
	if dialog == null:
		return Errors.internal("The Project Settings dialog was not found.")
	if params.get("open", false) == true and not dialog.visible:
		if not _open_settings_from_menu(tree.root):
			return Errors.internal("The Project Settings menu item was not found.")
		for i: int in MAX_UI_FRAMES:
			if dialog.visible:
				break
			await tree.process_frame
	var inspector: Node = EditorUi.general_settings_inspector()
	var advanced: CheckButton = EditorUi.find_node("CheckButton", dialog) as CheckButton
	if advanced != null and not advanced.button_pressed:
		advanced.button_pressed = true
		await tree.process_frame
	var segments: PackedStringArray = name.split("/")
	var section: String = segments[0]
	var property: String = "/".join(segments.slice(1))
	if segments.size() > 2:
		section = segments[0] + "/" + segments[1]
		property = "/".join(segments.slice(2))
	var out: Dictionary = {
		"visible": dialog.visible,
		"advanced": advanced != null and advanced.button_pressed,
		"section_listed": false,
		"property_found": false,
	}
	var categories: Tree = EditorUi.find_node("Tree", inspector) as Tree if inspector != null else null
	var item: TreeItem = _find_section(categories.get_root(), section) if categories != null and categories.get_root() != null else null
	if item != null:
		out["section_listed"] = true
		item.select(0)
		for i: int in 3:
			await tree.process_frame
		var editor: EditorProperty = _find_property(inspector, property)
		if editor != null:
			out["property_found"] = true
			out["editor"] = editor.get_class()
			out["widgets"] = _read_widgets(editor)
	if params.get("close", false) == true:
		dialog.hide()
	return out


static func _open_settings_from_menu(root: Node) -> bool:
	var menu: PopupMenu = _find_menu(root)
	if menu == null:
		return false
	for i: int in menu.item_count:
		if menu.get_item_text(i).begins_with(MENU_ITEM_PREFIX):
			menu.id_pressed.emit(menu.get_item_id(i))
			return true
	return false


static func _find_menu(node: Node) -> PopupMenu:
	if node is PopupMenu:
		var menu: PopupMenu = node
		for i: int in menu.item_count:
			if menu.get_item_text(i).begins_with(MENU_ITEM_PREFIX):
				return menu
	for child: Node in node.get_children(true):
		var found: PopupMenu = _find_menu(child)
		if found != null:
			return found
	return null


static func _find_section(item: TreeItem, section: String) -> TreeItem:
	if item == null:
		return null
	if str(item.get_metadata(0)) == section:
		return item
	var child: TreeItem = item.get_first_child()
	while child != null:
		var found: TreeItem = _find_section(child, section)
		if found != null:
			return found
		child = child.get_next()
	return null


static func _find_property(node: Node, property: String) -> EditorProperty:
	if node is EditorProperty:
		var editor: EditorProperty = node
		if str(editor.get_edited_property()) == property:
			return editor
	for child: Node in node.get_children(true):
		var found: EditorProperty = _find_property(child, property)
		if found != null:
			return found
	return null


## The values an editor's widgets display, by kind.
static func _read_widgets(editor: Node) -> Dictionary:
	var out: Dictionary = {"numbers": [], "texts": [], "checks": [], "colors": [], "options": []}
	_collect_widgets(editor, out)
	return out


static func _collect_widgets(node: Node, out: Dictionary) -> void:
	if node is EditorSpinSlider:
		var spin: EditorSpinSlider = node
		var numbers: Array = out["numbers"]
		numbers.append(spin.value)
	elif node is LineEdit:
		var line: LineEdit = node
		var texts: Array = out["texts"]
		texts.append(line.text)
	elif node is ColorPickerButton:
		var picker: ColorPickerButton = node
		var colors: Array = out["colors"]
		colors.append(VariantCodec.encode(picker.color))
	elif node is OptionButton:
		var option: OptionButton = node
		var options: Array = out["options"]
		options.append(option.get_item_text(option.selected) if option.selected >= 0 else "")
	elif node is CheckBox:
		var check: CheckBox = node
		var checks: Array = out["checks"]
		checks.append(check.button_pressed)
	for child: Node in node.get_children(true):
		_collect_widgets(child, out)
