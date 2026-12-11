@tool
extends RefCounted
## Control tools: setup_control and add_virtual_joystick.
##
## setup_control sets the layout, focus, mouse, theme and container settings
## of one Control in a call. Its changes are applied to the live control
## and recorded as one step of the scene's history: the stored properties
## that changed go back on undo (anchors, offsets and layout mode included,
## so a layout preset undoes exactly). A parent Container sets the position
## and size of its children on every layout, so the inputs it would undo
## (preset, anchors, offsets, position, size) are skipped there with a
## warning, as the editor greys them out.
##
## add_virtual_joystick adds an on-screen joystick: Godot's own
## VirtualJoystick node where the engine has it (4.7 and later), or a Control
## with a script written into the project (templates/virtual_joystick.gd)
## that also works with the mouse.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const PropertyAccess := preload("res://addons/godot_mcp_max/core/property_access.gd")
const Undo := preload("res://addons/godot_mcp_max/core/undo.gd")
const VisualBatch := preload("res://addons/godot_mcp_max/core/visual_batch.gd")
const ScriptFiles := preload("res://addons/godot_mcp_max/core/script_files.gd")
const ThemeData := preload("res://addons/godot_mcp_max/core/theme_data.gd")
const NodePropertyCommands := preload("res://addons/godot_mcp_max/commands/node_property_commands.gd")
const ResourceCommands := preload("res://addons/godot_mcp_max/commands/resource_commands.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")

const TEMPLATE_PATH: String = "res://addons/godot_mcp_max/templates/virtual_joystick.gd"
const DEFAULT_SCRIPT_PATH: String = "res://ui/virtual_joystick.gd"
const EMULATE_TOUCH_SETTING: String = "input_devices/pointing/emulate_touch_from_mouse"
const SIDES: PackedStringArray = ["left", "top", "right", "bottom"]
const SIZE_FLAGS: Dictionary = {
	"shrink_begin": 0, "fill": Control.SIZE_FILL, "expand": Control.SIZE_EXPAND,
	"shrink_center": Control.SIZE_SHRINK_CENTER, "shrink_end": Control.SIZE_SHRINK_END,
}
const GROW: PackedStringArray = ["begin", "end", "both"]
const FOCUS_MODES: PackedStringArray = ["none", "click", "all"]
const MOUSE_FILTERS: PackedStringArray = ["stop", "pass", "ignore"]
const ALIGNMENTS: PackedStringArray = ["begin", "center", "end"]
const LAYOUT_KEYS: PackedStringArray = ["preset", "anchors", "offsets", "position", "size"]
const JOYSTICK_MODES: PackedStringArray = ["fixed", "dynamic", "following"]
const VISIBILITIES: PackedStringArray = ["always", "touchscreen_only", "when_touched"]
const IMPLEMENTATIONS: PackedStringArray = ["auto", "builtin", "script"]
const ACTION_KEYS: PackedStringArray = ["left", "right", "up", "down"]
const DEFAULT_ACTIONS: Dictionary = {"left": "ui_left", "right": "ui_right", "up": "ui_up", "down": "ui_down"}
const LAYOUT_ORDER: PackedStringArray = [
	"layout_mode", "anchors_preset", "anchor_left", "anchor_top", "anchor_right", "anchor_bottom",
	"offset_left", "offset_top", "offset_right", "offset_bottom",
]
const JOYSTICK_PRESETS: PackedStringArray = [
	"top_left", "top_right", "bottom_left", "bottom_right", "center_left", "center_top", "center_right", "center_bottom", "center",
]


## The stored property values of an object before a call changes it, so the
## call can record what changed and put it back after a refusal.
class Recorder:
	extends RefCounted

	var object: Object
	var before: Dictionary = {}

	func _init(p_object: Object) -> void:
		object = p_object
		for info: Dictionary in object.get_property_list():
			var usage: int = info["usage"]
			if (usage & PROPERTY_USAGE_STORAGE) != 0:
				var name: String = info["name"]
				before[name] = object.get(name)
		# A control in position mode stores position and size, not its
		# anchors and offsets; those set its rectangle in every mode, so
		# they are what is recorded (position and size follow them).
		if object is Control:
			for name: String in LAYOUT_ORDER:
				remember(name)
			before.erase("position")
			before.erase("size")

	## Adds a property that is not stored yet (a theme override that is not
	## set) before it changes.
	func remember(name: String) -> void:
		if not before.has(name):
			before[name] = object.get(name)

	## [[property, before, now]] for every property that changed, the
	## layout ones first in the order the editor's layout menu sets them:
	## setting anchors_preset resizes the control, so the anchors and the
	## offsets must come after it, on undo as on redo.
	func differences() -> Array:
		var out: Array = []
		for name: String in LAYOUT_ORDER:
			if before.has(name):
				_difference(name, out)
		# Setting anchors_preset moves the offsets too, so when the layout
		# changed every anchor and offset is set after it, changed or not.
		if not out.is_empty():
			out.clear()
			for name: String in LAYOUT_ORDER:
				if before.has(name):
					out.append([name, before[name], object.get(name)])
		for name: Variant in before:
			if not LAYOUT_ORDER.has(str(name)):
				_difference(str(name), out)
		return out

	func _difference(name: String, out: Array) -> void:
		var now: Variant = object.get(name)
		if not PropertyAccess.same_value(before[name], now):
			out.append([name, before[name], now])

	func restore() -> void:
		for difference: Array in differences():
			object.set(str(difference[0]), difference[1])


var _log_buffer: LogBuffer = null


func _init(log_buffer: LogBuffer) -> void:
	_log_buffer = log_buffer


func register(router: CommandRouter) -> void:
	router.register("setup_control", setup_control)
	router.register("add_virtual_joystick", add_virtual_joystick)


static func _finish(result: Dictionary, fields: Dictionary, flags: Variant) -> Dictionary:
	result.merge(fields)
	if flags is Dictionary:
		var flag_fields: Dictionary = flags
		result.merge(flag_fields)
	return result


static func _whole(value: Variant) -> bool:
	if value is int:
		return true
	if value is float:
		var f: float = value
		return is_finite(f) and f == floorf(f)
	return false


static func _number(value: Variant) -> bool:
	if value is int:
		return true
	if value is float:
		var f: float = value
		return is_finite(f)
	return false


static func _vector(raw: Variant, key: String) -> Variant:
	var parsed: Dictionary = ValueParser.parse(raw, TYPE_VECTOR2, PROPERTY_HINT_NONE, "", key)
	if not parsed["ok"]:
		return ValueParser.to_error(parsed, key)
	return parsed["value"]


## {side: number} from {"left"?, "top"?, "right"?, "bottom"?}.
static func _sides(raw: Variant, key: String) -> Variant:
	if not raw is Dictionary or str(raw) == "{}":
		return Errors.invalid_params("%s must be {\"left\"?, \"top\"?, \"right\"?, \"bottom\"?} with numbers." % key)
	var dict: Dictionary = raw
	var out: Dictionary = {}
	for side: Variant in dict:
		if not SIDES.has(str(side)) or not _number(dict[side]):
			return Errors.invalid_params("%s must be {\"left\"?, \"top\"?, \"right\"?, \"bottom\"?} with numbers; got %s." % [key, JSON.stringify(dict)])
		out[str(side)] = Params.num(dict[side])
	return out


static func _rect_json(control: Control) -> Dictionary:
	var rect: Rect2 = control.get_rect()
	var global: Rect2 = control.get_global_rect()
	return {
		"position": VariantCodec.encode(rect.position),
		"size": VariantCodec.encode(rect.size),
		"global_position": VariantCodec.encode(global.position),
	}


# --- setup_control ------------------------------------------------------------------


## Returns {"path", "class", "changes", "rect", "anchors", "offsets",
## "warnings", "focus"?} plus the edit fields.
func setup_control(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var known: PackedStringArray = [
		"path", "scene", "preset", "resize_mode", "margin", "anchors", "offsets", "position", "size", "min_size", "size_flags",
		"grow", "pivot", "focus", "mouse_filter", "tooltip", "theme", "theme_type_variation", "overrides", "container", "properties",
	]
	var any_setting: bool = false
	for key: Variant in params:
		if not known.has(str(key)):
			return Errors.invalid_params("setup_control has no input %s." % str(key), "Its inputs: %s." % ", ".join(known.slice(2)))
		if not str(key) in ["path", "scene", "resize_mode", "margin"] and params[key] != null:
			any_setting = true
	if not any_setting:
		return Errors.invalid_params("Pass at least one setting: %s." % ", ".join(known.slice(2)))
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var resolved: Variant = SceneAccess.resolve(root, str(path_param), "path")
	if resolved is Errors.McpError:
		return resolved
	var node: Node = resolved
	var label: String = SceneAccess.node_path(root, node)
	if not node is Control:
		return Errors.invalid_params("%s is a %s, not a Control." % [label, node.get_class()], "setup_control works on Control nodes (Label, Button, Panel, containers, ...).")
	var control: Control = node
	var parent_container: Container = null
	if node != root and node.get_parent() is Container:
		parent_container = node.get_parent()
	var warnings: Array = []
	var recorder: Recorder = Recorder.new(control)
	var applied: Variant = _apply_settings(root, control, params, parent_container, recorder, warnings)
	if applied is Errors.McpError:
		recorder.restore()
		return applied
	var differences: Array = recorder.differences()
	var fields: Dictionary = {"scene": SceneAccess.path_or_null(root), "unsaved": SceneAccess.is_unsaved(root), "undo_action": null}
	if not differences.is_empty():
		var step: Undo.Step = Undo.begin("Set up %s" % str(control.name), root)
		for difference: Array in differences:
			step.manager.add_do_property(control, str(difference[0]), difference[2])
		for difference: Array in differences:
			step.manager.add_undo_property(control, str(difference[0]), difference[1])
		fields = step.commit()
	await control.get_tree().process_frame
	var changes: Array = []
	for difference: Array in differences:
		changes.append({"property": difference[0], "old_value": VariantCodec.encode(difference[1]), "value": VariantCodec.encode(control.get(str(difference[0])))})
	var out: Dictionary = {
		"path": label,
		"class": control.get_class(),
		"changes": changes,
		"rect": _rect_json(control),
		"anchors": {"left": control.anchor_left, "top": control.anchor_top, "right": control.anchor_right, "bottom": control.anchor_bottom},
		"offsets": {"left": control.offset_left, "top": control.offset_top, "right": control.offset_right, "bottom": control.offset_bottom},
		"warnings": warnings,
	}
	if params.get("focus") != null:
		out["focus"] = _focus_json(root, control)
	return _finish(out, fields, info["flags"])


static func _focus_json(root: Node, control: Control) -> Dictionary:
	var neighbors: Dictionary = {}
	for side: String in SIDES:
		neighbors[side] = _focus_target(root, control, control.get("focus_neighbor_" + side))
	return {
		"mode": FOCUS_MODES[clampi(control.focus_mode, 0, FOCUS_MODES.size() - 1)],
		"neighbors": neighbors,
		"next": _focus_target(root, control, control.focus_next),
		"previous": _focus_target(root, control, control.focus_previous),
	}


## The scene path a focus NodePath (relative to the control) resolves to.
static func _focus_target(root: Node, control: Control, value: Variant) -> Variant:
	var path: NodePath = value
	if path.is_empty():
		return null
	var found: Node = control.get_node_or_null(path)
	if found == null:
		return {"unresolved": str(path)}
	return SceneAccess.node_path(root, found)


## Applies every setting in a fixed order: theme first (it changes the
## minimum size), then contents, then the layout. Returns null or an error.
func _apply_settings(root: Node, control: Control, params: Dictionary, parent_container: Container, recorder: Recorder, warnings: Array) -> Variant:
	var label: String = SceneAccess.node_path(root, control)
	if params.has("theme"):
		var raw_theme: Variant = params["theme"]
		if raw_theme == null:
			control.theme = null
		else:
			var loaded: Variant = ThemeData.load_file(raw_theme, "Theme", "theme", "a theme file (.tres)")
			if loaded is Errors.McpError:
				return loaded
			var theme: Theme = loaded
			control.theme = theme
	if params.get("theme_type_variation") != null:
		if not params["theme_type_variation"] is String:
			return Errors.invalid_params("theme_type_variation must be a type name (\"\" clears it).")
		control.theme_type_variation = StringName(str(params["theme_type_variation"]))
	if params.get("properties") != null:
		if not params["properties"] is Dictionary:
			return Errors.invalid_params("properties must be {\"<property>\": value}, for example {\"text\": \"Start\"}.")
		var properties: Dictionary = params["properties"]
		for name: Variant in properties:
			var text: String = str(name)
			if text.contains(":"):
				return Errors.invalid_params("properties.%s: setup_control sets the control's own properties; a path into a resource goes through update_property." % text)
			if text.begins_with("theme_override_"):
				return Errors.invalid_params("properties.%s: pass theme overrides in overrides ({\"colors\": {\"font_color\": ...}})." % text)
			var plan: Variant = NodePropertyCommands.plan_property(root, control, text, properties[name], "properties." + text)
			if plan is Errors.McpError:
				return plan
			var plan_dict: Dictionary = plan
			recorder.remember(str(plan_dict["property"]))
			if not plan_dict["unchanged"]:
				ResourceCommands._apply(plan_dict)
	if params.get("overrides") != null:
		var overrides_error: Variant = _apply_overrides(control, params["overrides"], recorder)
		if overrides_error is Errors.McpError:
			return overrides_error
	if params.get("min_size") != null:
		var min_size: Variant = _vector(params["min_size"], "min_size")
		if min_size is Errors.McpError:
			return min_size
		control.custom_minimum_size = min_size
	if params.get("size_flags") != null:
		var flags_error: Variant = _apply_size_flags(control, params["size_flags"])
		if flags_error is Errors.McpError:
			return flags_error
		if parent_container == null:
			warnings.append("size_flags only take effect inside a container; %s's parent is not one." % label)
	# Layout: skipped under a container, which places its children itself.
	var layout_given: PackedStringArray = PackedStringArray()
	for key: String in LAYOUT_KEYS:
		if params.get(key) != null:
			layout_given.append(key)
	if parent_container != null and not layout_given.is_empty():
		warnings.append(
			"%s is inside the %s %s, which sets the position and size of its children on every layout; %s %s not applied. Use size_flags and min_size on the child, or the container's settings (container on the parent)." % [
				label, parent_container.get_class(), SceneAccess.node_path(root, parent_container), ", ".join(layout_given),
				"was" if layout_given.size() == 1 else "were",
			]
		)
	else:
		var layout_error: Variant = _apply_layout(control, params)
		if layout_error is Errors.McpError:
			return layout_error
	if params.get("grow") != null:
		if not params["grow"] is Dictionary:
			return Errors.invalid_params("grow must be {\"horizontal\"?: begin | end | both, \"vertical\"?: ...}.")
		var grow: Dictionary = params["grow"]
		for axis: Variant in grow:
			if not str(axis) in ["horizontal", "vertical"] or not GROW.has(str(grow[axis])):
				return Errors.invalid_params("grow must be {\"horizontal\"?: begin | end | both, \"vertical\"?: ...}; got %s." % JSON.stringify(grow))
			control.set("grow_" + str(axis), GROW.find(str(grow[axis])))
	if params.get("pivot") != null:
		if str(params["pivot"]) == "center":
			if "pivot_offset_ratio" in control:
				control.set("pivot_offset_ratio", Vector2(0.5, 0.5))
				control.pivot_offset = Vector2.ZERO
			else:
				control.pivot_offset = control.size / 2.0
		else:
			var pivot: Variant = _vector(params["pivot"], "pivot")
			if pivot is Errors.McpError:
				return pivot
			control.pivot_offset = pivot
	if params.get("focus") != null:
		var focus_error: Variant = _apply_focus(root, control, params["focus"])
		if focus_error is Errors.McpError:
			return focus_error
	if params.get("mouse_filter") != null:
		if not MOUSE_FILTERS.has(str(params["mouse_filter"])):
			return Errors.invalid_params("mouse_filter must be stop, pass or ignore.")
		control.mouse_filter = MOUSE_FILTERS.find(str(params["mouse_filter"])) as Control.MouseFilter
	if params.has("tooltip") and params["tooltip"] != null:
		if not params["tooltip"] is String:
			return Errors.invalid_params("tooltip must be text (\"\" clears it).")
		control.tooltip_text = str(params["tooltip"])
	if params.get("container") != null:
		var container_error: Variant = _apply_container(root, control, params["container"], recorder)
		if container_error is Errors.McpError:
			return container_error
	return null


func _apply_overrides(control: Control, raw: Variant, recorder: Recorder) -> Variant:
	if not raw is Dictionary:
		return Errors.invalid_params("overrides must be {\"colors\"?: {\"<name>\": value}, \"constants\"?: ..., \"font_sizes\"?: ..., \"fonts\"?: ..., \"icons\"?: ..., \"styleboxes\"?: ...}; null as a value removes that override.")
	var overrides: Dictionary = raw
	var themes: Array = []
	for pair: Array in ThemeData.theme_owners(control):
		themes.append(pair[1])
	for kind: Variant in overrides:
		var kind_text: String = str(kind)
		if not ThemeData.KINDS.has(kind_text):
			return Errors.invalid_params("overrides.%s is not an item kind; the kinds: %s." % [kind_text, ", ".join(PackedStringArray(ThemeData.KINDS.keys()))])
		if not overrides[kind] is Dictionary:
			return Errors.invalid_params("overrides.%s must be {\"<name>\": value}." % kind_text)
		var items: Dictionary = overrides[kind]
		var names: PackedStringArray = ThemeData.control_names(control, kind_text, themes)
		for name: Variant in items:
			var name_text: String = str(name)
			var key: String = "overrides.%s.%s" % [kind_text, name_text]
			var property: String = ThemeData.override_property(kind_text, name_text)
			recorder.remember(property)
			if items[name] == null:
				control.set(property, null)
				continue
			if not names.has(name_text):
				return Errors.invalid_params(
					"%s: a %s has no %s named %s." % [key, control.get_class(), ThemeData.singular(kind_text), name_text],
					"Its %s: %s." % [kind_text, ", ".join(names)],
					{"names": Array(names)}
				)
			var lookup: Callable = func(copy_type: String, copy_name: String) -> Variant:
				if copy_type.is_empty():
					return control.get_theme_stylebox(copy_name)
				return control.get_theme_stylebox(copy_name, copy_type)
			var value: Variant = ThemeData.parse_value(kind_text, items[name], key, lookup)
			if value is Errors.McpError:
				return value
			control.set(property, value)
	return null


func _apply_size_flags(control: Control, raw: Variant) -> Variant:
	if not raw is Dictionary:
		return Errors.invalid_params("size_flags must be {\"horizontal\"?: [\"fill\", \"expand\"], \"vertical\"?: [...], \"stretch_ratio\"?: n}.")
	var flags: Dictionary = raw
	for key: Variant in flags:
		var key_text: String = str(key)
		if key_text == "stretch_ratio":
			if not _number(flags[key]) or Params.num(flags[key]) <= 0.0:
				return Errors.invalid_params("size_flags.stretch_ratio must be a number above 0.")
			control.size_flags_stretch_ratio = Params.num(flags[key])
			continue
		if not key_text in ["horizontal", "vertical"]:
			return Errors.invalid_params("size_flags takes horizontal, vertical and stretch_ratio; got %s." % key_text)
		var list: Array = []
		if flags[key] is String:
			list = [flags[key]]
		elif flags[key] is Array:
			list = flags[key]
		else:
			return Errors.invalid_params("size_flags.%s must be a list of %s." % [key_text, ", ".join(PackedStringArray(SIZE_FLAGS.keys()))])
		var value: int = 0
		for flag: Variant in list:
			if not SIZE_FLAGS.has(str(flag)):
				return Errors.invalid_params("size_flags.%s: unknown flag %s; the flags: %s." % [key_text, str(flag), ", ".join(PackedStringArray(SIZE_FLAGS.keys()))])
			var bit: int = SIZE_FLAGS[str(flag)]
			value |= bit
		if (value & Control.SIZE_SHRINK_CENTER) != 0 and (value & Control.SIZE_SHRINK_END) != 0:
			return Errors.invalid_params("size_flags.%s: shrink_center and shrink_end exclude each other." % key_text)
		control.set("size_flags_" + key_text, value)
	return null


func _apply_layout(control: Control, params: Dictionary) -> Variant:
	if params.get("preset") != null:
		var preset_text: String = str(params["preset"])
		var preset: int = NodePropertyCommands.PRESETS.find(preset_text)
		if preset < 0:
			return Errors.invalid_params("preset must be one of %s." % ", ".join(NodePropertyCommands.PRESETS), "", {"allowed": Array(NodePropertyCommands.PRESETS)})
		var mode_param: Variant = Params.optional_enum(params, "resize_mode", "minsize", NodePropertyCommands.RESIZE_MODES)
		if mode_param is Errors.McpError:
			return mode_param
		var margin: int = 0
		if params.get("margin") != null:
			if not _whole(params["margin"]):
				return Errors.invalid_params("margin must be a whole number of pixels.")
			margin = Params.whole(params["margin"])
		var resize_mode: int = NodePropertyCommands.RESIZE_MODES.find(str(mode_param))
		# As the editor's layout menu: anchors mode, anchors and offsets from
		# the size the control has now, then the grow directions the preset
		# implies.
		control.set("layout_mode", 1)
		control.set_anchors_and_offsets_preset(preset as Control.LayoutPreset, resize_mode as Control.LayoutPresetMode, margin)
		control.grow_horizontal = _grow_for(control.anchor_left, control.anchor_right)
		control.grow_vertical = _grow_for(control.anchor_top, control.anchor_bottom)
	elif params.get("margin") != null or params.get("resize_mode") != null:
		return Errors.invalid_params("margin and resize_mode go with preset.")
	if params.get("anchors") != null:
		var anchors: Variant = _sides(params["anchors"], "anchors")
		if anchors is Errors.McpError:
			return anchors
		var anchor_values: Dictionary = anchors
		control.set("layout_mode", 1)
		control.anchors_preset = -1
		for side: Variant in anchor_values:
			var anchor: float = anchor_values[side]
			control.set_anchor(SIDES.find(str(side)) as Side, anchor, false, false)
	if params.get("offsets") != null:
		var offsets: Variant = _sides(params["offsets"], "offsets")
		if offsets is Errors.McpError:
			return offsets
		var offset_values: Dictionary = offsets
		for side: Variant in offset_values:
			var offset: float = offset_values[side]
			control.set_offset(SIDES.find(str(side)) as Side, offset)
	if params.get("position") != null:
		var position: Variant = _vector(params["position"], "position")
		if position is Errors.McpError:
			return position
		control.position = position
	if params.get("size") != null:
		var size: Variant = _vector(params["size"], "size")
		if size is Errors.McpError:
			return size
		control.size = size
	return null


## The grow direction a preset gives an axis with these anchors: end at
## the start edge, begin at the end edge, both when centred or stretched.
static func _grow_for(start: float, end: float) -> Control.GrowDirection:
	if start == end and start <= 0.0:
		return Control.GROW_DIRECTION_END
	if start == end and start >= 1.0:
		return Control.GROW_DIRECTION_BEGIN
	return Control.GROW_DIRECTION_BOTH


func _apply_focus(root: Node, control: Control, raw: Variant) -> Variant:
	if not raw is Dictionary:
		return Errors.invalid_params("focus must be {\"mode\"?: none | click | all, \"neighbors\"?: {\"left\"?, \"top\"?, \"right\"?, \"bottom\"?}, \"next\"?, \"previous\"?} with node paths.")
	var focus: Dictionary = raw
	for key: Variant in focus:
		var key_text: String = str(key)
		match key_text:
			"mode":
				if not FOCUS_MODES.has(str(focus[key])):
					return Errors.invalid_params("focus.mode must be none, click or all.")
				control.focus_mode = FOCUS_MODES.find(str(focus[key])) as Control.FocusMode
			"neighbors":
				if not focus[key] is Dictionary:
					return Errors.invalid_params("focus.neighbors must be {\"left\"?, \"top\"?, \"right\"?, \"bottom\"?} with node paths.")
				var neighbors: Dictionary = focus[key]
				for side: Variant in neighbors:
					if not SIDES.has(str(side)):
						return Errors.invalid_params("focus.neighbors takes left, top, right and bottom.")
					var path: Variant = _focus_path(root, control, neighbors[side], "focus.neighbors.%s" % str(side))
					if path is Errors.McpError:
						return path
					control.set("focus_neighbor_" + str(side), path)
			"next", "previous":
				var path: Variant = _focus_path(root, control, focus[key], "focus.%s" % key_text)
				if path is Errors.McpError:
					return path
				control.set("focus_" + key_text, path)
			_:
				return Errors.invalid_params("focus takes mode, neighbors, next and previous; got %s." % key_text)
	return null


## A focus target (a scene path, or null or "" to clear) as the NodePath
## from the control that the focus properties store.
static func _focus_path(root: Node, control: Control, raw: Variant, key: String) -> Variant:
	if raw == null or str(raw).is_empty():
		return NodePath()
	if not raw is String:
		return Errors.invalid_params("%s must be the path of a Control in the scene." % key)
	var resolved: Variant = SceneAccess.resolve(root, str(raw), key)
	if resolved is Errors.McpError:
		return resolved
	if not resolved is Control:
		var other: Node = resolved
		return Errors.invalid_params("%s: %s is a %s; focus moves between Controls." % [key, SceneAccess.node_path(root, other), other.get_class()])
	var target: Control = resolved
	if target == control:
		return Errors.invalid_params("%s points at the control itself." % key)
	return control.get_path_to(target)


## Container settings by plain names, per container class.
func _apply_container(root: Node, control: Control, raw: Variant, recorder: Recorder) -> Variant:
	var label: String = SceneAccess.node_path(root, control)
	if not control is Container:
		return Errors.invalid_params("%s is a %s, not a container; container settings apply to containers (HBoxContainer, GridContainer, MarginContainer, ...)." % [label, control.get_class()])
	if not raw is Dictionary:
		return Errors.invalid_params("container must be {\"<setting>\": value}.")
	var settings: Dictionary = raw
	var allowed: PackedStringArray = _container_keys(control)
	for key: Variant in settings:
		var key_text: String = str(key)
		var value: Variant = settings[key]
		if not allowed.has(key_text):
			return Errors.invalid_params(
				"container.%s does not apply to a %s." % [key_text, control.get_class()],
				("Its settings: %s." % ", ".join(allowed)) if not allowed.is_empty() else "A %s has no settings here; use overrides or properties." % control.get_class()
			)
		match key_text:
			"separation", "h_separation", "v_separation":
				if not _whole(value):
					return Errors.invalid_params("container.%s must be a whole number of pixels." % key_text)
				var property: String = ThemeData.override_property("constants", key_text)
				recorder.remember(property)
				control.set(property, Params.whole(value))
			"margins":
				var margins: Dictionary = {}
				if _number(value):
					for side: String in SIDES:
						margins[side] = value
				else:
					var sides: Variant = _sides(value, "container.margins")
					if sides is Errors.McpError:
						return sides
					margins = sides
				for side: Variant in margins:
					if not _whole(margins[side]):
						return Errors.invalid_params("container.margins values must be whole numbers of pixels.")
					var property: String = ThemeData.override_property("constants", "margin_" + str(side))
					recorder.remember(property)
					control.set(property, Params.whole(margins[side]))
			"columns":
				if not _whole(value) or Params.whole(value) < 1:
					return Errors.invalid_params("container.columns must be a whole number of 1 or more.")
				control.set("columns", Params.whole(value))
			"alignment":
				if not ALIGNMENTS.has(str(value)):
					return Errors.invalid_params("container.alignment must be begin, center or end.")
				control.set("alignment", ALIGNMENTS.find(str(value)))
			"use_top_left", "vertical", "reverse_fill", "follow_focus":
				if not value is bool:
					return Errors.invalid_params("container.%s must be true or false." % key_text)
				control.set(key_text, value)
			"split_offset":
				if not _whole(value):
					return Errors.invalid_params("container.split_offset must be a whole number of pixels.")
				control.set("split_offset", Params.whole(value))
	return null


static func _container_keys(control: Control) -> PackedStringArray:
	if control is BoxContainer:
		return ["separation", "alignment"]
	if control is GridContainer:
		return ["columns", "h_separation", "v_separation"]
	if control is MarginContainer:
		return ["margins"]
	if control is FlowContainer:
		return ["h_separation", "v_separation", "alignment", "vertical", "reverse_fill"]
	if control is SplitContainer:
		return ["separation", "split_offset", "vertical"]
	if control is CenterContainer:
		return ["use_top_left"]
	if control is ScrollContainer:
		return ["follow_focus"]
	return []


# --- add_virtual_joystick ----------------------------------------------------------------


## Returns {"path", "class", "implementation", "created_files", "actions",
## "rect", "center", "radius", "warnings"} plus the edit fields.
func add_virtual_joystick(params: Dictionary) -> Variant:
	var implementation_param: Variant = Params.optional_enum(params, "implementation", "auto", IMPLEMENTATIONS)
	if implementation_param is Errors.McpError:
		return implementation_param
	var mode_param: Variant = Params.optional_enum(params, "mode", "fixed", JOYSTICK_MODES)
	if mode_param is Errors.McpError:
		return mode_param
	var visibility_param: Variant = Params.optional_enum(params, "visibility", "always", VISIBILITIES)
	if visibility_param is Errors.McpError:
		return visibility_param
	var preset_param: Variant = Params.optional_enum(params, "preset", "bottom_left", JOYSTICK_PRESETS)
	if preset_param is Errors.McpError:
		return preset_param
	var overwrite: Variant = Params.optional_bool(params, "overwrite", false)
	if overwrite is Errors.McpError:
		return overwrite
	var diameter: float = 160.0
	if params.get("size") != null:
		if not _number(params["size"]) or Params.num(params["size"]) < 20.0 or Params.num(params["size"]) > 1000.0:
			return Errors.invalid_params("size must be the joystick's diameter in pixels, 20 to 1000.")
		diameter = Params.num(params["size"])
	var area: Vector2 = Vector2(diameter, diameter)
	if params.get("area_size") != null:
		var area_value: Variant = _vector(params["area_size"], "area_size")
		if area_value is Errors.McpError:
			return area_value
		area = area_value
		if area.x < diameter or area.y < diameter:
			return Errors.invalid_params("area_size must be at least the joystick's size (%s) on both axes." % diameter)
	var margin: float = 32.0
	if params.get("margin") != null:
		if not _number(params["margin"]):
			return Errors.invalid_params("margin must be a number of pixels.")
		margin = Params.num(params["margin"])
	var deadzone: float = 0.2
	if params.get("deadzone") != null:
		if not _number(params["deadzone"]) or Params.num(params["deadzone"]) < 0.0 or Params.num(params["deadzone"]) >= 1.0:
			return Errors.invalid_params("deadzone must be a number from 0 to below 1 (a fraction of the joystick's radius).")
		deadzone = Params.num(params["deadzone"])
	var clamp_zone: float = 1.0
	if params.get("clamp_zone") != null:
		if not _number(params["clamp_zone"]) or Params.num(params["clamp_zone"]) < 0.1 or Params.num(params["clamp_zone"]) > 2.0:
			return Errors.invalid_params("clamp_zone must be a number from 0.1 to 2 (how far the stick moves, as a fraction of the radius).")
		clamp_zone = Params.num(params["clamp_zone"])
	# Actions: each must exist in the project's input map.
	var actions: Dictionary = DEFAULT_ACTIONS.duplicate()
	if params.get("actions") != null:
		if not params["actions"] is Dictionary:
			return Errors.invalid_params("actions must be {\"left\"?, \"right\"?, \"up\"?, \"down\"?} with input map action names.")
		var given: Dictionary = params["actions"]
		for key: Variant in given:
			if not ACTION_KEYS.has(str(key)) or not given[key] is String or str(given[key]).is_empty():
				return Errors.invalid_params("actions must be {\"left\"?, \"right\"?, \"up\"?, \"down\"?} with input map action names; got %s." % JSON.stringify(given))
			actions[str(key)] = str(given[key])
	for key: String in ACTION_KEYS:
		var action: String = actions[key]
		if not ProjectSettings.has_setting("input/" + action):
			return Errors.not_found(
				"actions.%s: the input map has no action %s." % [key, action],
				"Add it with add_input_action first, or pick one of the project's actions (list_input_actions).",
				{"action": action}
			)
	var colors: Dictionary = {"base": Color(1, 1, 1, 0.25), "tip": Color(1, 1, 1, 0.65)}
	if params.get("colors") != null:
		if not params["colors"] is Dictionary:
			return Errors.invalid_params("colors must be {\"base\"?: colour, \"tip\"?: colour}.")
		var given_colors: Dictionary = params["colors"]
		for key: Variant in given_colors:
			if not str(key) in ["base", "tip"]:
				return Errors.invalid_params("colors takes base and tip.")
			var parsed: Dictionary = ValueParser.parse(given_colors[key], TYPE_COLOR, PROPERTY_HINT_NONE, "", "colors." + str(key))
			if not parsed["ok"]:
				return ValueParser.to_error(parsed, "colors." + str(key))
			colors[str(key)] = parsed["value"]
	var textures: Dictionary = {}
	if params.get("textures") != null:
		if not params["textures"] is Dictionary:
			return Errors.invalid_params("textures must be {\"base\"?: res:// image, \"tip\"?: res:// image}.")
		var given_textures: Dictionary = params["textures"]
		for key: Variant in given_textures:
			if not str(key) in ["base", "tip"]:
				return Errors.invalid_params("textures takes base and tip.")
			var texture: Variant = ThemeData.load_file(given_textures[key], "Texture2D", "textures." + str(key), "an image")
			if texture is Errors.McpError:
				return texture
			textures[str(key)] = texture
	var builtin_available: bool = ClassDB.class_exists("VirtualJoystick")
	var implementation: String = str(implementation_param)
	var visibility: String = str(visibility_param)
	if implementation == "builtin" and not builtin_available:
		return Errors.invalid_params(
			"This Godot version (%s) has no VirtualJoystick node; it came with Godot 4.7." % Engine.get_version_info()["string"],
			"Use implementation script (or auto)."
		)
	if implementation == "builtin" and visibility == "touchscreen_only":
		return Errors.invalid_params("The built-in VirtualJoystick shows always or when touched; touchscreen_only is a setting of the script joystick.", "Use implementation script, or visibility when_touched.")
	if implementation == "auto":
		implementation = "builtin" if builtin_available and visibility != "touchscreen_only" else "script"
	var script_path: String = ""
	if implementation == "script":
		var raw_script: String = str(params.get("script_path", DEFAULT_SCRIPT_PATH)) if params.get("script_path") != null else DEFAULT_SCRIPT_PATH
		var checked_script: Variant = ScriptFiles.script_path(raw_script, true, "script_path")
		if checked_script is Errors.McpError:
			return checked_script
		script_path = checked_script
	elif params.get("script_path") != null:
		return Errors.invalid_params("script_path goes with the script joystick; the built-in VirtualJoystick needs no script.", "Pass implementation: \"script\" to write one.")
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	# The parent: given, the scene's first CanvasLayer, or a new one.
	var parent: Node = null
	var new_layer: CanvasLayer = null
	var warnings: Array = []
	if params.get("parent") != null:
		if not params["parent"] is String:
			return Errors.invalid_params("parent must be the path of a node in the scene.")
		var resolved_parent: Variant = SceneAccess.resolve(root, str(params["parent"]), "parent")
		if resolved_parent is Errors.McpError:
			return resolved_parent
		parent = resolved_parent
		if not (parent is CanvasLayer or parent is Control or parent == root):
			return Errors.invalid_params(
				"parent: %s is a %s; a joystick goes under a CanvasLayer or a Control so it stays on screen." % [SceneAccess.node_path(root, parent), parent.get_class()],
				"Leave parent out to use (or create) a CanvasLayer."
			)
		if parent is Container:
			warnings.append("%s is a container: it places the joystick itself, so preset and margin do not apply." % SceneAccess.node_path(root, parent))
	else:
		parent = _find_canvas_layer(root)
		if parent == null:
			if root is Control and not root is Container:
				parent = root
			else:
				new_layer = CanvasLayer.new()
				new_layer.name = VisualBatch.unique_name(root, "TouchControls")
				parent = new_layer
	var name_text: String = "VirtualJoystick"
	if params.get("name") != null:
		if not params["name"] is String or not str(params["name"]).validate_node_name() == str(params["name"]) or str(params["name"]).is_empty():
			return Errors.invalid_params("name must be a node name (no . : @ / \" %).")
		name_text = str(params["name"])
	var created_files: Array = []
	var joystick: Control = null
	if implementation == "builtin":
		joystick = ClassDB.instantiate("VirtualJoystick")
		joystick.set("joystick_mode", JOYSTICK_MODES.find(str(mode_param)))
		joystick.set("joystick_size", diameter)
		joystick.set("tip_size", diameter / 2.0)
		joystick.set("deadzone_ratio", deadzone)
		joystick.set("clampzone_ratio", clamp_zone)
		joystick.set("visibility_mode", 1 if visibility == "when_touched" else 0)
		for key: String in ACTION_KEYS:
			joystick.set("action_" + key, StringName(str(actions[key])))
		if params.get("colors") != null or not textures.is_empty():
			for part: String in ["base", "tip"]:
				var part_color: Color = colors[part]
				var box: StyleBox = _joystick_box(part_color, textures.get(part))
				var item: String = "joystick" if part == "base" else "tip"
				joystick.add_theme_stylebox_override("normal_" + item, box)
				joystick.add_theme_stylebox_override("pressed_" + item, box)
		if not ProjectSettings.get_setting(EMULATE_TOUCH_SETTING, false):
			warnings.append(
				"The built-in VirtualJoystick reacts to touches. To try it with the mouse on a desktop, set %s to true (set_project_setting), or add it with implementation script, which also takes the mouse." % EMULATE_TOUCH_SETTING
			)
	else:
		var replace: bool = overwrite == true
		var written: Variant = await _write_script(script_path, replace)
		if written is Errors.McpError:
			return written
		var written_info: Dictionary = written
		if written_info["created"]:
			created_files.append(script_path)
		var script: Script = ResourceLoader.load(script_path, "", ResourceLoader.CACHE_MODE_REPLACE)
		if script == null or str(script.get_instance_base_type()) != "Control":
			return Errors.internal("%s was written but does not load as a script." % script_path)
		joystick = Control.new()
		joystick.set_script(script)
		joystick.set("mode", JOYSTICK_MODES.find(str(mode_param)))
		joystick.set("visibility", VISIBILITIES.find(visibility))
		joystick.set("base_radius", diameter / 2.0)
		joystick.set("tip_radius", diameter * 0.225)
		joystick.set("deadzone", deadzone)
		joystick.set("clamp_zone", clamp_zone)
		for key: String in ACTION_KEYS:
			joystick.set("action_" + key, StringName(str(actions[key])))
		joystick.set("base_color", colors["base"])
		joystick.set("tip_color", colors["tip"])
		if textures.has("base"):
			joystick.set("base_texture", textures["base"])
		if textures.has("tip"):
			joystick.set("tip_texture", textures["tip"])
	joystick.name = VisualBatch.unique_name(parent, name_text) if new_layer == null else name_text
	joystick.mouse_filter = Control.MOUSE_FILTER_IGNORE if implementation == "script" else joystick.mouse_filter
	_place(joystick, str(preset_param), area, margin)
	if params.get("position") != null:
		var position: Variant = _vector(params["position"], "position")
		if position is Errors.McpError:
			joystick.free()
			if new_layer != null:
				new_layer.free()
			return position
		joystick.set("layout_mode", 0)
		joystick.set_anchors_preset(Control.PRESET_TOP_LEFT)
		joystick.position = position
		joystick.size = area
	var batch: VisualBatch = VisualBatch.new(root)
	if new_layer != null:
		new_layer.add_child(joystick)
		batch.add_node(root, new_layer)
	else:
		batch.add_node(parent, joystick)
	var committed: Variant = batch.commit("Add virtual joystick %s" % str(joystick.name))
	if committed is Errors.McpError:
		return committed
	var fields: Dictionary = committed
	await joystick.get_tree().process_frame
	var rect: Rect2 = joystick.get_global_rect()
	var center: Vector2 = rect.position + rect.size / 2.0
	if implementation == "builtin" and str(mode_param) == "fixed":
		var ratio: Vector2 = joystick.get("initial_offset_ratio")
		center = rect.position + rect.size * ratio
	var actions_out: Dictionary = {}
	for key: String in ACTION_KEYS:
		actions_out[key] = actions[key]
	var out: Dictionary = {
		"path": SceneAccess.node_path(root, joystick),
		"class": joystick.get_class(),
		"implementation": implementation,
		"mode": mode_param,
		"created_files": created_files,
		"actions": actions_out,
		"rect": _rect_json(joystick),
		"center": VariantCodec.encode(center),
		"radius": diameter / 2.0,
		"warnings": warnings,
	}
	if implementation == "script":
		out["script"] = script_path
	if new_layer != null:
		out["canvas_layer"] = SceneAccess.node_path(root, new_layer)
	return _finish(out, fields, info["flags"])


static func _find_canvas_layer(root: Node) -> CanvasLayer:
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var node: Node = stack.pop_front()
		if node is CanvasLayer and node != root:
			var layer: CanvasLayer = node
			return layer
		for child: Node in node.get_children():
			if child.owner == root:
				stack.append(child)
	return null


## A round stylebox of colour, or a texture stylebox.
static func _joystick_box(color: Color, texture: Variant) -> StyleBox:
	if texture is Texture2D:
		var textured: StyleBoxTexture = StyleBoxTexture.new()
		textured.texture = texture
		return textured
	var box: StyleBoxFlat = StyleBoxFlat.new()
	box.bg_color = color
	box.set_corner_radius_all(4096)
	box.anti_aliasing = true
	return box


## Anchors the joystick to a corner, edge or the centre of its parent area,
## keeping its size, margin pixels from the edges.
static func _place(control: Control, preset_name: String, area: Vector2, margin: float) -> void:
	var preset: int = NodePropertyCommands.PRESETS.find(preset_name)
	control.set("layout_mode", 1)
	control.anchors_preset = preset
	var horizontal: Vector2 = _axis_offsets(control.anchor_left, area.x, margin)
	var vertical: Vector2 = _axis_offsets(control.anchor_top, area.y, margin)
	control.offset_left = horizontal.x
	control.offset_right = horizontal.y
	control.offset_top = vertical.x
	control.offset_bottom = vertical.y


static func _axis_offsets(anchor: float, length: float, margin: float) -> Vector2:
	if anchor <= 0.0:
		return Vector2(margin, margin + length)
	if anchor >= 1.0:
		return Vector2(-margin - length, -margin)
	return Vector2(-length / 2.0, length / 2.0)


## Writes the joystick script from the template unless the same text is
## there already. Returns {"created": bool} or an error (a different file
## at the path without overwrite).
func _write_script(path: String, overwrite: bool) -> Variant:
	var template: String = FileAccess.get_file_as_string(TEMPLATE_PATH)
	if template.is_empty():
		return Errors.internal("The joystick template %s is missing." % TEMPLATE_PATH)
	if Paths.file_exists(path):
		var existing: String = FileAccess.get_file_as_string(path)
		if existing == template:
			return {"created": false}
		if not overwrite:
			return Errors.already_exists(
				"%s already exists with other content." % path,
				"Pass overwrite: true to replace it with the joystick script, or a different script_path.",
				{"path": path}
			)
	await ScriptFiles.lock(path)
	var err: Errors.McpError = ScriptFiles.write_atomic(path, template.to_utf8_buffer())
	if err == null:
		await ScriptFiles.after_write(path, template, true)
	ScriptFiles.unlock(path)
	if err != null:
		return err
	return {"created": true}
