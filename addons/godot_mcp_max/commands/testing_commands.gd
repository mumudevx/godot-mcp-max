@tool
extends RefCounted
## Testing tools: assert_node_state, assert_screen_text, run_test_scenario,
## run_stress_test and get_test_report. The checks and the scenario steps
## run inside the game (runtime/game_testing.gd); this side starts and stops
## the game for a scenario, lets a game that stopped at a script error
## continue (the error fails the scenario instead of stalling it), and keeps
## the results of this editor session for get_test_report, so they survive
## game restarts.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const GameSession := preload("res://addons/godot_mcp_max/core/game_session.gd")
const DataFiles := preload("res://addons/godot_mcp_max/core/data_files.gd")
const SceneRunCommands := preload("res://addons/godot_mcp_max/commands/scene_run_commands.gd")

const MAX_INSTANCE: int = 63
const CALL_TIMEOUT_MS: int = 10000
const MARGIN_MS: int = 5000
const DEFAULT_SCENARIO_TIMEOUT_MS: int = 120000
const MAX_SCENARIO_TIMEOUT_MS: int = 900000
const MAX_STRESS_MS: int = 300000
const MAX_RUNS: int = 500
const FORMATS: PackedStringArray = ["json", "markdown", "junit"]
const REPORT_EXTENSIONS: Dictionary[String, PackedStringArray] = {
	"json": ["json"],
	"markdown": ["md", "markdown", "txt"],
	"junit": ["xml"],
}

var _session: GameSession = null
var _scene_run: SceneRunCommands = null
var _runs: Array[Dictionary] = []
var _counter: int = 0


func _init(session: GameSession, scene_run: SceneRunCommands) -> void:
	_session = session
	_scene_run = scene_run


func register(router: CommandRouter) -> void:
	router.register("assert_node_state", assert_node_state)
	router.register("assert_screen_text", assert_screen_text)
	router.register("run_test_scenario", run_test_scenario)
	router.register("run_stress_test", run_stress_test)
	router.register("get_test_report", get_test_report)


static func _instance(params: Dictionary) -> Variant:
	return Params.optional_int(params, "instance", 0, 0, MAX_INSTANCE)


static func _without(params: Dictionary, keys: PackedStringArray) -> Dictionary:
	var out: Dictionary = params.duplicate()
	for key: String in keys:
		out.erase(key)
	return out


static func _number(params: Dictionary, key: String, default: int, max_value: int) -> int:
	if params.get(key) is int or params.get(key) is float:
		return clampi(int(Params.num(params[key])), 0, max_value)
	return default


func _call(method: String, params: Dictionary, timeout_ms: int, on_break: Callable = Callable(), keep_partial: bool = false) -> Variant:
	var instance: Variant = _instance(params)
	if instance is Errors.McpError:
		return instance
	return await _session.call_game(method, _without(params, ["instance"]), timeout_ms, Params.whole(instance), on_break, keep_partial)


func _store(run: Dictionary) -> void:
	_counter += 1
	run["id"] = _counter
	_runs.append(run)
	if _runs.size() > MAX_RUNS:
		_runs = _runs.slice(_runs.size() - MAX_RUNS)


# --- assertions --------------------------------------------------------------------


func assert_node_state(params: Dictionary) -> Variant:
	return await _call("assert_node_state", params, CALL_TIMEOUT_MS + _number(params, "wait_ms", 0, 60000))


func assert_screen_text(params: Dictionary) -> Variant:
	return await _call("assert_screen_text", params, CALL_TIMEOUT_MS + _number(params, "wait_ms", 0, 60000))


# --- run_test_scenario ---------------------------------------------------------------


## Returns {"name", "passed", "completed", "steps", "failed_step"?,
## "failure"?, "duration_ms", "errors", "screenshots", "scene",
## "started_game", "stopped_game", "id"}.
func run_test_scenario(params: Dictionary) -> Variant:
	var name_param: Variant = Params.required_string(params, "name")
	if name_param is Errors.McpError:
		return Errors.invalid_params("name is required: a short name for the report, such as \"start menu to first pickup\".")
	var scene: Variant = Params.optional_string(params, "scene", "")
	if scene is Errors.McpError:
		return scene
	var timeout: Variant = Params.optional_int(params, "timeout_ms", DEFAULT_SCENARIO_TIMEOUT_MS, 1000, MAX_SCENARIO_TIMEOUT_MS)
	if timeout is Errors.McpError:
		return timeout
	var instance: Variant = _instance(params)
	if instance is Errors.McpError:
		return instance
	var step_list: Array = params.get("steps") if params.get("steps") is Array else []
	if step_list.is_empty():
		return Errors.invalid_params("steps must be a non-empty list of steps.")
	var stop_after_param: Variant = params.get("stop_game_after")
	if stop_after_param != null and not stop_after_param is bool:
		return Errors.invalid_params("stop_game_after must be true or false.")
	var started_at: String = Time.get_datetime_string_from_system(true)
	var started_msec: int = Time.get_ticks_msec()
	var started_game: bool = false
	var play_result: Dictionary = {}
	var scene_text: String = str(scene).strip_edges()
	var running: bool = EditorInterface.is_playing_scene()
	if not scene_text.is_empty() or not running:
		if Params.whole(instance) != 0:
			return Errors.invalid_params("instance applies to a game that runs already; a scenario that starts its game uses instance 0.")
		var play_params: Dictionary = {"mode": "main", "restart": true}
		if not scene_text.is_empty():
			play_params = {"mode": "custom", "path": scene_text, "restart": true}
		var played: Variant = await _scene_run.play_scene(play_params)
		if played is Errors.McpError:
			return played
		play_result = played
		started_game = true
		if play_result.get("playing") != true or play_result.get("stopped_at_error") == true:
			var failure: Dictionary = {
				"code": "game_start_failed",
				"message": "The game %s." % ("stopped at a script error while starting" if play_result.get("stopped_at_error") == true else "exited while starting"),
			}
			var failed_run: Dictionary = _scenario_record(str(name_param), started_at, started_msec, {"steps": [], "completed": false, "errors": play_result.get("errors", []), "screenshots": []}, failure, str(play_result.get("scene", scene_text)), true)
			if play_result.get("playing") == true:
				await _scene_run.stop_scene({})
			failed_run["stopped_game"] = play_result.get("playing") == true
			_store(failed_run)
			return failed_run
	var stop_after: bool = started_game if stop_after_param == null else stop_after_param == true
	var break_errors: Array = []
	var game_params: Dictionary = _without(params, ["name", "scene", "timeout_ms", "stop_game_after"])
	game_params["name"] = name_param
	var result: Variant = await _call("run_test_scenario", game_params, Params.whole(timeout) + MARGIN_MS, _break_resumer(break_errors), true)
	var body: Dictionary = {}
	var failure_info: Dictionary = {}
	if result is Errors.McpError:
		var err: Errors.McpError = result
		if err.code == Errors.INVALID_PARAMS or err.code == Errors.NOT_FOUND:
			if stop_after and EditorInterface.is_playing_scene():
				await _scene_run.stop_scene({})
			return err
		failure_info = err.to_dict()
		body = {"steps": [], "completed": false, "errors": [], "screenshots": []}
	elif _is_partial(result):
		var partial: Dictionary = result
		var partial_body: Dictionary = partial["body"]
		var partial_error: Errors.McpError = partial["error"]
		body = {"steps": partial_body.get("steps", []), "completed": false, "errors": partial_body.get("errors", []), "screenshots": [], "ended_by": partial["ended_by"]}
		failure_info = partial_error.to_dict()
	else:
		body = result
	# Errors that stopped the game in the debugger, unless the game's own
	# logger reported them too.
	var errors: Array = body.get("errors", [])
	for extra: Dictionary in break_errors:
		var known: bool = false
		for seen: Variant in errors:
			var seen_entry: Dictionary = seen if seen is Dictionary else {}
			if str(seen_entry.get("message", "")) == str(extra["message"]):
				known = true
				seen_entry["stopped_debugger"] = true
		if not known:
			errors.append(extra)
	body["errors"] = errors
	var scene_path: String = str(play_result.get("scene", SceneRunCommands.playing_scene_path()))
	var run: Dictionary = _scenario_record(str(name_param), started_at, started_msec, body, failure_info, scene_path, started_game)
	run["stopped_game"] = false
	if stop_after and EditorInterface.is_playing_scene():
		var stopped: Variant = await _scene_run.stop_scene({})
		run["stopped_game"] = stopped is Dictionary
	_store(run)
	return run


## A break handler that lets a game stopped at a script error continue and
## keeps the error; a breakpoint is not continued.
func _break_resumer(errors: Array) -> Callable:
	var session: GameSession = _session
	return func(session_id: int, info: Dictionary) -> bool:
		if info.get("can_continue") != false:
			return false
		var entry: Dictionary = {"message": "A script error stopped the game in the debugger.", "stopped_debugger": true}
		if info.get("last_error") is Dictionary:
			var last: Dictionary = info["last_error"]
			entry["message"] = str(last.get("message", entry["message"]))
			for key: String in ["file", "line", "function"]:
				if last.has(key):
					entry[key] = last[key]
		var stack: Array = info.get("stack", [])
		if not stack.is_empty():
			entry["stack"] = stack
		errors.append(entry)
		GameSession.continue_game(session.get_session(session_id))
		return true


static func _is_partial(value: Variant) -> bool:
	var dict: Dictionary = value if value is Dictionary else {}
	return dict.get("$partial") == true


static func _scenario_record(name: String, started_at: String, started_msec: int, body: Dictionary, failure_info: Dictionary, scene: String, started_game: bool) -> Dictionary:
	var steps: Array = body.get("steps", [])
	var errors: Array = body.get("errors", [])
	var completed: bool = body.get("completed") == true
	var all_ok: bool = true
	var failed_step: int = -1
	for i: int in steps.size():
		var step: Dictionary = steps[i]
		if step.get("ok") != true:
			all_ok = false
			if failed_step < 0:
				failed_step = Params.whole(step.get("index", i))
	var run: Dictionary = {
		"kind": "scenario",
		"name": name,
		"passed": completed and all_ok and errors.is_empty() and failure_info.is_empty(),
		"completed": completed,
		"started_at": started_at,
		"duration_ms": Time.get_ticks_msec() - started_msec,
		"scene": scene,
		"started_game": started_game,
		"steps": steps,
		"errors": errors,
		"screenshots": body.get("screenshots", []),
	}
	if body.has("released_at_end"):
		run["released_at_end"] = body["released_at_end"]
	if body.has("ended_by"):
		run["ended_by"] = body["ended_by"]
	if failed_step >= 0:
		run["failed_step"] = failed_step
		var failed: Dictionary = steps[_step_position(steps, failed_step)]
		run["failure"] = failed.get("failure", {})
	elif not failure_info.is_empty():
		run["failure"] = failure_info
	elif not errors.is_empty():
		var first: Dictionary = errors[0]
		run["failure"] = {"code": "script_error", "message": "The game logged %d error%s: %s" % [errors.size(), "" if errors.size() == 1 else "s", str(first.get("message", ""))]}
	if not failure_info.is_empty() and not run.has("error"):
		run["error"] = failure_info
	return run


static func _step_position(steps: Array, index: int) -> int:
	for i: int in steps.size():
		var step: Dictionary = steps[i]
		if Params.whole(step.get("index", i)) == index:
			return i
	return 0


# --- run_stress_test ---------------------------------------------------------------


func run_stress_test(params: Dictionary) -> Variant:
	var name_param: Variant = Params.optional_string(params, "name", "stress test")
	if name_param is Errors.McpError:
		return name_param
	var duration: int = _number(params, "duration_ms", 5000, MAX_STRESS_MS)
	var started_at: String = Time.get_datetime_string_from_system(true)
	var game_params: Dictionary = _without(params, ["name"])
	var break_errors: Array = []
	var result: Variant = await _call("run_stress_test", game_params, duration * 2 + CALL_TIMEOUT_MS + MARGIN_MS, _break_resumer(break_errors), true)
	if result is Errors.McpError:
		return result
	var out: Dictionary = result
	if out.get("$partial") == true:
		var body: Dictionary = out["body"]
		var err: Errors.McpError = out["error"]
		out = {"completed": false, "ended_by": out["ended_by"], "error": err.to_dict(), "progress": body, "errors": [], "budget": {"passed": false, "violations": []}}
	else:
		out["completed"] = true
	var errors: Array = out.get("errors", [])
	for extra: Dictionary in break_errors:
		var known: bool = false
		for seen: Variant in errors:
			var seen_dict: Dictionary = seen if seen is Dictionary else {}
			if str(seen_dict.get("message", "")) == str(extra["message"]):
				known = true
		if not known:
			errors.append(extra)
	out["errors"] = errors
	var budget: Dictionary = out.get("budget", {})
	out["kind"] = "stress"
	out["name"] = name_param
	out["started_at"] = started_at
	out["passed"] = out["completed"] == true and budget.get("passed") == true and errors.is_empty()
	_store(out)
	return out


# --- get_test_report ---------------------------------------------------------------


## Returns {"format", "totals", "runs" (json), "report" (markdown and
## junit text), "path"?, "cleared"?}.
func get_test_report(params: Dictionary) -> Variant:
	var format: Variant = Params.optional_enum(params, "format", "json", FORMATS)
	if format is Errors.McpError:
		return format
	var save_path: Variant = DataFiles.save_path_param(params, "save_path", REPORT_EXTENSIONS[str(format)])
	if save_path is Errors.McpError:
		return save_path
	var clear: Variant = Params.optional_bool(params, "clear", false)
	if clear is Errors.McpError:
		return clear
	var last: Variant = Params.optional_int(params, "last", 0, 0, MAX_RUNS)
	if last is Errors.McpError:
		return last
	var runs: Array = _runs.duplicate()
	if Params.whole(last) > 0 and runs.size() > Params.whole(last):
		runs = runs.slice(runs.size() - Params.whole(last))
	var totals: Dictionary = totals_of(runs)
	var out: Dictionary = {"format": format, "totals": totals, "generated_at": Time.get_datetime_string_from_system(true)}
	var text: String = ""
	match str(format):
		"json":
			out["runs"] = runs
			text = JSON.stringify({"generated_at": out["generated_at"], "totals": totals, "runs": runs}, "\t", false)
		"markdown":
			text = markdown(runs, totals)
			out["report"] = text
		_:
			text = junit(runs)
			out["report"] = text
	if not str(save_path).is_empty():
		var written: Errors.McpError = await DataFiles.write_text(str(save_path), text)
		if written != null:
			return written
		out["path"] = save_path
	if clear == true:
		out["cleared"] = _runs.size()
		_runs.clear()
	return out


static func totals_of(runs: Array) -> Dictionary:
	var passed: int = 0
	var scenarios: int = 0
	var stress: int = 0
	var steps: int = 0
	var failed_steps: int = 0
	for run: Dictionary in runs:
		if run.get("passed") == true:
			passed += 1
		if run.get("kind") == "scenario":
			scenarios += 1
			var list: Array = run.get("steps", [])
			steps += list.size()
			for step: Dictionary in list:
				if step.get("ok") != true:
					failed_steps += 1
		else:
			stress += 1
	return {"runs": runs.size(), "passed": passed, "failed": runs.size() - passed, "scenarios": scenarios, "stress_tests": stress, "steps": steps, "failed_steps": failed_steps}


static func _failure_text(run: Dictionary) -> String:
	if run.get("failure") is Dictionary:
		var failure: Dictionary = run["failure"]
		return str(failure.get("message", ""))
	if run.get("kind") == "stress":
		var budget: Dictionary = run.get("budget", {})
		var parts: PackedStringArray = PackedStringArray()
		for violation: Dictionary in budget.get("violations", []):
			parts.append(str(violation.get("message", "")))
		var errors: Array = run.get("errors", [])
		if not errors.is_empty():
			var first: Dictionary = errors[0]
			parts.append("%d game error%s: %s" % [errors.size(), "" if errors.size() == 1 else "s", str(first.get("message", ""))])
		if run.get("error") is Dictionary:
			var err: Dictionary = run["error"]
			parts.append(str(err.get("message", "")))
		return " ".join(parts)
	return ""


static func _md(text: String) -> String:
	return text.replace("|", "\\|").replace("\n", " ")


static func markdown(runs: Array, totals: Dictionary) -> String:
	var lines: PackedStringArray = PackedStringArray()
	lines.append("# Test report")
	lines.append("")
	lines.append("%d run%s: %d passed, %d failed (%d scenario%s, %d stress test%s)." % [
		totals["runs"], "" if Params.whole(totals["runs"]) == 1 else "s", totals["passed"], totals["failed"],
		totals["scenarios"], "" if Params.whole(totals["scenarios"]) == 1 else "s",
		totals["stress_tests"], "" if Params.whole(totals["stress_tests"]) == 1 else "s",
	])
	if runs.is_empty():
		lines.append("")
		lines.append("No scenarios or stress tests have run in this editor session.")
	for run: Dictionary in runs:
		lines.append("")
		lines.append("## %s %s: %s" % ["PASS" if run.get("passed") == true else "FAIL", "Scenario" if run.get("kind") == "scenario" else "Stress test", _md(str(run.get("name", "")))])
		lines.append("")
		lines.append("Run %s at %s, %s ms." % [str(run.get("id", "")), str(run.get("started_at", "")), str(run.get("duration_ms", ""))])
		var failure: String = _failure_text(run)
		if run.get("passed") != true and not failure.is_empty():
			lines.append("")
			lines.append("Failure%s: %s" % [" at step %s" % str(run["failed_step"]) if run.has("failed_step") else "", _md(failure)])
		if run.get("kind") == "scenario":
			var steps: Array = run.get("steps", [])
			if not steps.is_empty():
				lines.append("")
				lines.append("| Step | Kind | Result | ms | Detail |")
				lines.append("| --- | --- | --- | --- | --- |")
				for step: Dictionary in steps:
					var detail: String = ""
					if step.get("failure") is Dictionary:
						var step_failure: Dictionary = step["failure"]
						detail = str(step_failure.get("message", ""))
					lines.append("| %s | %s | %s | %s | %s |" % [str(step.get("index", "")), str(step.get("kind", "")), "ok" if step.get("ok") == true else "FAILED", str(step.get("duration_ms", "")), _md(detail)])
		else:
			var fps: Dictionary = run.get("fps", {})
			var frame_ms: Dictionary = run.get("frame_ms", {})
			var memory: Dictionary = run.get("memory", {})
			var nodes: Dictionary = run.get("nodes", {})
			lines.append("")
			lines.append("- fps avg %s, min %s; frame ms p50 %s, p95 %s, max %s" % [str(fps.get("avg", "")), str(fps.get("min", "")), str(frame_ms.get("p50", "")), str(frame_ms.get("p95", "")), str(frame_ms.get("max", ""))])
			lines.append("- memory %s to %s MB (peak %s); nodes %s to %s (peak %s); seed %s" % [str(memory.get("start", "")), str(memory.get("end", "")), str(memory.get("peak", "")), str(nodes.get("start", "")), str(nodes.get("end", "")), str(nodes.get("peak", "")), str(run.get("seed", ""))])
		var errors: Array = run.get("errors", [])
		if not errors.is_empty():
			lines.append("")
			lines.append("Game errors:")
			for error: Dictionary in errors:
				var where: String = ""
				if not str(error.get("file", "")).is_empty():
					where = " (%s:%s)" % [str(error["file"]), str(error.get("line", ""))]
				lines.append("- %s%s" % [_md(str(error.get("message", ""))), where])
		var shots: Array = run.get("screenshots", [])
		if not shots.is_empty():
			lines.append("")
			lines.append("Screenshots:")
			for shot: Dictionary in shots:
				lines.append("- %s" % str(shot.get("path", "")))
	return "\n".join(lines) + "\n"


static func _xml(text: String) -> String:
	return text.xml_escape(true)


static func _seconds(ms: Variant) -> String:
	return "%.3f" % (Params.num(ms) / 1000.0 if (ms is int or ms is float) else 0.0)


static func junit(runs: Array) -> String:
	var lines: PackedStringArray = PackedStringArray()
	var total_tests: int = 0
	var total_failures: int = 0
	var total_time: float = 0.0
	var suites: PackedStringArray = PackedStringArray()
	for run: Dictionary in runs:
		var cases: PackedStringArray = PackedStringArray()
		var failures: int = 0
		var suite_name: String = "%s: %s" % [str(run.get("kind", "")), str(run.get("name", ""))]
		if run.get("kind") == "scenario":
			var steps: Array = run.get("steps", [])
			for step: Dictionary in steps:
				var case_name: String = "step %s: %s" % [str(step.get("index", "")), str(step.get("kind", ""))]
				var case_text: String = "    <testcase classname=\"%s\" name=\"%s\" time=\"%s\"" % [_xml(suite_name), _xml(case_name), _seconds(step.get("duration_ms", 0))]
				if step.get("ok") == true:
					cases.append(case_text + "/>")
				else:
					failures += 1
					var failure: Dictionary = step.get("failure", {})
					cases.append(case_text + ">")
					cases.append("      <failure type=\"%s\" message=\"%s\">%s</failure>" % [_xml(str(failure.get("code", "failed"))), _xml(str(failure.get("message", ""))), _xml(JSON.stringify(failure))])
					cases.append("    </testcase>")
			# A run that failed without a failed step (the game exited, errors
			# between steps) gets one testcase for the whole scenario.
			var errors: Array = run.get("errors", [])
			if failures == 0 and run.get("passed") != true:
				var whole_case: String = "    <testcase classname=\"%s\" name=\"scenario\" time=\"%s\">" % [_xml(suite_name), _seconds(run.get("duration_ms", 0))]
				cases.append(whole_case)
				failures += 1
				var message: String = _failure_text(run)
				if not errors.is_empty() and message.is_empty():
					message = "The game logged errors."
				cases.append("      <failure type=\"%s\" message=\"%s\">%s</failure>" % ["script_error" if not errors.is_empty() else "incomplete", _xml(message), _xml(JSON.stringify(errors))])
				cases.append("    </testcase>")
		else:
			var case_line: String = "    <testcase classname=\"%s\" name=\"budget\" time=\"%s\"" % [_xml(suite_name), _seconds(run.get("duration_ms", 0))]
			if run.get("passed") == true:
				cases.append(case_line + "/>")
			else:
				failures += 1
				cases.append(case_line + ">")
				cases.append("      <failure type=\"budget\" message=\"%s\">%s</failure>" % [_xml(_failure_text(run)), _xml(JSON.stringify(run.get("budget", {})))])
				cases.append("    </testcase>")
		var count: int = 0
		for line: String in cases:
			if line.begins_with("    <testcase"):
				count += 1
		total_tests += count
		total_failures += failures
		total_time += Params.num(run.get("duration_ms", 0)) / 1000.0
		var errors_text: String = ""
		var run_errors: Array = run.get("errors", [])
		if not run_errors.is_empty():
			var texts: PackedStringArray = PackedStringArray()
			for error: Dictionary in run_errors:
				texts.append("%s (%s:%s)" % [str(error.get("message", "")), str(error.get("file", "")), str(error.get("line", ""))])
			errors_text = "\n    <system-err>%s</system-err>" % _xml("\n".join(texts))
		suites.append("  <testsuite name=\"%s\" tests=\"%d\" failures=\"%d\" errors=\"0\" time=\"%s\" timestamp=\"%s\">\n%s%s\n  </testsuite>" % [
			_xml(suite_name), count, failures, _seconds(run.get("duration_ms", 0)), _xml(str(run.get("started_at", ""))), "\n".join(cases), errors_text,
		])
	lines.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
	lines.append("<testsuites name=\"godot-mcp-max\" tests=\"%d\" failures=\"%d\" errors=\"0\" time=\"%.3f\">" % [total_tests, total_failures, total_time])
	for suite: String in suites:
		lines.append(suite)
	lines.append("</testsuites>")
	return "\n".join(lines) + "\n"
