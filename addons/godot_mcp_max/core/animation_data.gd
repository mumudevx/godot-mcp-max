@tool
extends RefCounted
## Animations of AnimationPlayers: where they live, track targets, keys in
## and out, and the state copies the animation tools use for undo.
##
## Where animations live (verified on Godot 4.7.2). An AnimationPlayer holds
## AnimationLibrary resources by name; the default library is "" and its
## animations are addressed by their plain name, the others as
## "library/name". A library or an animation is either built into the scene
## (resource_path empty or "res://scene.tscn::..."), saved in its own file
## (a .tres/.res, edited in the editor's global history and saved there), or
## part of another file: a model import ("res://hero.glb::Animation_x",
## tracks marked imported) or another scene. Those are read-only here: the
## next import or that scene's own file would overwrite a change.
##
## Undo. An edit is made on a work copy of the animation (copy()); when the
## call has checked everything, the step records "put the animation in the
## work copy's state" as its do operation and "put it back in its old state"
## as its undo operation (Restorer.restore()). The Animation object stays the
## same, so libraries, trees and the editor's Animation panel keep pointing
## at it; the panel redraws because the animation emits changed.
##
## Keys. Times are stored as 32-bit floats when a scene is saved, so they are
## rounded to 32 bits before they are compared or reported. Inserting a key
## at the time of an existing key (within half the animation's step, or
## 0.0001 s when the step is 0) replaces that key.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const PropertyAccess := preload("res://addons/godot_mcp_max/core/property_access.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")

const TRACK_TYPES: Dictionary[String, int] = {
	"value": Animation.TYPE_VALUE,
	"position_3d": Animation.TYPE_POSITION_3D,
	"rotation_3d": Animation.TYPE_ROTATION_3D,
	"scale_3d": Animation.TYPE_SCALE_3D,
	"blend_shape": Animation.TYPE_BLEND_SHAPE,
	"method": Animation.TYPE_METHOD,
	"bezier": Animation.TYPE_BEZIER,
	"audio": Animation.TYPE_AUDIO,
	"animation": Animation.TYPE_ANIMATION,
}
const INTERPOLATIONS: Dictionary[String, int] = {
	"nearest": Animation.INTERPOLATION_NEAREST,
	"linear": Animation.INTERPOLATION_LINEAR,
	"cubic": Animation.INTERPOLATION_CUBIC,
	"linear_angle": Animation.INTERPOLATION_LINEAR_ANGLE,
	"cubic_angle": Animation.INTERPOLATION_CUBIC_ANGLE,
}
const UPDATE_MODES: Dictionary[String, int] = {
	"continuous": Animation.UPDATE_CONTINUOUS,
	"discrete": Animation.UPDATE_DISCRETE,
	"capture": Animation.UPDATE_CAPTURE,
}
const LOOP_MODES: Dictionary[String, int] = {
	"none": Animation.LOOP_NONE,
	"linear": Animation.LOOP_LINEAR,
	"pingpong": Animation.LOOP_PINGPONG,
}
## Named easing curves for key transitions (the number is the curve
## exponent Godot stores: 1 linear, above 1 ease in, between 0 and 1 ease
## out, below 0 ease in and out, 0 constant).
const TRANSITIONS: Dictionary[String, float] = {
	"linear": 1.0,
	"constant": 0.0,
	"ease_in": 2.0,
	"ease_out": 0.5,
	"ease_in_out": -2.0,
	"ease_out_in": -0.5,
}
const KEY_FIELDS: Dictionary = {
	"value": ["time", "value", "transition"],
	"position_3d": ["time", "value", "transition"],
	"rotation_3d": ["time", "value", "transition"],
	"scale_3d": ["time", "value", "transition"],
	"blend_shape": ["time", "value", "transition"],
	"method": ["time", "method", "args", "transition"],
	"bezier": ["time", "value", "in_handle", "out_handle"],
	"audio": ["time", "stream", "start_offset", "end_offset"],
	"animation": ["time", "animation"],
}
const AUDIO_PLAYERS: PackedStringArray = ["AudioStreamPlayer", "AudioStreamPlayer2D", "AudioStreamPlayer3D"]
const MAX_KEYS_PER_CALL: int = 10000
const MIN_TOLERANCE: float = 0.0001
## Properties of an Animation that are not part of its content.
const SKIPPED_STATE: PackedStringArray = ["resource_local_to_scene", "resource_name", "resource_path", "resource_scene_unique_id", "script"]


## Puts an animation in a state taken with state(). Kept alive by the undo
## history that calls it.
class Restorer:
	extends RefCounted

	func restore(animation: Animation, values: Array) -> void:
		animation.clear()
		for pair: Array in values:
			animation.set(str(pair[0]), pair[1])


## The stored content of an animation as [[property, value], ...] in the
## order the loader sets them (tracks/<n>/type first, which creates track n).
static func state(animation: Animation) -> Array:
	var out: Array = []
	for info: Dictionary in animation.get_property_list():
		var usage: int = info["usage"]
		var name: String = str(info["name"])
		if (usage & PROPERTY_USAGE_STORAGE) == 0 or SKIPPED_STATE.has(name):
			continue
		var value: Variant = animation.get(name)
		if value is Array:
			var list: Array = value
			value = list.duplicate(true)
		elif value is Dictionary:
			var dict: Dictionary = value
			value = dict.duplicate(true)
		out.append([name, value])
	return out


## A new Animation with the content of animation, to edit before a commit.
static func copy(animation: Animation) -> Animation:
	var work: Animation = Animation.new()
	Restorer.new().restore(work, state(animation))
	return work


## True when two animations have the same content.
static func same_content(a: Animation, b: Animation) -> bool:
	return var_to_str(state(a)) == var_to_str(state(b))


# --- names and players ------------------------------------------------------------


## [library, name] of "library/name" or "name" (the default library "").
static func split_name(full: String) -> Array:
	var text: String = full.strip_edges()
	var slash: int = text.find("/")
	if slash < 0:
		return ["", text]
	return [text.substr(0, slash), text.substr(slash + 1)]


static func full_name(library: String, name: String) -> String:
	return name if library.is_empty() else "%s/%s" % [library, name]


## Every AnimationPlayer in the scene of root (also inside instanced scenes),
## in tree order.
static func players(root: Node) -> Array[AnimationPlayer]:
	var out: Array[AnimationPlayer] = []
	if root is AnimationPlayer:
		out.append(root as AnimationPlayer)
	for node: Node in root.find_children("*", "AnimationPlayer", true, false):
		out.append(node as AnimationPlayer)
	return out


## Resolves the node at text. edit false also accepts nodes inside instanced
## scenes without editable children (they can be read). Returns the Node or
## an error.
static func resolve_node(root: Node, text: String, key: String, edit: bool) -> Variant:
	var resolved: Variant = SceneAccess.resolve(root, text, key)
	if resolved is Errors.McpError and not edit:
		var err: Errors.McpError = resolved
		var data: Dictionary = err.data if err.data is Dictionary else {}
		if err.code == Errors.INVALID_PARAMS and data.has("instance_root"):
			var clean: String = text.strip_edges().trim_prefix("./")
			var node: Node = root.get_node_or_null(NodePath(clean))
			if node != null:
				return node
	return resolved


## Resolves an AnimationPlayer. Returns it or an error naming the players.
static func resolve_player(root: Node, text: String, edit: bool, key: String = "player") -> Variant:
	var resolved: Variant = resolve_node(root, text, key, edit)
	if resolved is Errors.McpError:
		var err: Errors.McpError = resolved
		if err.code == Errors.NOT_FOUND:
			var data: Dictionary = err.data if err.data is Dictionary else {}
			err.data = {"path": text, "suggestions": data.get("suggestions", []), "players": player_paths(root)}
			if not player_paths(root).is_empty():
				err.hint += " The scene's AnimationPlayers: %s." % ", ".join(PackedStringArray(player_paths(root)))
		return err
	var node: Node = resolved
	if not node is AnimationPlayer:
		return Errors.invalid_params(
			"%s is a %s, not an AnimationPlayer." % [SceneAccess.node_path(root, node), node.get_class()],
			"The scene's AnimationPlayers: %s. create_animation with create_player: true adds one." % (", ".join(PackedStringArray(player_paths(root))) if not player_paths(root).is_empty() else "none"),
			{"players": player_paths(root)}
		)
	return node


static func player_paths(root: Node) -> Array:
	var out: Array = []
	for player: AnimationPlayer in players(root):
		out.append(SceneAccess.node_path(root, player))
	return out


## Every animation name of a player ("library/name" for named libraries).
static func animation_names(player: AnimationMixer) -> Array:
	var out: Array = []
	for name: StringName in player.get_animation_list():
		out.append(str(name))
	return out


## Finds an animation of a player. Returns {"library", "name", "full",
## "lib": AnimationLibrary, "animation": Animation} or not_found listing the
## animations.
static func find_animation(player: AnimationMixer, full: String) -> Variant:
	var parts: Array = split_name(full)
	var library: String = parts[0]
	var name: String = parts[1]
	if player.has_animation_library(StringName(library)):
		var lib: AnimationLibrary = player.get_animation_library(StringName(library))
		if lib.has_animation(StringName(name)):
			return {"library": library, "name": name, "full": full_name(library, name), "lib": lib, "animation": lib.get_animation(StringName(name))}
	var names: Array = animation_names(player)
	var suggestions: Array = PropertyAccess.suggest(full, names)
	return Errors.not_found(
		"%s has no animation %s." % [player.name, full],
		("Did you mean %s? " % ", ".join(PackedStringArray(suggestions)) if not suggestions.is_empty() else "") + "Its animations: %s." % (", ".join(PackedStringArray(names)) if not names.is_empty() else "none"),
		{"animation": full, "animations": names, "suggestions": suggestions}
	)


## The node animation track paths of a player start from (its root_node,
## by default its parent), or null.
static func anim_root(player: AnimationMixer) -> Node:
	if not player.is_inside_tree():
		# A player create_animation is about to add: its parent is kept in
		# the "pending_parent" meta until it is in the scene.
		var pending: Variant = player.get_meta(&"pending_parent", null)
		if not pending is Node:
			return null
		var parent: Node = pending
		var text: String = str(player.root_node)
		if text == "..":
			return parent
		if text.begins_with("../"):
			return parent.get_node_or_null(NodePath(text.substr(3)))
		return null
	return player.get_node_or_null(player.root_node)


# --- where a resource lives ---------------------------------------------------------


## Why a library or animation cannot be changed from the scene of root (""
## when it can): it is part of an imported file or of another scene.
static func read_only_reason(resource: Resource, root: Node) -> String:
	var path: String = resource.resource_path
	if path.is_empty():
		return ""
	var file: String = path.get_slice("::", 0)
	var extension: String = file.get_extension().to_lower()
	if path.contains("::") and file == root.scene_file_path:
		return ""
	if FileAccess.file_exists(file + ".import"):
		return "it is imported from %s, so the next import would overwrite a change" % file
	if ["tscn", "scn", "escn"].has(extension):
		return "it is part of the scene %s; open that scene to change it" % file
	if not ["tres", "res"].has(extension):
		return "it is part of %s, which Godot cannot save back" % file
	return ""


## The file a library or animation is saved in when it is not built into the
## scene of root ("" when it is built in or new).
static func saved_file(resource: Resource, root: Node) -> String:
	var path: String = resource.resource_path
	if path.is_empty():
		return ""
	var file: String = path.get_slice("::", 0)
	if path.contains("::") and file == root.scene_file_path:
		return ""
	return file


## The hint given when an edit hits a read-only animation.
static func read_only_hint(full: String) -> String:
	return ("Godot's way to make it editable: in the Animation panel, Animation > Manage Animations > Make Unique (or save the library to a .tres file); " +
		"or in the model's Advanced Import Settings, set the animation's Save to File with Keep Custom Tracks. " +
		"To get an editable copy in a new library of this scene: create_animation {\"name\": \"edited/%s\", \"duplicate_from\": \"%s\"}.") % [split_name(full)[1], full]


# --- track targets -----------------------------------------------------------------


## Checks a track target and returns {"node", "path": NodePath relative to
## the player's root, "info": property info for value and bezier tracks,
## "property": the subpath ("" for none)} or an error.
static func track_target(root: Node, player: AnimationMixer, node_text: String, type_name: String, property: String) -> Variant:
	var base: Node = anim_root(player)
	if base == null:
		return Errors.invalid_params(
			"The root node of %s (%s) does not exist, so track paths cannot be made." % [player.name, str(player.root_node)],
			"Set the player's root_node with update_property, for example \"..\" (its parent)."
		)
	var resolved: Variant = SceneAccess.resolve(root, node_text, "node")
	if resolved is Errors.McpError:
		return resolved
	var node: Node = resolved
	var relative: String = str(base.get_path_to(node))
	if relative.is_empty():
		relative = "."
	var sub: String = property.strip_edges()
	var info: Dictionary = {}
	match type_name:
		"value", "bezier":
			if sub.is_empty():
				return Errors.invalid_params(
					"A %s track needs property: the property of %s it animates, for example \"position\" or \"modulate:a\"." % [type_name, node.name],
					"Sub-paths are allowed: \"position:x\", \"material:albedo_color\"."
				)
			var access: Variant = PropertyAccess.resolve(node, sub)
			if access is Errors.McpError:
				return access
			var found: Dictionary = access
			var top_info: Dictionary = found["top_info"]
			var reason: String = PropertyAccess.not_writable_reason(top_info, sub)
			if not reason.is_empty():
				return Errors.invalid_params("%s cannot be animated: %s." % [sub, reason], "Pick an editable property; get_node_properties lists them.")
			info = found["info"]
			var info_type: int = Params.whole(info["type"])
			if type_name == "bezier" and info_type != TYPE_FLOAT and info_type != TYPE_INT:
				return Errors.invalid_params(
					"A bezier track animates one number; %s of %s is a %s." % [sub, node.name, type_string(info_type)],
					"Animate a component, for example \"%s:x\", or use a value track." % sub
				)
		"position_3d", "rotation_3d", "scale_3d":
			if not node is Node3D:
				return Errors.invalid_params(
					"A %s track moves a Node3D or a bone of a Skeleton3D; %s is a %s." % [type_name, node.name, node.get_class()],
					"Use a value track for 2D nodes, for example {\"type\": \"value\", \"property\": \"position\"}."
				)
			if not sub.is_empty():
				if not node is Skeleton3D:
					return Errors.invalid_params(
						"property names a bone for %s tracks, and %s is not a Skeleton3D." % [type_name, node.name],
						"Leave property out to move the node itself."
					)
				var skeleton: Skeleton3D = node
				if skeleton.find_bone(sub) < 0:
					return bone_not_found(skeleton, sub, "property")
		"blend_shape":
			if not node is MeshInstance3D:
				return Errors.invalid_params("A blend_shape track drives a MeshInstance3D; %s is a %s." % [node.name, node.get_class()])
			var mesh_instance: MeshInstance3D = node
			if sub.is_empty():
				return Errors.invalid_params("A blend_shape track needs property: the blend shape's name.", "Blend shapes of %s: %s." % [node.name, ", ".join(PackedStringArray(blend_shapes(mesh_instance)))])
			if mesh_instance.find_blend_shape_by_name(StringName(sub)) < 0:
				var shapes: Array = blend_shapes(mesh_instance)
				return Errors.not_found(
					"%s has no blend shape %s." % [node.name, sub],
					"Its blend shapes: %s." % (", ".join(PackedStringArray(shapes)) if not shapes.is_empty() else "none (its mesh has no blend shapes)"),
					{"suggestions": PropertyAccess.suggest(sub, shapes), "blend_shapes": shapes}
				)
		"method", "audio", "animation":
			if not sub.is_empty():
				return Errors.invalid_params("A %s track takes no property; it targets the node itself." % type_name)
			if type_name == "audio" and not AUDIO_PLAYERS.has(node.get_class()) and not _is_audio_player(node):
				return Errors.invalid_params("An audio track plays through an AudioStreamPlayer, AudioStreamPlayer2D or AudioStreamPlayer3D; %s is a %s." % [node.name, node.get_class()])
			if type_name == "animation":
				if not node is AnimationPlayer:
					return Errors.invalid_params("An animation track plays animations of another AnimationPlayer; %s is a %s." % [node.name, node.get_class()])
				if node == player:
					return Errors.invalid_params("An animation track cannot play animations of its own player.")
	var path_text: String = relative if sub.is_empty() else relative + ":" + sub
	return {"node": node, "path": NodePath(path_text), "info": info, "property": sub}


static func _is_audio_player(node: Node) -> bool:
	return node is AudioStreamPlayer or node is AudioStreamPlayer2D or node is AudioStreamPlayer3D


static func blend_shapes(mesh_instance: MeshInstance3D) -> Array:
	var out: Array = []
	var mesh: Mesh = mesh_instance.mesh
	if mesh is ArrayMesh:
		var array_mesh: ArrayMesh = mesh
		for i: int in array_mesh.get_blend_shape_count():
			out.append(str(array_mesh.get_blend_shape_name(i)))
	return out


static func bone_names(skeleton: Skeleton3D) -> Array:
	var out: Array = []
	for i: int in skeleton.get_bone_count():
		out.append(skeleton.get_bone_name(i))
	return out


static func bone_not_found(skeleton: Skeleton3D, bone: String, key: String) -> Errors.McpError:
	var names: Array = bone_names(skeleton)
	var suggestions: Array = PropertyAccess.suggest(bone, names)
	return Errors.not_found(
		"%s has no bone %s (%s)." % [skeleton.name, bone, key],
		("Did you mean %s? " % ", ".join(PackedStringArray(suggestions)) if not suggestions.is_empty() else "") + "Its bones: %s." % ", ".join(PackedStringArray(names.slice(0, 60))),
		{"bone": bone, "suggestions": suggestions, "bones": names.slice(0, 200)}
	)


## Index of the track of type with path in animation, or -1.
static func find_track(animation: Animation, path: NodePath, type: int) -> int:
	for i: int in animation.get_track_count():
		if animation.track_get_type(i) == type and animation.track_get_path(i) == path:
			return i
	return -1


static func type_name_of(type: int) -> String:
	for name: String in TRACK_TYPES:
		if TRACK_TYPES[name] == type:
			return name
	return "unknown"


static func name_of(table: Dictionary, value: int) -> String:
	for name: Variant in table:
		if Params.whole(table[name]) == value:
			return str(name)
	return str(value)


# --- keys in -----------------------------------------------------------------------


## A time rounded to the 32-bit float a saved scene keeps.
static func f32(value: float) -> float:
	var packed: PackedFloat32Array = PackedFloat32Array([value])
	return packed[0]


## The shortest decimal that is the same 32-bit float as value: what
## results report for times, lengths and steps (0.1, not
## 0.10000000149011612).
static func short(value: float) -> float:
	var stored: float = f32(value)
	if not is_finite(stored):
		return stored
	for digits: int in range(0, 10):
		# Through text: snappedf(0.3000000119, 0.1) gives 0.30000000000000004.
		var candidate: float = String.num(stored, digits).to_float()
		if f32(candidate) == stored:
			return candidate
	return stored


## The tolerance two key times are the same within.
static func tolerance(animation: Animation) -> float:
	return maxf(animation.step / 2.0, MIN_TOLERANCE)


## Parses a transition: a number or a name of TRANSITIONS. Returns a float
## or an error.
static func parse_transition(raw: Variant, label: String) -> Variant:
	if raw == null:
		return 1.0
	if raw is float or raw is int:
		var number: float = Params.num(raw)
		if not is_finite(number):
			return Errors.invalid_params("%s must be a finite number." % label)
		return number
	if raw is String and TRANSITIONS.has(str(raw)):
		return TRANSITIONS[str(raw)]
	return Errors.invalid_params(
		"%s must be a number (the easing exponent: 1 linear, 2 ease in, 0.5 ease out, -2 ease in and out) or one of %s." % [label, ", ".join(PackedStringArray(TRANSITIONS.keys()))],
		"", {"allowed": TRANSITIONS.keys()}
	)


## Parses the keys of a track. target is the result of track_target (or for
## an existing track, the same shape). Returns an Array of key dictionaries
## {"time", "value", "transition", ...} sorted as given, or an error.
static func parse_keys(raw_keys: Variant, type_name: String, target: Dictionary, key_label: String = "keys") -> Variant:
	if not raw_keys is Array:
		return Errors.invalid_params("%s must be an array of keys, for example [{\"time\": 0, \"value\": 1}]." % key_label)
	var list: Array = raw_keys
	if list.size() > MAX_KEYS_PER_CALL:
		return Errors.invalid_params("%s may hold at most %d keys." % [key_label, MAX_KEYS_PER_CALL])
	var out: Array = []
	for i: int in list.size():
		var parsed: Variant = parse_key(list[i], type_name, target, "%s[%d]" % [key_label, i])
		if parsed is Errors.McpError:
			return parsed
		out.append(parsed)
	return out


static func parse_key(raw: Variant, type_name: String, target: Dictionary, label: String) -> Variant:
	if not raw is Dictionary:
		return Errors.invalid_params("%s must be an object such as %s." % [label, key_example(type_name)])
	var key: Dictionary = raw
	var allowed_list: Array = KEY_FIELDS[type_name]
	var allowed: PackedStringArray = PackedStringArray(allowed_list)
	for field: Variant in key:
		if not allowed.has(str(field)):
			return Errors.invalid_params(
				"%s has an unknown field %s for a %s track." % [label, str(field), type_name],
				"Keys of %s tracks take %s, for example %s." % [type_name, ", ".join(allowed), key_example(type_name)]
			)
	var time_raw: Variant = key.get("time")
	if not (time_raw is float or time_raw is int) or not is_finite(Params.num(time_raw)):
		return Errors.invalid_params("%s.time must be a number of seconds." % label, "For example %s." % key_example(type_name))
	var time: float = Params.num(time_raw)
	if time < 0.0:
		return Errors.invalid_params("%s.time must not be negative; got %s." % [label, str(time)])
	var out: Dictionary = {"time": f32(time)}
	var info: Dictionary = target.get("info", {})
	match type_name:
		"value":
			if not key.has("value"):
				return Errors.invalid_params("%s needs value." % label, "For example %s." % key_example(type_name))
			var parsed: Dictionary = ValueParser.parse_property(key["value"], info, label + ".value") if not info.is_empty() else ValueParser.parse(key["value"], TYPE_NIL, PROPERTY_HINT_NONE, "", label + ".value")
			if not parsed["ok"]:
				return ValueParser.to_error(parsed, "%s of the track %s" % [label, str(target.get("path", ""))])
			out["value"] = parsed["value"]
		"position_3d", "scale_3d":
			var vector: Dictionary = ValueParser.parse(key.get("value"), TYPE_VECTOR3, PROPERTY_HINT_NONE, "", label + ".value")
			if not vector["ok"]:
				return ValueParser.to_error(vector, label)
			out["value"] = vector["value"]
		"rotation_3d":
			var rotation: Variant = parse_rotation(key.get("value"), label + ".value")
			if rotation is Errors.McpError:
				return rotation
			out["value"] = rotation
		"blend_shape":
			var weight: Dictionary = ValueParser.parse(key.get("value"), TYPE_FLOAT, PROPERTY_HINT_NONE, "", label + ".value")
			if not weight["ok"]:
				return ValueParser.to_error(weight, label)
			out["value"] = weight["value"]
		"method":
			var method: Variant = key.get("method")
			if not method is String or str(method).is_empty():
				return Errors.invalid_params("%s.method must be the name of a method of the node." % label, "For example %s." % key_example(type_name))
			var node: Node = target.get("node")
			if node != null and not node.has_method(StringName(str(method))):
				var methods: Array = method_names(node)
				var suggestions: Array = PropertyAccess.suggest(str(method), methods)
				return Errors.not_found(
					"%s has no method %s." % [node.name, str(method)],
					("Did you mean %s?" % ", ".join(PackedStringArray(suggestions))) if not suggestions.is_empty() else "Add the method to the node's script first.",
					{"method": method, "suggestions": suggestions}
				)
			var args_raw: Variant = key.get("args", [])
			if not args_raw is Array:
				return Errors.invalid_params("%s.args must be an array of values." % label)
			var args: Array = []
			var raw_args: Array = args_raw
			for a: int in raw_args.size():
				var arg: Dictionary = ValueParser.parse(raw_args[a], TYPE_NIL, PROPERTY_HINT_NONE, "", "%s.args[%d]" % [label, a])
				if not arg["ok"]:
					return ValueParser.to_error(arg, label)
				args.append(arg["value"])
			out["value"] = {"method": StringName(str(method)), "args": args}
		"bezier":
			var number: Dictionary = ValueParser.parse(key.get("value"), TYPE_FLOAT, PROPERTY_HINT_NONE, "", label + ".value")
			if not number["ok"]:
				return ValueParser.to_error(number, label)
			out["value"] = number["value"]
			for handle: String in ["in_handle", "out_handle"]:
				var parsed_handle: Dictionary = ValueParser.parse(key.get(handle, [0, 0]), TYPE_VECTOR2, PROPERTY_HINT_NONE, "", "%s.%s" % [label, handle])
				if not parsed_handle["ok"]:
					return ValueParser.to_error(parsed_handle, label)
				out[handle] = parsed_handle["value"]
		"audio":
			var stream: Dictionary = ValueParser.parse(key.get("stream"), TYPE_OBJECT, PROPERTY_HINT_RESOURCE_TYPE, "AudioStream", label + ".stream")
			if not stream["ok"]:
				return ValueParser.to_error(stream, label)
			out["value"] = stream["value"]
			for offset: String in ["start_offset", "end_offset"]:
				var raw_offset: Variant = key.get(offset, 0.0)
				if not (raw_offset is float or raw_offset is int) or Params.num(raw_offset) < 0.0:
					return Errors.invalid_params("%s.%s must be a number of seconds, 0 or more." % [label, offset])
				out[offset] = Params.num(raw_offset)
		"animation":
			var clip: Variant = key.get("animation")
			if not clip is String or str(clip).is_empty():
				return Errors.invalid_params("%s.animation must be an animation name of the target player, or \"[stop]\"." % label)
			var target_node: Node = target.get("node")
			if target_node is AnimationPlayer and str(clip) != "[stop]":
				var other: AnimationPlayer = target_node
				if not other.has_animation(StringName(str(clip))):
					var names: Array = animation_names(other)
					return Errors.not_found(
						"%s has no animation %s." % [other.name, str(clip)],
						"Its animations: %s." % ", ".join(PackedStringArray(names)),
						{"animations": names, "suggestions": PropertyAccess.suggest(str(clip), names)}
					)
			out["value"] = StringName(str(clip))
	if type_name != "bezier" and type_name != "audio" and type_name != "animation":
		var transition: Variant = parse_transition(key.get("transition"), label + ".transition")
		if transition is Errors.McpError:
			return transition
		out["transition"] = transition
	return out


## A rotation: a Quaternion (4 numbers or "Quaternion(...)"), or Euler angles
## in degrees (3 numbers or "Vector3(...)").
static func parse_rotation(raw: Variant, label: String) -> Variant:
	var is_euler: bool = false
	if raw is Array:
		var list: Array = raw
		is_euler = list.size() == 3
	elif raw is String:
		is_euler = str(raw).strip_edges().begins_with("Vector3")
	if is_euler:
		var euler: Dictionary = ValueParser.parse(raw, TYPE_VECTOR3, PROPERTY_HINT_NONE, "", label)
		if not euler["ok"]:
			return ValueParser.to_error(euler, label)
		var degrees: Vector3 = euler["value"]
		return Quaternion.from_euler(Vector3(deg_to_rad(degrees.x), deg_to_rad(degrees.y), deg_to_rad(degrees.z)))
	var quaternion: Dictionary = ValueParser.parse(raw, TYPE_QUATERNION, PROPERTY_HINT_NONE, "", label)
	if not quaternion["ok"]:
		return Errors.invalid_params(
			"%s must be Euler angles in degrees ([x, y, z]) or a quaternion ([x, y, z, w] or \"Quaternion(x, y, z, w)\")." % label,
			str(quaternion["message"])
		)
	var q: Quaternion = quaternion["value"]
	if q.length_squared() < 0.000001:
		return Errors.invalid_params("%s is a zero quaternion; a rotation needs a unit quaternion such as [0, 0, 0, 1]." % label)
	return q.normalized()


static func key_example(type_name: String) -> String:
	match type_name:
		"value":
			return "{\"time\": 0.5, \"value\": [100, 0], \"transition\": \"ease_out\"}"
		"position_3d", "scale_3d":
			return "{\"time\": 0.5, \"value\": [0, 1, 0]}"
		"rotation_3d":
			return "{\"time\": 0.5, \"value\": [0, 90, 0]} (Euler degrees) or {\"time\": 0.5, \"value\": [0, 0.7071, 0, 0.7071]}"
		"blend_shape":
			return "{\"time\": 0.5, \"value\": 0.8}"
		"method":
			return "{\"time\": 0.5, \"method\": \"play_sound\", \"args\": [\"step\"]}"
		"bezier":
			return "{\"time\": 0.5, \"value\": 2, \"in_handle\": [-0.1, 0], \"out_handle\": [0.1, 0]}"
		"audio":
			return "{\"time\": 0, \"stream\": \"res://sfx/step.wav\", \"start_offset\": 0}"
		"animation":
			return "{\"time\": 0, \"animation\": \"spin\"}"
	return "{\"time\": 0}"


static func method_names(node: Node) -> Array:
	var out: Array = []
	var attached: Variant = node.get_script()
	if attached is Script:
		var script: Script = attached
		for method: Dictionary in script.get_script_method_list():
			out.append(str(method["name"]))
	for method: Dictionary in node.get_method_list():
		var name: String = str(method["name"])
		if not name.begins_with("_") and not out.has(name):
			out.append(name)
	return out


## Inserts a parsed key into track of animation, replacing a key at the same
## time (within the tolerance). Returns true when a key was replaced.
static func insert_key(animation: Animation, track: int, type_name: String, key: Dictionary) -> bool:
	var time: float = key["time"]
	var replaced: bool = false
	var existing: int = find_key(animation, track, time)
	if existing >= 0:
		animation.track_remove_key(track, existing)
		replaced = true
	var index: int = -1
	match type_name:
		"value", "method":
			index = animation.track_insert_key(track, time, key["value"], Params.num(key["transition"]))
		"position_3d":
			var position: Vector3 = key["value"]
			index = animation.position_track_insert_key(track, time, position)
		"rotation_3d":
			var rotation: Quaternion = key["value"]
			index = animation.rotation_track_insert_key(track, time, rotation)
		"scale_3d":
			var scale: Vector3 = key["value"]
			index = animation.scale_track_insert_key(track, time, scale)
		"blend_shape":
			index = animation.blend_shape_track_insert_key(track, time, Params.num(key["value"]))
		"bezier":
			var in_handle: Vector2 = key["in_handle"]
			var out_handle: Vector2 = key["out_handle"]
			index = animation.bezier_track_insert_key(track, time, Params.num(key["value"]), in_handle, out_handle)
		"audio":
			var stream: Resource = key["value"]
			index = animation.audio_track_insert_key(track, time, stream, Params.num(key["start_offset"]), Params.num(key["end_offset"]))
		"animation":
			var clip: StringName = key["value"]
			index = animation.animation_track_insert_key(track, time, clip)
	if index >= 0 and key.has("transition") and type_name != "value" and type_name != "method":
		animation.track_set_key_transition(track, index, Params.num(key["transition"]))
	return replaced


## Index of the key of track at time (within the tolerance), or -1.
static func find_key(animation: Animation, track: int, time: float) -> int:
	var limit: float = tolerance(animation)
	var best: int = -1
	var best_distance: float = INF
	for i: int in animation.track_get_key_count(track):
		var distance: float = absf(f32(animation.track_get_key_time(track, i)) - f32(time))
		if distance <= limit and distance < best_distance:
			best = i
			best_distance = distance
	return best


## Adds a track to animation for a checked target and sets its options.
## Returns the track index.
static func add_track(animation: Animation, type_name: String, path: NodePath, options: Dictionary, index: int = -1) -> int:
	var track: int = animation.add_track(TRACK_TYPES[type_name] as Animation.TrackType, index)
	animation.track_set_path(track, path)
	apply_track_options(animation, track, options)
	return track


## Parses the track options interpolation, update_mode and loop_wrap.
## Returns {"interpolation"?, "update_mode"?, "loop_wrap"?, "enabled"?} or an
## error.
static func parse_track_options(params: Dictionary, type_name: String) -> Variant:
	var out: Dictionary = {}
	var interpolation: Variant = params.get("interpolation")
	if interpolation != null:
		if not interpolation is String or not INTERPOLATIONS.has(str(interpolation)):
			return Errors.invalid_params("interpolation must be one of %s." % ", ".join(PackedStringArray(INTERPOLATIONS.keys())), "", {"allowed": INTERPOLATIONS.keys()})
		if ["method", "audio", "animation", "bezier"].has(type_name):
			return Errors.invalid_params("%s tracks have no interpolation setting." % type_name)
		out["interpolation"] = INTERPOLATIONS[str(interpolation)]
	var update: Variant = params.get("update_mode")
	if update != null:
		if not update is String or not UPDATE_MODES.has(str(update)):
			return Errors.invalid_params("update_mode must be one of %s." % ", ".join(PackedStringArray(UPDATE_MODES.keys())), "", {"allowed": UPDATE_MODES.keys()})
		if type_name != "value":
			return Errors.invalid_params("update_mode applies to value tracks only.")
		out["update_mode"] = UPDATE_MODES[str(update)]
	for flag: String in ["loop_wrap", "enabled"]:
		var raw: Variant = params.get(flag)
		if raw != null:
			if not raw is bool:
				return Errors.invalid_params("%s must be true or false." % flag)
			out[flag] = raw
	return out


static func apply_track_options(animation: Animation, track: int, options: Dictionary) -> void:
	if options.has("interpolation"):
		animation.track_set_interpolation_type(track, Params.whole(options["interpolation"]) as Animation.InterpolationType)
	if options.has("update_mode"):
		animation.value_track_set_update_mode(track, Params.whole(options["update_mode"]) as Animation.UpdateMode)
	if options.has("loop_wrap"):
		var loop_wrap: bool = options["loop_wrap"] == true
		animation.track_set_interpolation_loop_wrap(track, loop_wrap)
	if options.has("enabled"):
		var enabled: bool = options["enabled"] == true
		animation.track_set_enabled(track, enabled)


# --- keys and tracks out --------------------------------------------------------------


static func encode_key(animation: Animation, track: int, index: int) -> Dictionary:
	var type: int = animation.track_get_type(track)
	var out: Dictionary = {"time": short(animation.track_get_key_time(track, index))}
	match type:
		Animation.TYPE_BEZIER:
			out["value"] = animation.bezier_track_get_key_value(track, index)
			out["in_handle"] = VariantCodec.encode(animation.bezier_track_get_key_in_handle(track, index))
			out["out_handle"] = VariantCodec.encode(animation.bezier_track_get_key_out_handle(track, index))
		Animation.TYPE_AUDIO:
			out["stream"] = VariantCodec.encode(animation.audio_track_get_key_stream(track, index))
			out["start_offset"] = animation.audio_track_get_key_start_offset(track, index)
			out["end_offset"] = animation.audio_track_get_key_end_offset(track, index)
		Animation.TYPE_ANIMATION:
			out["animation"] = str(animation.animation_track_get_key_animation(track, index))
		Animation.TYPE_METHOD:
			out["method"] = str(animation.method_track_get_name(track, index))
			out["args"] = VariantCodec.encode(animation.method_track_get_params(track, index))
			out["transition"] = animation.track_get_key_transition(track, index)
		_:
			var value: Variant = animation.track_get_key_value(track, index)
			out["value"] = VariantCodec.encode(value)
			if value is Quaternion:
				var q: Quaternion = value
				var euler: Vector3 = q.get_euler()
				out["euler_degrees"] = [snappedf(rad_to_deg(euler.x), 0.001), snappedf(rad_to_deg(euler.y), 0.001), snappedf(rad_to_deg(euler.z), 0.001)]
			out["transition"] = animation.track_get_key_transition(track, index)
	return out


static func encode_keys(animation: Animation, track: int, limit: int) -> Array:
	var out: Array = []
	for i: int in mini(animation.track_get_key_count(track), limit):
		out.append(encode_key(animation, track, i))
	return out


## {"index", "type", "path", "keys"} (keys is the count).
static func track_summary(animation: Animation, track: int) -> Dictionary:
	return {
		"index": track,
		"type": type_name_of(animation.track_get_type(track)),
		"path": str(animation.track_get_path(track)),
		"keys": animation.track_get_key_count(track),
	}


static func track_summaries(animation: Animation) -> Array:
	var out: Array = []
	for i: int in animation.get_track_count():
		out.append(track_summary(animation, i))
	return out


## The value a track gives at time, or null for tracks without one.
static func value_at(animation: Animation, track: int, time: float) -> Variant:
	if animation.track_get_key_count(track) == 0:
		return null
	match animation.track_get_type(track):
		Animation.TYPE_VALUE:
			return VariantCodec.encode(animation.value_track_interpolate(track, time))
		Animation.TYPE_POSITION_3D:
			return VariantCodec.encode(animation.position_track_interpolate(track, time))
		Animation.TYPE_ROTATION_3D:
			return VariantCodec.encode(animation.rotation_track_interpolate(track, time))
		Animation.TYPE_SCALE_3D:
			return VariantCodec.encode(animation.scale_track_interpolate(track, time))
		Animation.TYPE_BLEND_SHAPE:
			return animation.blend_shape_track_interpolate(track, time)
		Animation.TYPE_BEZIER:
			return animation.bezier_track_interpolate(track, time)
	return null


## Does the track's target exist? {"node_exists", "property_exists",
## "problem" ("" when fine)}.
static func check_target(base: Node, animation: Animation, track: int) -> Dictionary:
	var path: NodePath = animation.track_get_path(track)
	var out: Dictionary = {"node_exists": false, "property_exists": false, "problem": ""}
	if base == null:
		out["problem"] = "the player's root node does not exist"
		return out
	var node_part: NodePath = NodePath(str(path).get_slice(":", 0))
	var node: Node = base.get_node_or_null(node_part)
	if node == null:
		out["problem"] = "no node at %s" % str(node_part)
		return out
	out["node_exists"] = true
	var sub: String = str(path.get_concatenated_subnames())
	var type: int = animation.track_get_type(track)
	if sub.is_empty():
		out["property_exists"] = true
		if type == Animation.TYPE_VALUE or type == Animation.TYPE_BEZIER:
			out["property_exists"] = false
			out["problem"] = "the track names no property"
		return out
	match type:
		Animation.TYPE_POSITION_3D, Animation.TYPE_ROTATION_3D, Animation.TYPE_SCALE_3D:
			out["property_exists"] = node is Skeleton3D and (node as Skeleton3D).find_bone(sub) >= 0
			if not out["property_exists"]:
				out["problem"] = "%s has no bone %s" % [node.name, sub]
		Animation.TYPE_BLEND_SHAPE:
			out["property_exists"] = node is MeshInstance3D and (node as MeshInstance3D).find_blend_shape_by_name(StringName(sub)) >= 0
			if not out["property_exists"]:
				out["problem"] = "%s has no blend shape %s" % [node.name, sub]
		_:
			var access: Variant = PropertyAccess.resolve(node, sub)
			out["property_exists"] = not access is Errors.McpError
			if not out["property_exists"]:
				out["problem"] = "%s has no property %s" % [node.name, sub]
	if type == Animation.TYPE_METHOD:
		for i: int in animation.track_get_key_count(track):
			var method: StringName = animation.method_track_get_name(track, i)
			if not node.has_method(method):
				out["problem"] = "%s has no method %s" % [node.name, str(method)]
				break
	return out


## Animation names referenced by the AnimationTrees and animation tracks of
## the scene: [{"kind": "tree" | "animation_track", ...}] for full name on
## player.
static func references_to(root: Node, player: AnimationPlayer, full: String) -> Array:
	var out: Array = []
	for node: Node in root.find_children("*", "AnimationTree", true, false):
		var tree: AnimationTree = node
		if tree.get_node_or_null(tree.anim_player) != player or tree.tree_root == null:
			continue
		var found: Array = []
		_tree_uses(tree.tree_root, "", full, found, 0)
		for at: String in found:
			out.append({"kind": "tree", "tree": SceneAccess.node_path(root, tree), "node": at})
	for other: AnimationPlayer in players(root):
		var other_root: Node = anim_root(other)
		if other_root == null:
			continue
		for anim_name: StringName in other.get_animation_list():
			var animation: Animation = other.get_animation(anim_name)
			for t: int in animation.get_track_count():
				if animation.track_get_type(t) != Animation.TYPE_ANIMATION:
					continue
				if other_root.get_node_or_null(animation.track_get_path(t)) != player:
					continue
				for k: int in animation.track_get_key_count(t):
					if str(animation.animation_track_get_key_animation(t, k)) == full:
						out.append({"kind": "animation_track", "player": SceneAccess.node_path(root, other), "animation": str(anim_name), "track": t})
						break
	return out


static func _tree_uses(node: AnimationNode, at: String, full: String, out: Array, depth: int) -> void:
	if depth > 16 or node == null:
		return
	if node is AnimationNodeAnimation:
		if str((node as AnimationNodeAnimation).animation) == full:
			out.append(at)
		return
	for child: Array in children_of(node):
		var name: String = child[0]
		var child_node: AnimationNode = child[1]
		_tree_uses(child_node, name if at.is_empty() else at + "/" + name, full, out, depth + 1)


## [[name, AnimationNode]] of the nodes inside a tree node.
static func children_of(node: AnimationNode) -> Array:
	var out: Array = []
	if node is AnimationNodeStateMachine:
		var machine: AnimationNodeStateMachine = node
		for name: StringName in machine.get_node_list():
			if str(name) == "Start" or str(name) == "End":
				continue
			out.append([str(name), machine.get_node(name)])
	elif node is AnimationNodeBlendTree:
		var blend_tree: AnimationNodeBlendTree = node
		for name: StringName in blend_tree.get_node_list():
			if str(name) == "output":
				continue
			out.append([str(name), blend_tree.get_node(name)])
	elif node is AnimationNodeBlendSpace1D:
		var space1: AnimationNodeBlendSpace1D = node
		for i: int in space1.get_blend_point_count():
			out.append([point_name(space1, i), space1.get_blend_point_node(i)])
	elif node is AnimationNodeBlendSpace2D:
		var space2: AnimationNodeBlendSpace2D = node
		for i: int in space2.get_blend_point_count():
			out.append([point_name(space2, i), space2.get_blend_point_node(i)])
	return out


## The name of a blend point: its own name when it has one, else its index.
static func point_name(space: AnimationRootNode, index: int) -> String:
	var name: Variant = space.get("blend_point_%d/name" % index)
	if (name is String or name is StringName) and not str(name).is_empty():
		return str(name)
	return str(index)


## The present values of everything the animations of mixer animate:
## [[object, property path, value], ...], for putting a pose back
## (Object.set_indexed). Bones are read through the skeleton's
## bones/<i>/position|rotation|scale properties.
static func pose_snapshot(mixer: AnimationMixer) -> Array:
	var out: Array = []
	var seen: Dictionary = {}
	var base: Node = anim_root(mixer)
	if base == null:
		return out
	for full: Variant in animation_names(mixer):
		var animation: Animation = mixer.get_animation(StringName(str(full)))
		if animation == null:
			continue
		for track: int in animation.get_track_count():
			var path: NodePath = animation.track_get_path(track)
			var node: Node = base.get_node_or_null(NodePath(str(path).get_slice(":", 0)))
			if node == null:
				continue
			var subname: String = str(path.get_concatenated_subnames())
			var properties: PackedStringArray = []
			match animation.track_get_type(track):
				Animation.TYPE_VALUE, Animation.TYPE_BEZIER:
					properties.append(subname)
				Animation.TYPE_POSITION_3D, Animation.TYPE_ROTATION_3D, Animation.TYPE_SCALE_3D:
					var field: String = {Animation.TYPE_POSITION_3D: "position", Animation.TYPE_ROTATION_3D: "rotation", Animation.TYPE_SCALE_3D: "scale"}[animation.track_get_type(track)]
					if node is Skeleton3D and not subname.is_empty():
						var skeleton: Skeleton3D = node
						var bone: int = skeleton.find_bone(subname)
						if bone >= 0:
							properties.append("bones/%d/%s" % [bone, field])
					elif node is Node3D:
						properties.append("quaternion" if field == "rotation" else field)
				Animation.TYPE_BLEND_SHAPE:
					properties.append("blend_shapes/" + subname)
			for property: String in properties:
				if property.is_empty():
					continue
				var key: String = "%d:%s" % [node.get_instance_id(), property]
				if seen.has(key):
					continue
				seen[key] = true
				out.append([node, NodePath(property), node.get_indexed(NodePath(property))])
	return out
