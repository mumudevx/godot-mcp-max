@tool
extends RefCounted
## AnimationPlayer tools: list_animations, create_animation,
## add_animation_track, set_animation_keyframe, get_animation_info,
## remove_animation.
##
## Every edit is one undo step (core/animation_edit.gd). An animation built
## into the scene is edited in the scene's history; one in a library or
## animation file (.tres/.res) in the editor's global history, with the file
## saved both ways; animations imported from a model or built into another
## scene are read-only (reads work, edits are refused with the way to make
## them editable). See core/animation_data.gd for keys and track paths.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const NodeRules := preload("res://addons/godot_mcp_max/core/node_rules.gd")
const AnimationData := preload("res://addons/godot_mcp_max/core/animation_data.gd")
const AnimationEdit := preload("res://addons/godot_mcp_max/core/animation_edit.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")

const MAX_TRACKS_PER_CALL: int = 200
const MAX_LENGTH: float = 100000.0
const KEYS_DEFAULT_LIMIT: int = 200
const KEYS_MAX_LIMIT: int = 10000
const INVALID_NAME_CHARACTERS: PackedStringArray = ["/", ":", ",", "["]

var _log_buffer: LogBuffer = null


func _init(log_buffer: LogBuffer) -> void:
	_log_buffer = log_buffer


func register(router: CommandRouter) -> void:
	router.register("list_animations", list_animations)
	router.register("create_animation", create_animation)
	router.register("add_animation_track", add_animation_track)
	router.register("set_animation_keyframe", set_animation_keyframe)
	router.register("get_animation_info", get_animation_info)
	router.register("remove_animation", remove_animation)


static func _finish(result: Dictionary, fields: Variant, flags: Variant) -> Dictionary:
	if fields is Dictionary:
		var field_values: Dictionary = fields
		result.merge(field_values)
	if flags is Dictionary:
		var flag_fields: Dictionary = flags
		result.merge(flag_fields)
	return result


## {"root", "flags"} of the targeted scene, or an error.
func _scene(params: Dictionary) -> Variant:
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	return target


## {"root", "flags", "player", "found": find_animation result} for a call on
## an existing animation, or an error.
func _animation_target(params: Dictionary, edit: bool) -> Variant:
	var player_text: Variant = Params.required_string(params, "player")
	if player_text is Errors.McpError:
		return player_text
	var animation_text: Variant = Params.required_string(params, "animation")
	if animation_text is Errors.McpError:
		return animation_text
	var target: Variant = await _scene(params)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var player: Variant = AnimationData.resolve_player(root, str(player_text), edit)
	if player is Errors.McpError:
		return player
	var player_node: AnimationPlayer = player
	var found: Variant = AnimationData.find_animation(player_node, str(animation_text))
	if found is Errors.McpError:
		return found
	return {"root": root, "flags": info["flags"], "player": player, "found": found}


## Puts edit in the mode the animation (and its library) needs: refused for
## read-only ones, file mode for those saved in their own file. Returns null
## or an error.
static func prepare_edit(edit: AnimationEdit, root: Node, found: Dictionary) -> Errors.McpError:
	var animation: Animation = found["animation"]
	var lib: AnimationLibrary = found["lib"]
	var full: String = found["full"]
	for resource: Resource in [lib, animation]:
		var reason: String = AnimationData.read_only_reason(resource, root)
		if not reason.is_empty():
			return Errors.invalid_params(
				"The animation %s is read-only: %s." % [full, reason],
				AnimationData.read_only_hint(full),
				{"animation": full, "read_only": true}
			)
	var file: String = AnimationData.saved_file(animation, root)
	var save_target: Resource = animation
	if file.is_empty():
		file = AnimationData.saved_file(lib, root)
		save_target = lib
	elif animation.resource_path.contains("::"):
		save_target = ResourceLoader.load(file)
	if file.is_empty():
		return null
	var writable: Variant = Paths.check_writable(file)
	if writable is Errors.McpError:
		return writable
	if save_target == null:
		return Errors.internal("Could not load %s, the file the animation %s is saved in." % [file, full])
	edit.begin_file(file, save_target)
	return null


static func _library_mode(edit: AnimationEdit, root: Node, lib: AnimationLibrary, label: String, removing: String = "") -> Errors.McpError:
	var reason: String = AnimationData.read_only_reason(lib, root)
	if not reason.is_empty():
		var hint: String = "Add the animation to another library: name it \"<library>/<name>\" with a new library name, and the library is created in this scene."
		if not removing.is_empty():
			hint = "An animation imported from a model is left out in the model's Advanced Import Settings, not removed in the scene. " + AnimationData.read_only_hint(removing)
		return Errors.invalid_params(
			"The animation library %s is read-only: %s." % [label, reason],
			hint,
			{"library": label, "read_only": true}
		)
	var file: String = AnimationData.saved_file(lib, root)
	if file.is_empty():
		return null
	var writable: Variant = Paths.check_writable(file)
	if writable is Errors.McpError:
		return writable
	edit.begin_file(file, lib)
	return null


static func _check_name(name: String, what: String) -> Errors.McpError:
	if name.strip_edges().is_empty():
		return Errors.invalid_params("The %s name must not be empty." % what)
	for character: String in INVALID_NAME_CHARACTERS:
		if name.contains(character):
			return Errors.invalid_params("The %s name %s contains %s; names may not contain / : , or [." % [what, name, character])
	return null


static func _parse_float(params: Dictionary, key: String, min_value: float, max_value: float) -> Variant:
	var raw: Variant = params.get(key)
	if raw == null:
		return null
	if not (raw is float or raw is int) or not is_finite(Params.num(raw)):
		return Errors.invalid_params("%s must be a number." % key)
	var value: float = Params.num(raw)
	if value < min_value or value > max_value:
		return Errors.invalid_params("%s must be between %s and %s; got %s." % [key, str(min_value), str(max_value), str(value)])
	return value


## Applies length, loop_mode and step of params to work. Returns null or an
## error.
static func _apply_animation_settings(params: Dictionary, work: Animation, allow_zero_length: bool = false) -> Errors.McpError:
	var length: Variant = _parse_float(params, "length", 0.0, MAX_LENGTH)
	if length is Errors.McpError:
		return length
	if length != null:
		if Params.num(length) <= 0.0 and not allow_zero_length:
			return Errors.invalid_params("length must be more than 0 seconds.")
		work.length = Params.num(length)
	var loop: Variant = params.get("loop_mode")
	if loop != null:
		if not loop is String or not AnimationData.LOOP_MODES.has(str(loop)):
			return Errors.invalid_params("loop_mode must be one of none, linear, pingpong.", "", {"allowed": AnimationData.LOOP_MODES.keys()})
		work.loop_mode = AnimationData.LOOP_MODES[str(loop)] as Animation.LoopMode
	var step: Variant = _parse_float(params, "step", 0.0, 10.0)
	if step is Errors.McpError:
		return step
	if step != null:
		work.step = Params.num(step)
	return null


## The latest key time of an animation (0 without keys).
static func _last_key_time(animation: Animation) -> float:
	var last: float = 0.0
	for t: int in animation.get_track_count():
		var count: int = animation.track_get_key_count(t)
		if count > 0:
			last = maxf(last, animation.track_get_key_time(t, count - 1))
	return last


## Refuses keys after the end of work unless extend, which lengthens it.
## Returns null or an error.
static func _check_end(work: Animation, extend: bool) -> Errors.McpError:
	var last: float = AnimationData.f32(_last_key_time(work))
	if last <= AnimationData.short(work.length) + 0.000001:
		return null
	if extend:
		work.length = last
		return null
	return Errors.invalid_params(
		"A key at %s s is after the end of the animation (length %s s)." % [str(last), str(AnimationData.short(work.length))],
		"Pass extend: true to lengthen the animation to its last key, or set length.",
		{"length": AnimationData.short(work.length), "last_key": last}
	)


static func _animation_result(player: AnimationPlayer, root: Node, found: Dictionary) -> Dictionary:
	return {"player": SceneAccess.node_path(root, player), "animation": found["full"]}


# --- list_animations -----------------------------------------------------------


## Returns {"players": [{"path", "root_node", "autoplay", "current"?,
## "libraries": [{"name", "path"?, "read_only", "animations": [...]}]}]}.
func list_animations(params: Dictionary) -> Variant:
	var path_param: Variant = Params.optional_string(params, "path", "")
	if path_param is Errors.McpError:
		return path_param
	var library_param: Variant = Params.optional_string(params, "library", "")
	if library_param is Errors.McpError:
		return library_param
	var target: Variant = await _scene(params)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var players: Array[AnimationPlayer] = []
	if not str(path_param).is_empty():
		var player: Variant = AnimationData.resolve_player(root, str(path_param), false, "path")
		if player is Errors.McpError:
			return player
		var one: AnimationPlayer = player
		players.append(one)
	else:
		players = AnimationData.players(root)
	var library_filter: Variant = params.get("library")
	var out: Array = []
	for player: AnimationPlayer in players:
		var libraries: Array = []
		for library_name: StringName in player.get_animation_library_list():
			if library_filter != null and str(library_name) != str(library_param):
				continue
			var lib: AnimationLibrary = player.get_animation_library(library_name)
			var entry: Dictionary = {"name": str(library_name), "read_only": not AnimationData.read_only_reason(lib, root).is_empty()}
			var file: String = AnimationData.saved_file(lib, root)
			if not file.is_empty():
				entry["path"] = lib.resource_path
			var animations: Array = []
			var names: Array = []
			for listed: StringName in lib.get_animation_list():
				names.append(str(listed))
			names.sort()
			for anim_name: Variant in names:
				var animation: Animation = lib.get_animation(StringName(str(anim_name)))
				var item: Dictionary = {
					"name": AnimationData.full_name(str(library_name), str(anim_name)),
					"length": AnimationData.short(animation.length),
					"loop_mode": AnimationData.name_of(AnimationData.LOOP_MODES, animation.loop_mode),
					"tracks": animation.get_track_count(),
					"step": AnimationData.short(animation.step),
				}
				if not AnimationData.read_only_reason(animation, root).is_empty():
					item["read_only"] = true
				var own: String = AnimationData.saved_file(animation, root)
				if not own.is_empty() and not animation.resource_path.contains("::"):
					item["path"] = animation.resource_path
				animations.append(item)
			entry["animations"] = animations
			libraries.append(entry)
		var player_entry: Dictionary = {
			"path": SceneAccess.node_path(root, player),
			"root_node": str(player.root_node),
			"autoplay": player.autoplay,
			"libraries": libraries,
		}
		if not str(player.assigned_animation).is_empty():
			player_entry["current"] = str(player.assigned_animation)
		if not SceneAccess.belongs_to_scene(root, player):
			player_entry["inside_instance"] = true
		out.append(player_entry)
	return _finish({"players": out}, {}, info["flags"])


# --- create_animation ----------------------------------------------------------


## Returns {"player", "library", "name", "length", "loop_mode", "step",
## "tracks", "created", "overwritten", "player_created"?} plus the edit
## fields.
func create_animation(params: Dictionary) -> Variant:
	var name_param: Variant = Params.required_string(params, "name")
	if name_param is Errors.McpError:
		return name_param
	var create_player: Variant = Params.optional_bool(params, "create_player", false)
	if create_player is Errors.McpError:
		return create_player
	var overwrite: Variant = Params.optional_bool(params, "overwrite", false)
	if overwrite is Errors.McpError:
		return overwrite
	var extend: Variant = Params.optional_bool(params, "extend", false)
	if extend is Errors.McpError:
		return extend
	var autoplay_param: Variant = params.get("autoplay")
	if autoplay_param != null and not autoplay_param is bool:
		return Errors.invalid_params("autoplay must be true or false.")
	var player_text: Variant = Params.optional_string(params, "player", "")
	if player_text is Errors.McpError:
		return player_text
	var parent_text: Variant = Params.optional_string(params, "parent", "")
	if parent_text is Errors.McpError:
		return parent_text
	var duplicate_param: Variant = Params.optional_string(params, "duplicate_from", "")
	if duplicate_param is Errors.McpError:
		return duplicate_param
	var tracks_param: Variant = params.get("tracks")
	if tracks_param != null and not tracks_param is Array:
		return Errors.invalid_params("tracks must be an array of tracks in the add_animation_track form.")
	if tracks_param is Array and _len(tracks_param) > MAX_TRACKS_PER_CALL:
		return Errors.invalid_params("tracks may hold at most %d tracks." % MAX_TRACKS_PER_CALL)
	if str(player_text).is_empty() and (create_player != true or str(parent_text).is_empty()):
		return Errors.invalid_params(
			"player is required: the AnimationPlayer to add the animation to.",
			"With create_player: true, player is the path of the new AnimationPlayer (or pass parent to create one named AnimationPlayer there)."
		)
	var parts: Array = AnimationData.split_name(str(name_param))
	var library_name: String = parts[0]
	var anim_name: String = parts[1]
	var bad: Errors.McpError = _check_name(anim_name, "animation")
	if bad != null:
		return bad
	if str(name_param).contains("/"):
		bad = _check_name(library_name, "library")
		if bad != null:
			return bad
	var target: Variant = await _scene(params)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var edit: AnimationEdit = AnimationEdit.new(root)
	var player: AnimationPlayer = null
	var player_created: bool = false
	var new_parent: Node = null
	if not str(player_text).is_empty():
		var existing: Node = null
		var resolved: Variant = SceneAccess.resolve(root, str(player_text), "player")
		if resolved is Node:
			existing = resolved
		elif create_player != true:
			return AnimationData.resolve_player(root, str(player_text), true)
		elif _code(resolved) != Errors.NOT_FOUND:
			return resolved
		if existing != null:
			if not existing is AnimationPlayer:
				return AnimationData.resolve_player(root, str(player_text), true)
			player = existing
		else:
			var clean: String = str(player_text).strip_edges().trim_prefix("./")
			var parent_path: String = clean.get_base_dir() if clean.contains("/") else "."
			var parent_resolved: Variant = SceneAccess.resolve(root, parent_path, "player")
			if parent_resolved is Errors.McpError:
				return parent_resolved
			new_parent = parent_resolved
			var new_name: String = clean.get_file()
			var name_error: Errors.McpError = NodeRules.check_node_name(new_name, "player")
			if name_error != null:
				return name_error
			player = AnimationPlayer.new()
			player.name = new_name
	else:
		var parent_resolved: Variant = SceneAccess.resolve(root, str(parent_text), "parent")
		if parent_resolved is Errors.McpError:
			return parent_resolved
		new_parent = parent_resolved
		player = AnimationPlayer.new()
		player.name = _unique_child_name(new_parent, "AnimationPlayer")
	if new_parent != null:
		player_created = true
		if new_parent.get_node_or_null(NodePath(str(player.name))) != null:
			player.free()
			return Errors.already_exists("%s already has a child named %s." % [SceneAccess.node_path(root, new_parent), str(player_text).get_file()])
	var overwrite_flag: bool = overwrite == true
	var extend_flag: bool = extend == true
	if player_created:
		player.set_meta(&"pending_parent", new_parent)
	var result: Variant = _build_animation(params, root, player, player_created, library_name, anim_name, edit, overwrite_flag, extend_flag, autoplay_param, str(duplicate_param), tracks_param)
	if player_created:
		player.remove_meta(&"pending_parent")
	if result is Errors.McpError:
		if player_created:
			player.free()
		return result
	if player_created:
		edit.add_node(new_parent, player)
	var out: Dictionary = result
	var fields: Variant = edit.commit("Create Animation %s" % AnimationData.full_name(library_name, anim_name))
	if fields is Errors.McpError:
		return fields
	out["player"] = SceneAccess.node_path(root, player)
	if player_created:
		out["player_created"] = true
	return _finish(out, fields, info["flags"])


static func _len(value: Variant) -> int:
	var list: Array = value
	return list.size()


static func _code(value: Variant) -> String:
	var err: Errors.McpError = value
	return err.code


static func _unique_child_name(parent: Node, base: String) -> String:
	if parent.get_node_or_null(NodePath(base)) == null:
		return base
	var number: int = 2
	while parent.get_node_or_null(NodePath("%s%d" % [base, number])) != null:
		number += 1
	return "%s%d" % [base, number]


## Builds the animation of create_animation into edit. Returns the result
## fields or an error; on error nothing was recorded that matters (edit is
## dropped).
func _build_animation(params: Dictionary, root: Node, player: AnimationPlayer, player_created: bool, library_name: String, anim_name: String, edit: AnimationEdit, overwrite: bool, extend: bool, autoplay: Variant, duplicate_from: String, tracks_param: Variant) -> Variant:
	var full: String = AnimationData.full_name(library_name, anim_name)
	var lib: AnimationLibrary = null
	var new_library: bool = false
	if player.has_animation_library(StringName(library_name)):
		lib = player.get_animation_library(StringName(library_name))
		var mode_error: Errors.McpError = _library_mode(edit, root, lib, library_name if not library_name.is_empty() else "\"\" (the default library)")
		if mode_error != null:
			return mode_error
	else:
		lib = AnimationLibrary.new()
		new_library = true
	var existing: Animation = null
	if lib.has_animation(StringName(anim_name)):
		existing = lib.get_animation(StringName(anim_name))
		if not overwrite:
			return Errors.already_exists(
				"%s already has an animation %s." % [player.name, full],
				"Pass overwrite: true to replace it, or change it with add_animation_track and set_animation_keyframe.",
				{"animation": full}
			)
		var reason: String = AnimationData.read_only_reason(existing, root)
		if not reason.is_empty():
			return Errors.invalid_params("The animation %s is read-only: %s." % [full, reason], AnimationData.read_only_hint(full), {"animation": full, "read_only": true})
		var own: String = AnimationData.saved_file(existing, root)
		if not own.is_empty() and not existing.resource_path.contains("::"):
			if not edit.file.is_empty() and edit.file != own:
				return Errors.invalid_params("%s is saved in its own file %s; overwrite it there with a call that only changes that file." % [full, own])
			edit.begin_file(own, existing)
	var work: Animation = Animation.new()
	if not duplicate_from.is_empty():
		var source: Variant = AnimationData.find_animation(player, duplicate_from)
		if source is Errors.McpError:
			return source
		var source_found: Dictionary = source
		var source_animation: Animation = source_found["animation"]
		work = AnimationData.copy(source_animation)
		for t: int in work.get_track_count():
			work.track_set_imported(t, false)
	var settings_error: Errors.McpError = _apply_animation_settings(params, work)
	if settings_error != null:
		return settings_error
	if tracks_param is Array:
		var tracks: Array = tracks_param
		for i: int in tracks.size():
			if not tracks[i] is Dictionary:
				return Errors.invalid_params("tracks[%d] must be an object in the add_animation_track form, for example {\"type\": \"value\", \"node\": \"Sprite\", \"property\": \"position\", \"keys\": [...]}." % i)
			var track_spec: Dictionary = tracks[i]
			var added: Variant = _add_track_to(root, player, work, track_spec, "tracks[%d]" % i, true)
			if added is Errors.McpError:
				return added
	var end_error: Errors.McpError = _check_end(work, extend)
	if end_error != null:
		return end_error
	if autoplay == true and not edit.file.is_empty():
		return Errors.invalid_params(
			"autoplay changes the player in the scene, but this call edits %s, which is saved in its own file; one call changes one of them." % edit.file,
			"Leave autoplay out here and set it afterwards with update_property {\"path\": \"%s\", \"property\": \"autoplay\", \"value\": \"%s\"}." % [SceneAccess.node_path(root, player) if player.is_inside_tree() else str(player.name), full]
		)
	if existing != null:
		edit.animation_content(existing, work)
	else:
		if new_library:
			lib.add_animation(StringName(anim_name), work)
			if player_created:
				player.add_animation_library(StringName(library_name), lib)
			else:
				edit.pair(player, "add_animation_library", [StringName(library_name), lib], player, "remove_animation_library", [StringName(library_name)])
				edit.keep_on_do(lib)
		else:
			edit.pair(lib, "add_animation", [StringName(anim_name), work], lib, "remove_animation", [StringName(anim_name)])
			edit.keep_on_do(work)
	if autoplay == true:
		if player_created:
			player.autoplay = full
		else:
			edit.property(player, "autoplay", full, player.autoplay)
	return {
		"library": library_name,
		"name": full,
		"length": AnimationData.short(work.length),
		"loop_mode": AnimationData.name_of(AnimationData.LOOP_MODES, work.loop_mode),
		"step": AnimationData.short(work.step),
		"tracks": AnimationData.track_summaries(work),
		"created": existing == null,
		"overwritten": existing != null,
		"library_created": new_library,
	}


## Adds one track in the add_animation_track form to work. Returns the track
## index or an error.
static func _add_track_to(root: Node, player: AnimationPlayer, work: Animation, spec: Dictionary, label: String, allow_duplicate_default: bool) -> Variant:
	var type_name: String = "value"
	var raw_type: Variant = spec.get("type")
	if raw_type != null:
		if not raw_type is String or not AnimationData.TRACK_TYPES.has(str(raw_type)):
			return Errors.invalid_params("%s.type must be one of %s." % [label, ", ".join(PackedStringArray(AnimationData.TRACK_TYPES.keys()))], "", {"allowed": AnimationData.TRACK_TYPES.keys()})
		type_name = str(raw_type)
	var node_text: Variant = spec.get("node")
	if not node_text is String or str(node_text).is_empty():
		return Errors.invalid_params("%s.node is required: the node the track animates, relative to the scene root." % label)
	var property: Variant = spec.get("property", "")
	if not property is String:
		return Errors.invalid_params("%s.property must be a string." % label)
	var known: PackedStringArray = ["type", "node", "property", "keys", "interpolation", "update_mode", "loop_wrap", "enabled", "index", "allow_duplicate"]
	for key: Variant in spec:
		if not known.has(str(key)):
			return Errors.invalid_params("%s has an unknown field %s." % [label, str(key)], "Tracks take %s." % ", ".join(known))
	var target: Variant = AnimationData.track_target(root, player, str(node_text), type_name, str(property))
	if target is Errors.McpError:
		return target
	var target_info: Dictionary = target
	var options: Variant = AnimationData.parse_track_options(spec, type_name)
	if options is Errors.McpError:
		return options
	var allow_duplicate: bool = spec.get("allow_duplicate", false) == true
	var path: NodePath = target_info["path"]
	var duplicate_index: int = AnimationData.find_track(work, path, AnimationData.TRACK_TYPES[type_name])
	if duplicate_index >= 0 and not allow_duplicate and not allow_duplicate_default:
		return Errors.already_exists(
			"The animation already has a %s track for %s (track %d)." % [type_name, str(path), duplicate_index],
			"Add keys to it with set_animation_keyframe {\"track\": %d, \"keys\": [...]}, or pass allow_duplicate: true." % duplicate_index,
			{"track": duplicate_index}
		)
	if duplicate_index >= 0 and allow_duplicate_default and not allow_duplicate:
		return Errors.already_exists(
			"%s: there is already a %s track for %s in this animation." % [label, type_name, str(path)],
			"Put all keys of one property into one track, or pass allow_duplicate: true on the track.",
			{"track": duplicate_index}
		)
	var keys: Array = []
	if spec.get("keys") != null:
		var parsed: Variant = AnimationData.parse_keys(spec["keys"], type_name, target_info, label + ".keys")
		if parsed is Errors.McpError:
			return parsed
		keys = parsed
	var index: int = -1
	var raw_index: Variant = spec.get("index")
	if raw_index != null:
		if not (raw_index is int or raw_index is float) or Params.num(raw_index) != floorf(Params.num(raw_index)) or Params.whole(raw_index) < 0 or Params.whole(raw_index) > work.get_track_count():
			return Errors.invalid_params("%s.index must be a track position from 0 to %d." % [label, work.get_track_count()])
		index = Params.whole(raw_index)
	var option_values: Dictionary = options
	var track: int = AnimationData.add_track(work, type_name, path, option_values, index)
	for key: Dictionary in keys:
		AnimationData.insert_key(work, track, type_name, key)
	return track


# --- add_animation_track -------------------------------------------------------


## Returns {"player", "animation", "track": {"index", "type", "path", "keys"}}
## plus the edit fields.
func add_animation_track(params: Dictionary) -> Variant:
	var extend: Variant = Params.optional_bool(params, "extend", false)
	if extend is Errors.McpError:
		return extend
	var addressed: Variant = await _animation_target(params, true)
	if addressed is Errors.McpError:
		return addressed
	var info: Dictionary = addressed
	var root: Node = info["root"]
	var player: AnimationPlayer = info["player"]
	var found: Dictionary = info["found"]
	var edit: AnimationEdit = AnimationEdit.new(root)
	var mode_error: Errors.McpError = prepare_edit(edit, root, found)
	if mode_error != null:
		return mode_error
	var animation: Animation = found["animation"]
	var work: Animation = AnimationData.copy(animation)
	var spec: Dictionary = {}
	for key: String in ["type", "node", "property", "keys", "interpolation", "update_mode", "loop_wrap", "enabled", "index", "allow_duplicate"]:
		if params.has(key) and params[key] != null:
			spec[key] = params[key]
	var added: Variant = _add_track_to(root, player, work, spec, "track", false)
	if added is Errors.McpError:
		var err: Errors.McpError = added
		err.message = err.message.replace("track.", "")
		return err
	var extend_flag: bool = extend == true
	var end_error: Errors.McpError = _check_end(work, extend_flag)
	if end_error != null:
		return end_error
	var track: int = added
	edit.animation_content(animation, work)
	var fields: Variant = edit.commit("Add Animation Track")
	if fields is Errors.McpError:
		return fields
	var out: Dictionary = _animation_result(player, root, found)
	out["track"] = {
		"index": track,
		"type": AnimationData.type_name_of(work.track_get_type(track)),
		"path": str(work.track_get_path(track)),
		"keys": AnimationData.encode_keys(work, track, KEYS_DEFAULT_LIMIT),
	}
	out["length"] = AnimationData.short(work.length)
	return _finish(out, fields, info["flags"])


# --- set_animation_keyframe ----------------------------------------------------


## The checked target of an existing track, in the shape of
## AnimationData.track_target (node may be null when it is missing).
static func _existing_target(player: AnimationPlayer, animation: Animation, track: int) -> Dictionary:
	var path: NodePath = animation.track_get_path(track)
	var base: Node = AnimationData.anim_root(player)
	var node: Node = null
	if base != null:
		node = base.get_node_or_null(NodePath(str(path).get_slice(":", 0)))
	var out: Dictionary = {"node": node, "path": path, "info": {}, "property": str(path.get_concatenated_subnames())}
	var sub: String = out["property"]
	if node != null and not sub.is_empty() and (animation.track_get_type(track) == Animation.TYPE_VALUE or animation.track_get_type(track) == Animation.TYPE_BEZIER):
		var access: Variant = AnimationData.PropertyAccess.resolve(node, sub)
		if access is Dictionary:
			var access_info: Dictionary = access
			out["info"] = access_info["info"]
	return out


## Returns {"player", "animation", "track", "inserted", "replaced",
## "removed", "keys_total", "length", "track_created"} plus the edit fields.
func set_animation_keyframe(params: Dictionary) -> Variant:
	var extend: Variant = Params.optional_bool(params, "extend", false)
	if extend is Errors.McpError:
		return extend
	var clear: Variant = Params.optional_bool(params, "clear", false)
	if clear is Errors.McpError:
		return clear
	var given: int = 0
	for key: String in ["keys", "remove_times"]:
		if params.get(key) != null:
			given += 1
	if clear == true:
		given += 1
	if given > 1:
		return Errors.invalid_params("Pass one of keys, remove_times and clear: true.")
	var track_param: Variant = params.get("track")
	if track_param == null and given > 0:
		return Errors.invalid_params("track is required: a track index, or {\"node\", \"property\"?, \"type\"?}.")
	var addressed: Variant = await _animation_target(params, true)
	if addressed is Errors.McpError:
		return addressed
	var info: Dictionary = addressed
	var root: Node = info["root"]
	var player: AnimationPlayer = info["player"]
	var found: Dictionary = info["found"]
	var edit: AnimationEdit = AnimationEdit.new(root)
	var mode_error: Errors.McpError = prepare_edit(edit, root, found)
	if mode_error != null:
		return mode_error
	var animation: Animation = found["animation"]
	var work: Animation = AnimationData.copy(animation)
	var settings_error: Errors.McpError = _apply_animation_settings(params, work)
	if settings_error != null:
		return settings_error
	var track: int = -1
	var track_created: bool = false
	var target: Dictionary = {}
	if track_param != null:
		if track_param is int or track_param is float:
			var number: float = Params.num(track_param)
			if number != floorf(number) or number < 0 or int(number) >= work.get_track_count():
				return Errors.not_found(
					"The animation %s has no track %s; it has %d tracks." % [found["full"], str(track_param), work.get_track_count()],
					"Read the tracks with get_animation_info.",
					{"tracks": AnimationData.track_summaries(work)}
				)
			track = int(number)
			target = _existing_target(player, work, track)
		elif track_param is Dictionary:
			var spec: Dictionary = track_param
			var node_text: Variant = spec.get("node")
			if not node_text is String or str(node_text).is_empty():
				return Errors.invalid_params("track.node is required when track is an object.")
			var property: String = str(spec.get("property", "")) if spec.get("property") is String else ""
			var type_given: bool = spec.get("type") != null
			var type_name: String = str(spec.get("type")) if type_given else "value"
			if not AnimationData.TRACK_TYPES.has(type_name):
				return Errors.invalid_params("track.type must be one of %s." % ", ".join(PackedStringArray(AnimationData.TRACK_TYPES.keys())))
			if not type_given and property.is_empty():
				type_name = ""
			if type_name.is_empty():
				# A node without property: any track of that node.
				var resolved: Variant = SceneAccess.resolve(root, str(node_text), "track.node")
				if resolved is Errors.McpError:
					return resolved
				var base: Node = AnimationData.anim_root(player)
				var track_node: Node = resolved
				var wanted: String = str(base.get_path_to(track_node)) if base != null else ""
				for t: int in work.get_track_count():
					if str(work.track_get_path(t)) == wanted:
						track = t
						break
				if track < 0:
					return Errors.not_found(
						"The animation %s has no track for %s." % [found["full"], str(node_text)],
						"Name property (and type) to create one.",
						{"tracks": AnimationData.track_summaries(work)}
					)
				target = _existing_target(player, work, track)
			else:
				var checked: Variant = AnimationData.track_target(root, player, str(node_text), type_name, property)
				if checked is Errors.McpError:
					return checked
				target = checked
				var target_path: NodePath = target["path"]
				track = AnimationData.find_track(work, target_path, AnimationData.TRACK_TYPES[type_name])
				if track < 0:
					var create: Variant = Params.optional_bool(params, "create_track", true)
					if create is Errors.McpError:
						return create
					if create != true:
						return Errors.not_found(
							"The animation %s has no %s track for %s." % [found["full"], type_name, str(target["path"])],
							"Leave create_track out (or true) to create it, or add it with add_animation_track.",
							{"tracks": AnimationData.track_summaries(work)}
						)
					track = AnimationData.add_track(work, type_name, target_path, {})
					track_created = true
		else:
			return Errors.invalid_params("track must be a track index or an object {\"node\", \"property\"?, \"type\"?}.")
	var inserted: int = 0
	var replaced: int = 0
	var removed: int = 0
	if track >= 0:
		var type_name: String = AnimationData.type_name_of(work.track_get_type(track))
		if params.get("keys") != null:
			var parsed: Variant = AnimationData.parse_keys(params["keys"], type_name, target)
			if parsed is Errors.McpError:
				return parsed
			for key: Dictionary in parsed:
				if AnimationData.insert_key(work, track, type_name, key):
					replaced += 1
				else:
					inserted += 1
		elif params.get("remove_times") != null:
			var times_raw: Variant = params["remove_times"]
			if not times_raw is Array:
				return Errors.invalid_params("remove_times must be an array of key times in seconds.")
			var missing: Array = []
			for raw_time: Variant in times_raw:
				if not (raw_time is float or raw_time is int):
					return Errors.invalid_params("remove_times must be an array of numbers.")
				var index: int = AnimationData.find_key(work, track, Params.num(raw_time))
				if index < 0:
					missing.append(raw_time)
				else:
					work.track_remove_key(track, index)
					removed += 1
			if not missing.is_empty():
				var times: Array = []
				for k: int in animation.track_get_key_count(track) if track < animation.get_track_count() else 0:
					times.append(AnimationData.short(animation.track_get_key_time(track, k)))
				return Errors.not_found(
					"Track %d has no key at %s." % [track, ", ".join(PackedStringArray(missing.map(func(v: Variant) -> String: return str(v))))],
					"Its key times: %s. Times match within %s s." % [", ".join(PackedStringArray(times.map(func(v: Variant) -> String: return str(v)))), str(AnimationData.tolerance(work))],
					{"times": times}
				)
		elif clear == true:
			removed = work.track_get_key_count(track)
			for k: int in range(removed - 1, -1, -1):
				work.track_remove_key(track, k)
	var extend_flag: bool = extend == true
	var end_error: Errors.McpError = _check_end(work, extend_flag)
	if end_error != null:
		return end_error
	edit.animation_content(animation, work)
	if AnimationData.same_content(animation, work):
		edit = AnimationEdit.new(root)
		if prepare_edit(edit, root, found) != null:
			return Errors.internal("Unreachable.")
	var fields: Variant = edit.commit("Set Animation Keys")
	if fields is Errors.McpError:
		return fields
	var out: Dictionary = _animation_result(player, root, found)
	out["track"] = null
	if track >= 0:
		out["track"] = AnimationData.track_summary(work, track)
	out["track_created"] = track_created
	out["inserted"] = inserted
	out["replaced"] = replaced
	out["removed"] = removed
	out["keys_total"] = null
	if track >= 0:
		out["keys_total"] = work.track_get_key_count(track)
	out["length"] = AnimationData.short(work.length)
	out["loop_mode"] = AnimationData.name_of(AnimationData.LOOP_MODES, work.loop_mode)
	out["step"] = AnimationData.short(work.step)
	return _finish(out, fields, info["flags"])


# --- get_animation_info --------------------------------------------------------


## Returns {"player", "library", "name", "length", "loop_mode", "step",
## "read_only", "tracks": [...], "problems": [...]}.
func get_animation_info(params: Dictionary) -> Variant:
	var include_keys: Variant = Params.optional_bool(params, "include_keys", true)
	if include_keys is Errors.McpError:
		return include_keys
	var limit: Variant = Params.optional_int(params, "limit", KEYS_DEFAULT_LIMIT, 0, KEYS_MAX_LIMIT)
	if limit is Errors.McpError:
		return limit
	var at: Variant = _parse_float(params, "at", 0.0, MAX_LENGTH)
	if at is Errors.McpError:
		return at
	var addressed: Variant = await _animation_target(params, false)
	if addressed is Errors.McpError:
		return addressed
	var info: Dictionary = addressed
	var root: Node = info["root"]
	var player: AnimationPlayer = info["player"]
	var found: Dictionary = info["found"]
	var animation: Animation = found["animation"]
	var lib: AnimationLibrary = found["lib"]
	var base: Node = AnimationData.anim_root(player)
	var selected: Variant = _selected_tracks(params.get("tracks"), animation, base, root)
	if selected is Errors.McpError:
		return selected
	var selected_list: Array = selected
	var tracks: Array = []
	var problems: Array = []
	var length: float = AnimationData.short(animation.length)
	for t: int in animation.get_track_count():
		var check: Dictionary = AnimationData.check_target(base, animation, t)
		var count: int = animation.track_get_key_count(t)
		var problem: String = check["problem"]
		if not problem.is_empty():
			problems.append({"track": t, "path": str(animation.track_get_path(t)), "problem": problem})
		if count > 0 and AnimationData.f32(animation.track_get_key_time(t, count - 1)) > AnimationData.f32(animation.length) + 0.000001:
			problems.append({"track": t, "path": str(animation.track_get_path(t)), "problem": "keys after the end of the animation (%s s) never play" % str(length)})
		if not selected_list.has(t):
			continue
		var type: int = animation.track_get_type(t)
		var entry: Dictionary = {
			"index": t,
			"type": AnimationData.type_name_of(type),
			"path": str(animation.track_get_path(t)),
			"node_exists": check["node_exists"],
			"property_exists": check["property_exists"],
			"enabled": animation.track_is_enabled(t),
			"keys_total": count,
		}
		if animation.track_is_imported(t):
			entry["imported"] = true
		if type != Animation.TYPE_METHOD and type != Animation.TYPE_AUDIO and type != Animation.TYPE_ANIMATION and type != Animation.TYPE_BEZIER:
			entry["interpolation"] = AnimationData.name_of(AnimationData.INTERPOLATIONS, animation.track_get_interpolation_type(t))
			entry["loop_wrap"] = animation.track_get_interpolation_loop_wrap(t)
		if type == Animation.TYPE_VALUE:
			entry["update_mode"] = AnimationData.name_of(AnimationData.UPDATE_MODES, animation.value_track_get_update_mode(t))
		if include_keys == true:
			entry["keys"] = AnimationData.encode_keys(animation, t, Params.whole(limit))
			entry["truncated"] = count > Params.whole(limit)
		if at != null:
			entry["value_at"] = AnimationData.value_at(animation, t, Params.num(at))
		tracks.append(entry)
	var read_only_reason: String = AnimationData.read_only_reason(animation, root)
	if read_only_reason.is_empty():
		read_only_reason = AnimationData.read_only_reason(lib, root)
	var out: Dictionary = {
		"player": SceneAccess.node_path(root, player),
		"library": found["library"],
		"name": found["full"],
		"length": length,
		"loop_mode": AnimationData.name_of(AnimationData.LOOP_MODES, animation.loop_mode),
		"step": AnimationData.short(animation.step),
		"read_only": not read_only_reason.is_empty(),
		"autoplay": player.autoplay == found["full"],
		"tracks": tracks,
		"tracks_total": animation.get_track_count(),
		"problems": problems,
	}
	if not read_only_reason.is_empty():
		out["read_only_reason"] = read_only_reason
	var file: String = AnimationData.saved_file(animation, root)
	if file.is_empty():
		file = AnimationData.saved_file(lib, root)
	if not file.is_empty():
		out["file"] = file
	if at != null:
		out["at"] = Params.num(at)
	return _finish(out, {}, info["flags"])


## Indices of the tracks a tracks filter keeps: null keeps all; an array of
## indices; or {"node": <scene path>} for the tracks of a node.
static func _selected_tracks(raw: Variant, animation: Animation, base: Node, root: Node) -> Variant:
	var out: Array = []
	if raw == null:
		for t: int in animation.get_track_count():
			out.append(t)
		return out
	if raw is Array:
		for item: Variant in raw:
			if not (item is int or item is float) or Params.num(item) != floorf(Params.num(item)) or Params.whole(item) < 0 or Params.whole(item) >= animation.get_track_count():
				return Errors.invalid_params("tracks must list track indices from 0 to %d." % (animation.get_track_count() - 1))
			out.append(Params.whole(item))
		return out
	var filter: Dictionary = raw if raw is Dictionary else {}
	if filter.get("node") is String:
		var resolved: Variant = AnimationData.resolve_node(root, str(filter["node"]), "tracks.node", false)
		if resolved is Errors.McpError:
			return resolved
		var filter_node: Node = resolved
		var wanted: String = str(base.get_path_to(filter_node)) if base != null else ""
		for t: int in animation.get_track_count():
			if str(animation.track_get_path(t)).get_slice(":", 0) == wanted:
				out.append(t)
		return out
	return Errors.invalid_params("tracks must be an array of track indices or {\"node\": <node path>}.")


# --- remove_animation ----------------------------------------------------------


## Returns {"removed": {...}, "was_autoplay", "referenced_by": [...]} plus
## the edit fields.
func remove_animation(params: Dictionary) -> Variant:
	var player_text: Variant = Params.required_string(params, "player")
	if player_text is Errors.McpError:
		return player_text
	var animation_param: Variant = Params.optional_string(params, "animation", "")
	if animation_param is Errors.McpError:
		return animation_param
	var library_param: Variant = params.get("library")
	if library_param != null and not library_param is String:
		return Errors.invalid_params("library must be a library name (\"\" for the default library).")
	var confirm: Variant = Params.optional_bool(params, "confirm", false)
	if confirm is Errors.McpError:
		return confirm
	var track_param: Variant = params.get("track")
	if str(animation_param).is_empty() and library_param == null:
		return Errors.invalid_params("Pass animation (with track to remove one track), or library with confirm: true.")
	if not str(animation_param).is_empty() and library_param != null:
		return Errors.invalid_params("Pass animation or library, not both.")
	if track_param != null and str(animation_param).is_empty():
		return Errors.invalid_params("track needs animation: the animation the track is in.")
	var target: Variant = await _scene(params)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var resolved: Variant = AnimationData.resolve_player(root, str(player_text), true)
	if resolved is Errors.McpError:
		return resolved
	var player: AnimationPlayer = resolved
	var edit: AnimationEdit = AnimationEdit.new(root)
	var out: Dictionary = {"player": SceneAccess.node_path(root, player), "was_autoplay": false, "referenced_by": []}
	var action: String = ""
	if library_param != null:
		var library_name: String = str(library_param)
		if not player.has_animation_library(StringName(library_name)):
			var names: Array = []
			for name: StringName in player.get_animation_library_list():
				names.append(str(name))
			return Errors.not_found("%s has no animation library %s." % [player.name, library_name if not library_name.is_empty() else "\"\""], "Its libraries: %s." % ", ".join(PackedStringArray(names.map(func(v: Variant) -> String: return "\"%s\"" % str(v)))), {"libraries": names})
		var lib: AnimationLibrary = player.get_animation_library(StringName(library_name))
		var animations: Array = []
		for name: StringName in lib.get_animation_list():
			animations.append(AnimationData.full_name(library_name, str(name)))
		if confirm != true:
			return Errors.invalid_params(
				"Removing the library %s removes its %d animations (%s); pass confirm: true." % [library_name if not library_name.is_empty() else "\"\"", animations.size(), ", ".join(PackedStringArray(animations))],
				"", {"animations": animations}
			)
		for full: Variant in animations:
			var references: Array = out["referenced_by"]
			references.append_array(AnimationData.references_to(root, player, str(full)))
			if player.autoplay == str(full):
				out["was_autoplay"] = true
				edit.property(player, "autoplay", "", player.autoplay)
		edit.pair(player, "remove_animation_library", [StringName(library_name)], player, "add_animation_library", [StringName(library_name), lib])
		edit.keep_on_undo(lib)
		var removed_library: Dictionary = {"library": library_name, "animations": animations, "path": null}
		if not AnimationData.saved_file(lib, root).is_empty():
			removed_library["path"] = lib.resource_path
		out["removed"] = removed_library
		action = "Remove Animation Library"
	else:
		var found_variant: Variant = AnimationData.find_animation(player, str(animation_param))
		if found_variant is Errors.McpError:
			return found_variant
		var found: Dictionary = found_variant
		var full: String = found["full"]
		var animation: Animation = found["animation"]
		if track_param != null:
			var mode_error: Errors.McpError = prepare_edit(edit, root, found)
			if mode_error != null:
				return mode_error
			if not (track_param is int or track_param is float) or Params.num(track_param) != floorf(Params.num(track_param)) or Params.whole(track_param) < 0 or Params.whole(track_param) >= animation.get_track_count():
				return Errors.not_found(
					"The animation %s has no track %s; it has %d tracks." % [full, str(track_param), animation.get_track_count()],
					"Read the tracks with get_animation_info.", {"tracks": AnimationData.track_summaries(animation)}
				)
			var track: int = Params.whole(track_param)
			var work: Animation = AnimationData.copy(animation)
			out["removed"] = {"animation": full, "track": AnimationData.track_summary(animation, track)}
			work.remove_track(track)
			edit.animation_content(animation, work)
			action = "Remove Animation Track"
		else:
			var lib: AnimationLibrary = found["lib"]
			var mode_error: Errors.McpError = _library_mode(edit, root, lib, str(found["library"]) if not str(found["library"]).is_empty() else "\"\" (the default library)", full)
			if mode_error != null:
				return mode_error
			out["referenced_by"] = AnimationData.references_to(root, player, full)
			if player.autoplay == full:
				out["was_autoplay"] = true
				if not edit.file.is_empty():
					return Errors.invalid_params(
						"%s is the player's autoplay animation, and the library is saved in its own file %s; one call changes one of them." % [full, edit.file],
						"Clear autoplay first: update_property {\"path\": \"%s\", \"property\": \"autoplay\", \"value\": \"\"}." % SceneAccess.node_path(root, player)
					)
				edit.property(player, "autoplay", "", player.autoplay)
			var short_name: StringName = StringName(str(found["name"]))
			edit.pair(lib, "remove_animation", [short_name], lib, "add_animation", [short_name, animation])
			edit.keep_on_undo(animation)
			out["removed"] = {"animation": full, "tracks": animation.get_track_count(), "length": AnimationData.short(animation.length)}
			action = "Remove Animation %s" % full
	var fields: Variant = edit.commit(action)
	if fields is Errors.McpError:
		return fields
	return _finish(out, fields, info["flags"])
