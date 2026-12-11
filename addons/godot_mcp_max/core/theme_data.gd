@tool
extends RefCounted
## Theme helpers of the UI tools: item kinds, value inputs, StyleBox forms,
## the presets of create_theme, and where a control's theme values come
## from.
##
## A Theme stores items per type name: colours, constants, fonts, font sizes,
## icons and styleboxes (Theme.DATA_TYPE_*). A type is a Control class
## ("Button") or a type variation: a name declared with a base type
## (set_type_variation("HeaderLabel", "Label")) that a control uses through
## its theme_type_variation property. A Control looks a value up in this
## order: its own override (theme_override_<kind>/<name>), then the themes of
## its theme owners (itself and the Control or Window ancestors with a theme,
## nearest first; a non-Control parent ends the chain), then the project
## theme (gui/theme/custom), then the default theme. In each theme it tries
## the types of its chain: the variation and its bases, then its class and
## the classes it inherits.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")

const PROJECT_THEME_SETTING: String = "gui/theme/custom"
## Item kind: [Theme data type, override property prefix, singular name].
const KINDS: Dictionary = {
	"colors": [Theme.DATA_TYPE_COLOR, "theme_override_colors/", "color"],
	"constants": [Theme.DATA_TYPE_CONSTANT, "theme_override_constants/", "constant"],
	"fonts": [Theme.DATA_TYPE_FONT, "theme_override_fonts/", "font"],
	"font_sizes": [Theme.DATA_TYPE_FONT_SIZE, "theme_override_font_sizes/", "font_size"],
	"icons": [Theme.DATA_TYPE_ICON, "theme_override_icons/", "icon"],
	"styleboxes": [Theme.DATA_TYPE_STYLEBOX, "theme_override_styles/", "stylebox"],
}
const STYLEBOX_TYPES: Dictionary = {
	"flat": "StyleBoxFlat",
	"texture": "StyleBoxTexture",
	"line": "StyleBoxLine",
	"empty": "StyleBoxEmpty",
}
const STYLEBOX_KEYS: Dictionary = {
	"flat": ["bg_color", "border_width", "border_color", "corner_radius", "corner_detail", "content_margin", "shadow_color", "shadow_size", "shadow_offset", "expand_margin", "anti_aliasing", "skew", "draw_center", "border_blend"],
	"texture": ["texture", "texture_margin", "region", "axis_stretch", "modulate", "draw_center", "content_margin", "expand_margin"],
	"line": ["color", "thickness", "vertical", "grow_begin", "grow_end", "content_margin"],
	"empty": ["content_margin"],
}
const SIDES: PackedStringArray = ["left", "top", "right", "bottom"]
const CORNERS: PackedStringArray = ["top_left", "top_right", "bottom_right", "bottom_left"]
const AXIS_STRETCH: PackedStringArray = ["stretch", "tile", "tile_fit"]


static func data_type(kind: String) -> int:
	var entry: Array = KINDS[kind]
	return entry[0]


static func singular(kind: String) -> String:
	var entry: Array = KINDS[kind]
	return entry[2]


static func override_property(kind: String, name: String) -> String:
	var entry: Array = KINDS[kind]
	return str(entry[1]) + name


# --- types and names -------------------------------------------------------------


## True for a class a theme type can name: Control or Window and the classes
## that inherit them.
static func is_theme_class(type: String) -> bool:
	return ClassDB.class_exists(type) and (ClassDB.is_parent_class(type, "Control") or ClassDB.is_parent_class(type, "Window"))


## The class and the classes it inherits, up to Control or Window.
static func class_chain(type: String) -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	var current: String = type
	while not current.is_empty() and ClassDB.class_exists(current):
		out.append(current)
		if current == "Control" or current == "Window":
			break
		current = ClassDB.get_parent_class(current)
	return out


## The item names of kind the default theme has for a class and the classes
## it inherits, sorted.
static func default_names(kind: String, type: String) -> PackedStringArray:
	var theme: Theme = ThemeDB.get_default_theme()
	var seen: Dictionary = {}
	for each: String in class_chain(type):
		for name: String in theme.get_theme_item_list(data_type(kind), each):
			seen[name] = true
	var out: PackedStringArray = PackedStringArray(seen.keys())
	out.sort()
	return out


## The base class a type variation ends at in theme (or the default theme),
## or "" when type is not a variation there.
static func variation_class(theme: Theme, type: String) -> String:
	var current: String = type
	for i: int in 16:
		var base: String = ""
		if theme != null:
			base = str(theme.get_type_variation_base(current))
		if base.is_empty():
			base = str(ThemeDB.get_default_theme().get_type_variation_base(current))
		if base.is_empty():
			return current if current != type and is_theme_class(current) else ""
		current = base
		if is_theme_class(current):
			return current
	return ""


## Checks that a theme file may get item name of kind for type. Returns null
## or an error naming the type's items. base_type declares the type a
## variation in the same call.
static func check_name(theme: Theme, kind: String, type: String, name: String, base_type: String, allow_new: bool, key: String) -> Errors.McpError:
	if type.is_empty():
		return Errors.invalid_params("%s.type is required: a Control class (Button, Label, ...) or a type variation." % key)
	if name.is_empty():
		return Errors.invalid_params("%s.name is required." % key)
	if allow_new:
		return null
	if is_theme_class(type):
		var names: PackedStringArray = default_names(kind, type)
		if names.has(name):
			return null
		return Errors.invalid_params(
			"%s has no %s named %s in the default theme." % [type, singular(kind), name],
			("Its %s: %s. " % [kind, ", ".join(names)] if not names.is_empty() else "%s has no %s at all. " % [type, kind]) + "Pass allow_new: true to add the name anyway (only scripts that read it will use it).",
			{"type": type, "kind": kind, "names": Array(names)}
		)
	if not base_type.is_empty() or not variation_class(theme, type).is_empty():
		return null
	return Errors.invalid_params(
		"%s is neither a Control class nor a type variation of the theme." % type,
		"Declare it a variation with base_type (for example \"base_type\": \"Label\"), check the class name, or pass allow_new: true.",
		{"type": type}
	)


## The item names of kind a control can use: the default theme's for its
## class chain plus what its themes define for its types.
static func control_names(control: Control, kind: String, themes: Array) -> PackedStringArray:
	var seen: Dictionary = {}
	for name: String in default_names(kind, control.get_class()):
		seen[name] = true
	var types: PackedStringArray = control_types(control, themes)
	for theme_value: Variant in themes:
		var theme: Theme = theme_value
		for type: String in types:
			for name: String in theme.get_theme_item_list(data_type(kind), type):
				seen[name] = true
	var out: PackedStringArray = PackedStringArray(seen.keys())
	out.sort()
	return out


# --- values ------------------------------------------------------------------------


## Parses an item value of kind. Stylebox values go through build_stylebox
## (copy_lookup finds the stylebox a copy_from names). Returns the value or
## an error.
static func parse_value(kind: String, raw: Variant, key: String, copy_lookup: Callable) -> Variant:
	match kind:
		"colors":
			var color: Dictionary = ValueParser.parse(raw, TYPE_COLOR, PROPERTY_HINT_NONE, "", key)
			if not color["ok"]:
				return ValueParser.to_error(color, key)
			return color["value"]
		"constants":
			if not _whole(raw):
				return Errors.invalid_params("%s must be a whole number (a constant: a size in pixels, a flag or a count)." % key)
			return Params.whole(raw)
		"font_sizes":
			if not _whole(raw) or Params.whole(raw) < 1:
				return Errors.invalid_params("%s must be a whole number of 1 or more (a font size in pixels)." % key)
			return Params.whole(raw)
		"fonts":
			return load_file(raw, "Font", key, "a font file (.ttf, .otf, .woff2, a FontFile or SystemFont .tres)")
		"icons":
			return load_file(raw, "Texture2D", key, "an image")
		"styleboxes":
			return build_stylebox(raw, key, copy_lookup)
	return Errors.internal("Unknown item kind %s." % kind)


static func _whole(value: Variant) -> bool:
	if value is int:
		return true
	if value is float:
		var f: float = value
		return is_finite(f) and f == floorf(f)
	return false


## Loads a resource file of class wanted. Returns it or an error.
static func load_file(raw: Variant, wanted: String, key: String, what: String) -> Variant:
	if not raw is String or str(raw).is_empty():
		return Errors.invalid_params("%s must be the res:// path of %s." % [key, what])
	var normalized: Variant = Paths.normalize(str(raw))
	if normalized is Errors.McpError:
		return normalized
	var path: String = normalized
	if not Paths.file_exists(path):
		return Paths.not_found(path, key)
	var loaded: Resource = ResourceLoader.load(path) if ResourceLoader.exists(path) else null
	if loaded == null or not loaded.is_class(wanted):
		return Errors.invalid_params(
			"%s is not %s (it loads as %s)." % [path, what, loaded.get_class() if loaded != null else "nothing"],
			"A file that was just added is usable after the editor imported it: call wait_for_import first."
		)
	return loaded


## Builds a StyleBox from one of the forms: {"type": "flat" | "texture" |
## "line" | "empty", ...}, a res:// path of a saved StyleBox, or
## {"copy_from": {"type", "name"}, ...changes}. Returns it or an error.
static func build_stylebox(raw: Variant, key: String, copy_lookup: Callable) -> Variant:
	if raw is String:
		return load_file(raw, "StyleBox", key, "a saved StyleBox (.tres)")
	if not raw is Dictionary:
		return Errors.invalid_params(
			"%s must be a stylebox: {\"type\": \"flat\", \"bg_color\": ...}, {\"type\": \"texture\" | \"line\" | \"empty\", ...}, a res:// path of a saved StyleBox, or {\"copy_from\": {\"type\", \"name\"}, ...changes}." % key
		)
	var spec: Dictionary = raw
	var box: StyleBox = null
	var form: String = ""
	if spec.has("copy_from"):
		var from: Variant = spec["copy_from"]
		var from_name: Variant = null
		if from is Dictionary:
			var from_dict: Dictionary = from
			from_name = from_dict.get("name")
		if not from_name is String:
			return Errors.invalid_params("%s.copy_from must be {\"type\": \"Button\", \"name\": \"normal\"}." % key)
		var source: Dictionary = from
		var found: Variant = copy_lookup.call(str(source.get("type", "")), str(source["name"]))
		if found is Errors.McpError:
			return found
		if not found is StyleBox:
			return Errors.invalid_params("%s.copy_from: there is no stylebox %s for %s to copy." % [key, str(source["name"]), str(source.get("type", "the control"))])
		var original: StyleBox = found
		box = original.duplicate(true)
		form = _form_of(box)
		if spec.has("type") and str(spec["type"]) != form:
			return Errors.invalid_params("%s: copy_from gives a %s stylebox, but type is %s." % [key, form, str(spec["type"])], "Leave type out when copying.")
	else:
		var type_text: String = str(spec.get("type", ""))
		if not STYLEBOX_TYPES.has(type_text):
			return Errors.invalid_params("%s.type must be flat, texture, line or empty; got %s." % [key, JSON.stringify(spec.get("type"))])
		form = type_text
		box = ClassDB.instantiate(str(STYLEBOX_TYPES[type_text]))
	var allowed: Array = STYLEBOX_KEYS.get(form, [])
	for name: Variant in spec:
		var text: String = str(name)
		if text == "type" or text == "copy_from":
			continue
		if not allowed.has(text):
			return Errors.invalid_params("%s: a %s stylebox has no setting %s." % [key, form, text], "Its settings: %s." % ", ".join(PackedStringArray(allowed)))
		var err: Errors.McpError = _apply_setting(box, form, text, spec[name], "%s.%s" % [key, text])
		if err != null:
			return err
	return box


static func _form_of(box: StyleBox) -> String:
	for form: Variant in STYLEBOX_TYPES:
		if box.get_class() == str(STYLEBOX_TYPES[form]):
			return str(form)
	return "custom"


static func _apply_setting(box: StyleBox, form: String, name: String, raw: Variant, key: String) -> Errors.McpError:
	match name:
		"bg_color", "border_color", "shadow_color", "color", "modulate":
			var parsed: Dictionary = ValueParser.parse(raw, TYPE_COLOR, PROPERTY_HINT_NONE, "", key)
			if not parsed["ok"]:
				return ValueParser.to_error(parsed, key)
			box.set("modulate_color" if name == "modulate" else name, parsed["value"])
		"border_width":
			return _per_side(box, "border_width_%s", raw, key, true)
		"content_margin":
			return _per_side(box, "content_margin_%s", raw, key, false)
		"expand_margin":
			return _per_side(box, "expand_margin_%s", raw, key, false)
		"texture_margin":
			return _per_side(box, "texture_margin_%s", raw, key, false)
		"corner_radius":
			var values: Array = []
			if raw is float or raw is int:
				values = [raw, raw, raw, raw]
			elif raw is Array and str(raw).count(",") == 3:
				values = raw
			elif raw is Dictionary:
				var dict: Dictionary = raw
				for corner: String in CORNERS:
					values.append(dict.get(corner, box.get("corner_radius_" + corner)))
				for given: Variant in dict:
					if not CORNERS.has(str(given)):
						return Errors.invalid_params("%s takes %s." % [key, ", ".join(CORNERS)])
			else:
				return Errors.invalid_params("%s must be one number, four numbers [top_left, top_right, bottom_right, bottom_left] or {\"top_left\", ...}." % key)
			for i: int in 4:
				if not _whole(values[i]) or Params.whole(values[i]) < 0:
					return Errors.invalid_params("%s values must be whole numbers of 0 or more." % key)
				box.set("corner_radius_" + CORNERS[i], Params.whole(values[i]))
		"corner_detail", "shadow_size", "thickness":
			if not _whole(raw) or Params.whole(raw) < 0:
				return Errors.invalid_params("%s must be a whole number of 0 or more." % key)
			box.set(name, Params.whole(raw))
		"grow_begin", "grow_end":
			if not (raw is float or raw is int):
				return Errors.invalid_params("%s must be a number." % key)
			box.set(name, Params.num(raw))
		"shadow_offset", "skew":
			var vector: Dictionary = ValueParser.parse(raw, TYPE_VECTOR2, PROPERTY_HINT_NONE, "", key)
			if not vector["ok"]:
				return ValueParser.to_error(vector, key)
			box.set(name, vector["value"])
		"anti_aliasing", "draw_center", "vertical", "border_blend":
			if not raw is bool:
				return Errors.invalid_params("%s must be true or false." % key)
			box.set(name, raw)
		"texture":
			var texture: Variant = load_file(raw, "Texture2D", key, "an image")
			if texture is Errors.McpError:
				return texture
			box.set("texture", texture)
		"region":
			var rect: Dictionary = ValueParser.parse(raw, TYPE_RECT2, PROPERTY_HINT_NONE, "", key)
			if not rect["ok"]:
				return ValueParser.to_error(rect, key)
			box.set("region_rect", rect["value"])
		"axis_stretch":
			if not raw is Dictionary:
				return Errors.invalid_params("%s must be {\"horizontal\"?: stretch | tile | tile_fit, \"vertical\"?: ...}." % key)
			var axes: Dictionary = raw
			for axis: Variant in axes:
				if not str(axis) in ["horizontal", "vertical"] or not AXIS_STRETCH.has(str(axes[axis])):
					return Errors.invalid_params("%s must be {\"horizontal\"?: stretch | tile | tile_fit, \"vertical\"?: ...}." % key)
				box.set("axis_stretch_" + str(axis), AXIS_STRETCH.find(str(axes[axis])))
	if form == "custom":
		return Errors.invalid_params("%s: the copied stylebox is a %s; only flat, texture, line and empty styleboxes take settings." % [key, box.get_class()])
	return null


## Sets property_pattern % side from one number or {"left", "top", "right",
## "bottom"} (whole numbers when whole is true).
static func _per_side(box: StyleBox, pattern: String, raw: Variant, key: String, whole: bool) -> Errors.McpError:
	var values: Dictionary = {}
	if raw is float or raw is int:
		for side: String in SIDES:
			values[side] = raw
	elif raw is Dictionary:
		var dict: Dictionary = raw
		for side: Variant in dict:
			if not SIDES.has(str(side)):
				return Errors.invalid_params("%s takes left, top, right and bottom." % key)
			values[str(side)] = dict[side]
	else:
		return Errors.invalid_params("%s must be one number or {\"left\", \"top\", \"right\", \"bottom\"}." % key)
	for side: Variant in values:
		var value: Variant = values[side]
		if whole and (not _whole(value) or Params.whole(value) < 0):
			return Errors.invalid_params("%s values must be whole numbers of 0 or more." % key)
		if not whole and not (value is float or value is int):
			return Errors.invalid_params("%s values must be numbers." % key)
		var property: String = pattern % str(side)
		if box.get(property) == null:
			return Errors.invalid_params("A %s has no %s." % [box.get_class(), property])
		if whole:
			box.set(property, Params.whole(value))
		else:
			box.set(property, Params.num(value))
	return null


## {"class", "path"?, <stored properties>} of a StyleBox (null for none).
static func describe_stylebox(box: StyleBox) -> Variant:
	if box == null:
		return null
	var out: Dictionary = {"class": box.get_class()}
	var path: String = box.resource_path
	if not path.is_empty() and not path.contains("::"):
		out["path"] = path
	for info: Dictionary in box.get_property_list():
		var usage: int = info["usage"]
		var name: String = info["name"]
		if (usage & PROPERTY_USAGE_STORAGE) == 0 or name.begins_with("resource_") or name == "script":
			continue
		out[name] = VariantCodec.encode(box.get(name))
	return out


## JSON form of an item value.
static func value_json(kind: String, value: Variant) -> Variant:
	if value == null:
		return null
	if kind == "styleboxes":
		var box: StyleBox = value
		return describe_stylebox(box)
	return VariantCodec.encode(value)


# --- theme items ------------------------------------------------------------------


static func theme_has(theme: Theme, kind: String, name: String, type: String) -> bool:
	return theme.has_theme_item(data_type(kind), name, type)


static func theme_get(theme: Theme, kind: String, name: String, type: String) -> Variant:
	if not theme.has_theme_item(data_type(kind), name, type):
		return null
	return theme.get_theme_item(data_type(kind), name, type)


## {kind: {name: value json}} for one type of a theme.
static func type_items(theme: Theme, type: String) -> Dictionary:
	var out: Dictionary = {}
	for kind: Variant in KINDS:
		var items: Dictionary = {}
		var names: PackedStringArray = theme.get_theme_item_list(data_type(str(kind)), type)
		names.sort()
		for name: String in names:
			items[name] = value_json(str(kind), theme.get_theme_item(data_type(str(kind)), name, type))
		out[kind] = items
	return out


## {kind: count} of a theme's items.
static func item_counts(theme: Theme) -> Dictionary:
	var out: Dictionary = {}
	for kind: Variant in KINDS:
		var count: int = 0
		for type: String in theme.get_type_list():
			count += theme.get_theme_item_list(data_type(str(kind)), type).size()
		out[kind] = count
	return out


# --- where a control's values come from ------------------------------------------


## The theme owners of a control, nearest first: [[node, theme], ...] for it
## and its Control or Window ancestors that have a theme. A non-Control
## parent ends the chain.
static func theme_owners(control: Control) -> Array:
	var out: Array = []
	var node: Node = control
	while node != null and (node is Control or node is Window):
		var theme: Variant = node.get("theme")
		if theme is Theme:
			out.append([node, theme])
		node = node.get_parent()
	return out


## The project theme from the project setting (what the game uses), or
## null. The editor applies a changed setting only after a restart.
static func project_theme() -> Theme:
	var value: Variant = ProjectSettings.get_setting(PROJECT_THEME_SETTING, "")
	var path: String = str(value) if value != null else ""
	if path.begins_with("uid://"):
		var id: int = ResourceUID.text_to_id(path)
		path = ResourceUID.get_id_path(id) if ResourceUID.has_id(id) else ""
	if path.is_empty() or not ResourceLoader.exists(path):
		return null
	var loaded: Resource = ResourceLoader.load(path)
	return loaded if loaded is Theme else null


static func project_theme_path() -> String:
	var theme: Theme = project_theme()
	return theme.resource_path if theme != null else ""


## The type names a control looks values up with, in order: its variation
## and the variation's bases (from the first theme that declares it), then
## its class chain.
static func control_types(control: Control, themes: Array) -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	var variation: String = str(control.theme_type_variation)
	if not variation.is_empty():
		out.append(variation)
		var declaring: Theme = null
		for theme_value: Variant in themes:
			var theme: Theme = theme_value
			if not str(theme.get_type_variation_base(variation)).is_empty():
				declaring = theme
				break
		if declaring == null and not str(ThemeDB.get_default_theme().get_type_variation_base(variation)).is_empty():
			declaring = ThemeDB.get_default_theme()
		var current: String = variation
		for i: int in 16:
			if declaring == null:
				break
			var base: String = str(declaring.get_type_variation_base(current))
			if base.is_empty() or out.has(base):
				break
			if is_theme_class(base):
				break
			out.append(base)
			current = base
	for each: String in class_chain(control.get_class()):
		if not out.has(each):
			out.append(each)
	return out


## Where a control's item comes from: "override", "theme <file> on <node>",
## "project theme", "default theme" or "none".
static func item_source(root: Node, control: Control, kind: String, name: String) -> String:
	if _has_override(control, kind, name):
		return "override"
	var owners: Array = theme_owners(control)
	var themes: Array = []
	for pair: Array in owners:
		themes.append(pair[1])
	var project: Theme = project_theme()
	if project != null:
		themes.append(project)
	var types: PackedStringArray = control_types(control, themes)
	for pair: Array in owners:
		var owner_node: Node = pair[0]
		var theme: Theme = pair[1]
		for type: String in types:
			if theme.has_theme_item(data_type(kind), name, type):
				var file: String = theme.resource_path
				var label: String = file if not file.is_empty() and not file.contains("::") else "(built-in)"
				return "theme %s on %s" % [label, SceneAccess.node_path(root, owner_node) if root != null and (owner_node == root or root.is_ancestor_of(owner_node)) else str(owner_node.get_path())]
	for type: String in types:
		if project != null and project.has_theme_item(data_type(kind), name, type):
			return "project theme"
	for type: String in types:
		if ThemeDB.get_default_theme().has_theme_item(data_type(kind), name, type):
			return "default theme"
	return "none"


static func _has_override(control: Control, kind: String, name: String) -> bool:
	match kind:
		"colors":
			return control.has_theme_color_override(name)
		"constants":
			return control.has_theme_constant_override(name)
		"fonts":
			return control.has_theme_font_override(name)
		"font_sizes":
			return control.has_theme_font_size_override(name)
		"icons":
			return control.has_theme_icon_override(name)
		"styleboxes":
			return control.has_theme_stylebox_override(name)
	return false


## The value a control uses for an item.
static func control_value(control: Control, kind: String, name: String) -> Variant:
	match kind:
		"colors":
			return control.get_theme_color(name)
		"constants":
			return control.get_theme_constant(name)
		"fonts":
			return control.get_theme_font(name)
		"font_sizes":
			return control.get_theme_font_size(name)
		"icons":
			return control.get_theme_icon(name)
		"styleboxes":
			return control.get_theme_stylebox(name)
	return null


# --- presets ---------------------------------------------------------------------


## Palette of each preset: background, surface, raised (hover), accent,
## text, muted text, border, field (input background).
const PALETTES: Dictionary = {
	"dark": {"background": "#1e2127", "surface": "#2b303b", "raised": "#353b48", "accent": "#4c8bf5", "text": "#e6e6e6", "muted": "#6b7079", "border": "#3b4252", "field": "#15171c", "on_accent": "#ffffff"},
	"light": {"background": "#f5f6f8", "surface": "#ffffff", "raised": "#eef1f5", "accent": "#2563eb", "text": "#1f2328", "muted": "#8c959f", "border": "#d0d7de", "field": "#ffffff", "on_accent": "#ffffff"},
}


static func _flat(bg: String, border: String, border_width: int, radius: int, margin_x: float, margin_y: float) -> StyleBoxFlat:
	var box: StyleBoxFlat = StyleBoxFlat.new()
	box.bg_color = Color(bg)
	box.border_color = Color(border)
	box.set_border_width_all(border_width)
	box.set_corner_radius_all(radius)
	box.content_margin_left = margin_x
	box.content_margin_right = margin_x
	box.content_margin_top = margin_y
	box.content_margin_bottom = margin_y
	box.anti_aliasing = true
	return box


## Fills theme with a preset (dark or light): flat styleboxes and matching
## colours for Button, Panel, PanelContainer, LineEdit, Label and the
## containers' spacing.
static func apply_preset(theme: Theme, preset: String) -> void:
	var p: Dictionary = PALETTES[preset]
	var background: String = p["background"]
	var surface: String = p["surface"]
	var raised: String = p["raised"]
	var accent: String = p["accent"]
	var text: String = p["text"]
	var muted: String = p["muted"]
	var border: String = p["border"]
	var field: String = p["field"]
	var on_accent: String = p["on_accent"]
	theme.set_stylebox("normal", "Button", _flat(surface, border, 1, 6, 12, 6))
	theme.set_stylebox("hover", "Button", _flat(raised, accent, 1, 6, 12, 6))
	theme.set_stylebox("pressed", "Button", _flat(accent, accent, 1, 6, 12, 6))
	theme.set_stylebox("disabled", "Button", _flat(background, border, 1, 6, 12, 6))
	var focus: StyleBoxFlat = _flat(surface, accent, 2, 6, 12, 6)
	focus.draw_center = false
	theme.set_stylebox("focus", "Button", focus)
	theme.set_color("font_color", "Button", Color(text))
	theme.set_color("font_hover_color", "Button", Color(text))
	theme.set_color("font_pressed_color", "Button", Color(on_accent))
	theme.set_color("font_focus_color", "Button", Color(text))
	theme.set_color("font_disabled_color", "Button", Color(muted))
	var panel: StyleBoxFlat = _flat(background, border, 1, 8, 12, 12)
	theme.set_stylebox("panel", "Panel", panel)
	theme.set_stylebox("panel", "PanelContainer", panel)
	theme.set_stylebox("normal", "LineEdit", _flat(field, border, 1, 4, 8, 6))
	theme.set_stylebox("focus", "LineEdit", _flat(field, accent, 2, 4, 8, 6))
	theme.set_stylebox("read_only", "LineEdit", _flat(background, border, 1, 4, 8, 6))
	theme.set_color("font_color", "LineEdit", Color(text))
	theme.set_color("font_placeholder_color", "LineEdit", Color(muted))
	theme.set_color("caret_color", "LineEdit", Color(accent))
	var selection: Color = Color(accent)
	selection.a = 0.35
	theme.set_color("selection_color", "LineEdit", selection)
	theme.set_color("font_color", "Label", Color(text))
	for box_type: String in ["BoxContainer", "HBoxContainer", "VBoxContainer"]:
		theme.set_constant("separation", box_type, 8)
	theme.set_constant("h_separation", "GridContainer", 8)
	theme.set_constant("v_separation", "GridContainer", 8)
	for side: String in SIDES:
		theme.set_constant("margin_" + side, "MarginContainer", 12)
