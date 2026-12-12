@tool
extends RefCounted
## Test-support methods. Registered only when the editor runs with
## GODOT_MCP_MAX_TEST=1; otherwise they do not exist (unknown_method).

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const JsonSafe := preload("res://addons/godot_mcp_max/core/json_safe.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")

const MAX_SLEEP_SECONDS: float = 600.0

var _log_buffer: LogBuffer = null


func _init(log_buffer: LogBuffer) -> void:
	_log_buffer = log_buffer


func register(router: CommandRouter) -> void:
	router.register("internal.echo", echo)
	router.register("internal.sleep", sleep)
	router.register("internal.fail", fail)
	router.register("internal.get_logs", get_logs)
	router.register("internal.quit", quit_editor)
	router.register("internal.codec_samples", codec_samples)
	router.register("internal.rescan", rescan)
	router.register("internal.editor_paths", editor_paths)


## The folders the editor reads and writes outside the project:
## {"config_dir", "data_dir", "cache_dir", "settings_file", "user_data_dir",
## "os_config_dir", "os_data_dir", "os_cache_dir"}. Tests use it to check that
## the editor runs with the isolated home folder.
func editor_paths(_params: Dictionary) -> Variant:
	var paths: EditorPaths = EditorInterface.get_editor_paths()
	var settings: EditorSettings = EditorInterface.get_editor_settings()
	return {
		"config_dir": paths.get_config_dir(),
		"data_dir": paths.get_data_dir(),
		"cache_dir": paths.get_cache_dir(),
		"settings_file": settings.resource_path,
		"user_data_dir": OS.get_user_data_dir(),
		"os_config_dir": OS.get_config_dir(),
		"os_data_dir": OS.get_data_dir(),
		"os_cache_dir": OS.get_cache_dir(),
	}


## Returns {value} unchanged.
func echo(params: Dictionary) -> Variant:
	if not params.has("value"):
		return Errors.invalid_params("internal.echo needs a value.")
	return {"value": params["value"]}


## Waits the given number of seconds, then returns {slept}.
func sleep(params: Dictionary) -> Variant:
	var raw: Variant = params.get("seconds")
	if not (raw is float or raw is int):
		return Errors.invalid_params("internal.sleep needs seconds as a number.")
	var seconds: float = _to_float(raw)
	if seconds < 0.0 or seconds > MAX_SLEEP_SECONDS:
		return Errors.invalid_params("seconds must be between 0 and %d." % int(MAX_SLEEP_SECONDS))
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	if seconds > 0.0:
		await tree.create_timer(seconds, true, false, true).timeout
	return {"slept": seconds}


## Fails on purpose. mode: "error" returns a structured error, "bad_return"
## returns a non-Dictionary, "script_error" hits a runtime script error.
func fail(params: Dictionary) -> Variant:
	var mode: Variant = params.get("mode")
	match mode:
		"error":
			return Errors.internal("Deliberate failure requested by internal.fail.", "This method exists for tests.")
		"bad_return":
			return 42
		"script_error":
			var empty: Dictionary = {}
			var missing: Object = empty.get("missing")
			# Calling a method on null is a runtime error; the handler stops here.
			missing.call("deliberate_script_error")
			return {"unreachable": true}
		_:
			return Errors.invalid_params(
				"Unknown mode: %s" % str(mode), "Use one of: error, bad_return, script_error."
			)


## Returns log entries with a sequence number greater than since.
func get_logs(params: Dictionary) -> Variant:
	var raw: Variant = params.get("since", 0)
	if not (raw is float or raw is int):
		return Errors.invalid_params("since must be a number.")
	# Every entry the editor logged, also the ones clear_output hid; game
	# output only when include_game is set (the test harness checks editor
	# errors, and some tests provoke errors in games on purpose).
	var result: Dictionary = _log_buffer.get_since(int(_to_float(raw)), true)
	if params.get("include_game") != true:
		var entries: Array = result["entries"]
		result["entries"] = entries.filter(func(entry: Dictionary) -> bool: return entry.get("source") != LogBuffer.SOURCE_GAME)
	return result


## Asks the editor to quit normally, after this response has been sent. Lets
## tests observe a clean shutdown; operating-system signals end the editor
## without running plugin cleanup.
func quit_editor(_params: Dictionary) -> Variant:
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	_quit_later.call_deferred(tree)
	return {"quitting": true}


func _quit_later(tree: SceneTree) -> void:
	# Two frames, so the response frame is flushed to the socket first.
	await tree.process_frame
	await tree.process_frame
	tree.quit()


static func _to_float(value: Variant) -> float:
	if value is float:
		var f: float = value
		return f
	if value is int:
		var i: int = value
		return float(i)
	return 0.0


## Starts a full rescan of the project files and returns at once, while the
## scan is still running. Lets tests check that file tools wait for it.
func rescan(_params: Dictionary) -> Variant:
	var efs: EditorFileSystem = EditorInterface.get_resource_filesystem()
	efs.scan()
	return {"scanning": efs.is_scanning()}


## Builds one engine value per row of the value encoding table and returns,
## for each sample name: {"value": VariantCodec.encode(v), "type":
## VariantCodec.type_name(v), "via_json_safe": the same value after a
## JsonSafe.encode / decode round trip}. Temporary nodes and resources are
## freed before returning.
func codec_samples(_params: Dictionary) -> Variant:
	# The node samples need the scene the editor opens when its first scan
	# ends, which on a slow machine comes after the endpoint file.
	var not_started: Errors.McpError = await EditorFiles.wait_for_startup()
	if not_started != null:
		return not_started
	var temporary: Array[Object] = []
	var samples: Dictionary = {}
	samples["null"] = null
	samples["bool"] = true
	samples["int"] = -42
	samples["float"] = 1.5
	samples["float_inf"] = INF
	samples["float_nan"] = NAN
	samples["string"] = "text \"quoted\""
	samples["string_name"] = &"a_name"
	samples["node_path"] = NodePath("Parent/Child:position")
	samples["array"] = [1, "two", [3.5, null], {"k": false}]
	var typed: Array[int] = [1, 2, 3]
	samples["typed_array"] = typed
	samples["packed_byte_array"] = PackedByteArray([0, 1, 255])
	var big_bytes: PackedByteArray = PackedByteArray()
	big_bytes.resize(300)
	samples["packed_byte_array_large"] = big_bytes
	var limit_bytes: PackedByteArray = PackedByteArray()
	limit_bytes.resize(VariantCodec.MAX_INLINE_BYTES)
	samples["packed_byte_array_limit"] = limit_bytes
	samples["packed_int32_array"] = PackedInt32Array([1, -2])
	samples["packed_int64_array"] = PackedInt64Array([9007199254740991])
	samples["packed_float32_array"] = PackedFloat32Array([0.5, INF])
	samples["packed_float64_array"] = PackedFloat64Array([0.25])
	samples["packed_string_array"] = PackedStringArray(["a", "b"])
	samples["packed_vector2_array"] = PackedVector2Array([Vector2(1, 2)])
	samples["packed_vector3_array"] = PackedVector3Array([Vector3(1, 2, 3)])
	samples["packed_vector4_array"] = PackedVector4Array([Vector4(1, 2, 3, 4)])
	samples["packed_color_array"] = PackedColorArray([Color(1, 0, 0, 1)])
	samples["dictionary"] = {"s": 1, 2: "int key", &"sn": [true], Vector2(1, 2): "vector key", "nested": {"x": null}}
	var typed_dict: Dictionary[String, int] = {"a": 1}
	samples["typed_dictionary"] = typed_dict
	samples["vector2"] = Vector2(1, 2.5)
	samples["vector2i"] = Vector2i(1, 2)
	samples["vector3"] = Vector3(1, 2, 3)
	samples["vector3i"] = Vector3i(1, 2, 3)
	samples["vector4"] = Vector4(1, 2, 3, 4)
	samples["vector4i"] = Vector4i(1, 2, 3, 4)
	samples["rect2"] = Rect2(0, 0, 10, 20)
	samples["rect2i"] = Rect2i(0, 0, 10, 20)
	samples["color"] = Color(1, 0, 0, 1)
	samples["quaternion"] = Quaternion(0, 0, 0, 1)
	samples["basis"] = Basis.IDENTITY
	samples["transform2d"] = Transform2D.IDENTITY
	samples["transform3d"] = Transform3D.IDENTITY
	samples["plane"] = Plane(0, 1, 0, 2)
	samples["aabb"] = AABB(Vector3(0, 0, 0), Vector3(1, 2, 3))
	samples["projection"] = Projection.IDENTITY

	samples["resource_with_path"] = load("res://resources/materials/red.tres")
	var shape: BoxShape3D = BoxShape3D.new()
	samples["resource_without_path"] = shape
	var builtin: BoxShape3D = BoxShape3D.new()
	builtin.resource_path = "res://main.tscn::BoxShape3D_codec"
	samples["resource_builtin"] = builtin

	var root: Node = EditorInterface.get_edited_scene_root()
	samples["has_edited_scene"] = root != null
	if root != null:
		samples["node_scene_root"] = root
		var child: Node3D = Node3D.new()
		child.name = "CodecProbe"
		root.add_child(child)
		temporary.append(child)
		samples["node_in_scene"] = child
	var outside: Node = EditorInterface.get_base_control()
	samples["node_outside_scene"] = outside
	var detached: Node = Node.new()
	temporary.append(detached)
	samples["node_detached"] = detached

	samples["object"] = RefCounted.new()
	var freed: Object = Object.new()
	freed.free()
	samples["object_freed"] = freed
	samples["callable"] = Callable(outside, "get_name")
	samples["callable_lambda"] = func() -> void: pass
	samples["signal"] = Signal(outside, "ready")
	samples["rid_empty"] = RID()
	samples["rid"] = shape.get_rid()

	var deep: Array = []
	var cursor: Array = deep
	for i: int in 40:
		var next: Array = []
		cursor.append(next)
		cursor = next
	samples["deep_array"] = deep
	var cyclic: Array = [1]
	cyclic.append(cyclic)
	samples["cyclic_array"] = cyclic
	var cyclic_dict: Dictionary = {"a": 1}
	cyclic_dict["self"] = cyclic_dict
	samples["cyclic_dictionary"] = cyclic_dict

	var out: Dictionary = {}
	for name: String in samples:
		var value: Variant = samples[name]
		var via: Dictionary = JsonSafe.decode(JsonSafe.encode(value))
		out[name] = {
			"value": VariantCodec.encode(value),
			"type": VariantCodec.type_name(value),
			"via_json_safe": via.get("value"),
		}

	# Break the cycles so the containers can be freed.
	cyclic.clear()
	cyclic_dict.clear()
	for obj: Object in temporary:
		var node: Node = obj as Node
		if node != null and node.get_parent() != null:
			node.get_parent().remove_child(node)
		obj.free()
	return {"samples": out}
