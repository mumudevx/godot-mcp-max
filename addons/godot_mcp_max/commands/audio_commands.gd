@tool
extends RefCounted
## Audio tools: get_audio_bus_layout, add_audio_bus, set_audio_bus,
## add_audio_bus_effect, add_audio_player, get_audio_info.
##
## The bus layout lives in AudioServer; the editor's Audio panel follows its
## bus_layout_changed signal, and the game loads the layout file named by
## audio/buses/default_bus_layout (res://default_bus_layout.tres by default).
## A bus edit changes AudioServer, takes AudioServer.generate_bus_layout()
## before and after, and records one step in the editor's global history
## whose do and undo apply a layout and save it to the layout file. Effects
## are shared between a generated layout and the server, so an effect is
## replaced by a copy before its settings change and the "before" layout
## keeps the old one. A failed call puts the old layout back.
##
## Players are scene nodes: add_audio_player is one step in the scene's
## history (core/visual_batch.gd). Renaming a bus updates the players of the
## open scenes that used the old name in the same global step.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const NodeRules := preload("res://addons/godot_mcp_max/core/node_rules.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")
const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")
const VisualBatch := preload("res://addons/godot_mcp_max/core/visual_batch.gd")
const LayerNames := preload("res://addons/godot_mcp_max/core/layer_names.gd")
const PhysicsData := preload("res://addons/godot_mcp_max/core/physics_data.gd")
const GameSession := preload("res://addons/godot_mcp_max/core/game_session.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const ResourceCommands := preload("res://addons/godot_mcp_max/commands/resource_commands.gd")

const GAME_CALL_TIMEOUT_MS: int = 15000
const MAX_INSTANCE: int = 63
const MAX_BUSES: int = 64
const MAX_STREAMS: int = 64
const MAX_SCAN_FILES: int = 5000
const LAYOUT_SETTING: String = "audio/buses/default_bus_layout"
const DEFAULT_LAYOUT: String = "res://default_bus_layout.tres"
## Short effect name: class.
const EFFECTS: Dictionary = {
	"reverb": "AudioEffectReverb",
	"delay": "AudioEffectDelay",
	"chorus": "AudioEffectChorus",
	"compressor": "AudioEffectCompressor",
	"limiter": "AudioEffectHardLimiter",
	"eq": "AudioEffectEQ10",
	"eq6": "AudioEffectEQ6",
	"eq10": "AudioEffectEQ10",
	"eq21": "AudioEffectEQ21",
	"low_pass": "AudioEffectLowPassFilter",
	"high_pass": "AudioEffectHighPassFilter",
	"band_pass": "AudioEffectBandPassFilter",
	"notch": "AudioEffectNotchFilter",
	"low_shelf": "AudioEffectLowShelfFilter",
	"high_shelf": "AudioEffectHighShelfFilter",
	"distortion": "AudioEffectDistortion",
	"phaser": "AudioEffectPhaser",
	"pitch_shift": "AudioEffectPitchShift",
	"amplify": "AudioEffectAmplify",
	"panner": "AudioEffectPanner",
	"stereo_enhance": "AudioEffectStereoEnhance",
	"spectrum_analyzer": "AudioEffectSpectrumAnalyzer",
	"capture": "AudioEffectCapture",
	"record": "AudioEffectRecord",
}
## Named starting points: {effect: {preset: {property: value}}}.
const PRESETS: Dictionary = {
	"reverb": {
		"room": {"room_size": 0.3, "damping": 0.6, "spread": 1.0, "wet": 0.2, "dry": 1.0, "predelay_msec": 20.0, "predelay_feedback": 0.2, "hipass": 0.0},
		"hall": {"room_size": 0.8, "damping": 0.35, "spread": 1.0, "wet": 0.35, "dry": 1.0, "predelay_msec": 60.0, "predelay_feedback": 0.3, "hipass": 0.1},
		"cave": {"room_size": 1.0, "damping": 0.1, "spread": 1.0, "wet": 0.5, "dry": 0.9, "predelay_msec": 120.0, "predelay_feedback": 0.6, "hipass": 0.0},
	},
	"delay": {
		"slapback": {"tap1_active": true, "tap1_delay_ms": 90.0, "tap1_level_db": -6.0, "tap2_active": false, "feedback_active": false, "dry": 1.0},
		"echo": {"tap1_active": true, "tap1_delay_ms": 250.0, "tap1_level_db": -6.0, "tap2_active": true, "tap2_delay_ms": 500.0, "tap2_level_db": -12.0, "feedback_active": true, "feedback_delay_ms": 340.0, "feedback_level_db": -9.0, "dry": 1.0},
	},
	"compressor": {
		"gentle": {"threshold": -18.0, "ratio": 2.5, "attack_us": 20000.0, "release_ms": 250.0, "gain": 2.0},
		"strong": {"threshold": -24.0, "ratio": 8.0, "attack_us": 5000.0, "release_ms": 120.0, "gain": 6.0},
	},
	"limiter": {
		"master": {"ceiling_db": -0.3, "pre_gain_db": 0.0, "release": 0.1},
	},
}
const ATTENUATION_MODELS: PackedStringArray = ["inverse", "inverse_square", "logarithmic", "disabled"]

var _log_buffer: LogBuffer = null
var _session: GameSession = null


## Applies a bus layout to AudioServer, sets the bus of players (a renamed
## bus) and saves the layout to the layout file: the do and undo of a bus
## edit. The players are set here rather than as undo properties because the
## step is in the global history and the players are in scene histories (the
## editor refuses to mix them in one action).
class LayoutApplier:
	extends RefCounted

	var last_error: Error = OK

	func apply(layout: AudioBusLayout, path: String, players: Array, buses: Array) -> void:
		EditorUi.quiet_audio_buses()
		AudioServer.set_bus_layout(layout)
		for i: int in players.size():
			var player: Object = players[i]
			if is_instance_valid(player):
				player.set("bus", buses[i])
		last_error = ResourceSaver.save(layout, path)


func _init(log_buffer: LogBuffer, session: GameSession) -> void:
	_log_buffer = log_buffer
	_session = session


func register(router: CommandRouter) -> void:
	router.register("get_audio_bus_layout", get_audio_bus_layout)
	router.register("add_audio_bus", add_audio_bus)
	router.register("set_audio_bus", set_audio_bus)
	router.register("add_audio_bus_effect", add_audio_bus_effect)
	router.register("add_audio_player", add_audio_player)
	router.register("get_audio_info", get_audio_info)


static func layout_file() -> String:
	var value: Variant = ProjectSettings.get_setting(LAYOUT_SETTING, DEFAULT_LAYOUT)
	var text: String = str(value) if value != null else ""
	# The editor may store the setting as a uid:// path once the file exists.
	if text.begins_with("uid://"):
		var id: int = ResourceUID.text_to_id(text)
		text = ResourceUID.get_id_path(id) if ResourceUID.has_id(id) else ""
	return text if not text.is_empty() else DEFAULT_LAYOUT


static func is_player(node: Node) -> bool:
	return node is AudioStreamPlayer or node is AudioStreamPlayer2D or node is AudioStreamPlayer3D


static func is_listener(node: Node) -> bool:
	return node is AudioListener2D or node is AudioListener3D


static func _game_flags(params: Dictionary) -> Variant:
	var instance: Variant = Params.optional_int(params, "instance", 0, 0, MAX_INSTANCE)
	return instance


func _game_call(method: String, params: Dictionary) -> Variant:
	var instance: Variant = _game_flags(params)
	if instance is Errors.McpError:
		return instance
	var forwarded: Dictionary = params.duplicate()
	for key: String in ["game", "instance", "scene"]:
		forwarded.erase(key)
	return await _session.call_game(method, forwarded, GAME_CALL_TIMEOUT_MS, Params.whole(instance))


# --- layout description ----------------------------------------------------------


## The stored settings of an effect: {property: encoded value}.
static func effect_properties(effect: AudioEffect) -> Dictionary:
	var out: Dictionary = {}
	for info: Dictionary in effect.get_property_list():
		var usage: int = info["usage"]
		var name: String = info["name"]
		if (usage & PROPERTY_USAGE_STORAGE) == 0 or name.begins_with("resource_") or name == "script":
			continue
		out[name] = VariantCodec.encode(effect.get(name))
	return out


static func bus_json(index: int) -> Dictionary:
	var effects: Array = []
	for e: int in AudioServer.get_bus_effect_count(index):
		var effect: AudioEffect = AudioServer.get_bus_effect(index, e)
		effects.append({"index": e, "class": effect.get_class(), "enabled": AudioServer.is_bus_effect_enabled(index, e), "properties": effect_properties(effect)})
	return {
		"index": index,
		"name": AudioServer.get_bus_name(index),
		"volume_db": AudioServer.get_bus_volume_db(index),
		"send": str(AudioServer.get_bus_send(index)) if index > 0 else "",
		"mute": AudioServer.is_bus_mute(index),
		"solo": AudioServer.is_bus_solo(index),
		"bypass_effects": AudioServer.is_bus_bypassing_effects(index),
		"effects": effects,
	}


## The buses saved in a scene file for its players: {node path: bus}. A
## player whose bus does not exist reports Master (AudioStreamPlayer falls
## back to it), so a missing bus only shows in the file.
static func saved_buses(root: Node) -> Dictionary:
	var out: Dictionary = {}
	if root == null or root.scene_file_path.is_empty() or not FileAccess.file_exists(root.scene_file_path):
		return out
	var packed: PackedScene = ResourceLoader.load(root.scene_file_path, "PackedScene") as PackedScene
	if packed == null:
		return out
	var state: SceneState = packed.get_state()
	for i: int in state.get_node_count():
		for p: int in state.get_node_property_count(i):
			if state.get_node_property_name(i, p) == &"bus":
				var path: String = str(state.get_node_path(i))
				if path.begins_with("./"):
					path = path.substr(2)
				out[path] = str(state.get_node_property_value(i, p))
	return out


## The bus a player is meant to use: the saved one when the live player
## fell back to Master because its bus is missing.
static func player_bus(node: Node, label: String, saved: Dictionary) -> String:
	var live: String = str(node.get("bus"))
	if live == "Master" and saved.has(label) and AudioServer.get_bus_index(StringName(str(saved[label]))) < 0:
		return str(saved[label])
	return live


## Players of the open scenes: [{"scene", "root", "node", "path", "bus"}].
static func open_players() -> Array:
	var out: Array = []
	for tab: Dictionary in SceneAccess.tabs():
		var root: Node = tab["root"]
		var saved: Dictionary = saved_buses(root)
		var stack: Array[Node] = [root]
		while not stack.is_empty():
			var node: Node = stack.pop_back()
			if is_player(node):
				var label: String = SceneAccess.node_path(root, node)
				out.append({"scene": tab["path"], "root": root, "node": node, "path": label, "bus": player_bus(node, label, saved)})
			for child: Node in node.get_children():
				if child.owner != null:
					stack.append(child)
	return out


## Scene files that are not open and store a player on bus: [paths].
static func scene_files_using(bus: String) -> Array:
	var open: Array = SceneAccess.open_scene_paths()
	var out: Array = []
	var needle_a: String = "bus = &\"%s\"" % bus.c_escape()
	var needle_b: String = "bus = \"%s\"" % bus.c_escape()
	var stack: Array[String] = ["res://"]
	var seen: int = 0
	while not stack.is_empty() and seen < MAX_SCAN_FILES:
		var dir_path: String = stack.pop_back()
		var dir: DirAccess = DirAccess.open(dir_path)
		if dir == null:
			continue
		for sub: String in dir.get_directories():
			if sub.begins_with(".") or (dir_path == "res://" and sub == "addons"):
				continue
			stack.append(dir_path.path_join(sub))
		for file: String in dir.get_files():
			if file.get_extension() != "tscn":
				continue
			seen += 1
			var path: String = dir_path.path_join(file)
			if open.has(path):
				continue
			var text: String = FileAccess.get_file_as_string(path)
			if text.contains(needle_a) or text.contains(needle_b):
				out.append(path)
	return out


## Returns {"layout_file", "layout_file_exists", "buses", "used_by",
## "problems"}.
func get_audio_bus_layout(_params: Dictionary) -> Variant:
	var buses: Array = []
	for i: int in AudioServer.bus_count:
		buses.append(bus_json(i))
	var used_by: Dictionary = {}
	var problems: Array = []
	var edited: Node = SceneAccess.edited_root()
	if edited != null:
		for entry: Dictionary in open_players():
			if entry["root"] != edited:
				continue
			var bus: String = entry["bus"]
			if not used_by.has(bus):
				used_by[bus] = []
			var users: Array = used_by[bus]
			users.append(entry["path"])
			if AudioServer.get_bus_index(bus) < 0:
				problems.append({"path": entry["path"], "problem": "is saved on bus %s, which does not exist: it plays on Master, and saving the scene drops the bus name" % bus})
	problems.append_array(send_problems())
	return {
		"layout_file": layout_file(),
		"layout_file_exists": FileAccess.file_exists(layout_file()),
		"buses": buses,
		"used_by": used_by,
		"problems": problems,
		"scene": SceneAccess.path_or_null(edited),
	}


static func send_problems() -> Array:
	var out: Array = []
	for i: int in range(1, AudioServer.bus_count):
		var send: String = str(AudioServer.get_bus_send(i))
		var target: int = AudioServer.get_bus_index(send)
		if target < 0:
			out.append({"bus": AudioServer.get_bus_name(i), "problem": "sends to %s, which does not exist (the mix goes to Master)" % send})
		elif target >= i:
			out.append({"bus": AudioServer.get_bus_name(i), "problem": "sends to %s, which comes after it; buses can only send to a bus before them, so the mix goes to Master" % send})
	return out


# --- layout edits ----------------------------------------------------------------


## Runs edit (a Callable returning null or an error) on AudioServer and
## records it as one global undo step that saves the layout. Returns the
## edit fields {"layout_file", "saved", "undo_action"} or an error.
static func record_layout(action: String, before: AudioBusLayout, players: Array) -> Variant:
	var after: AudioBusLayout = AudioServer.generate_bus_layout()
	var path: String = layout_file()
	var applier: LayoutApplier = LayoutApplier.new()
	var manager: EditorUndoRedoManager = EditorInterface.get_editor_undo_redo()
	var nodes: Array = []
	var old_buses: Array = []
	var new_buses: Array = []
	for change: Array in players:
		nodes.append(change[0])
		old_buses.append(StringName(str(change[1])))
		new_buses.append(StringName(str(change[2])))
	manager.create_action(action, UndoRedo.MERGE_DISABLE, AudioServer)
	manager.add_do_method(applier, "apply", after, path, nodes, new_buses)
	manager.add_undo_method(applier, "apply", before, path, nodes, old_buses)
	manager.commit_action()
	var edited: Node = SceneAccess.edited_root()
	for node: Variant in nodes:
		var player: Node = node
		if edited != null and (player == edited or edited.is_ancestor_of(player)):
			EditorInterface.mark_scene_as_unsaved()
			break
	if applier.last_error != OK:
		return Errors.internal(
			"The bus layout was changed in the editor but %s could not be saved: %s." % [path, error_string(applier.last_error)],
			"Check that the file is writable; the change is on the undo history.",
			{"layout_file": path, "undo_action": action}
		)
	await EditorFiles.file_written(path)
	return {"layout_file": path, "saved": true, "undo_action": action}


## A bus by name or index. Returns the index or an error.
static func bus_index(raw: Variant, key: String = "bus") -> Variant:
	if raw is int or (raw is float and is_equal_approx(Params.num(raw), roundf(Params.num(raw)))):
		var index: int = Params.whole(raw)
		if index < 0 or index >= AudioServer.bus_count:
			return Errors.not_found("There is no bus %d; the layout has %d (0 to %d)." % [index, AudioServer.bus_count, AudioServer.bus_count - 1], "", {"buses": bus_names()})
		return index
	if raw is String and not str(raw).is_empty():
		var found: int = AudioServer.get_bus_index(StringName(str(raw)))
		if found < 0:
			return Errors.not_found("There is no bus named %s." % str(raw), "Buses: %s. Add one with add_audio_bus." % ", ".join(PackedStringArray(bus_names())), {"buses": bus_names()})
		return found
	return Errors.invalid_params("%s must be a bus name or index." % key)


static func bus_names() -> Array:
	var out: Array = []
	for i: int in AudioServer.bus_count:
		out.append(AudioServer.get_bus_name(i))
	return out


static func _path_or_null(resource: Resource) -> Variant:
	if resource == null:
		return null
	return resource.resource_path


## True only for the boolean true.
static func is_true(value: Variant) -> bool:
	return typeof(value) == TYPE_BOOL and value == true


static func _check_bus_name(name: String) -> Errors.McpError:
	if name.strip_edges().is_empty() or name != name.strip_edges():
		return Errors.invalid_params("A bus name must be non-empty and have no leading or trailing spaces.")
	if name.length() > 64:
		return Errors.invalid_params("A bus name has at most 64 characters.")
	if name.contains("\"") or name.contains("\n"):
		return Errors.invalid_params("A bus name cannot contain quotes or line breaks.")
	return null


## Checks that bus index can send to send_name. Returns null or an error.
static func _check_send(index: int, send_name: String) -> Errors.McpError:
	var target: int = AudioServer.get_bus_index(StringName(send_name))
	if target < 0:
		return Errors.not_found("There is no bus named %s to send to." % send_name, "Buses: %s." % ", ".join(PackedStringArray(bus_names())))
	if target == index:
		return Errors.invalid_params("A bus cannot send to itself.")
	if target > index:
		return Errors.invalid_params(
			"%s comes after %s in the layout; a send to it would make a loop or be ignored (Godot mixes buses from last to first, so a bus can only send to a bus before it)." % [send_name, AudioServer.get_bus_name(index)],
			"Move the bus after %s with set_audio_bus index, or send to an earlier bus." % send_name,
			{"buses": bus_names()}
		)
	return null


## Makes an effect from a short name or class name with preset and
## properties. Returns the AudioEffect or an error.
static func make_effect(spec: Dictionary) -> Variant:
	var raw: Variant = spec.get("effect")
	if not raw is String or str(raw).is_empty():
		return Errors.invalid_params("effect is required: a short name (%s) or an AudioEffect class name." % ", ".join(PackedStringArray(EFFECTS.keys())))
	var effect_name: String = str(raw)
	var class_text: String = effect_name
	if EFFECTS.has(effect_name.to_lower()):
		class_text = str(EFFECTS[effect_name.to_lower()])
		if effect_name.to_lower() == "eq" and spec.get("bands") != null:
			var bands: int = Params.whole(spec["bands"])
			if not bands in [6, 10, 21]:
				return Errors.invalid_params("bands must be 6, 10 or 21.")
			class_text = "AudioEffectEQ%d" % bands
	elif not ClassDB.class_exists(class_text) or not ClassDB.is_parent_class(class_text, "AudioEffect") or not ClassDB.can_instantiate(class_text):
		return Errors.invalid_params(
			"%s is not an audio effect." % effect_name,
			"Effects: %s, or an AudioEffect class name." % ", ".join(PackedStringArray(EFFECTS.keys())),
			{"allowed": EFFECTS.keys()}
		)
	var made: Object = ClassDB.instantiate(class_text)
	var effect: AudioEffect = made as AudioEffect
	var values: Dictionary = {}
	if spec.get("preset") != null:
		var short: String = ""
		for key: Variant in EFFECTS:
			if EFFECTS[key] == class_text and PRESETS.has(key):
				short = str(key)
		var preset_name: Variant = spec["preset"]
		var presets: Dictionary = PRESETS.get(short, {})
		if presets.is_empty():
			return Errors.invalid_params("%s has no presets." % effect_name, "Presets exist for %s." % ", ".join(PackedStringArray(PRESETS.keys())))
		if not preset_name is String or not presets.has(str(preset_name)):
			return Errors.invalid_params("%s presets: %s." % [short, ", ".join(PackedStringArray(presets.keys()))])
		var preset_values: Dictionary = presets[str(preset_name)]
		values = preset_values.duplicate()
	var properties: Variant = spec.get("properties")
	if properties != null and not properties is Dictionary:
		return Errors.invalid_params("properties must be an object of effect settings.")
	if properties is Dictionary:
		var given: Dictionary = properties
		values.merge(given, true)
	var known: Dictionary = effect_properties(effect)
	for key: Variant in values:
		if not known.has(str(key)):
			return Errors.invalid_params(
				"%s has no setting %s." % [class_text, str(key)],
				"Settings of %s: %s." % [class_text, ", ".join(PackedStringArray(known.keys()))],
				{"class": class_text, "properties": known.keys()}
			)
		var planned: Variant = ResourceCommands._plan(effect, "", str(key), values[key], "properties.%s" % str(key))
		if planned is Errors.McpError:
			return planned
		var plan: Dictionary = planned
		ResourceCommands._apply(plan)
	return effect


## Adds the effects of an effects list to bus index. Returns null or an
## error.
static func _add_effects(index: int, list: Variant) -> Errors.McpError:
	if list == null:
		return null
	if not list is Array:
		return Errors.invalid_params("effects must be a list of {effect, preset?, properties?, enabled?}.")
	var entries: Array = list
	for i: int in entries.size():
		var item: Variant = entries[i]
		var spec: Dictionary = {}
		if item is String:
			spec = {"effect": item}
		elif item is Dictionary:
			spec = item
		else:
			return Errors.invalid_params("effects[%d] must be an effect name or {effect, preset?, properties?, enabled?}." % i)
		var made: Variant = make_effect(spec)
		if made is Errors.McpError:
			return made
		var effect: AudioEffect = made
		AudioServer.add_bus_effect(index, effect)
		if spec.get("enabled") == false:
			AudioServer.set_bus_effect_enabled(index, AudioServer.get_bus_effect_count(index) - 1, false)
	return null


## Returns {"bus", "created", "layout_file", "saved", "undo_action"}.
func add_audio_bus(params: Dictionary) -> Variant:
	var name_param: Variant = Params.required_string(params, "name")
	if name_param is Errors.McpError:
		return name_param
	var bus_name: String = str(name_param)
	var bad: Errors.McpError = _check_bus_name(bus_name)
	if bad != null:
		return bad
	if AudioServer.get_bus_index(StringName(bus_name)) >= 0:
		return Errors.already_exists("There is already a bus named %s." % bus_name, "Change it with set_audio_bus, or pick another name.", {"bus": bus_name})
	if AudioServer.bus_count >= MAX_BUSES:
		return Errors.invalid_params("The layout already has %d buses." % AudioServer.bus_count)
	for key: String in ["mute", "solo", "bypass_effects"]:
		var flag: Variant = Params.optional_bool(params, key, false)
		if flag is Errors.McpError:
			return flag
	var index: Variant = Params.optional_int(params, "index", AudioServer.bus_count, 1, AudioServer.bus_count)
	if index is Errors.McpError:
		return index
	var send_param: Variant = Params.optional_string(params, "send", "Master")
	if send_param is Errors.McpError:
		return send_param
	var volume: Variant = params.get("volume_db")
	if volume != null and (not (volume is float or volume is int) or Params.num(volume) < -80.0 or Params.num(volume) > 24.0):
		return Errors.invalid_params("volume_db must be a number from -80 to 24.")
	var at: int = Params.whole(index)
	var send_index: int = AudioServer.get_bus_index(StringName(str(send_param)))
	if send_index < 0:
		return Errors.not_found("There is no bus named %s to send to." % str(send_param), "Buses: %s." % ", ".join(PackedStringArray(bus_names())))
	if send_index >= at:
		return Errors.invalid_params(
			"The new bus would come before %s, which it sends to; a bus can only send to a bus before it." % str(send_param),
			"Leave index out (the end) or pick an index after %d." % send_index
		)
	var before: AudioBusLayout = AudioServer.generate_bus_layout()
	AudioServer.add_bus(at)
	AudioServer.set_bus_name(at, bus_name)
	AudioServer.set_bus_send(at, StringName(str(send_param)))
	if volume != null:
		AudioServer.set_bus_volume_db(at, Params.num(volume))
	AudioServer.set_bus_mute(at, is_true(params.get("mute")))
	AudioServer.set_bus_solo(at, is_true(params.get("solo")))
	AudioServer.set_bus_bypass_effects(at, is_true(params.get("bypass_effects")))
	var err: Errors.McpError = _add_effects(at, params.get("effects"))
	if err != null:
		EditorUi.quiet_audio_buses()
		AudioServer.set_bus_layout(before)
		return err
	var fields: Variant = await record_layout("Add audio bus %s" % bus_name, before, [])
	if fields is Errors.McpError:
		return fields
	var out: Dictionary = {"bus": bus_json(AudioServer.get_bus_index(StringName(bus_name))), "created": true}
	var field_values: Dictionary = fields
	out.merge(field_values)
	return out


## Returns {"bus", "changes", "updated_players", "stale_players",
## "layout_file", "saved", "undo_action"} (bus null after a removal).
func set_audio_bus(params: Dictionary) -> Variant:
	if not params.has("bus"):
		return Errors.invalid_params("bus is required: a bus name or index.")
	var found: Variant = bus_index(params["bus"])
	if found is Errors.McpError:
		return found
	var index: int = found
	var old_name: String = AudioServer.get_bus_name(index)
	for key: String in ["mute", "solo", "bypass_effects", "remove", "confirm"]:
		var flag: Variant = Params.optional_bool(params, key, false)
		if flag is Errors.McpError:
			return flag
	var keys: Array = ["name", "volume_db", "send", "mute", "solo", "bypass_effects", "index", "remove", "remove_effect", "set_effect"]
	var any: bool = false
	for key: Variant in params:
		if str(key) in ["bus", "confirm"]:
			continue
		if not keys.has(str(key)):
			return Errors.invalid_params("%s is not a setting of set_audio_bus." % str(key), "Settings: %s." % ", ".join(PackedStringArray(keys)))
		any = true
	if not any:
		return Errors.invalid_params("Pass at least one change: %s." % ", ".join(PackedStringArray(keys)))
	if index == 0:
		for key: String in ["name", "index", "send"]:
			if params.has(key):
				return Errors.invalid_params("Master cannot be %s." % {"name": "renamed", "index": "moved", "send": "sent anywhere (it is the output)"}[key])
		if params.get("remove") == true:
			return Errors.invalid_params("Master cannot be removed.")
	var remove: bool = params.get("remove") == true
	if remove and params.size() > 3 - (0 if params.has("confirm") else 1):
		var others: Array = []
		for key: Variant in params:
			if not str(key) in ["bus", "remove", "confirm"]:
				others.append(str(key))
		if not others.is_empty():
			return Errors.invalid_params("remove cannot be combined with other changes (%s)." % ", ".join(PackedStringArray(others)))
	var players: Array = []
	for entry: Dictionary in open_players():
		if entry["bus"] == old_name:
			players.append(entry)
	var renaming: bool = params.has("name") and str(params.get("name")) != old_name
	var stale: Array = []
	if remove or renaming:
		stale = scene_files_using(old_name)
	if remove and (not players.is_empty() or not stale.is_empty()) and params.get("confirm") != true:
		var used: Array = []
		for entry: Dictionary in players:
			used.append("%s:%s" % [str(entry["scene"]), str(entry["path"])])
		return Errors.invalid_params(
			"Bus %s is used by %d player(s) in open scenes and %d other scene file(s); they would play on Master." % [old_name, players.size(), stale.size()],
			"Pass confirm: true to remove it anyway.",
			{"players": used, "scene_files": stale}
		)
	var before: AudioBusLayout = AudioServer.generate_bus_layout()
	var changes: Array = []
	var player_changes: Array = []
	var err: Errors.McpError = null
	if remove:
		var dependents: Array = []
		for i: int in AudioServer.bus_count:
			if i != index and str(AudioServer.get_bus_send(i)) == old_name:
				dependents.append(AudioServer.get_bus_name(i))
		EditorUi.quiet_audio_buses()
		AudioServer.remove_bus(index)
		for dependent: Variant in dependents:
			var dep_index: int = AudioServer.get_bus_index(StringName(str(dependent)))
			AudioServer.set_bus_send(dep_index, &"Master")
			changes.append({"property": "%s:send" % str(dependent), "old_value": old_name, "value": "Master"})
		changes.append({"property": "removed", "old_value": old_name, "value": null})
	else:
		err = _apply_bus_changes(index, params, changes)
		if err == null and renaming:
			for entry: Dictionary in players:
				player_changes.append([entry["node"], old_name, str(params["name"])])
	if err != null:
		EditorUi.quiet_audio_buses()
		AudioServer.set_bus_layout(before)
		return err
	var label: String = old_name
	var fields: Variant = await record_layout(("Remove audio bus %s" % label) if remove else ("Set audio bus %s" % label), before, player_changes)
	if fields is Errors.McpError:
		return fields
	var updated: Array = []
	for change: Array in player_changes:
		var node: Node = change[0]
		for entry: Dictionary in players:
			if entry["node"] == node:
				var root_node: Node = entry["root"]
				updated.append({"scene": entry["scene"], "path": entry["path"], "old_bus": old_name, "bus": str(node.get("bus")), "marked_unsaved": root_node == SceneAccess.edited_root()})
	var stale_list: Array = []
	if remove:
		for entry: Dictionary in players:
			stale_list.append({"scene": entry["scene"], "path": entry["path"], "bus": old_name})
	for file: Variant in stale:
		stale_list.append({"scene": str(file), "bus": old_name})
	var new_index: int = -1 if remove else AudioServer.get_bus_index(StringName(str(params.get("name", old_name))))
	var out: Dictionary = {
		"bus": null,
		"changes": changes,
		"updated_players": updated,
		"stale_players": stale_list,
	}
	if new_index >= 0:
		out["bus"] = bus_json(new_index)
	var field_values: Dictionary = fields
	out.merge(field_values)
	return out


## Applies the non-removal changes of set_audio_bus to AudioServer.
static func _apply_bus_changes(start_index: int, params: Dictionary, changes: Array) -> Errors.McpError:
	var index: int = start_index
	if params.has("name"):
		var new_name: Variant = params["name"]
		if not new_name is String:
			return Errors.invalid_params("name must be a string.")
		var bad: Errors.McpError = _check_bus_name(str(new_name))
		if bad != null:
			return bad
		var old_name: String = AudioServer.get_bus_name(index)
		if str(new_name) != old_name:
			if AudioServer.get_bus_index(StringName(str(new_name))) >= 0:
				return Errors.already_exists("There is already a bus named %s." % str(new_name))
			var senders: Array = []
			for i: int in AudioServer.bus_count:
				if str(AudioServer.get_bus_send(i)) == old_name:
					senders.append(i)
			AudioServer.set_bus_name(index, str(new_name))
			for sender: Variant in senders:
				var sender_index: int = Params.whole(sender)
				if str(AudioServer.get_bus_send(sender_index)) != str(new_name):
					AudioServer.set_bus_send(sender_index, StringName(str(new_name)))
			changes.append({"property": "name", "old_value": old_name, "value": str(new_name)})
	if params.has("index"):
		var raw_to: Variant = params["index"]
		if not (raw_to is int or raw_to is float) or Params.whole(raw_to) < 1 or Params.whole(raw_to) >= AudioServer.bus_count:
			return Errors.invalid_params("index must be from 1 to %d (Master stays first)." % (AudioServer.bus_count - 1))
		var to: int = Params.whole(raw_to)
		if to != index:
			var moved_name: String = AudioServer.get_bus_name(index)
			AudioServer.move_bus(index, to if to < index else to + 1)
			var now: int = AudioServer.get_bus_index(StringName(moved_name))
			changes.append({"property": "index", "old_value": index, "value": now})
			index = now
			var problems: Array = send_problems()
			if not problems.is_empty():
				var first: Dictionary = problems[0]
				return Errors.invalid_params("Moving %s there breaks a send: %s %s." % [moved_name, str(first["bus"]), str(first["problem"])], "A bus can only send to a bus before it; move it elsewhere or change the sends first.")
	if params.has("send"):
		var send: Variant = params["send"]
		if not send is String:
			return Errors.invalid_params("send must be a bus name.")
		var err_send: Errors.McpError = _check_send(index, str(send))
		if err_send != null:
			return err_send
		var old_send: String = str(AudioServer.get_bus_send(index))
		AudioServer.set_bus_send(index, StringName(str(send)))
		changes.append({"property": "send", "old_value": old_send, "value": str(send)})
	if params.has("volume_db"):
		var volume: Variant = params["volume_db"]
		if not (volume is float or volume is int) or Params.num(volume) < -80.0 or Params.num(volume) > 24.0:
			return Errors.invalid_params("volume_db must be a number from -80 to 24.")
		changes.append({"property": "volume_db", "old_value": AudioServer.get_bus_volume_db(index), "value": Params.num(volume)})
		AudioServer.set_bus_volume_db(index, Params.num(volume))
	for key: String in ["mute", "solo", "bypass_effects"]:
		if params.has(key):
			var old_flag: bool = false
			match key:
				"mute":
					old_flag = AudioServer.is_bus_mute(index)
					AudioServer.set_bus_mute(index, is_true(params[key]))
				"solo":
					old_flag = AudioServer.is_bus_solo(index)
					AudioServer.set_bus_solo(index, is_true(params[key]))
				"bypass_effects":
					old_flag = AudioServer.is_bus_bypassing_effects(index)
					AudioServer.set_bus_bypass_effects(index, is_true(params[key]))
			changes.append({"property": key, "old_value": old_flag, "value": params[key] == true})
	if params.has("set_effect"):
		var err_set: Errors.McpError = _set_effect(index, params["set_effect"], changes)
		if err_set != null:
			return err_set
	if params.has("remove_effect"):
		var raw_effect: Variant = params["remove_effect"]
		var count: int = AudioServer.get_bus_effect_count(index)
		if not (raw_effect is int or raw_effect is float) or Params.whole(raw_effect) < 0 or Params.whole(raw_effect) >= count:
			return Errors.invalid_params("remove_effect must be an effect index of the bus (0 to %d)." % (count - 1) if count > 0 else "The bus has no effects to remove.")
		var effect_index: int = Params.whole(raw_effect)
		changes.append({"property": "effects[%d]" % effect_index, "old_value": AudioServer.get_bus_effect(index, effect_index).get_class(), "value": null})
		AudioServer.remove_bus_effect(index, effect_index)
	return null


static func _set_effect(index: int, raw: Variant, changes: Array) -> Errors.McpError:
	if not raw is Dictionary:
		return Errors.invalid_params("set_effect must be {index, enabled?, properties?}.")
	var spec: Dictionary = raw
	for key: Variant in spec:
		if not str(key) in ["index", "enabled", "properties"]:
			return Errors.invalid_params("set_effect takes index, enabled and properties; %s is not one of them." % str(key))
	var count: int = AudioServer.get_bus_effect_count(index)
	var raw_index: Variant = spec.get("index")
	if not (raw_index is int or raw_index is float) or Params.whole(raw_index) < 0 or Params.whole(raw_index) >= count:
		return Errors.invalid_params(("set_effect.index must be an effect index of the bus (0 to %d)." % (count - 1)) if count > 0 else "The bus has no effects.")
	var effect_index: int = Params.whole(raw_index)
	if spec.has("enabled"):
		if not spec["enabled"] is bool:
			return Errors.invalid_params("set_effect.enabled must be true or false.")
		changes.append({"property": "effects[%d].enabled" % effect_index, "old_value": AudioServer.is_bus_effect_enabled(index, effect_index), "value": spec["enabled"]})
		AudioServer.set_bus_effect_enabled(index, effect_index, is_true(spec["enabled"]))
	if spec.get("properties") != null:
		if not spec["properties"] is Dictionary:
			return Errors.invalid_params("set_effect.properties must be an object of effect settings.")
		var values: Dictionary = spec["properties"]
		# A copy, so the layout taken before the call keeps the old settings.
		var old_effect: AudioEffect = AudioServer.get_bus_effect(index, effect_index)
		var effect: AudioEffect = old_effect.duplicate() as AudioEffect
		var known: Dictionary = effect_properties(effect)
		for key: Variant in values:
			if not known.has(str(key)):
				return Errors.invalid_params(
					"%s has no setting %s." % [effect.get_class(), str(key)],
					"Settings of %s: %s." % [effect.get_class(), ", ".join(PackedStringArray(known.keys()))],
					{"class": effect.get_class(), "properties": known.keys()}
				)
			var planned: Variant = ResourceCommands._plan(effect, "", str(key), values[key], "set_effect.properties.%s" % str(key))
			if planned is Errors.McpError:
				return planned
			var effect_plan: Dictionary = planned
			ResourceCommands._apply(effect_plan)
			changes.append({"property": "effects[%d].%s" % [effect_index, str(key)], "old_value": known[str(key)], "value": VariantCodec.encode(effect.get(str(key)))})
		var enabled: bool = AudioServer.is_bus_effect_enabled(index, effect_index)
		AudioServer.remove_bus_effect(index, effect_index)
		AudioServer.add_bus_effect(index, effect, effect_index)
		AudioServer.set_bus_effect_enabled(index, effect_index, enabled)
	return null


## Returns {"bus", "effect", "layout_file", "saved", "undo_action"}.
func add_audio_bus_effect(params: Dictionary) -> Variant:
	if not params.has("bus"):
		return Errors.invalid_params("bus is required: a bus name or index.")
	var found: Variant = bus_index(params["bus"])
	if found is Errors.McpError:
		return found
	var index: int = found
	var enabled: Variant = Params.optional_bool(params, "enabled", true)
	if enabled is Errors.McpError:
		return enabled
	var count: int = AudioServer.get_bus_effect_count(index)
	var at: Variant = Params.optional_int(params, "index", count, 0, count)
	if at is Errors.McpError:
		return at
	var made: Variant = make_effect(params)
	if made is Errors.McpError:
		return made
	var effect: AudioEffect = made
	var before: AudioBusLayout = AudioServer.generate_bus_layout()
	var position: int = Params.whole(at)
	AudioServer.add_bus_effect(index, effect, position)
	AudioServer.set_bus_effect_enabled(index, position, is_true(enabled))
	var fields: Variant = await record_layout("Add %s to audio bus %s" % [effect.get_class(), AudioServer.get_bus_name(index)], before, [])
	if fields is Errors.McpError:
		return fields
	var out: Dictionary = {
		"bus": AudioServer.get_bus_name(index),
		"effect": {"index": position, "class": effect.get_class(), "enabled": AudioServer.is_bus_effect_enabled(index, position), "properties": effect_properties(AudioServer.get_bus_effect(index, position))},
	}
	var field_values: Dictionary = fields
	out.merge(field_values)
	return out


# --- players ---------------------------------------------------------------------


## {"path"?, "class", "length", "loops"} of a stream.
static func stream_json(stream: AudioStream) -> Variant:
	if stream == null:
		return null
	var out: Dictionary = {"class": stream.get_class(), "length": stream.get_length(), "loops": stream_loops(stream)}
	if not stream.resource_path.is_empty() and not stream.resource_path.contains("::"):
		out["path"] = stream.resource_path
	if stream is AudioStreamRandomizer:
		var randomizer: AudioStreamRandomizer = stream
		var parts: Array = []
		for i: int in randomizer.streams_count:
			var part: AudioStream = randomizer.get_stream(i)
			parts.append(_path_or_null(part))
		out["streams"] = parts
		out["random_pitch"] = randomizer.random_pitch
		out["random_volume_offset_db"] = randomizer.random_volume_offset_db
	elif stream is AudioStreamPlaylist:
		var playlist: AudioStreamPlaylist = stream
		var items: Array = []
		for i: int in playlist.stream_count:
			var item: AudioStream = playlist.get_list_stream(i)
			items.append(_path_or_null(item))
		out["streams"] = items
		out["shuffle"] = playlist.shuffle
	return out


static func stream_loops(stream: AudioStream) -> Variant:
	if stream is AudioStreamWAV:
		return (stream as AudioStreamWAV).loop_mode != AudioStreamWAV.LOOP_DISABLED
	if stream is AudioStreamOggVorbis:
		return (stream as AudioStreamOggVorbis).loop
	if stream is AudioStreamMP3:
		return (stream as AudioStreamMP3).loop
	if stream is AudioStreamPlaylist:
		return (stream as AudioStreamPlaylist).loop
	return null


## Loads an audio stream file. Returns the AudioStream or an error.
static func load_stream(raw: Variant, key: String) -> Variant:
	if not raw is String or str(raw).is_empty():
		return Errors.invalid_params("%s must be a res:// path of an audio file." % key)
	var normalized: Variant = Paths.normalize(str(raw))
	if normalized is Errors.McpError:
		return normalized
	var path: String = normalized
	if not FileAccess.file_exists(path) and not ResourceLoader.exists(path):
		return Errors.not_found("%s does not exist." % path, "Check the path; a file copied in just now needs wait_for_import first.", {"path": path})
	if not ResourceLoader.exists(path, "AudioStream"):
		if FileAccess.file_exists(path) and not FileAccess.file_exists(path + ".import") and path.get_extension().to_lower() in ["wav", "ogg", "mp3"]:
			return Errors.invalid_params("%s has not been imported yet." % path, "Call wait_for_import, then try again.", {"path": path})
		return Errors.invalid_params("%s is not an imported audio stream." % path, "Pass a .wav, .ogg or .mp3 file the editor has imported (call wait_for_import after copying files in), or a saved AudioStream resource.", {"path": path})
	var loaded: Resource = ResourceLoader.load(path)
	if not loaded is AudioStream:
		return Errors.invalid_params("%s is a %s, not an audio stream." % [path, loaded.get_class() if loaded != null else "file that does not load"], "Call wait_for_import if it was copied in just now.", {"path": path})
	return loaded


## The stream of an add_audio_player stream input. Returns the AudioStream
## or an error.
static func build_stream(raw: Variant) -> Variant:
	if raw is String:
		return load_stream(raw, "stream")
	if not raw is Dictionary:
		return Errors.invalid_params("stream must be a path, {\"randomizer\": [paths], \"pitch_variation\"?, \"volume_variation\"?} or {\"playlist\": [paths], \"loop\"?, \"shuffle\"?}.")
	var spec: Dictionary = raw
	if spec.has("randomizer") == spec.has("playlist"):
		return Errors.invalid_params("stream takes either randomizer or playlist.")
	var key: String = "randomizer" if spec.has("randomizer") else "playlist"
	var allowed: Array = ["randomizer", "pitch_variation", "volume_variation"] if key == "randomizer" else ["playlist", "loop", "shuffle", "fade_time"]
	for item: Variant in spec:
		if not allowed.has(str(item)):
			return Errors.invalid_params("A %s stream takes %s; %s is not one of them." % [key, ", ".join(PackedStringArray(allowed)), str(item)])
	var list_raw: Variant = spec[key]
	var list: Array = list_raw if list_raw is Array else []
	if list.is_empty() or list.size() > MAX_STREAMS:
		return Errors.invalid_params("stream.%s must be a list of 1 to %d audio paths." % [key, MAX_STREAMS])
	var streams: Array[AudioStream] = []
	for i: int in list.size():
		var loaded: Variant = load_stream(list[i], "stream.%s[%d]" % [key, i])
		if loaded is Errors.McpError:
			return loaded
		var part: AudioStream = loaded
		streams.append(part)
	if key == "randomizer":
		var randomizer: AudioStreamRandomizer = AudioStreamRandomizer.new()
		for part: AudioStream in streams:
			randomizer.add_stream(-1, part, 1.0)
		if spec.get("pitch_variation") != null:
			var pitch: Variant = spec["pitch_variation"]
			if not (pitch is float or pitch is int) or Params.num(pitch) < 0.0 or Params.num(pitch) > 1.0:
				return Errors.invalid_params("pitch_variation must be from 0 to 1 (0.1 plays each sound up to 10% higher or lower).")
			randomizer.random_pitch = 1.0 + Params.num(pitch)
		if spec.get("volume_variation") != null:
			var volume: Variant = spec["volume_variation"]
			if not (volume is float or volume is int) or Params.num(volume) < 0.0 or Params.num(volume) > 40.0:
				return Errors.invalid_params("volume_variation must be a number of dB from 0 to 40.")
			randomizer.random_volume_offset_db = Params.num(volume)
		return randomizer
	var playlist: AudioStreamPlaylist = AudioStreamPlaylist.new()
	playlist.stream_count = streams.size()
	for i: int in streams.size():
		playlist.set_list_stream(i, streams[i])
	for flag: String in ["loop", "shuffle"]:
		if spec.has(flag):
			if not spec[flag] is bool:
				return Errors.invalid_params("stream.%s must be true or false." % flag)
			playlist.set(flag, spec[flag] == true)
	if spec.get("fade_time") != null:
		var fade: Variant = spec["fade_time"]
		if not (fade is float or fade is int) or Params.num(fade) < 0.0:
			return Errors.invalid_params("stream.fade_time must be a number of seconds of 0 or more.")
		playlist.fade_time = Params.num(fade)
	return playlist


## Returns {"path", "class", "created", "stream", "bus", "changes",
## "warnings"} plus the edit fields.
func add_audio_player(params: Dictionary) -> Variant:
	var parent_param: Variant = Params.required_string(params, "parent")
	if parent_param is Errors.McpError:
		return parent_param
	var kind: Variant = Params.optional_enum(params, "kind", "auto", PackedStringArray(["auto", "plain", "2d", "3d"]))
	if kind is Errors.McpError:
		return kind
	var name_param: Variant = Params.optional_string(params, "name", "")
	if name_param is Errors.McpError:
		return name_param
	for key: String in ["autoplay", "loop"]:
		var flag: Variant = Params.optional_bool(params, key, false)
		if flag is Errors.McpError:
			return flag
	if params.get("properties") != null and not params["properties"] is Dictionary:
		return Errors.invalid_params("properties must be an object of property names and values.")
	if params.get("name") != null:
		var bad_name: Errors.McpError = NodeRules.check_node_name(str(name_param))
		if bad_name != null:
			return bad_name
	var bus_param: Variant = Params.optional_string(params, "bus", "Master")
	if bus_param is Errors.McpError:
		return bus_param
	if AudioServer.get_bus_index(StringName(str(bus_param))) < 0:
		return Errors.not_found("There is no bus named %s." % str(bus_param), "Buses: %s. Add one with add_audio_bus." % ", ".join(PackedStringArray(bus_names())), {"buses": bus_names()})
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var parent_resolved: Variant = SceneAccess.resolve(root, str(parent_param), "parent")
	if parent_resolved is Errors.McpError:
		return parent_resolved
	var parent: Node = parent_resolved
	var dimension: int = PhysicsData.dimension_of(parent)
	var chosen: String = str(kind)
	if chosen == "auto":
		chosen = "2d" if dimension == 2 else ("3d" if dimension == 3 else "plain")
	var class_text: String = {"plain": "AudioStreamPlayer", "2d": "AudioStreamPlayer2D", "3d": "AudioStreamPlayer3D"}[chosen]
	var positional: Array = ["max_distance", "attenuation", "panning_strength", "area_mask", "unit_size", "max_db"]
	for key: String in positional:
		if params.get(key) != null:
			if chosen == "plain":
				return Errors.invalid_params("%s is a positional setting; an AudioStreamPlayer is not positional." % key, "Pass kind 2d or 3d (or a 2D/3D parent) for a positional player.")
			if chosen == "2d" and key in ["unit_size", "max_db"]:
				return Errors.invalid_params("%s is an AudioStreamPlayer3D setting." % key)
	var node_name: String = str(name_param)
	if node_name.is_empty():
		node_name = VisualBatch.unique_name(parent, class_text)
	elif parent.get_node_or_null(NodePath(node_name)) != null:
		return Errors.already_exists("%s already has a child named %s." % [SceneAccess.node_path(root, parent), node_name], "Pick another name.")
	var stream: AudioStream = null
	if params.get("stream") != null:
		var built: Variant = build_stream(params["stream"])
		if built is Errors.McpError:
			return built
		stream = built
	var warnings: Array = []
	if params.get("loop") != null:
		var wanted: bool = params["loop"] == true
		if stream == null:
			return Errors.invalid_params("loop needs a stream: looping is a setting of the stream, not of the player.")
		var loops: Variant = stream_loops(stream)
		if stream is AudioStreamPlaylist:
			(stream as AudioStreamPlaylist).loop = wanted
		elif loops == null:
			return Errors.invalid_params("A %s has no loop setting." % stream.get_class(), "Looping belongs to the sounds inside it (their import settings).")
		elif loops != wanted:
			var file: String = stream.resource_path
			var setting: String = "edit/loop_mode (0 detect from file, 1 disabled, 2 forward)" if stream is AudioStreamWAV else "loop"
			return Errors.invalid_params(
				"Looping of %s is an import setting of the file, not a player setting; it is %s now." % [file, "on" if loops == true else "off"],
				"Set %s in %s.import (the Import dock, or the file) and reimport, then call again; or wrap the sound in a playlist stream with loop." % [setting, file],
				{"stream": file, "loops": loops}
			)
	var player: Node = ClassDB.instantiate(class_text)
	player.name = node_name
	var batch: VisualBatch = VisualBatch.new(root)
	if stream != null:
		player.set("stream", stream)
	player.set("bus", StringName(str(bus_param)))
	var simple: Dictionary = {"volume_db": "volume_db", "pitch_scale": "pitch_scale", "autoplay": "autoplay", "max_polyphony": "max_polyphony", "max_distance": "max_distance", "panning_strength": "panning_strength", "unit_size": "unit_size", "max_db": "max_db"}
	for key: Variant in simple:
		if params.get(key) != null:
			var err: Errors.McpError = batch.set_new(player, str(simple[key]), params[key], str(simple[key]), str(key))
			if err != null:
				player.free()
				return err
	if params.get("attenuation") != null:
		var attenuation: Variant = params["attenuation"]
		if chosen == "2d":
			var err_2d: Errors.McpError = batch.set_new(player, "attenuation", attenuation, "attenuation")
			if err_2d != null:
				player.free()
				return err_2d
		else:
			if not attenuation is String or not ATTENUATION_MODELS.has(str(attenuation)):
				player.free()
				return Errors.invalid_params("attenuation of a 3D player is a model: %s." % ", ".join(ATTENUATION_MODELS))
			player.set("attenuation_model", ATTENUATION_MODELS.find(str(attenuation)))
	if params.get("area_mask") != null:
		var bits: Variant = LayerNames.apply(params["area_mask"], Params.whole(player.get("area_mask")), "2d_physics" if chosen == "2d" else "3d_physics", "area_mask")
		if bits is Errors.McpError:
			player.free()
			return bits
		player.set("area_mask", bits)
	if params.get("properties") is Dictionary:
		var values: Dictionary = params["properties"]
		for key: Variant in values:
			var err_property: Errors.McpError = batch.set_new(player, str(key), values[key], str(key), "properties.%s" % str(key))
			if err_property != null:
				player.free()
				return err_property
	if params.get("autoplay") == true and stream == null:
		warnings.append("autoplay is on but the player has no stream.")
	if chosen != "plain" and dimension != 0 and ("2d" if dimension == 2 else "3d") != chosen:
		warnings.append("A %s player under the %dD node %s does not follow its position." % [chosen, dimension, str(parent.name)])
	batch.add_node(parent, player)
	var fields: Variant = batch.commit("Add %s" % node_name)
	if fields is Errors.McpError:
		return fields
	var out: Dictionary = {
		"path": SceneAccess.node_path(root, player),
		"class": class_text,
		"created": true,
		"stream": stream_json(stream),
		"bus": str(player.get("bus")),
		"warnings": warnings,
	}
	return _finish(out, fields, info["flags"])


static func _finish(result: Dictionary, fields: Variant, flags: Variant) -> Dictionary:
	if fields is Dictionary:
		var field_values: Dictionary = fields
		result.merge(field_values)
	if flags is Dictionary:
		var flag_fields: Dictionary = flags
		result.merge(flag_fields)
	return result


## Returns {"players", "listeners", "problems", "scene"} (editor) or the
## game's audio state with game: true.
func get_audio_info(params: Dictionary) -> Variant:
	var game: Variant = Params.optional_bool(params, "game", false)
	if game is Errors.McpError:
		return game
	var path_param: Variant = Params.optional_string(params, "path", "")
	if path_param is Errors.McpError:
		return path_param
	if game == true:
		var forwarded: Dictionary = {"instance": params.get("instance")}
		if not str(path_param).is_empty():
			forwarded["path"] = path_param
		return await _game_call("get_audio_state", forwarded)
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var start: Node = root
	if not str(path_param).is_empty():
		var resolved: Variant = SceneAccess.resolve(root, str(path_param), "path")
		if resolved is Errors.McpError:
			return resolved
		start = resolved
	var players: Array = []
	var listeners: Array = []
	var problems: Array = []
	var saved: Dictionary = saved_buses(root)
	var stack: Array[Node] = [start]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		var children: Array[Node] = node.get_children()
		children.reverse()
		for child: Node in children:
			if child.owner != null or child == root:
				stack.append(child)
		var label: String = SceneAccess.node_path(root, node)
		if is_player(node):
			var bus: String = player_bus(node, label, saved)
			var stream_value: Variant = node.get("stream")
			var stream: AudioStream = stream_value if stream_value is AudioStream else null
			var entry: Dictionary = {
				"path": label, "class": node.get_class(), "stream": stream_json(stream), "bus": bus,
				"bus_exists": AudioServer.get_bus_index(StringName(bus)) >= 0,
				"volume_db": node.get("volume_db"), "pitch_scale": node.get("pitch_scale"), "autoplay": node.get("autoplay"),
				"max_polyphony": node.get("max_polyphony"),
			}
			if node is AudioStreamPlayer2D:
				entry["positional"] = {"max_distance": node.get("max_distance"), "attenuation": node.get("attenuation"), "panning_strength": node.get("panning_strength"), "area_mask": LayerNames.numbers(Params.whole(node.get("area_mask")))}
			elif node is AudioStreamPlayer3D:
				entry["positional"] = {"max_distance": node.get("max_distance"), "attenuation": ATTENUATION_MODELS[Params.whole(node.get("attenuation_model"))], "unit_size": node.get("unit_size"), "max_db": node.get("max_db"), "panning_strength": node.get("panning_strength"), "area_mask": LayerNames.numbers(Params.whole(node.get("area_mask")))}
			players.append(entry)
			if entry["bus_exists"] == false:
				problems.append({"path": label, "problem": "is saved on bus %s, which does not exist: it plays on Master, and saving the scene drops the bus name" % bus})
			if stream == null:
				problems.append({"path": label, "problem": "has no stream"})
		elif is_listener(node):
			listeners.append({"path": label, "class": node.get_class(), "current": node.call("is_current")})
	var out: Dictionary = {"scene": SceneAccess.path_or_null(root), "players": players, "listeners": listeners, "problems": problems}
	return _finish(out, {}, info["flags"])
