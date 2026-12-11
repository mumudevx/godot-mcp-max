@tool
extends RefCounted
## Input tools: the editor half of input simulation (runtime/game_input.gd
## does the work inside the game) and the input map tools
## get_input_actions and set_input_action.
##
## The input map lives in the input/* project settings: {"deadzone",
## "events": [InputEvent]} per action. The engine's built-in ui_* actions
## exist as settings with an engine default (ProjectSettings
## .property_get_revert); a project overrides one by storing it in
## project.godot. Feature-tag variants (input/ui_*.macos) are not listed.
## The editor process's own InputMap holds editor actions, not the
## project's, and is never touched. A running game loaded its InputMap when
## it started and does not see later edits of project.godot, so
## set_input_action also sends the change to every running game.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const GameSession := preload("res://addons/godot_mcp_max/core/game_session.gd")
const InputEvents := preload("res://addons/godot_mcp_max/core/input_events.gd")
const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")
const ProjectCommands := preload("res://addons/godot_mcp_max/commands/project_commands.gd")
const DataFiles := preload("res://addons/godot_mcp_max/core/data_files.gd")

const MAX_INSTANCE: int = 63
const CALL_TIMEOUT_MS: int = 10000
const MARGIN_MS: int = 5000
const MAX_SEQUENCE_MS: int = 900000
const INPUT_PREFIX: String = "input/"
const DEFAULT_DEADZONE: float = 0.2
const MAX_EVENTS: int = 64
## Input recordings kept by stop_recording when no save_path is given and
## the recording is too large to return inline (the newest KEEP_RECORDINGS).
const INPUT_RECORDING_DIR: String = "res://.godot/mcp_max/input_recordings"
const KEEP_RECORDINGS: int = 20
## Recordings with at most this many events are returned inline.
const INLINE_EVENTS: int = 2000
const MAX_REPLAY_MS: int = 3600000
## Characters the Input Map tab refuses in action names.
const FORBIDDEN_NAME_CHARS: PackedStringArray = ["/", ":", "=", "\\", "\""]

var _session: GameSession = null


func _init(session: GameSession) -> void:
	_session = session


func register(router: CommandRouter) -> void:
	router.register("simulate_key", simulate_key)
	router.register("simulate_mouse_click", simulate_mouse_click)
	router.register("simulate_mouse_move", simulate_mouse_move)
	router.register("simulate_action", simulate_action)
	router.register("simulate_sequence", simulate_sequence)
	router.register("start_recording", start_recording)
	router.register("stop_recording", stop_recording)
	router.register("replay_recording", replay_recording)
	router.register("get_input_actions", get_input_actions)
	router.register("set_input_action", set_input_action)


static func _instance(params: Dictionary) -> Variant:
	return Params.optional_int(params, "instance", 0, 0, MAX_INSTANCE)


static func _without_instance(params: Dictionary) -> Dictionary:
	var out: Dictionary = params.duplicate()
	out.erase("instance")
	return out


func _call(method: String, params: Dictionary, timeout_ms: int, keep_partial: bool = false) -> Variant:
	var instance: Variant = _instance(params)
	if instance is Errors.McpError:
		return instance
	return await _session.call_game(method, _without_instance(params), timeout_ms, Params.whole(instance), Callable(), keep_partial)


## Timeout of a single input call: its hold time plus a margin (frames
## counted at 15 fps).
static func _hold_timeout(params: Dictionary) -> int:
	var duration: int = 0
	var frames: int = 0
	if params.get("duration_ms") is int or params.get("duration_ms") is float:
		duration = int(Params.num(params["duration_ms"]))
	if params.get("frames") is int or params.get("frames") is float:
		frames = int(Params.num(params["frames"]))
	var double: int = 2 if params.get("double") == true else 1
	return CALL_TIMEOUT_MS + clampi(duration, 0, 600000) * double + clampi(frames, 0, 36000) * 67 * double


func simulate_key(params: Dictionary) -> Variant:
	return await _call("simulate_key", params, _hold_timeout(params))


func simulate_mouse_click(params: Dictionary) -> Variant:
	return await _call("simulate_mouse_click", params, _hold_timeout(params))


func simulate_mouse_move(params: Dictionary) -> Variant:
	var timeout: int = _hold_timeout(params)
	if params.get("steps") is int or params.get("steps") is float:
		timeout += clampi(int(Params.num(params["steps"])), 0, 100000) * 67
	return await _call("simulate_mouse_move", params, timeout)


func simulate_action(params: Dictionary) -> Variant:
	return await _call("simulate_action", params, _hold_timeout(params))


## Upper bound of a sequence's run time, from its steps (the game checks the
## steps themselves).
static func _sequence_timeout(params: Dictionary) -> int:
	var total: int = CALL_TIMEOUT_MS
	var steps: Variant = params.get("steps")
	if not steps is Array:
		return total
	var list: Array = steps
	for raw: Variant in list:
		if not raw is Dictionary:
			continue
		var step: Dictionary = raw
		total += 300 + _hold_timeout(step) - CALL_TIMEOUT_MS
		if step.get("wait_ms") is int or step.get("wait_ms") is float:
			total += int(Params.num(step["wait_ms"]))
		if step.get("wait_frames") is int or step.get("wait_frames") is float:
			total += int(Params.num(step["wait_frames"])) * 67
		for kind: String in ["click", "move"]:
			if step.get(kind) is Dictionary:
				var fields: Dictionary = step[kind]
				total += _hold_timeout(fields) - CALL_TIMEOUT_MS
				if fields.get("steps") is int or fields.get("steps") is float:
					total += int(Params.num(fields["steps"])) * 67
		if step.get("wait_for") is Dictionary:
			var spec: Dictionary = step["wait_for"]
			total += int(Params.num(spec.get("timeout_ms", 5000)))
		if step.get("screenshot") == true:
			total += 5000
	return mini(total, MAX_SEQUENCE_MS)


## Returns {"steps", "completed", "held", "released_at_end", "duration_ms",
## "frames", "screenshots", "ended_by"?}.
func simulate_sequence(params: Dictionary) -> Variant:
	var result: Variant = await _call("simulate_sequence", params, _sequence_timeout(params), true)
	var partial: Dictionary = result if result is Dictionary else {}
	if partial.get("$partial") == true:
		var body: Dictionary = partial["body"]
		var err: Errors.McpError = partial["error"]
		return {
			"steps": body.get("steps", []),
			"completed": false,
			"ended_by": partial["ended_by"],
			"error": err.to_dict(),
			"held": [],
			"screenshots": [],
		}
	return result


# --- input recording ---------------------------------------------------------------


## Returns {"recording": true, "started_frame", "started_tick", "started_ms",
## "include", "sources", "max_events", "max_duration_ms", "restarted"?}.
func start_recording(params: Dictionary) -> Variant:
	return await _call("start_recording", params, CALL_TIMEOUT_MS)


## Returns {"events", "duration_ms", "frames", "physics_ticks", "ended_by",
## "path"?, "recording"? (inline when small), "inline": bool}.
func stop_recording(params: Dictionary) -> Variant:
	var save_path: Variant = DataFiles.save_path_param(params, "save_path", PackedStringArray(["json"]))
	if save_path is Errors.McpError:
		return save_path
	var discard: Variant = Params.optional_bool(params, "discard", false)
	if discard is Errors.McpError:
		return discard
	if discard == true and not str(save_path).is_empty():
		return Errors.invalid_params("Pass save_path or discard, not both.")
	var game_params: Dictionary = {"discard": discard, "instance": params.get("instance")}
	var result: Variant = await _call("stop_recording", game_params, CALL_TIMEOUT_MS)
	if result is Errors.McpError or discard == true:
		return result
	var out: Dictionary = result
	var recording: Dictionary = out.get("recording", {})
	var path: String = str(save_path)
	var inline: bool = Params.whole(out.get("events", 0)) <= INLINE_EVENTS
	if path.is_empty() and not inline:
		path = "%s/%s_%d.json" % [INPUT_RECORDING_DIR, Time.get_datetime_string_from_system(true).replace(":", "-"), Time.get_ticks_usec()]
	if not path.is_empty():
		var written: Errors.McpError = await DataFiles.write_text(path, JSON.stringify(recording, "\t", false))
		if written != null:
			return written
		out["path"] = path
		if _is_kept(path):
			DataFiles.prune_files(INPUT_RECORDING_DIR, KEEP_RECORDINGS)
	if not inline:
		out.erase("recording")
	out["inline"] = inline
	return out


static func _is_kept(path: String) -> bool:
	return path.begins_with(INPUT_RECORDING_DIR + "/")


## Returns {"events_replayed", "duration_ms", "frames", "physics_ticks",
## "completed", "timing", "speed", "checkpoints", "released", "held"}, or
## {"replaying": true, ...} with wait: false. A replay that ends early
## (game exited or paused, timeout) returns what was replayed so far, with
## ended_by and error.
func replay_recording(params: Dictionary) -> Variant:
	var game_params: Dictionary = params.duplicate()
	var has_path: bool = params.get("path") != null
	var has_recording: bool = params.get("recording") != null
	if has_path == has_recording:
		return Errors.invalid_params("Pass path (a recording file) or recording (the recording object), one of them.")
	var source: String = "inline"
	if has_path:
		if not params["path"] is String:
			return Errors.invalid_params("path must be a res:// or user:// .json file.")
		var checked: Variant = DataFiles.read_path(str(params["path"]), "path")
		if checked is Errors.McpError:
			return checked
		var text: Variant = DataFiles.read_text(str(checked))
		if text is Errors.McpError:
			return text
		# JSON.parse() reports a syntax error without logging it.
		var json: JSON = JSON.new()
		if json.parse(str(text)) != OK:
			return Errors.invalid_params("%s is not valid JSON: %s (line %d)." % [str(checked), json.get_error_message(), json.get_error_line()])
		var parsed: Variant = json.data
		if not parsed is Dictionary:
			return Errors.invalid_params("%s is not a recording: it does not hold a JSON object." % str(checked))
		game_params.erase("path")
		game_params["recording"] = parsed
		source = str(checked)
	var doc: Variant = game_params["recording"]
	var duration: int = 0
	if doc is Dictionary:
		var recording: Dictionary = doc
		duration = Params.whole(recording.get("duration_ms", 0)) if (recording.get("duration_ms") is int or recording.get("duration_ms") is float) else 0
	var speed: float = 1.0
	if params.get("speed") is int or params.get("speed") is float:
		speed = clampf(Params.num(params["speed"]), 0.1, 10.0)
	var timeout: int = CALL_TIMEOUT_MS
	if params.get("wait") != false:
		timeout = mini(CALL_TIMEOUT_MS + MARGIN_MS + int(duration / speed * 1.5), MAX_REPLAY_MS)
	var result: Variant = await _call("replay_recording", game_params, timeout, true)
	var partial: Dictionary = result if result is Dictionary else {}
	if partial.get("$partial") == true:
		var body: Dictionary = partial["body"]
		var err: Errors.McpError = partial["error"]
		return {
			"events_replayed": body.get("events_replayed", 0),
			"checkpoints": body.get("checkpoints", []),
			"completed": false,
			"ended_by": partial["ended_by"],
			"error": err.to_dict(),
			"held": [],
			"source": source,
		}
	if result is Dictionary:
		var out: Dictionary = result
		out["source"] = source
	return result


# --- get_input_actions -------------------------------------------------------------


## Returns {"actions": [{"name", "deadzone", "builtin", "overridden",
## "events"}], "total"}; with game: true, from the running game's InputMap.
func get_input_actions(params: Dictionary) -> Variant:
	var filter: Variant = Params.optional_string(params, "filter", "")
	if filter is Errors.McpError:
		return filter
	var include_builtin: Variant = Params.optional_bool(params, "include_builtin", false)
	if include_builtin is Errors.McpError:
		return include_builtin
	var game: Variant = Params.optional_bool(params, "game", false)
	if game is Errors.McpError:
		return game
	if game == true:
		return await _call("get_input_actions", {"filter": filter, "include_builtin": include_builtin, "instance": params.get("instance")}, CALL_TIMEOUT_MS)
	var stored: Dictionary = ProjectCommands.stored_setting_names()
	var actions: Array = []
	for name: String in action_names():
		var key: String = INPUT_PREFIX + name
		var builtin: bool = ProjectCommands.setting_default(key) != null
		var overridden: bool = builtin and stored.has(key)
		if builtin and not overridden and include_builtin != true:
			continue
		if not str(filter).is_empty() and not name.to_lower().contains(str(filter).to_lower()):
			continue
		actions.append(describe(name, builtin, overridden))
	return {"actions": actions, "total": actions.size()}


## Names of the project's input actions (feature-tag variants left out), in
## settings order.
static func action_names() -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	for prop: Dictionary in ProjectSettings.get_property_list():
		var name: String = prop["name"]
		if not name.begins_with(INPUT_PREFIX):
			continue
		var action: String = name.substr(INPUT_PREFIX.length())
		if action.contains("."):
			continue
		out.append(action)
	return out


static func _action_value(name: String) -> Dictionary:
	var raw: Variant = ProjectSettings.get_setting(INPUT_PREFIX + name)
	return raw if raw is Dictionary else {}


static func _events_of(value: Dictionary) -> Array[InputEvent]:
	var out: Array[InputEvent] = []
	var raw: Variant = value.get("events", [])
	if raw is Array:
		var list: Array = raw
		for item: Variant in list:
			if item is InputEvent:
				out.append(item)
	return out


static func describe(name: String, builtin: bool, overridden: bool) -> Dictionary:
	var value: Dictionary = _action_value(name)
	var events: Array = []
	for event: InputEvent in _events_of(value):
		events.append(InputEvents.encode(event))
	return {
		"name": name,
		"deadzone": snappedf(Params.num(value.get("deadzone", DEFAULT_DEADZONE)), 0.0001),
		"builtin": builtin,
		"overridden": overridden,
		"events": events,
	}


# --- set_input_action --------------------------------------------------------------


static func _decode_list(params: Dictionary, key: String) -> Variant:
	var raw: Variant = params.get(key)
	if raw == null:
		return null
	if not raw is Array:
		return Errors.invalid_params("%s must be a list of events or shorthand strings." % key)
	var list: Array = raw
	if list.size() > MAX_EVENTS:
		return Errors.invalid_params("%s may hold at most %d events." % [key, MAX_EVENTS])
	var out: Array[InputEvent] = []
	for i: int in list.size():
		var decoded: Variant = InputEvents.decode(list[i], "%s[%d]" % [key, i])
		if decoded is Errors.McpError:
			return decoded
		var event: InputEvent = decoded
		out.append(event)
	return out


static func _contains(list: Array[InputEvent], event: InputEvent) -> int:
	for i: int in list.size():
		if InputEvents.same_event(list[i], event):
			return i
	return -1


## Returns {"action", "created" | "updated" | "removed": true, "events",
## "deadzone", "builtin", "override", "saved", "applied_to_game",
## "not_present"?}.
func set_input_action(params: Dictionary) -> Variant:
	var name_param: Variant = Params.required_string(params, "action")
	if name_param is Errors.McpError:
		return name_param
	var name: String = str(name_param).strip_edges()
	for character: String in FORBIDDEN_NAME_CHARS:
		if name.contains(character):
			return Errors.invalid_params("%s is not a valid action name: it contains %s." % [name, character], "Action names may not contain / : = \\ or \".")
	if name.is_empty():
		return Errors.invalid_params("action must not be empty.")
	var remove_param: Variant = Params.optional_bool(params, "remove", false)
	if remove_param is Errors.McpError:
		return remove_param
	var remove: bool = remove_param
	var apply_param: Variant = Params.optional_bool(params, "apply_to_game", true)
	if apply_param is Errors.McpError:
		return apply_param
	var replace: Variant = _decode_list(params, "events")
	if replace is Errors.McpError:
		return replace
	var add: Variant = _decode_list(params, "add_events")
	if add is Errors.McpError:
		return add
	var drop: Variant = _decode_list(params, "remove_events")
	if drop is Errors.McpError:
		return drop
	var deadzone_param: Variant = params.get("deadzone")
	if deadzone_param != null:
		if not (deadzone_param is float or deadzone_param is int) or Params.num(deadzone_param) < 0.0 or Params.num(deadzone_param) > 1.0:
			return Errors.invalid_params("deadzone must be a number from 0 to 1.")
	var key: String = INPUT_PREFIX + name
	var exists: bool = ProjectSettings.has_setting(key) and not name.contains(".")
	var builtin: bool = ProjectCommands.setting_default(key) != null
	var changes: bool = replace != null or add != null or drop != null or deadzone_param != null
	if remove == true and changes:
		return Errors.invalid_params("remove cannot be combined with events, add_events, remove_events or deadzone.")
	if not exists and (remove == true or drop != null):
		var suggestions: Array = InputEvents.suggest(name, Array(action_names()))
		var hint: String = "List the actions with get_input_actions."
		if not suggestions.is_empty():
			hint = "Did you mean %s?" % ", ".join(PackedStringArray(suggestions))
		return Errors.not_found("The project has no input action %s." % name, hint, {"action": name, "suggestions": suggestions})
	if exists and not changes and remove != true:
		return Errors.invalid_params(
			"%s exists; pass events, add_events, remove_events, deadzone or remove: true." % name,
			"",
			{"current": describe(name, builtin, ProjectCommands.stored_setting_names().has(key))}
		)
	var value: Dictionary = _action_value(name) if exists else {}
	var deadzone: float = Params.num(value.get("deadzone", DEFAULT_DEADZONE)) if exists else DEFAULT_DEADZONE
	if deadzone_param != null:
		deadzone = Params.num(deadzone_param)
	var events: Array[InputEvent] = _events_of(value)
	var not_present: Array = []
	if remove == true:
		events.clear()
	else:
		if replace != null:
			var given: Array[InputEvent] = replace
			events = []
			for event: InputEvent in given:
				if _contains(events, event) < 0:
					events.append(event)
		if add != null:
			var added: Array[InputEvent] = add
			for event: InputEvent in added:
				if _contains(events, event) < 0:
					events.append(event)
		if drop != null:
			var dropped: Array[InputEvent] = drop
			for event: InputEvent in dropped:
				var index: int = _contains(events, event)
				if index < 0:
					not_present.append(InputEvents.encode(event))
				else:
					events.remove_at(index)
	if remove == true and not builtin:
		ProjectSettings.clear(key)
	else:
		# Fresh event copies, so the setting does not share objects with the
		# old value (the editor's undo of other edits keeps those).
		var stored_events: Array = []
		for event: InputEvent in events:
			stored_events.append(event.duplicate())
		ProjectSettings.set_setting(key, {"deadzone": deadzone, "events": stored_events})
	var err: Error = ProjectSettings.save()
	if err != OK:
		return Errors.internal("The input map was changed in the editor but project.godot could not be saved: %s." % error_string(err), "Check that project.godot is writable.")
	EditorUi.refresh_input_map()
	EditorUi.refresh_project_settings()
	var encoded: Array = []
	for event: InputEvent in events:
		encoded.append(InputEvents.encode(event))
	var result: Dictionary = {
		"action": name,
		"events": encoded,
		"deadzone": snappedf(deadzone, 0.0001),
		"builtin": builtin,
		"override": builtin,
		"saved": true,
		"applied_to_game": false,
	}
	if remove == true:
		result["removed"] = true
	elif exists:
		result["updated"] = true
	else:
		result["created"] = true
	if not not_present.is_empty():
		result["not_present"] = not_present
	if apply_param == true:
		var applied: Dictionary = await _apply_to_games(name, encoded, deadzone, remove and not builtin)
		var count: int = applied["count"]
		var game_errors: Array = applied["errors"]
		result["applied_to_game"] = count > 0
		if count > 0:
			result["games"] = count
		if not game_errors.is_empty():
			result["game_errors"] = game_errors
	return result


## Sends an action to every running game's InputMap. Returns {"count",
## "errors"}.
func _apply_to_games(name: String, events: Array, deadzone: float, remove: bool) -> Dictionary:
	var out: Dictionary = {"count": 0, "errors": []}
	var sessions: Array[int] = _session.active_sessions()
	var errors: Array = out["errors"]
	for instance: int in sessions.size():
		var sent: Variant = await _session.call_game("apply_input_action", {
			"action": name, "events": events, "deadzone": deadzone, "remove": remove,
		}, CALL_TIMEOUT_MS, instance)
		if sent is Errors.McpError:
			var err: Errors.McpError = sent
			errors.append({"instance": instance, "error": err.to_dict()})
		else:
			out["count"] = Params.whole(out["count"]) + 1
	return out
