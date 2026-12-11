@tool
extends RefCounted
## Names and sampling of Performance monitors, shared by
## get_performance_monitors (in the game) and get_editor_performance (in the
## editor). No editor classes are used, so the game can load it.
##
## Every built-in monitor is reachable by its constant name in lower case
## ("time_fps", "object_node_count"), and the common ones also by a short
## alias ("fps", "node_count"). physics_active_objects is the sum of the 2D
## and 3D counts. Custom monitors (Performance.add_custom_monitor) are named
## as registered ("game/enemies").

const DEFAULT_MONITORS: PackedStringArray = [
	"fps", "process_time", "physics_process_time", "memory_static", "object_count", "node_count",
	"orphan_node_count", "render_draw_calls", "physics_active_objects",
]
const ALIASES: Dictionary[String, String] = {
	"fps": "time_fps",
	"process_time": "time_process",
	"physics_process_time": "time_physics_process",
	"navigation_process_time": "time_navigation_process",
	"node_count": "object_node_count",
	"resource_count": "object_resource_count",
	"orphan_node_count": "object_orphan_node_count",
	"render_objects": "render_total_objects_in_frame",
	"render_primitives": "render_total_primitives_in_frame",
	"render_draw_calls": "render_total_draw_calls_in_frame",
	"video_memory": "render_video_mem_used",
	"texture_memory": "render_texture_mem_used",
	"buffer_memory": "render_buffer_mem_used",
}
const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")

const SUM_PHYSICS: String = "physics_active_objects"
const MAX_SAMPLES: int = 120
const MAX_NAMES: int = 100
const MAX_SUGGESTIONS: int = 5


## Built-in monitor names (lower-case constant names) to their ids.
static func builtin_ids() -> Dictionary:
	var out: Dictionary = {}
	for constant: String in ClassDB.class_get_enum_constants("Performance", "Monitor", true):
		if constant == "MONITOR_MAX":
			continue
		out[constant.to_lower()] = ClassDB.class_get_integer_constant("Performance", constant)
	return out


## Every name a caller may ask for: aliases, constant names, the physics sum
## and the custom monitors, sorted.
static func known_names() -> PackedStringArray:
	var names: PackedStringArray = PackedStringArray(builtin_ids().keys())
	names.append_array(PackedStringArray(ALIASES.keys()))
	names.append(SUM_PHYSICS)
	for custom: StringName in Performance.get_custom_monitor_names():
		names.append(str(custom))
	names.sort()
	return names


## Checks the requested names. Returns {"names": PackedStringArray} or
## {"unknown": name, "suggestions": [...]}.
static func check_names(requested: PackedStringArray) -> Dictionary:
	var ids: Dictionary = builtin_ids()
	var customs: Array[StringName] = Performance.get_custom_monitor_names()
	for name: String in requested:
		if ids.has(name) or ALIASES.has(name) or name == SUM_PHYSICS or customs.has(StringName(name)):
			continue
		return {"unknown": name, "suggestions": suggest(name, known_names())}
	return {"names": requested}


## The names to sample when the caller gave none: the default set plus every
## custom monitor.
static func default_names() -> PackedStringArray:
	var names: PackedStringArray = DEFAULT_MONITORS.duplicate()
	for custom: StringName in Performance.get_custom_monitor_names():
		names.append(str(custom))
	return names


static func custom_names() -> Array:
	var out: Array = []
	for custom: StringName in Performance.get_custom_monitor_names():
		out.append(str(custom))
	return out


## One sample: name -> float (null for a custom monitor that returned
## something that is not a number).
static func sample(names: PackedStringArray) -> Dictionary:
	var ids: Dictionary = builtin_ids()
	var out: Dictionary = {}
	for name: String in names:
		var key: String = ALIASES.get(name, name)
		if name == SUM_PHYSICS:
			out[name] = Performance.get_monitor(Performance.PHYSICS_2D_ACTIVE_OBJECTS) + Performance.get_monitor(Performance.PHYSICS_3D_ACTIVE_OBJECTS)
		elif ids.has(key):
			var id: int = ids[key]
			out[name] = Performance.get_monitor(id as Performance.Monitor)
		elif Performance.has_custom_monitor(StringName(name)):
			var value: Variant = Performance.get_custom_monitor(StringName(name))
			if value is float or value is int:
				out[name] = Params.num(value)
			else:
				out[name] = null
		else:
			out[name] = null
	return out


## Folds samples into name -> {"min", "max", "mean"}.
static func summarize(samples: Array[Dictionary], names: PackedStringArray) -> Dictionary:
	var out: Dictionary = {}
	for name: String in names:
		var count: int = 0
		var total: float = 0.0
		var low: float = INF
		var high: float = -INF
		for item: Dictionary in samples:
			var value: Variant = item.get(name)
			if not (value is float or value is int):
				continue
			var number: float = Params.num(value)
			count += 1
			total += number
			low = minf(low, number)
			high = maxf(high, number)
		if count > 0:
			# Rounding in the sum can put the mean just outside [min, max]
			# when every sample is the same value.
			out[name] = {"min": low, "max": high, "mean": clampf(total / count, low, high)}
		else:
			out[name] = null
	return out


## Up to five known names that look like name.
static func suggest(name: String, names: PackedStringArray) -> Array:
	var scored: Array = []
	var wanted: String = name.to_lower()
	for candidate: String in names:
		var score: float = wanted.similarity(candidate)
		if candidate.contains(wanted) and wanted.length() >= 3:
			score = maxf(score, 0.5)
		# Typos in short names ("fsp") share no letter pairs with the name.
		if edit_distance(wanted, candidate) <= maxi(1, floori(wanted.length() / 4.0)):
			score = maxf(score, 0.6)
		if score > 0.3:
			scored.append([score, candidate])
	scored.sort_custom(func(a: Array, b: Array) -> bool:
		var sa: float = a[0]
		var sb: float = b[0]
		return sa > sb if sa != sb else str(a[1]) < str(b[1]))
	var out: Array = []
	for item: Array in scored.slice(0, MAX_SUGGESTIONS):
		out.append(item[1])
	return out


## Validates monitors and samples. Returns {"names", "samples"} or an error.
static func sampling_params(params: Dictionary) -> Variant:
	var requested: Variant = Params.optional_string_array(params, "monitors", PackedStringArray(), MAX_NAMES)
	if requested is Errors.McpError:
		return requested
	var samples: Variant = Params.optional_int(params, "samples", 1, 1, MAX_SAMPLES)
	if samples is Errors.McpError:
		return samples
	var names: PackedStringArray = requested
	if names.is_empty():
		names = default_names()
	var check: Dictionary = check_names(names)
	if check.has("unknown"):
		var suggestions: Array = check["suggestions"]
		var hint: String = "Known names include %s." % ", ".join(DEFAULT_MONITORS)
		if not suggestions.is_empty():
			hint = "Did you mean %s?" % ", ".join(PackedStringArray(suggestions))
		return Errors.invalid_params(
			"Unknown monitor %s." % check["unknown"], hint,
			{"monitor": check["unknown"], "suggestions": suggestions, "known": Array(known_names())}
		)
	return {"names": names, "samples": samples}


## Samples once per frame. Returns {"monitors", "frames", "custom_monitors"}.
static func sample_monitors(names: PackedStringArray, samples: int) -> Dictionary:
	if samples <= 1:
		return {"monitors": sample(names), "frames": 1, "custom_monitors": custom_names()}
	var taken: Array[Dictionary] = []
	var main_loop: SceneTree = Engine.get_main_loop() as SceneTree
	for i: int in samples:
		if i > 0:
			await main_loop.process_frame
		taken.append(sample(names))
	return {"monitors": summarize(taken, names), "frames": samples, "custom_monitors": custom_names()}


## Edits (insert, delete, replace, swap two neighbours) that turn a into b.
static func edit_distance(a: String, b: String) -> int:
	var rows: Array[PackedInt32Array] = []
	for i: int in a.length() + 1:
		var row: PackedInt32Array = PackedInt32Array()
		row.resize(b.length() + 1)
		row[0] = i
		rows.append(row)
	for j: int in b.length() + 1:
		rows[0][j] = j
	for i: int in range(1, a.length() + 1):
		for j: int in range(1, b.length() + 1):
			var cost: int = 0 if a[i - 1] == b[j - 1] else 1
			var best: int = mini(mini(rows[i - 1][j] + 1, rows[i][j - 1] + 1), rows[i - 1][j - 1] + cost)
			if i > 1 and j > 1 and a[i - 1] == b[j - 2] and a[i - 2] == b[j - 1]:
				best = mini(best, rows[i - 2][j - 2] + 1)
			rows[i][j] = best
	return rows[a.length()][b.length()]
