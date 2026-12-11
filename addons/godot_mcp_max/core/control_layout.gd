@tool
extends RefCounted
## Layout presets of a Control, applied as the editor's layout menu applies
## them, and the recorder that turns what a call changed on a control into
## one undo step. Shared by set_anchor_preset and setup_control.
##
## A preset is applied to the live control: anchors mode, the preset's
## anchors, the offsets for the resize mode from the size the control had
## before the call (so the keep_* modes keep it, also on an axis a wide
## preset stretched before), then the grow directions the preset implies. The stored properties that changed are recorded afterwards, in
## the order the layout menu sets them (layout_mode and anchors_preset first:
## setting anchors_preset resizes the control, so anchors and offsets must be
## set after it, on undo as on redo).

const PropertyAccess := preload("res://addons/godot_mcp_max/core/property_access.gd")

## Control.LayoutPreset names in snake case, in enum order.
const PRESETS: PackedStringArray = [
	"top_left", "top_right", "bottom_left", "bottom_right", "center_left", "center_top", "center_right",
	"center_bottom", "center", "left_wide", "top_wide", "right_wide", "bottom_wide", "vcenter_wide",
	"hcenter_wide", "full_rect",
]
const RESIZE_MODES: PackedStringArray = ["minsize", "keep_width", "keep_height", "keep_size"]
const LAYOUT_ORDER: PackedStringArray = [
	"layout_mode", "anchors_preset", "anchor_left", "anchor_top", "anchor_right", "anchor_bottom",
	"offset_left", "offset_top", "offset_right", "offset_bottom",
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
	## layout ones first in LAYOUT_ORDER.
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


## Applies a layout preset to the live control (preset and resize_mode are
## indexes into PRESETS and RESIZE_MODES; margin in pixels).
static func apply_preset(control: Control, preset: int, resize_mode: int, margin: int) -> void:
	# set_anchors_and_offsets_preset() moves the anchors keeping the offsets,
	# which changes the size on an axis that was stretched before, and then
	# reads that size for the keep_* modes. The size before the call is put
	# back between the two, so keep_size keeps the size the control had.
	var size_before: Vector2 = control.size
	control.set("layout_mode", 1)
	control.set_anchors_preset(preset as Control.LayoutPreset)
	control.set_size(size_before)
	control.set_offsets_preset(preset as Control.LayoutPreset, resize_mode as Control.LayoutPresetMode, margin)
	control.grow_horizontal = grow_for(control.anchor_left, control.anchor_right)
	control.grow_vertical = grow_for(control.anchor_top, control.anchor_bottom)


## The grow direction a preset gives an axis with these anchors: end at
## the start edge, begin at the end edge, both when centred or stretched.
static func grow_for(start: float, end: float) -> Control.GrowDirection:
	if start == end and start <= 0.0:
		return Control.GROW_DIRECTION_END
	if start == end and start >= 1.0:
		return Control.GROW_DIRECTION_BEGIN
	return Control.GROW_DIRECTION_BOTH


## Records a recorder's differences on step's manager: do sets the values
## after the call, undo the values before it.
static func record(manager: EditorUndoRedoManager, object: Object, differences: Array) -> void:
	for difference: Array in differences:
		manager.add_do_property(object, str(difference[0]), difference[2])
	for difference: Array in differences:
		manager.add_undo_property(object, str(difference[0]), difference[1])
