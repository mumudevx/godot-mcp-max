extends RefCounted
## Playtests inside the game: assert_node_state, the steps of
## run_test_scenario and run_stress_test, game side. The editor keeps the
## results for get_test_report (commands/testing_commands.gd).
##
## A scenario runs every step inside the game, one after the other, like
## simulate_sequence (whose steps it reuses). Errors the game logs while it
## runs (script errors, push_error, engine errors) are read from the game's
## logger after every step: a step during which the game logged an error
## fails with code script_error. A script error with the editor's debugger
## attached also stops the game in the debugger; the editor lets it continue
## (testing_commands.gd) and the step then fails here.
##
## Stress measurements (run_stress_test): the time between process frames
## (Time.get_ticks_usec, one subtraction per frame), and the Performance
## monitors for physics time, static memory, objects, nodes, orphan nodes
## and draw calls, read every sample_interval_frames frames. Reading a
## monitor costs microseconds and walks nothing, so the measurement does not
## dominate; the frame times are kept in a PackedFloat32Array. Draw calls are
## 0 in a headless game, and a headless game runs unthrottled (no vsync), so
## its frame rate says little about a windowed one.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const PropertyAccess := preload("res://addons/godot_mcp_max/core/property_access.gd")
const GameInput := preload("res://addons/godot_mcp_max/runtime/game_input.gd")
const GameCapture := preload("res://addons/godot_mcp_max/runtime/game_capture.gd")
const GameLogger := preload("res://addons/godot_mcp_max/runtime/game_logger.gd")
const GameUi := preload("res://addons/godot_mcp_max/runtime/game_ui.gd")
const GameWorld := preload("res://addons/godot_mcp_max/runtime/game_world.gd")

const OPERATORS: PackedStringArray = ["equals", "not_equals", "greater", "less", "between", "approx", "matches", "exists"]
const MAX_CHECKS: int = 100
const MAX_WAIT_MS: int = 60000
const MAX_STEPS: int = 500
const SCENARIO_KINDS: PackedStringArray = ["assert_node", "assert_text", "click_text", "navigate", "set", "call", "speed"]
const MAX_STRESS_MS: int = 300000
const MAX_SPAWN: int = 5000
const MAX_RATE: float = 120.0
const CAPTURE_DIR: String = "res://.godot/mcp_max/captures/scenarios"
const PROGRESS_MSEC: int = 250

var _commands: Object = null
var _input: GameInput = null
var _capture: GameCapture = null
var _logger: GameLogger = null
var _ui: GameUi = null
var _world: GameWorld = null
var _counter: int = 0


func _init(commands: Object, input: GameInput, capture: GameCapture, logger: GameLogger, ui: GameUi, world: GameWorld) -> void:
	_commands = commands
	_input = input
	_capture = capture
	_logger = logger
	_ui = ui
	_world = world


## value rounded to digits decimals (the nearest double, so JSON prints it
## short).
static func _round(value: float, digits: int) -> float:
	var factor: float = pow(10.0, digits)
	return roundf(value * factor) / factor


static func _arr(value: Variant) -> Array:
	if value is Array:
		var list: Array = value
		return list
	return []


static func _dict(value: Variant) -> Dictionary:
	if value is Dictionary:
		var dict: Dictionary = value
		return dict
	return {}


static func tree() -> SceneTree:
	return Engine.get_main_loop() as SceneTree


# --- assert_node_state ------------------------------------------------------------


## The checked list of checks: [{"property", "op", "expected"}] or an error.
static func parse_checks(params: Dictionary) -> Variant:
	var raw: Variant = params.get("checks", [])
	if not raw is Array:
		return Errors.invalid_params("checks must be a list of {\"property\", \"equals\" | \"not_equals\" | \"greater\" | \"less\" | \"between\" | \"approx\" | \"matches\" | \"exists\"}.")
	var list: Array = raw
	if list.size() > MAX_CHECKS:
		return Errors.invalid_params("checks may hold at most %d entries." % MAX_CHECKS)
	var out: Array = []
	for i: int in list.size():
		if not list[i] is Dictionary:
			return Errors.invalid_params("checks[%d] must be an object such as {\"property\": \"hp\", \"equals\": 3}." % i)
		var check: Dictionary = list[i]
		var ops: PackedStringArray = PackedStringArray()
		for key: String in OPERATORS:
			if check.has(key):
				ops.append(key)
		if ops.size() != 1:
			return Errors.invalid_params("checks[%d] needs exactly one of %s; it has %s." % [i, ", ".join(OPERATORS), "none" if ops.is_empty() else ", ".join(ops)])
		var op: String = ops[0]
		var expected: Variant = check[op]
		var property: String = ""
		if check.get("property") != null:
			if not check["property"] is String or str(check["property"]).strip_edges().is_empty():
				return Errors.invalid_params("checks[%d].property must be a property name such as \"position:x\"." % i)
			property = str(check["property"]).strip_edges()
		elif op != "exists":
			return Errors.invalid_params("checks[%d].property is required (only exists may leave it out, to check the node itself)." % i)
		match op:
			"greater", "less":
				if not (expected is float or expected is int):
					return Errors.invalid_params("checks[%d].%s must be a number." % [i, op])
			"between":
				if not expected is Array or _arr(expected).size() != 2 or not (_arr(expected)[0] is float or _arr(expected)[0] is int) or not (_arr(expected)[1] is float or _arr(expected)[1] is int):
					return Errors.invalid_params("checks[%d].between must be [low, high] (numbers)." % i)
			"approx":
				if not expected is Dictionary or not _dict(expected).has("value") or not (_dict(expected).get("tolerance") is float or _dict(expected).get("tolerance") is int):
					return Errors.invalid_params("checks[%d].approx must be {\"value\", \"tolerance\"}." % i)
			"matches":
				if not expected is String:
					return Errors.invalid_params("checks[%d].matches must be a regular expression." % i)
				var regex: RegEx = RegEx.new()
				if regex.compile(str(expected), false) != OK:
					return Errors.invalid_params("checks[%d].matches is not a valid regular expression: %s." % [i, str(expected)])
			"exists":
				if not expected is bool:
					return Errors.invalid_params("checks[%d].exists must be true or false." % i)
		out.append({"property": property, "op": op, "expected": expected})
	return out


## Returns {"passed", "node", "found", "checks": [{"property", "expected",
## "actual", "passed", "reason"?}], "waited_ms"}.
func assert_node_state(params: Dictionary) -> Variant:
	var node_param: Variant = Params.required_string(params, "node")
	if node_param is Errors.McpError:
		return node_param
	var checks: Variant = parse_checks(params)
	if checks is Errors.McpError:
		return checks
	var in_group: Variant = Params.optional_string(params, "in_group", "")
	if in_group is Errors.McpError:
		return in_group
	var visible: Variant = params.get("visible")
	if visible != null and not visible is bool:
		return Errors.invalid_params("visible must be true or false.")
	var wait_ms: Variant = Params.optional_int(params, "wait_ms", 0, 0, MAX_WAIT_MS)
	if wait_ms is Errors.McpError:
		return wait_ms
	var check_list: Array = checks
	if check_list.is_empty() and str(in_group).is_empty() and visible == null:
		return Errors.invalid_params("Pass checks, in_group or visible: there is nothing to assert.")
	var path_text: String = str(node_param).strip_edges()
	var started: int = Time.get_ticks_msec()
	var outcome: Dictionary = {}
	while true:
		outcome = evaluate(path_text, check_list, str(in_group), visible)
		if outcome["passed"] == true or Time.get_ticks_msec() - started >= Params.whole(wait_ms):
			break
		await tree().process_frame
	outcome["waited_ms"] = Time.get_ticks_msec() - started
	return outcome


func evaluate(path_text: String, checks: Array, in_group: String, visible: Variant) -> Dictionary:
	var node: Node = _commands.call("find_node", path_text)
	var results: Array = []
	var passed: bool = true
	for check: Dictionary in checks:
		var entry: Dictionary = _check(node, check, path_text)
		results.append(entry)
		passed = passed and entry["passed"] == true
	if not in_group.is_empty():
		var groups: Array = []
		if node != null:
			for group: StringName in node.get_groups():
				if not str(group).begins_with("_"):
					groups.append(str(group))
		var in_it: bool = node != null and node.is_in_group(StringName(in_group))
		var group_entry: Dictionary = {"property": "(in_group)", "expected": {"in_group": in_group}, "actual": groups, "passed": in_it}
		if node == null:
			group_entry["reason"] = "The node %s does not exist." % path_text
		results.append(group_entry)
		passed = passed and in_it
	if visible != null:
		var shown: Variant = null
		if node is CanvasItem:
			shown = (node as CanvasItem).is_visible_in_tree()
		elif node is Node3D:
			shown = (node as Node3D).is_visible_in_tree()
		elif node is Window:
			shown = (node as Window).visible
		var ok: bool = shown is bool and shown == visible
		var visible_entry: Dictionary = {"property": "(visible)", "expected": {"visible": visible}, "actual": shown, "passed": ok}
		if node == null:
			visible_entry["reason"] = "The node %s does not exist." % path_text
		elif shown == null:
			visible_entry["reason"] = "A %s has no visibility." % node.get_class()
		results.append(visible_entry)
		passed = passed and ok
	return {
		"passed": passed,
		"node": str(node.get_path()) if node != null else path_text,
		"found": node != null,
		"checks": results,
	}


func _check(node: Node, check: Dictionary, path_text: String) -> Dictionary:
	var op: String = check["op"]
	var property: String = check["property"]
	var expected: Variant = check["expected"]
	var out: Dictionary = {"property": property if not property.is_empty() else "(node)", "expected": {op: expected}, "actual": null, "passed": false}
	if node == null:
		if op == "exists" and expected == false:
			out["passed"] = true
		out["reason"] = "The node %s does not exist." % path_text
		return out
	if property.is_empty():
		out["actual"] = str(node.get_path())
		out["passed"] = expected == true
		return out
	var access: Variant = PropertyAccess.resolve(node, property)
	if access is Errors.McpError:
		var err: Errors.McpError = access
		if op == "exists":
			out["passed"] = expected == false
		out["reason"] = err.message
		return out
	var found: Dictionary = access
	var value: Variant = found["value"]
	out["actual"] = VariantCodec.encode(value)
	match op:
		"exists":
			out["passed"] = expected == true
		"equals", "not_equals":
			var info: Dictionary = found["info"]
			var parsed: Dictionary = ValueParser.parse_property(expected, info, op)
			if parsed.get("ok") != true:
				out["reason"] = ValueParser.to_error(parsed, property).message
				return out
			var same: bool = GameInput.values_equal(value, parsed["value"])
			out["passed"] = same if op == "equals" else not same
		"greater", "less", "between":
			if not (value is float or value is int):
				out["reason"] = "%s is a %s, not a number." % [property, type_string(typeof(value))]
				return out
			var number: float = Params.num(value)
			if op == "greater":
				out["passed"] = number > Params.num(expected)
			elif op == "less":
				out["passed"] = number < Params.num(expected)
			else:
				var bounds: Array = expected
				out["passed"] = number >= Params.num(bounds[0]) and number <= Params.num(bounds[1])
		"approx":
			var spec: Dictionary = expected
			var tolerance: float = Params.num(spec["tolerance"])
			var approx_info: Dictionary = found["info"]
			var parsed_approx: Dictionary = ValueParser.parse_property(spec["value"], approx_info, "approx.value")
			if parsed_approx.get("ok") != true:
				out["reason"] = ValueParser.to_error(parsed_approx, property).message
				return out
			var distance: Variant = _distance(value, parsed_approx["value"])
			if distance == null:
				out["reason"] = "approx compares numbers, vectors and colours; %s is a %s." % [property, type_string(typeof(value))]
				return out
			out["difference"] = _round(Params.num(distance), 4)
			out["passed"] = Params.num(distance) <= tolerance
		"matches":
			var regex: RegEx = RegEx.new()
			regex.compile(str(expected), false)
			var text: String = str(value) if value is String or value is StringName else JSON.stringify(VariantCodec.encode(value)).trim_prefix("\"").trim_suffix("\"")
			out["passed"] = regex.search(text) != null
	return out


static func _distance(a: Variant, b: Variant) -> Variant:
	if (a is float or a is int) and (b is float or b is int):
		return absf(Params.num(a) - Params.num(b))
	if typeof(a) != typeof(b):
		return null
	match typeof(a):
		TYPE_VECTOR2:
			var a2: Vector2 = a
			var b2: Vector2 = b
			return a2.distance_to(b2)
		TYPE_VECTOR3:
			var a3: Vector3 = a
			var b3: Vector3 = b
			return a3.distance_to(b3)
		TYPE_VECTOR4:
			var a4: Vector4 = a
			var b4: Vector4 = b
			return a4.distance_to(b4)
		TYPE_VECTOR2I:
			var i2: Vector2i = a
			var j2: Vector2i = b
			return Vector2(i2).distance_to(Vector2(j2))
		TYPE_VECTOR3I:
			var i3: Vector3i = a
			var j3: Vector3i = b
			return Vector3(i3).distance_to(Vector3(j3))
		TYPE_COLOR:
			var ca: Color = a
			var cb: Color = b
			return Vector4(ca.r, ca.g, ca.b, ca.a).distance_to(Vector4(cb.r, cb.g, cb.b, cb.a))
	return null


## A one-line summary of the failed checks of an assert_node_state outcome.
static func failure_text(outcome: Dictionary) -> String:
	var parts: PackedStringArray = PackedStringArray()
	for check: Dictionary in outcome["checks"]:
		if check["passed"] == true:
			continue
		var expected: Dictionary = check["expected"]
		var op: String = str(expected.keys()[0])
		var wanted: String = GameInput.show_value(expected[op])
		var line: String = "%s.%s: expected %s %s, got %s" % [outcome["node"], check["property"], op.replace("_", " "), wanted, GameInput.show_value(check["actual"])]
		if check.has("reason"):
			line += " (%s)" % str(check["reason"])
		parts.append(line)
	return "; ".join(parts)


# --- run_test_scenario -----------------------------------------------------------


## Validates the steps of a scenario. Returns [[kind, plan], ...] or an error
## naming the step.
func parse_scenario(params: Dictionary) -> Variant:
	var raw: Variant = params.get("steps")
	if not raw is Array or _arr(raw).is_empty():
		return Errors.invalid_params("steps must be a non-empty list of steps.")
	var steps: Array = raw
	if steps.size() > MAX_STEPS:
		return Errors.invalid_params("A scenario may have at most %d steps; got %d." % [MAX_STEPS, steps.size()])
	var plans: Array = []
	for i: int in steps.size():
		var parsed: Variant = _parse_scenario_step(steps[i])
		if parsed is Errors.McpError:
			var err: Errors.McpError = parsed
			var data: Dictionary = err.data if err.data is Dictionary else {}
			data["step"] = i
			return Errors.make(err.code, "Step %d: %s" % [i, err.message], err.hint, data)
		plans.append(parsed)
	return plans


func _parse_scenario_step(raw: Variant) -> Variant:
	if not raw is Dictionary:
		return Errors.invalid_params("a step must be an object such as {\"click_text\": \"Start\"} or {\"wait_ms\": 100}.")
	var step: Dictionary = raw
	var mine: PackedStringArray = PackedStringArray()
	for kind: String in SCENARIO_KINDS:
		if step.has(kind):
			mine.append(kind)
	if step.has("screenshot") and (step["screenshot"] is String or step["screenshot"] == true):
		mine.append("screenshot")
	if mine.size() > 1:
		return Errors.invalid_params("a step does one thing; this one has %s." % ", ".join(mine), "Split it into one step per kind.")
	if mine.is_empty():
		# A simulate_sequence step.
		return _input.call("_parse_step", step)
	var kind: String = mine[0]
	var value: Variant = step[kind]
	match kind:
		"assert_node":
			if not value is Dictionary:
				return Errors.invalid_params("assert_node must be {\"node\", \"checks\", \"in_group\"?, \"visible\"?, \"wait_ms\"?}.")
			var spec: Dictionary = value
			var node: Variant = Params.required_string(spec, "node")
			if node is Errors.McpError:
				return Errors.invalid_params("assert_node.node is required.")
			var checks: Variant = parse_checks(spec)
			if checks is Errors.McpError:
				return checks
			return ["assert_node", spec]
		"assert_text":
			var text_spec: Dictionary = {"text": value} if value is String else _dict(value) if value is Dictionary else {}
			if text_spec.is_empty():
				return Errors.invalid_params("assert_text must be a text or {\"text\", \"exact\"?, \"regex\"?, \"absent\"?, \"region\"?, \"wait_ms\"?}.")
			var matcher: Variant = GameUi.text_matcher(text_spec, true)
			if matcher is Errors.McpError:
				return matcher
			return ["assert_text", text_spec]
		"click_text":
			var click_spec: Dictionary = {"text": value} if value is String else _dict(value) if value is Dictionary else {}
			if click_spec.is_empty() or not click_spec.get("text") is String:
				return Errors.invalid_params("click_text must be a text or {\"text\", \"exact\"?, \"type\"?, \"index\"?, \"wait_ms\"?}.")
			return ["click_text", click_spec]
		"navigate":
			if not value is Dictionary:
				return Errors.invalid_params("navigate must be {\"node\", \"target\", \"method\"?, \"actions\"?, \"arrive_distance\"?, \"timeout_ms\"?}.")
			var nav: Dictionary = value
			if not nav.get("node") is String or nav.get("target") == null:
				return Errors.invalid_params("navigate needs node and target.")
			return ["navigate", nav]
		"set":
			if not value is Dictionary or not _dict(value).get("node") is String or not _dict(value).get("property") is String or not _dict(value).has("value"):
				return Errors.invalid_params("set must be {\"node\", \"property\", \"value\"}.")
			return ["set", value]
		"call":
			if not value is Dictionary or not _dict(value).get("node") is String or not _dict(value).get("method") is String:
				return Errors.invalid_params("call must be {\"node\", \"method\", \"args\"?}.")
			var call_spec: Dictionary = value
			if call_spec.get("args") != null and not call_spec["args"] is Array:
				return Errors.invalid_params("call.args must be a list.")
			return ["call", call_spec]
		"screenshot":
			return ["scenario_screenshot", {"label": str(value) if value is String else "screenshot"}]
		"speed":
			if not (value is float or value is int) or Params.num(value) < 0.0 or Params.num(value) > 100.0:
				return Errors.invalid_params("speed must be a number from 0 to 100 (Engine.time_scale).")
			return ["speed", {"speed": Params.num(value)}]
	return Errors.invalid_params("Unknown step.")


## Runs a scenario. Returns {"steps", "completed", "passed", "failed_step"?,
## "errors", "screenshots", "duration_ms"}.
func run_scenario(params: Dictionary, progress: Callable = Callable()) -> Variant:
	var stop_on_failure: Variant = Params.optional_bool(params, "stop_on_failure", true)
	if stop_on_failure is Errors.McpError:
		return stop_on_failure
	var headless: bool = DisplayServer.get_name() == "headless"
	var shot_on_failure: Variant = Params.optional_bool(params, "screenshot_on_failure", not headless)
	if shot_on_failure is Errors.McpError:
		return shot_on_failure
	var parsed: Variant = parse_scenario(params)
	if parsed is Errors.McpError:
		return parsed
	var plans: Array = parsed
	var name: String = str(params.get("name", "scenario"))
	var op: GameInput.Op = GameInput.Op.new()
	var started: int = Time.get_ticks_msec()
	var start_seq: int = _logger.latest()
	var original_scale: float = Engine.time_scale
	var results: Array = []
	var screenshots: Array = []
	var errors: Array = []
	var failed_step: int = -1
	for i: int in plans.size():
		var entry: Array = plans[i]
		var kind: String = entry[0]
		var plan: Dictionary = entry[1]
		var step_seq: int = _logger.latest()
		var step_started: int = Time.get_ticks_msec()
		var step_result: Dictionary = {"index": i, "kind": "screenshot" if kind == "scenario_screenshot" else kind, "at_ms": step_started - started, "frame": Engine.get_process_frames()}
		var outcome: Variant = await _run_scenario_step(kind, plan, op, name, i)
		step_result["duration_ms"] = Time.get_ticks_msec() - step_started
		var step_errors: Array = _errors_since(step_seq)
		if outcome is Errors.McpError:
			var err: Errors.McpError = outcome
			step_result["ok"] = false
			step_result["failure"] = err.to_dict()
		elif outcome is Dictionary and _dict(outcome).has("$failed"):
			var failed: Dictionary = outcome
			step_result["ok"] = false
			step_result["failure"] = {"code": "assertion_failed", "message": failed["$failed"]}
			failed.erase("$failed")
			step_result["result"] = failed
		else:
			step_result["ok"] = true
			step_result["result"] = outcome
			if kind == "scenario_screenshot" and outcome is Dictionary and _dict(outcome).has("path"):
				screenshots.append(outcome)
		if not step_errors.is_empty():
			errors.append_array(step_errors)
			if step_result["ok"] == true:
				step_result["ok"] = false
				var first: Dictionary = step_errors[0]
				step_result["failure"] = {
					"code": "script_error",
					"message": "The game logged %d error%s during this step: %s" % [step_errors.size(), "" if step_errors.size() == 1 else "s", str(first.get("message", ""))],
					"data": {"errors": step_errors},
				}
		if step_result["ok"] == false:
			if failed_step < 0:
				failed_step = i
			if shot_on_failure == true and not headless:
				var shot: Variant = await _scenario_shot(name, "failure_step_%d" % i)
				if shot is Dictionary:
					step_result["screenshot"] = _dict(shot)["path"]
					screenshots.append(shot)
		results.append(step_result)
		if progress.is_valid():
			progress.call({"append": {"steps": [step_result]}, "set": {"errors": errors.duplicate(), "failed_step": failed_step}})
		if step_result["ok"] == false and stop_on_failure == true:
			break
	# Everything the scenario pressed is released, also after a failure.
	var final_op: GameInput.Op = GameInput.Op.new()
	var released: Array = _input.release_pressed_by(op, final_op)
	if final_op.sent > 0:
		await tree().process_frame
	Engine.time_scale = original_scale
	# Errors logged between steps (or by the releases) count too.
	for late: Dictionary in _errors_since(start_seq):
		var known: bool = false
		for seen: Dictionary in errors:
			if seen.get("seq") == late.get("seq"):
				known = true
		if not known:
			errors.append(late)
	var completed: bool = results.size() == plans.size()
	var all_ok: bool = true
	for step: Dictionary in results:
		all_ok = all_ok and step["ok"] == true
	var out: Dictionary = {
		"steps": results,
		"completed": completed,
		"passed": completed and all_ok and errors.is_empty(),
		"errors": errors,
		"screenshots": screenshots,
		"released_at_end": released,
		"held": _input.held_list(),
		"duration_ms": Time.get_ticks_msec() - started,
		"headless": headless,
	}
	if failed_step >= 0:
		out["failed_step"] = failed_step
	return out


## Errors (not warnings) logged after seq, as {"message", "file", "line",
## "function", "seq"}.
func _errors_since(seq: int) -> Array:
	var out: Array = []
	for entry: Dictionary in _logger.since(seq):
		if entry.get("kind") != "error":
			continue
		var text: String = str(entry.get("text", ""))
		# The addon's own capture refusals are not game errors.
		if text.begins_with("[godot-mcp-max]"):
			continue
		out.append({"message": text, "file": entry.get("file", ""), "line": entry.get("line", 0), "function": entry.get("function", ""), "seq": entry.get("seq", 0)})
	return out


func _run_scenario_step(kind: String, plan: Dictionary, op: GameInput.Op, name: String, index: int) -> Variant:
	match kind:
		"assert_node":
			var outcome: Variant = await assert_node_state(plan)
			if outcome is Errors.McpError:
				return outcome
			var result: Dictionary = outcome
			if result["passed"] != true:
				result["$failed"] = failure_text(result)
			return result
		"assert_text":
			var text_outcome: Variant = await _ui.assert_screen_text(plan)
			if text_outcome is Errors.McpError:
				return text_outcome
			var text_result: Dictionary = text_outcome
			text_result.erase("searched")
			text_result.erase("not_searched")
			if text_result["passed"] != true:
				text_result["$failed"] = str(text_result.get("message", "The text check failed."))
			return text_result
		"click_text":
			return await _ui.click_button_by_text(plan)
		"navigate":
			var nav_plan: Variant = _world.parse_navigation(plan)
			if nav_plan is Errors.McpError:
				return nav_plan
			var nav_spec: Dictionary = nav_plan
			var moved: Dictionary = await _world.run_navigation(nav_spec)
			moved.erase("trail")
			if moved["arrived"] != true:
				moved["$failed"] = "%s did not arrive at %s: it ended by %s, %s from the target." % [str(moved.get("node")), JSON.stringify(moved.get("target")), str(moved.get("ended_by")), str(moved.get("distance_left"))]
			return moved
		"set":
			return _commands.call("set_game_node_property", {"path": plan["node"], "property": plan["property"], "value": plan["value"]})
		"call":
			return await _call_method(plan)
		"scenario_screenshot":
			if DisplayServer.get_name() == "headless" and not GameCapture.generated_mode():
				return {"label": plan["label"], "skipped": "The game runs headless, so there is nothing to capture."}
			return await _scenario_shot(name, "%02d_%s" % [index, _safe(str(plan["label"]))])
		"speed":
			var previous: float = Engine.time_scale
			Engine.time_scale = Params.num(plan["speed"])
			return {"speed": Engine.time_scale, "previous": previous}
	return await _input.call("_run_step", kind, plan, op)


static func _safe(text: String) -> String:
	var out: String = ""
	for i: int in text.length():
		var character: String = text[i]
		out += character if character.is_valid_ascii_identifier() or (character >= "0" and character <= "9") or character == "-" else "_"
	return out.substr(0, 40)


func _call_method(plan: Dictionary) -> Variant:
	var resolved: Variant = _commands.call("resolve_node", str(plan["node"]), "call.node")
	if resolved is Errors.McpError:
		return resolved
	var node: Node = resolved
	var method: String = str(plan["method"])
	if not node.has_method(method):
		return Errors.not_found("%s has no method %s." % [str(node.get_path()), method])
	var args: Array = []
	var raw_args: Array = plan.get("args", [])
	for i: int in raw_args.size():
		var parsed: Dictionary = ValueParser.parse(raw_args[i], TYPE_NIL, PROPERTY_HINT_NONE, "", "call.args[%d]" % i)
		if parsed.get("ok") != true:
			return ValueParser.to_error(parsed, "call.args[%d]" % i)
		args.append(parsed["value"])
	var returned: Variant = node.callv(method, args)
	await tree().process_frame
	return {"node": str(node.get_path()), "method": method, "returned": VariantCodec.encode(returned)}


func _scenario_shot(name: String, label: String) -> Variant:
	var grabbed: Variant = await _capture.grab()
	if grabbed is Errors.McpError:
		return grabbed
	var image: Image = grabbed
	var folder: String = ProjectSettings.globalize_path(CAPTURE_DIR)
	DirAccess.make_dir_recursive_absolute(folder)
	_counter += 1
	var file: String = "%d_%s_%s_%d.png" % [int(Time.get_unix_time_from_system() * 1000.0), _safe(name), label, _counter]
	var scaled: Image = GameCapture.scaled(image, 1280)
	var err: Error = scaled.save_png(folder.path_join(file))
	if err != OK:
		return Errors.internal("Could not write the screenshot %s: %s." % [file, error_string(err)])
	return {"path": CAPTURE_DIR + "/" + file, "absolute_path": folder.path_join(file), "label": label, "width": scaled.get_width(), "height": scaled.get_height(), "frame": Engine.get_process_frames()}


# --- run_stress_test --------------------------------------------------------------


static func _percentile(sorted: PackedFloat32Array, fraction: float) -> float:
	if sorted.is_empty():
		return 0.0
	var index: int = clampi(ceili(fraction * sorted.size()) - 1, 0, sorted.size() - 1)
	return sorted[index]


## The checked random-input part of a stress test, or an error.
static func _stress_actions(value: Variant) -> Variant:
	if value == null:
		return {}
	if not value is Dictionary:
		return Errors.invalid_params("actions must be {\"names\"?: [actions], \"keys\"?: [key names], \"rate\"?: presses per second, \"hold_ms\"?}.")
	var spec: Dictionary = value
	var names: Array = []
	if spec.get("names") != null:
		if not spec["names"] is Array:
			return Errors.invalid_params("actions.names must be a list of input map actions.")
		for item: Variant in spec["names"]:
			var missing: Errors.McpError = GameInput.check_action(str(item), "actions.names")
			if missing != null:
				return missing
			names.append(str(item))
	var keys: Array = []
	if spec.get("keys") != null:
		if not spec["keys"] is Array:
			return Errors.invalid_params("actions.keys must be a list of key names.")
		for item: Variant in spec["keys"]:
			var plan: Variant = GameInput.parse_key({"key": item})
			if plan is Errors.McpError:
				return plan
			keys.append(plan)
	if names.is_empty() and keys.is_empty():
		for action: StringName in InputMap.get_actions():
			if not str(action).begins_with("ui_"):
				names.append(str(action))
		names.sort()
		if names.is_empty():
			return Errors.invalid_params("actions: the game's input map has no actions of its own; pass actions.names or actions.keys.")
	var rate: float = 10.0
	if spec.get("rate") != null:
		if not (spec["rate"] is float or spec["rate"] is int) or Params.num(spec["rate"]) <= 0.0 or Params.num(spec["rate"]) > MAX_RATE:
			return Errors.invalid_params("actions.rate must be from above 0 to %d presses per second." % int(MAX_RATE))
		rate = Params.num(spec["rate"])
	var hold: Variant = Params.optional_int(spec, "hold_ms", 100, 0, 5000)
	if hold is Errors.McpError:
		return hold
	return {"names": names, "keys": keys, "rate": rate, "hold_ms": hold}


## The checked spawn part, or an error.
func _stress_spawn(value: Variant) -> Variant:
	if value == null:
		return {}
	if not value is Dictionary:
		return Errors.invalid_params("spawn must be {\"scene\", \"count\", \"parent\"?, \"area\"?}.")
	var spec: Dictionary = value
	var scene: Variant = Params.required_string(spec, "scene")
	if scene is Errors.McpError:
		return Errors.invalid_params("spawn.scene is required: a res:// scene file.")
	if not ResourceLoader.exists(str(scene)):
		return Errors.not_found("spawn.scene %s does not exist." % str(scene))
	var packed: Variant = load(str(scene))
	if not packed is PackedScene:
		return Errors.invalid_params("spawn.scene %s is not a scene." % str(scene))
	var count: Variant = Params.optional_int(spec, "count", 10, 1, MAX_SPAWN)
	if count is Errors.McpError:
		return count
	var parent: Node = tree().current_scene
	if spec.get("parent") != null:
		var resolved: Variant = _commands.call("resolve_node", str(spec["parent"]), "spawn.parent")
		if resolved is Errors.McpError:
			return resolved
		parent = resolved
	if parent == null:
		return Errors.invalid_params("spawn.parent is required: the game has no current scene.")
	var area: Variant = null
	if spec.get("area") != null:
		var raw: Variant = spec["area"]
		if not raw is Array or not (_arr(raw).size() == 4 or _arr(raw).size() == 6):
			return Errors.invalid_params("spawn.area must be [x, y, width, height] (2D) or [x, y, z, width, height, depth] (3D).")
		for part: Variant in raw:
			if not (part is float or part is int):
				return Errors.invalid_params("spawn.area must hold numbers.")
		area = raw
	var spread: Variant = Params.optional_int(spec, "over_ms", 0, 0, MAX_STRESS_MS)
	if spread is Errors.McpError:
		return spread
	return {"scene": str(scene), "packed": packed, "count": count, "parent": parent, "area": area, "over_ms": spread}


## Returns {"duration_ms", "frames", "fps", "frame_ms", "physics_ms",
## "memory", "nodes", "objects", "orphans", "draw_calls", "errors", "budget",
## "seed", "spawned", "inputs"}.
func run_stress_test(params: Dictionary, progress: Callable = Callable()) -> Variant:
	var duration: Variant = Params.optional_int(params, "duration_ms", 5000, 100, MAX_STRESS_MS)
	if duration is Errors.McpError:
		return duration
	var interval: Variant = Params.optional_int(params, "sample_interval_frames", 10, 1, 600)
	if interval is Errors.McpError:
		return interval
	var actions: Variant = _stress_actions(params.get("actions"))
	if actions is Errors.McpError:
		return actions
	var spawn: Variant = _stress_spawn(params.get("spawn"))
	if spawn is Errors.McpError:
		return spawn
	var budget: Variant = params.get("budget")
	if budget != null and not budget is Dictionary:
		return Errors.invalid_params("budget must be {\"fps_min\"?, \"frame_ms_p95\"?, \"memory_mb\"?, \"nodes_max\"?, \"orphans_max\"?}.")
	var budget_spec: Dictionary = budget if budget is Dictionary else {}
	for key: Variant in budget_spec:
		if not str(key) in ["fps_min", "frame_ms_p95", "memory_mb", "nodes_max", "orphans_max"]:
			return Errors.invalid_params("budget.%s is not a budget; use fps_min, frame_ms_p95, memory_mb, nodes_max or orphans_max." % str(key))
		if not (budget_spec[key] is float or budget_spec[key] is int):
			return Errors.invalid_params("budget.%s must be a number." % str(key))
	var keep: Variant = Params.optional_bool(params, "keep_spawned", false)
	if keep is Errors.McpError:
		return keep
	var seed_value: int = randi()
	var spec_actions: Dictionary = actions
	if params.get("seed") != null:
		if not (params["seed"] is float or params["seed"] is int):
			return Errors.invalid_params("seed must be a whole number.")
		seed_value = Params.whole(params["seed"])
	elif params.get("actions") is Dictionary and _dict(params["actions"]).get("seed") != null:
		seed_value = Params.whole(_dict(params["actions"])["seed"])
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = seed_value
	var main_loop: SceneTree = tree()
	var op: GameInput.Op = GameInput.Op.new()
	var start_seq: int = _logger.latest()
	var spawned: Array[Node] = []
	var spawn_spec: Dictionary = spawn
	var to_spawn: int = Params.whole(spawn_spec.get("count", 0))
	var frame_times: PackedFloat32Array = PackedFloat32Array()
	var samples: Dictionary = {"physics_ms": [], "memory": [], "nodes": [], "objects": [], "orphans": [], "draw_calls": []}
	var start_memory: float = Performance.get_monitor(Performance.MEMORY_STATIC)
	var start_nodes: float = Performance.get_monitor(Performance.OBJECT_NODE_COUNT)
	var start_orphans: float = Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)
	var start_objects: float = Performance.get_monitor(Performance.OBJECT_COUNT)
	var input_count: int = 0
	var releases: Array = []
	var next_press_ms: float = 0.0
	await main_loop.process_frame
	var started: int = Time.get_ticks_msec()
	var last_usec: int = Time.get_ticks_usec()
	var start_frame: int = Engine.get_process_frames()
	var last_progress: int = started
	var count: int = 0
	while true:
		var now_usec: int = Time.get_ticks_usec()
		if count > 0:
			frame_times.append((now_usec - last_usec) / 1000.0)
		last_usec = now_usec
		var elapsed: int = Time.get_ticks_msec() - started
		# Spawning, spread over over_ms (all at once by default).
		if spawned.size() < to_spawn:
			var spread_ms: int = Params.whole(spawn_spec["over_ms"])
			var due: int = to_spawn if spread_ms <= 0 else mini(to_spawn, ceili(float(elapsed) / spread_ms * to_spawn))
			while spawned.size() < due:
				var made: Node = _spawn_one(spawn_spec, rng)
				if made == null:
					to_spawn = spawned.size()
					break
				spawned.append(made)
		# Random input.
		if not spec_actions.is_empty():
			for i: int in range(releases.size() - 1, -1, -1):
				var pending: Array = releases[i]
				if Params.num(pending[0]) <= elapsed:
					_release_random(op, _arr(pending[1]))
					releases.remove_at(i)
			while next_press_ms <= elapsed:
				var pressed: Variant = _press_random(op, spec_actions, rng)
				input_count += 1
				releases.append([elapsed + Params.whole(spec_actions["hold_ms"]), pressed])
				next_press_ms += 1000.0 / Params.num(spec_actions["rate"])
		if count % Params.whole(interval) == 0:
			_sample(samples)
		count += 1
		if progress.is_valid() and Time.get_ticks_msec() - last_progress >= PROGRESS_MSEC:
			last_progress = Time.get_ticks_msec()
			progress.call({"set": {"elapsed_ms": elapsed, "frames": count, "spawned": spawned.size(), "inputs": input_count}})
		if elapsed >= Params.whole(duration):
			break
		await main_loop.process_frame
	_sample(samples)
	var end_memory: float = Performance.get_monitor(Performance.MEMORY_STATIC)
	var end_nodes: float = Performance.get_monitor(Performance.OBJECT_NODE_COUNT)
	var end_orphans: float = Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)
	var end_objects: float = Performance.get_monitor(Performance.OBJECT_COUNT)
	var real_ms: int = Time.get_ticks_msec() - started
	var frames: int = Engine.get_process_frames() - start_frame
	for pending: Array in releases:
		_release_random(op, _arr(pending[1]))
	var final_op: GameInput.Op = GameInput.Op.new()
	_input.release_pressed_by(op, final_op)
	if op.sent > 0 or final_op.sent > 0:
		await main_loop.process_frame
	var removed: int = 0
	if keep != true:
		for node: Node in spawned:
			if is_instance_valid(node):
				node.queue_free()
				removed += 1
		if removed > 0:
			await main_loop.process_frame
	var sorted: PackedFloat32Array = frame_times.duplicate()
	sorted.sort()
	var total_ms: float = 0.0
	for value: float in frame_times:
		total_ms += value
	var avg_ms: float = total_ms / frame_times.size() if not frame_times.is_empty() else 0.0
	var worst: float = sorted[sorted.size() - 1] if not sorted.is_empty() else 0.0
	var p95: float = _percentile(sorted, 0.95)
	var mb: float = 1024.0 * 1024.0
	var memory_peak: float = maxf(_peak(samples["memory"]), maxf(start_memory, end_memory))
	var nodes_peak: float = maxf(_peak(samples["nodes"]), maxf(start_nodes, end_nodes))
	var orphans_peak: float = maxf(_peak(samples["orphans"]), maxf(start_orphans, end_orphans))
	var out: Dictionary = {
		"duration_ms": real_ms,
		"frames": frames,
		"fps": {
			"avg": _round(frames * 1000.0 / maxf(1.0, real_ms), 2),
			"min": _round(1000.0 / worst, 2) if worst > 0.0 else 0.0,
			"p5": _round(1000.0 / p95, 2) if p95 > 0.0 else 0.0,
		},
		"frame_ms": {
			"avg": _round(avg_ms, 3),
			"p50": _round(_percentile(sorted, 0.5), 3),
			"p95": _round(p95, 3),
			"p99": _round(_percentile(sorted, 0.99), 3),
			"max": _round(worst, 3),
		},
		"physics_ms": {"avg": _round(_mean(samples["physics_ms"]), 3), "max": _round(_peak(samples["physics_ms"]), 3)},
		"memory": {"start": _round(start_memory / mb, 2), "end": _round(end_memory / mb, 2), "peak": _round(memory_peak / mb, 2), "unit": "MB"},
		"nodes": {"start": int(start_nodes), "end": int(end_nodes), "peak": int(nodes_peak)},
		"objects": {"start": int(start_objects), "end": int(end_objects), "peak": int(maxf(_peak(samples["objects"]), end_objects))},
		"orphans": {"start": int(start_orphans), "end": int(end_orphans), "peak": int(orphans_peak)},
		"draw_calls": {"avg": _round(_mean(samples["draw_calls"]), 2), "max": int(_peak(samples["draw_calls"]))},
		"samples": _arr(samples["memory"]).size(),
		"seed": seed_value,
		"spawned": spawned.size(),
		"spawned_removed": removed,
		"inputs": input_count,
		"headless": DisplayServer.get_name() == "headless",
		"errors": _errors_since(start_seq),
	}
	var violations: Array = []
	var fps_info: Dictionary = out["fps"]
	var frame_info: Dictionary = out["frame_ms"]
	if budget_spec.has("fps_min") and Params.num(fps_info["avg"]) < Params.num(budget_spec["fps_min"]):
		violations.append({"budget": "fps_min", "limit": budget_spec["fps_min"], "actual": fps_info["avg"], "message": "Average fps %s is below %s." % [str(fps_info["avg"]), GameInput.show_value(budget_spec["fps_min"])]})
	if budget_spec.has("frame_ms_p95") and Params.num(frame_info["p95"]) > Params.num(budget_spec["frame_ms_p95"]):
		violations.append({"budget": "frame_ms_p95", "limit": budget_spec["frame_ms_p95"], "actual": frame_info["p95"], "message": "95th percentile frame time %s ms is above %s ms." % [str(frame_info["p95"]), GameInput.show_value(budget_spec["frame_ms_p95"])]})
	if budget_spec.has("memory_mb") and memory_peak / mb > Params.num(budget_spec["memory_mb"]):
		violations.append({"budget": "memory_mb", "limit": budget_spec["memory_mb"], "actual": _round(memory_peak / mb, 2), "message": "Peak static memory %s MB is above %s MB." % [str(_round(memory_peak / mb, 2)), GameInput.show_value(budget_spec["memory_mb"])]})
	if budget_spec.has("nodes_max") and nodes_peak > Params.num(budget_spec["nodes_max"]):
		violations.append({"budget": "nodes_max", "limit": budget_spec["nodes_max"], "actual": int(nodes_peak), "message": "Peak node count %d is above %s." % [int(nodes_peak), GameInput.show_value(budget_spec["nodes_max"])]})
	if budget_spec.has("orphans_max") and orphans_peak > Params.num(budget_spec["orphans_max"]):
		violations.append({"budget": "orphans_max", "limit": budget_spec["orphans_max"], "actual": int(orphans_peak), "message": "Peak orphan node count %d is above %s." % [int(orphans_peak), GameInput.show_value(budget_spec["orphans_max"])]})
	out["budget"] = {"passed": violations.is_empty(), "violations": violations, "limits": budget_spec}
	return out


static func _sample(samples: Dictionary) -> void:
	_arr(samples["physics_ms"]).append(Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0)
	_arr(samples["memory"]).append(Performance.get_monitor(Performance.MEMORY_STATIC))
	_arr(samples["nodes"]).append(Performance.get_monitor(Performance.OBJECT_NODE_COUNT))
	_arr(samples["objects"]).append(Performance.get_monitor(Performance.OBJECT_COUNT))
	_arr(samples["orphans"]).append(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_arr(samples["draw_calls"]).append(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME))


static func _peak(values: Variant) -> float:
	var top: float = 0.0
	for value: Variant in values:
		top = maxf(top, Params.num(value))
	return top


static func _mean(values: Variant) -> float:
	var list: Array = values
	if list.is_empty():
		return 0.0
	var total: float = 0.0
	for value: Variant in list:
		total += Params.num(value)
	return total / list.size()


func _spawn_one(spec: Dictionary, rng: RandomNumberGenerator) -> Node:
	var parent: Node = spec["parent"]
	if not is_instance_valid(parent) or not parent.is_inside_tree():
		return null
	var packed: PackedScene = spec["packed"]
	var made: Node = packed.instantiate()
	if made == null:
		return null
	var area: Variant = spec["area"]
	if area is Array:
		var box: Array = area
		if box.size() == 4 and made is Node2D:
			var item: Node2D = made
			item.position = Vector2(Params.num(box[0]) + rng.randf() * Params.num(box[2]), Params.num(box[1]) + rng.randf() * Params.num(box[3]))
		elif box.size() == 6 and made is Node3D:
			var spatial: Node3D = made
			spatial.position = Vector3(Params.num(box[0]) + rng.randf() * Params.num(box[3]), Params.num(box[1]) + rng.randf() * Params.num(box[4]), Params.num(box[2]) + rng.randf() * Params.num(box[5]))
		elif box.size() == 4 and made is Control:
			var control: Control = made
			control.position = Vector2(Params.num(box[0]) + rng.randf() * Params.num(box[2]), Params.num(box[1]) + rng.randf() * Params.num(box[3]))
	parent.add_child(made)
	return made


## Presses a random action or key from the stress spec. Returns what to
## release.
func _press_random(op: GameInput.Op, spec: Dictionary, rng: RandomNumberGenerator) -> Array:
	var names: Array = spec["names"]
	var keys: Array = spec["keys"]
	var total: int = names.size() + keys.size()
	var pick: int = rng.randi_range(0, total - 1)
	if pick < names.size():
		var action: String = names[pick]
		_input.hold_action(op, action)
		return ["action", action]
	var plan: Dictionary = keys[pick - names.size()]
	var event: InputEventKey = InputEventKey.new()
	event.keycode = plan["keycode"]
	event.physical_keycode = plan["physical_keycode"]
	event.key_label = plan["keycode"]
	event.unicode = plan["unicode"]
	event.pressed = true
	_input.send(op, event)
	return ["key", plan]


func _release_random(op: GameInput.Op, pressed: Array) -> void:
	if pressed[0] == "action":
		_input.release_action(op, str(pressed[1]))
		return
	var plan: Dictionary = pressed[1]
	var event: InputEventKey = InputEventKey.new()
	event.keycode = plan["keycode"]
	event.physical_keycode = plan["physical_keycode"]
	event.key_label = plan["keycode"]
	event.pressed = false
	_input.send(op, event)
