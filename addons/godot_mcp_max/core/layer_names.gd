@tool
extends RefCounted
## Layer numbers, layer names and layer bitmasks of the physics, navigation
## and avoidance layers.
##
## The project names layers in ProjectSettings under
## layer_names/<kind>/layer_<n> with kind one of 2d_physics, 3d_physics,
## 2d_navigation, 3d_navigation and avoidance (32 layers each; Godot 4.7.2).
## An empty name is the default and is not written to project.godot. The
## Inspector's layer grid (EditorPropertyLayers) reads the names when it is
## built, so set_names() re-inspects the edited object after a change; the
## Project Settings dialog is refreshed through core/editor_ui.gd.
##
## Name changes are project settings: like set_project_setting they are saved
## to project.godot at once and are not on an undo history (the scene's
## history cannot hold them, and the editor's global history would make one
## call two undo steps when it also edits nodes).
##
## A layer list in tool input is an array of layer numbers (1..32) and layer
## names, or {"add": [...], "remove": [...]} to change the current bits.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")

const KINDS: PackedStringArray = ["2d_physics", "3d_physics", "2d_navigation", "3d_navigation", "avoidance"]
const LAYER_COUNT: int = 32
const MAX_NAME_LENGTH: int = 64


static func setting(kind: String, layer: int) -> String:
	return "layer_names/%s/layer_%d" % [kind, layer]


## The name of a layer ("" when it has none).
static func name_of(kind: String, layer: int) -> String:
	return str(ProjectSettings.get_setting(setting(kind, layer), ""))


## {layer number: name} of the named layers of kind.
static func named(kind: String) -> Dictionary:
	var out: Dictionary = {}
	for layer: int in range(1, LAYER_COUNT + 1):
		var text: String = name_of(kind, layer)
		if not text.is_empty():
			out[layer] = text
	return out


## The layer numbers set in bits, ascending.
static func numbers(bits: int) -> Array:
	var out: Array = []
	for layer: int in range(1, LAYER_COUNT + 1):
		if (bits & (1 << (layer - 1))) != 0:
			out.append(layer)
	return out


## The names of the layers set in bits, in the order of numbers(); an
## unnamed layer is listed as "".
static func names(bits: int, kind: String) -> Array:
	var out: Array = []
	for layer: Variant in numbers(bits):
		out.append(name_of(kind, Params.whole(layer)))
	return out


## The layer number of one list item (a number or a layer name), or an error.
static func layer_number(item: Variant, kind: String, key: String) -> Variant:
	if item is int or (item is float and is_finite(Params.num(item)) and Params.num(item) == floorf(Params.num(item))):
		var number: int = Params.whole(item)
		if number < 1 or number > LAYER_COUNT:
			return Errors.invalid_params("%s: layer %d is out of range; layers are numbered 1 to %d." % [key, number, LAYER_COUNT], "", {"layer": number})
		return number
	if item is String:
		var text: String = str(item).strip_edges()
		if text.is_valid_int():
			return layer_number(text.to_int(), kind, key)
		var found: Dictionary = named(kind)
		for layer: Variant in found:
			if str(found[layer]) == text:
				return Params.whole(layer)
		for layer: Variant in found:
			if str(found[layer]).to_lower() == text.to_lower():
				return Params.whole(layer)
		var listed: PackedStringArray = PackedStringArray()
		for layer: Variant in found:
			listed.append("%d %s" % [Params.whole(layer), str(found[layer])])
		return Errors.invalid_params(
			"%s: no %s layer is named %s." % [key, kind, text],
			("Named %s layers: %s." % [kind, ", ".join(listed)]) if not listed.is_empty() else "No %s layer has a name yet; use layer numbers, or name layers with names: {\"%s\": {\"1\": \"player\"}}." % [kind, kind],
			{"name": text, "named": _named_json(found)}
		)
	return Errors.invalid_params("%s: a layer is a number from 1 to %d or a layer name; got %s." % [key, LAYER_COUNT, JSON.stringify(item)])


## The bitmask of a list of layer numbers and names, or an error.
static func bits_of(list: Variant, kind: String, key: String) -> Variant:
	if not list is Array:
		return Errors.invalid_params("%s must be a list of layer numbers or names." % key)
	var bits: int = 0
	for item: Variant in list:
		var number: Variant = layer_number(item, kind, key)
		if number is Errors.McpError:
			return number
		bits |= 1 << (Params.whole(number) - 1)
	return bits


## The new bitmask for a layer input: a list (the whole set) or {"add",
## "remove"} applied to current. Returns the int or an error.
static func apply(spec: Variant, current: int, kind: String, key: String) -> Variant:
	if spec is Array:
		return bits_of(spec, kind, key)
	if spec is Dictionary:
		var change: Dictionary = spec
		for change_key: Variant in change:
			if not str(change_key) in ["add", "remove"]:
				return Errors.invalid_params("%s takes add and remove; %s is not one of them." % [key, str(change_key)])
		var out: int = current
		if change.has("add"):
			var added: Variant = bits_of(change["add"], kind, key + ".add")
			if added is Errors.McpError:
				return added
			out |= Params.whole(added)
		if change.has("remove"):
			var removed: Variant = bits_of(change["remove"], kind, key + ".remove")
			if removed is Errors.McpError:
				return removed
			out &= ~Params.whole(removed)
		return out
	return Errors.invalid_params("%s must be a list of layer numbers or names, or {\"add\": [...], \"remove\": [...]}." % key)


static func _named_json(found: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for layer: Variant in found:
		out[str(layer)] = found[layer]
	return out


## Checks a names input {kind: {"<layer>": name}} for the allowed kinds and
## returns [[kind, layer, name]] or an error. A name "" or null clears it.
static func parse_names(raw: Variant, allowed: PackedStringArray) -> Variant:
	if not raw is Dictionary:
		return Errors.invalid_params("names must be an object such as {\"%s\": {\"1\": \"player\"}}." % allowed[0])
	var input: Dictionary = raw
	var out: Array = []
	for kind_key: Variant in input:
		var kind: String = str(kind_key)
		if not allowed.has(kind):
			return Errors.invalid_params("names: %s is not a layer kind this tool names; use %s." % [kind, ", ".join(allowed)], "", {"allowed": Array(allowed)})
		if not input[kind_key] is Dictionary:
			return Errors.invalid_params("names.%s must be an object of layer numbers to names, such as {\"1\": \"player\"}." % kind)
		var layers: Dictionary = input[kind_key]
		for layer_key: Variant in layers:
			var layer_text: String = str(layer_key)
			if not layer_text.is_valid_int() or layer_text.to_int() < 1 or layer_text.to_int() > LAYER_COUNT:
				return Errors.invalid_params("names.%s: %s is not a layer number from 1 to %d." % [kind, layer_text, LAYER_COUNT])
			var value: Variant = layers[layer_key]
			if value != null and not value is String:
				return Errors.invalid_params("names.%s.%s must be a string (\"\" or null clears the name)." % [kind, layer_text])
			var text: String = str(value).strip_edges() if value != null else ""
			if text.length() > MAX_NAME_LENGTH:
				return Errors.invalid_params("names.%s.%s is longer than %d characters." % [kind, layer_text, MAX_NAME_LENGTH])
			if text.is_valid_int():
				return Errors.invalid_params("names.%s.%s: %s is a number; a layer name must not be one (a number in a layer list means a layer number)." % [kind, layer_text, text])
			out.append([kind, layer_text.to_int(), text])
	# Two layers of one kind must not end up with the same name.
	for kind: String in allowed:
		var final: Dictionary = named(kind)
		for entry: Array in out:
			if str(entry[0]) == kind:
				final[Params.whole(entry[1])] = str(entry[2])
		var seen: Dictionary = {}
		for layer: Variant in final:
			var text: String = str(final[layer])
			if text.is_empty():
				continue
			if seen.has(text.to_lower()):
				return Errors.invalid_params("names.%s: layers %d and %d would both be named %s; names must be unique within a kind." % [kind, Params.whole(seen[text.to_lower()]), Params.whole(layer), text])
			seen[text.to_lower()] = layer
	return out


## Sets parsed names (parse_names()) in ProjectSettings without saving, so
## layer lists of the same call can use them. Returns {"changed": {kind:
## [{"layer", "old_name", "name"}]}, "undo": [[setting, old name]]}.
static func stage_names(parsed: Array) -> Dictionary:
	var changed: Dictionary = {}
	var undo: Array = []
	for entry: Array in parsed:
		var kind: String = entry[0]
		var layer: int = entry[1]
		var text: String = entry[2]
		var old: String = name_of(kind, layer)
		if old == text:
			continue
		ProjectSettings.set_setting(setting(kind, layer), text)
		undo.append([setting(kind, layer), old])
		if not changed.has(kind):
			changed[kind] = []
		var list: Array = changed[kind]
		list.append({"layer": layer, "old_name": old, "name": text})
	return {"changed": changed, "undo": undo}


## Puts staged names back (a call that failed after stage_names()).
static func unstage_names(staged: Dictionary) -> void:
	var undo: Array = staged["undo"]
	for i: int in range(undo.size() - 1, -1, -1):
		var entry: Array = undo[i]
		ProjectSettings.set_setting(str(entry[0]), str(entry[1]))


## Saves staged names to project.godot and refreshes the editor UI. Returns
## null or an error.
static func save_names(staged: Dictionary) -> Errors.McpError:
	var undo: Array = staged["undo"]
	if undo.is_empty():
		return null
	var err: Error = ProjectSettings.save()
	if err != OK:
		return Errors.internal("The layer names were changed in the editor but project.godot could not be saved: %s." % error_string(err), "Check that project.godot is writable.")
	EditorUi.refresh_project_settings()
	refresh_inspector()
	return null


## Rebuilds the Inspector of the edited object so its layer grids show the
## new names.
static func refresh_inspector() -> void:
	var inspector: EditorInspector = EditorInterface.get_inspector()
	if inspector == null:
		return
	var edited: Object = inspector.get_edited_object()
	if edited == null:
		return
	inspector.edit(null)
	inspector.edit(edited)
