@tool
extends RefCounted
## Input events as JSON, shared by the editor (input map tools) and the game
## (input simulation, the game's InputMap). Uses no editor class.
##
## Encoded form of an event (what get_input_actions returns and
## set_input_action accepts):
## - {"type": "key", "text", "keycode", "physical_keycode", "key_label",
##   "unicode", "modifiers": [...], "device"}: key names as Godot prints them
##   ("W", "Space", "Escape"), null when unset;
## - {"type": "mouse_button", "text", "button": "left" | ..., "modifiers",
##   "double_click", "device"};
## - {"type": "joypad_button", "text", "button": "a" | ..., "device"};
## - {"type": "joypad_motion", "text", "axis": "left_x" | ..., "axis_value",
##   "device"};
## - other classes: {"type": <class>, "text"} (read only).
## text is InputEvent.as_text(): "W" for a keycode, "W - Physical" for a
## physical keycode, "W - Unicode" for a key label.
##
## Shorthand strings (set_input_action): "W", "Shift+W", "Space" (keycode,
## the Input Map dialog's default key mode), "W - Physical" or
## "W (Physical)" (physical keycode), "W - Unicode" or "W (Unicode)" (key
## label), "mouse_left" ... "mouse_xbutton2", "joy_a" ... "joy_dpad_right",
## "joy_left_x-" / "joy_left_x+" ... "joy_trigger_right" (axis, direction).

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")

## The device of events written to the input map: all devices, as the Input
## Map dialog's "All Devices".
const ALL_DEVICES: int = -1
const MOUSE_BUTTONS: Dictionary[String, int] = {
	"left": MOUSE_BUTTON_LEFT,
	"right": MOUSE_BUTTON_RIGHT,
	"middle": MOUSE_BUTTON_MIDDLE,
	"wheel_up": MOUSE_BUTTON_WHEEL_UP,
	"wheel_down": MOUSE_BUTTON_WHEEL_DOWN,
	"wheel_left": MOUSE_BUTTON_WHEEL_LEFT,
	"wheel_right": MOUSE_BUTTON_WHEEL_RIGHT,
	"xbutton1": MOUSE_BUTTON_XBUTTON1,
	"xbutton2": MOUSE_BUTTON_XBUTTON2,
}
const JOY_BUTTONS: Dictionary[String, int] = {
	"a": JOY_BUTTON_A,
	"b": JOY_BUTTON_B,
	"x": JOY_BUTTON_X,
	"y": JOY_BUTTON_Y,
	"back": JOY_BUTTON_BACK,
	"guide": JOY_BUTTON_GUIDE,
	"start": JOY_BUTTON_START,
	"left_stick": JOY_BUTTON_LEFT_STICK,
	"right_stick": JOY_BUTTON_RIGHT_STICK,
	"left_shoulder": JOY_BUTTON_LEFT_SHOULDER,
	"right_shoulder": JOY_BUTTON_RIGHT_SHOULDER,
	"dpad_up": JOY_BUTTON_DPAD_UP,
	"dpad_down": JOY_BUTTON_DPAD_DOWN,
	"dpad_left": JOY_BUTTON_DPAD_LEFT,
	"dpad_right": JOY_BUTTON_DPAD_RIGHT,
	"misc1": JOY_BUTTON_MISC1,
	"paddle1": JOY_BUTTON_PADDLE1,
	"paddle2": JOY_BUTTON_PADDLE2,
	"paddle3": JOY_BUTTON_PADDLE3,
	"paddle4": JOY_BUTTON_PADDLE4,
	"touchpad": JOY_BUTTON_TOUCHPAD,
}
const JOY_AXES: Dictionary[String, int] = {
	"left_x": JOY_AXIS_LEFT_X,
	"left_y": JOY_AXIS_LEFT_Y,
	"right_x": JOY_AXIS_RIGHT_X,
	"right_y": JOY_AXIS_RIGHT_Y,
	"trigger_left": JOY_AXIS_TRIGGER_LEFT,
	"trigger_right": JOY_AXIS_TRIGGER_RIGHT,
}
const MODIFIERS: PackedStringArray = ["shift", "ctrl", "alt", "meta"]
## Other spellings of the modifier names.
const MODIFIER_ALIASES: Dictionary[String, String] = {
	"control": "ctrl", "option": "alt", "cmd": "meta", "command": "meta", "super": "meta", "win": "meta",
}
const MODIFIER_KEYS: Dictionary[String, Key] = {
	"shift": KEY_SHIFT, "ctrl": KEY_CTRL, "alt": KEY_ALT, "meta": KEY_META,
}
const MAX_SUGGESTIONS: int = 5

static var _key_names: PackedStringArray = PackedStringArray()


## Every key name Godot knows ("A", "Space", "Escape", "F1", ...).
static func key_names() -> PackedStringArray:
	if not _key_names.is_empty():
		return _key_names
	var names: PackedStringArray = PackedStringArray()
	for code: int in range(32, 256):
		var text: String = OS.get_keycode_string(code)
		if not text.is_empty() and not names.has(text):
			names.append(text)
	for code: int in range(KEY_SPECIAL + 1, KEY_SPECIAL + 0x200):
		var text: String = OS.get_keycode_string(code)
		if not text.is_empty() and not text.begins_with("(") and not names.has(text):
			names.append(text)
	_key_names = names
	return names


## Up to five key names that look like name.
static func suggest_keys(name: String) -> Array:
	return suggest(name, Array(key_names()))


static func suggest(name: String, names: Array) -> Array:
	var scored: Array = []
	var wanted: String = name.to_lower()
	for candidate: Variant in names:
		var text: String = str(candidate)
		var score: float = wanted.similarity(text.to_lower())
		if text.to_lower().begins_with(wanted) and not wanted.is_empty():
			score = maxf(score, 0.6)
		elif wanted.length() >= 3 and _distance(wanted, text.to_lower()) <= 2:
			# Typos such as swapped letters, which share few letter pairs.
			score = maxf(score, 0.5 - 0.1 * _distance(wanted, text.to_lower()))
		if score > 0.3:
			scored.append([score, text])
	scored.sort_custom(func(a: Array, b: Array) -> bool:
		var sa: float = a[0]
		var sb: float = b[0]
		return sa > sb if sa != sb else str(a[1]) < str(b[1]))
	var out: Array = []
	for item: Array in scored.slice(0, MAX_SUGGESTIONS):
		out.append(item[1])
	return out


## Edit distance (Levenshtein, with adjacent swaps counted as one edit).
static func _distance(a: String, b: String) -> int:
	if absi(a.length() - b.length()) > 2:
		return 3
	var width: int = b.length() + 1
	var cells: PackedInt32Array = PackedInt32Array()
	cells.resize((a.length() + 1) * width)
	for i: int in a.length() + 1:
		cells[i * width] = i
	for j: int in width:
		cells[j] = j
	for i: int in range(1, a.length() + 1):
		for j: int in range(1, width):
			var cost: int = 0 if a[i - 1] == b[j - 1] else 1
			var best: int = mini(mini(cells[(i - 1) * width + j] + 1, cells[i * width + j - 1] + 1), cells[(i - 1) * width + j - 1] + cost)
			if i > 1 and j > 1 and a[i - 1] == b[j - 2] and a[i - 2] == b[j - 1]:
				best = mini(best, cells[(i - 2) * width + j - 2] + 1)
			cells[i * width + j] = best
	return cells[a.length() * width + b.length()]


## The keycode of one key name ("W", "space", "Esc"), or KEY_NONE.
static func keycode_of(name: String) -> Key:
	var text: String = name.strip_edges()
	if text.is_empty():
		return KEY_NONE
	var found: Key = OS.find_keycode_from_string(text)
	if found != KEY_NONE:
		return found
	# find_keycode_from_string is case-sensitive for names such as "Space".
	for known: String in key_names():
		if known.to_lower() == text.to_lower():
			return OS.find_keycode_from_string(known)
	match text.to_lower():
		"esc":
			return KEY_ESCAPE
		"return":
			return KEY_ENTER
		"del":
			return KEY_DELETE
		"ins":
			return KEY_INSERT
		"control":
			return KEY_CTRL
		"cmd", "command", "super", "win":
			return KEY_META
		"option":
			return KEY_ALT
		"pgup":
			return KEY_PAGEUP
		"pgdown":
			return KEY_PAGEDOWN
	return KEY_NONE


## A modifier name ("shift", "Ctrl", "cmd") in its canonical form, or "".
static func modifier_name(text: String) -> String:
	var lower: String = text.strip_edges().to_lower()
	if MODIFIERS.has(lower):
		return lower
	return MODIFIER_ALIASES.get(lower, "")


## Reads a modifiers list (["shift", "ctrl"]) into a Dictionary of the four
## canonical names, or an error.
static func parse_modifiers(value: Variant, key: String = "modifiers") -> Variant:
	var out: Dictionary = {"shift": false, "ctrl": false, "alt": false, "meta": false}
	if value == null:
		return out
	var items: Array = []
	if value is String:
		items = Array(str(value).split("+", false))
	elif value is Array:
		items = value
	else:
		return Errors.invalid_params("%s must be a list such as [\"shift\", \"ctrl\"]." % key)
	for item: Variant in items:
		var name: String = modifier_name(str(item)) if item is String else ""
		if name.is_empty():
			return Errors.invalid_params(
				"%s: %s is not a modifier." % [key, str(item)],
				"Use shift, ctrl, alt or meta (cmd)."
			)
		out[name] = true
	return out


static func any_modifier(mods: Dictionary) -> bool:
	for name: String in MODIFIERS:
		if mods.get(name) == true:
			return true
	return false


static func merge_modifiers(a: Dictionary, b: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for name: String in MODIFIERS:
		out[name] = a.get(name) == true or b.get(name) == true
	return out


static func modifier_list(mods: Dictionary) -> Array:
	var out: Array = []
	for name: String in MODIFIERS:
		if mods.get(name) == true:
			out.append(name)
	return out


static func apply_modifiers(event: InputEventWithModifiers, mods: Dictionary) -> void:
	event.shift_pressed = mods.get("shift") == true
	event.ctrl_pressed = mods.get("ctrl") == true
	event.alt_pressed = mods.get("alt") == true
	event.meta_pressed = mods.get("meta") == true


static func modifiers_of(event: InputEventWithModifiers) -> Array:
	var out: Array = []
	if event.shift_pressed:
		out.append("shift")
	if event.ctrl_pressed:
		out.append("ctrl")
	if event.alt_pressed:
		out.append("alt")
	if event.meta_pressed:
		out.append("meta")
	return out


## A key combination such as "W", "Shift+A" or "ctrl+shift+F5": returns
## {"keycode": Key, "modifiers": {...}, "label": "Shift+A"} or an error with
## suggestions. A lone modifier key ("Shift") is a key, not a modifier.
static func parse_combo(text: String, key: String = "key") -> Variant:
	var stripped: String = text.strip_edges()
	if stripped.is_empty():
		return Errors.invalid_params("%s must not be empty." % key, "Use a key name such as \"W\", \"Space\" or \"Shift+A\".")
	var parts: PackedStringArray = PackedStringArray()
	if stripped == "+" or stripped.ends_with("++"):
		# "+" itself, or a combination ending in the plus key.
		parts = stripped.substr(0, maxi(0, stripped.length() - 2)).split("+", false)
		parts.append("+")
	else:
		parts = stripped.split("+", false)
	if parts.is_empty():
		return Errors.invalid_params("%s is not a key: %s." % [key, text])
	var mods: Dictionary = {"shift": false, "ctrl": false, "alt": false, "meta": false}
	for i: int in parts.size() - 1:
		var name: String = modifier_name(parts[i])
		if name.is_empty():
			return Errors.invalid_params(
				"%s: %s in %s is not a modifier." % [key, parts[i], text],
				"Write modifiers before the key, joined by +: \"Shift+A\", \"Ctrl+Shift+S\"."
			)
		mods[name] = true
	var last: String = parts[parts.size() - 1]
	var code: Key = KEY_PLUS if last == "+" else keycode_of(last)
	if code == KEY_NONE:
		var suggestions: Array = suggest_keys(last)
		var hint: String = "Use a key name as Godot prints it, for example \"W\", \"Space\", \"Escape\", \"Enter\", \"Left\" or \"F1\"."
		if not suggestions.is_empty():
			hint = "Did you mean %s?" % ", ".join(PackedStringArray(suggestions))
		return Errors.invalid_params("%s: %s is not a key name." % [key, last], hint, {"key": last, "suggestions": suggestions})
	# A key name that already carries modifier bits ("Shift+A" found whole).
	var bare: Key = (code & KEY_CODE_MASK) as Key
	if code & KEY_MASK_SHIFT:
		mods["shift"] = true
	if code & KEY_MASK_CTRL:
		mods["ctrl"] = true
	if code & KEY_MASK_ALT:
		mods["alt"] = true
	if code & KEY_MASK_META:
		mods["meta"] = true
	return {"keycode": bare, "modifiers": mods, "label": combo_label(bare, mods)}


static func combo_label(keycode: Key, mods: Dictionary) -> String:
	var parts: PackedStringArray = PackedStringArray()
	for name: String in MODIFIERS:
		if mods.get(name) == true:
			parts.append(name.capitalize() if name != "ctrl" else "Ctrl")
	parts.append(OS.get_keycode_string(keycode))
	return "+".join(parts)


## The text a key types: the character of a printable key (upper case with
## shift for letters), or 0.
static func unicode_for(keycode: Key, shift: bool) -> int:
	var code: int = keycode
	if code >= KEY_A and code <= KEY_Z:
		return code if shift else code + 32
	if code >= 32 and code < 127:
		return code
	return 0


## A key name or code given as a number or a string, or KEY_NONE.
static func _key_value(value: Variant) -> Key:
	if value is int:
		var number: int = value
		return number as Key
	if value is float:
		var f: float = value
		return int(f) as Key
	if value is String:
		return keycode_of(str(value))
	return KEY_NONE


# --- encoding ----------------------------------------------------------------


static func _key_text(code: Key) -> Variant:
	if code == KEY_NONE:
		return null
	return OS.get_keycode_string(code)


static func button_name(index: int) -> Variant:
	for name: String in MOUSE_BUTTONS:
		if MOUSE_BUTTONS[name] == index:
			return name
	return index


static func joy_button_name(index: int) -> Variant:
	for name: String in JOY_BUTTONS:
		if JOY_BUTTONS[name] == index:
			return name
	return index


static func joy_axis_name(index: int) -> Variant:
	for name: String in JOY_AXES:
		if JOY_AXES[name] == index:
			return name
	return index


## The encoded form of an event (see the top of this file).
static func encode(event: InputEvent) -> Dictionary:
	var out: Dictionary = {"type": event.get_class(), "text": event.as_text()}
	if event is InputEventKey:
		var key: InputEventKey = event
		out["type"] = "key"
		out["keycode"] = _key_text(key.keycode)
		out["physical_keycode"] = _key_text(key.physical_keycode)
		out["key_label"] = _key_text(key.key_label)
		out["unicode"] = key.unicode
		out["modifiers"] = modifiers_of(key)
		out["device"] = key.device
	elif event is InputEventMouseButton:
		var button: InputEventMouseButton = event
		out["type"] = "mouse_button"
		out["button"] = button_name(button.button_index)
		out["modifiers"] = modifiers_of(button)
		out["double_click"] = button.double_click
		out["device"] = button.device
	elif event is InputEventJoypadButton:
		var joy_button: InputEventJoypadButton = event
		out["type"] = "joypad_button"
		out["button"] = joy_button_name(joy_button.button_index)
		out["device"] = joy_button.device
	elif event is InputEventJoypadMotion:
		var motion: InputEventJoypadMotion = event
		out["type"] = "joypad_motion"
		out["axis"] = joy_axis_name(motion.axis)
		out["axis_value"] = motion.axis_value
		out["device"] = motion.device
	return out


# --- decoding ----------------------------------------------------------------


## An input map event from its encoded form or a shorthand string, or an
## error.
static func decode(value: Variant, key: String = "event") -> Variant:
	if value is String:
		return _decode_shorthand(str(value), key)
	if not value is Dictionary:
		return Errors.invalid_params(
			"%s must be an event object or a shorthand string." % key,
			"For example \"W\", \"Space\", \"mouse_left\", \"joy_a\", \"joy_left_x-\" or {\"type\": \"key\", \"physical_keycode\": \"W\"}."
		)
	var dict: Dictionary = value
	var type: String = str(dict.get("type", ""))
	var device: int = ALL_DEVICES
	if dict.get("device") is int or dict.get("device") is float:
		device = Params.whole(dict["device"])
	match type:
		"key":
			var event: InputEventKey = InputEventKey.new()
			for field: String in ["keycode", "physical_keycode", "key_label"]:
				var raw: Variant = dict.get(field)
				if raw == null:
					continue
				var code: Key = _key_value(raw)
				if code == KEY_NONE:
					var suggestions: Array = suggest_keys(str(raw))
					return Errors.invalid_params("%s.%s: %s is not a key." % [key, field, str(raw)], "Did you mean %s?" % ", ".join(PackedStringArray(suggestions)) if not suggestions.is_empty() else "", {"suggestions": suggestions})
				event.set(field, code)
			if event.keycode == KEY_NONE and event.physical_keycode == KEY_NONE and event.key_label == KEY_NONE:
				return Errors.invalid_params("%s: a key event needs keycode, physical_keycode or key_label." % key)
			if dict.get("unicode") is int or dict.get("unicode") is float:
				event.unicode = Params.whole(dict["unicode"])
			var mods: Variant = parse_modifiers(dict.get("modifiers"), "%s.modifiers" % key)
			if mods is Errors.McpError:
				return mods
			var mod_dict: Dictionary = mods
			apply_modifiers(event, mod_dict)
			event.device = device
			return event
		"mouse_button":
			var index: Variant = _button_index(dict.get("button"), MOUSE_BUTTONS)
			if index == null:
				return Errors.invalid_params("%s.button must be one of %s or a button number." % [key, ", ".join(PackedStringArray(MOUSE_BUTTONS.keys()))])
			var button: InputEventMouseButton = InputEventMouseButton.new()
			button.button_index = Params.whole(index) as MouseButton
			button.double_click = dict.get("double_click") == true
			var mods: Variant = parse_modifiers(dict.get("modifiers"), "%s.modifiers" % key)
			if mods is Errors.McpError:
				return mods
			var mod_dict: Dictionary = mods
			apply_modifiers(button, mod_dict)
			button.device = device
			return button
		"joypad_button":
			var index: Variant = _button_index(dict.get("button"), JOY_BUTTONS)
			if index == null:
				return Errors.invalid_params("%s.button must be one of %s or a button number." % [key, ", ".join(PackedStringArray(JOY_BUTTONS.keys()))])
			var joy: InputEventJoypadButton = InputEventJoypadButton.new()
			joy.button_index = Params.whole(index) as JoyButton
			joy.device = device
			return joy
		"joypad_motion":
			var axis: Variant = _button_index(dict.get("axis"), JOY_AXES)
			if axis == null:
				return Errors.invalid_params("%s.axis must be one of %s or an axis number." % [key, ", ".join(PackedStringArray(JOY_AXES.keys()))])
			var raw_value: Variant = dict.get("axis_value", 1.0)
			if not (raw_value is float or raw_value is int):
				return Errors.invalid_params("%s.axis_value must be a number from -1 to 1." % key)
			var motion: InputEventJoypadMotion = InputEventJoypadMotion.new()
			motion.axis = Params.whole(axis) as JoyAxis
			motion.axis_value = clampf(Params.num(raw_value), -1.0, 1.0)
			motion.device = device
			return motion
	return Errors.invalid_params(
		"%s.type must be key, mouse_button, joypad_button or joypad_motion; got %s." % [key, type if not type.is_empty() else "nothing"],
		"Other event classes cannot be written to the input map by this tool."
	)


static func _button_index(raw: Variant, names: Dictionary[String, int]) -> Variant:
	if raw is int:
		return raw
	if raw is float:
		var f: float = raw
		return int(f)
	if raw is String:
		var text: String = str(raw).to_lower()
		if names.has(text):
			return names[text]
	return null


static func _decode_shorthand(text: String, key: String) -> Variant:
	var stripped: String = text.strip_edges()
	var lower: String = stripped.to_lower()
	if lower.begins_with("mouse_"):
		var name: String = lower.substr(6)
		if not MOUSE_BUTTONS.has(name):
			return _unknown_shorthand(stripped, key)
		var button: InputEventMouseButton = InputEventMouseButton.new()
		button.button_index = MOUSE_BUTTONS[name] as MouseButton
		button.device = ALL_DEVICES
		return button
	if lower.begins_with("joy_"):
		var rest: String = lower.substr(4)
		if JOY_BUTTONS.has(rest):
			var joy: InputEventJoypadButton = InputEventJoypadButton.new()
			joy.button_index = JOY_BUTTONS[rest] as JoyButton
			joy.device = ALL_DEVICES
			return joy
		var direction: float = 1.0
		var axis_name: String = rest
		if rest.ends_with("-") or rest.ends_with("+"):
			direction = -1.0 if rest.ends_with("-") else 1.0
			axis_name = rest.substr(0, rest.length() - 1)
		if JOY_AXES.has(axis_name):
			var motion: InputEventJoypadMotion = InputEventJoypadMotion.new()
			motion.axis = JOY_AXES[axis_name] as JoyAxis
			motion.axis_value = direction
			motion.device = ALL_DEVICES
			return motion
		return _unknown_shorthand(stripped, key)
	var mode: String = "keycode"
	var combo: String = stripped
	for suffix: Array in [[" - Physical", "physical_keycode"], [" (Physical)", "physical_keycode"], [" - Unicode", "key_label"], [" (Unicode)", "key_label"], [" (Keycode)", "keycode"]]:
		var ending: String = suffix[0]
		if combo.to_lower().ends_with(ending.to_lower()):
			mode = suffix[1]
			combo = combo.substr(0, combo.length() - ending.length())
			break
	var parsed: Variant = parse_combo(combo, key)
	if parsed is Errors.McpError:
		return parsed
	var info: Dictionary = parsed
	var event: InputEventKey = InputEventKey.new()
	event.set(mode, info["keycode"])
	var mods: Dictionary = info["modifiers"]
	apply_modifiers(event, mods)
	event.device = ALL_DEVICES
	return event


static func _unknown_shorthand(text: String, key: String) -> Errors.McpError:
	var names: Array = []
	for name: String in MOUSE_BUTTONS:
		names.append("mouse_" + name)
	for name: String in JOY_BUTTONS:
		names.append("joy_" + name)
	for name: String in JOY_AXES:
		names.append("joy_%s-" % name)
		names.append("joy_%s+" % name)
	var suggestions: Array = suggest(text, names)
	var hint: String = "Mouse buttons are mouse_left, mouse_right, ...; joypad buttons joy_a, joy_b, ...; axes joy_left_x-, joy_left_x+, ..."
	if not suggestions.is_empty():
		hint = "Did you mean %s?" % ", ".join(PackedStringArray(suggestions))
	return Errors.invalid_params("%s: %s is not an input event shorthand." % [key, text], hint, {"suggestions": suggestions})


## True when two input map events are the same input (InputEvent.is_match
## with exact modifiers, and the same key mode for keys).
static func same_event(a: InputEvent, b: InputEvent) -> bool:
	if a.get_class() != b.get_class():
		return false
	if a is InputEventKey:
		var ka: InputEventKey = a
		var kb: InputEventKey = b
		return ka.keycode == kb.keycode and ka.physical_keycode == kb.physical_keycode and ka.key_label == kb.key_label and modifiers_of(ka) == modifiers_of(kb)
	if a is InputEventJoypadMotion:
		var ma: InputEventJoypadMotion = a
		var mb: InputEventJoypadMotion = b
		return ma.axis == mb.axis and signf(ma.axis_value) == signf(mb.axis_value)
	return a.is_match(b, true)
