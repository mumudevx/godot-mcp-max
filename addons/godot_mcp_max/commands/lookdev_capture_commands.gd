@tool
extends RefCounted
## Look-dev captures: capture_view_set, capture_turntable,
## capture_time_sequence, and the plugin side of capture_comparison and
## analyze_image (pixels of images and captures, marks, composed images).
##
## Every capture renders off screen (core/lookdev_render.gd) with a camera
## of its own, so the editor's view camera, the selection and the undo
## history are never touched. What a capture changes for the frames it
## draws is put back before the call returns: the editor's preview sun
## (hidden while drawing), particle and animation state
## (core/effect_time.gd), a light or sky turned for a turntable. Nothing is
## added to the edited scene.
##
## Images are composed here (core/image_sheet.gd: contact sheets with
## labels, split images) and written as PNG to save_path or to
## .godot/mcp_max/lookdev/ (the newest files are kept). The server reads
## them and returns them as image content. Pixel statistics and differences
## are computed by the server, which gets raw RGBA8 pixels written to
## .godot/mcp_max/tmp/ (lookdev_image_raw) and deletes them.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const LookdevView := preload("res://addons/godot_mcp_max/core/lookdev_view.gd")
const LookdevRender := preload("res://addons/godot_mcp_max/core/lookdev_render.gd")
const ImageSheet := preload("res://addons/godot_mcp_max/core/image_sheet.gd")
const EffectTime := preload("res://addons/godot_mcp_max/core/effect_time.gd")
const EditorCamera := preload("res://addons/godot_mcp_max/core/editor_camera.gd")
const GameSession := preload("res://addons/godot_mcp_max/core/game_session.gd")
const ScreenshotCommands := preload("res://addons/godot_mcp_max/commands/screenshot_commands.gd")

const LAYOUTS: PackedStringArray = ["sheet", "separate"]
const ENVIRONMENTS: PackedStringArray = ["scene", "neutral"]
const ROTATE_MODES: PackedStringArray = ["camera", "light"]
const DEFAULT_SIZE: Vector2i = Vector2i(512, 512)
const DEFAULT_MAX_SIZE: int = 1024
const MAX_TURNTABLE_FRAMES: int = 36
const MAX_TIMES: int = 36
const MAX_SECONDS: float = 60.0
const DEFAULT_TIME_FRAMES: int = 6
const MARK_DIR: String = "res://.godot/mcp_max/lookdev/marks"
const TMP_DIR: String = "res://.godot/mcp_max/tmp"
const GAME_CALL_MARGIN_MS: int = 20000

var _log_buffer: LogBuffer = null
var _session: GameSession = null
var _counter: int = 0


func _init(log_buffer: LogBuffer, session: GameSession) -> void:
	_log_buffer = log_buffer
	_session = session


func register(router: CommandRouter) -> void:
	router.register("capture_view_set", capture_view_set)
	router.register("capture_turntable", capture_turntable)
	router.register("capture_time_sequence", capture_time_sequence)
	router.register("lookdev_image_raw", lookdev_image_raw)
	router.register("lookdev_mark", lookdev_mark)
	router.register("lookdev_compose", lookdev_compose)


# --- shared input -------------------------------------------------------------


## Reads the inputs every capture takes and finds the scene and target.
## Returns {"root", "target" (Node3D or null), "target_label", "size",
## "layout", "max_size", "save_path", "environment"} or an error.
func _common(params: Dictionary, with_environment: bool = true, any_node: bool = false) -> Variant:
	var size: Variant = LookdevView.parse_size(params.get("size"), DEFAULT_SIZE)
	if size is Errors.McpError:
		return size
	var layout: Variant = Params.optional_enum(params, "layout", "sheet", LAYOUTS)
	if layout is Errors.McpError:
		return layout
	var max_size: Variant = Params.optional_int(params, "max_size", DEFAULT_MAX_SIZE, 16, 4096)
	if max_size is Errors.McpError:
		return max_size
	var save_path: Variant = ScreenshotCommands.save_path_param(params)
	if save_path is Errors.McpError:
		return save_path
	var environment: Variant = "scene"
	if with_environment:
		environment = Params.optional_enum(params, "environment", "scene", ENVIRONMENTS)
		if environment is Errors.McpError:
			return environment
	var target_param: Variant = Params.optional_string(params, "target", "")
	if target_param is Errors.McpError:
		return target_param
	var available: Variant = LookdevRender.check_available()
	if available is Errors.McpError:
		return available
	var scene: Variant = await _scene_root()
	if scene is Errors.McpError:
		return scene
	var root: Node = scene
	var target: Node3D = null
	var holder: Node = root
	var label: String = "."
	if not str(target_param).is_empty():
		var resolved: Variant = SceneAccess.resolve(root, str(target_param), "target")
		if resolved is Errors.McpError:
			return resolved
		holder = resolved
		label = SceneAccess.node_path(root, holder)
		if resolved is Node3D:
			target = resolved
		elif not any_node:
			return Errors.invalid_params(
				"target %s is a %s, not a 3D node; the look-dev captures frame 3D nodes." % [label, holder.get_class()],
				"Pass a Node3D (a mesh, a model's root, a particle system), or leave target out to frame the whole scene."
			)
	return {
		"root": root,
		"target": target,
		"holder": holder,
		"target_label": label,
		"size": size,
		"layout": layout,
		"max_size": max_size,
		"save_path": save_path,
		"environment": environment,
	}


## The edited scene's root when it has 3D nodes, or an error.
func _scene_root() -> Variant:
	var target: Variant = await SceneAccess.target({}, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	if not root is Node3D and root.find_children("*", "Node3D", true, false).is_empty():
		return Errors.invalid_params(
			"The edited scene %s has no 3D nodes; the look-dev captures render 3D scenes." % str(root.name),
			"Open a 3D scene with open_scene. For a 2D effect in a running game use capture_time_sequence with game: true, or capture_frames."
		)
	return root


## Notes about how a scene-environment capture differs from the editor's
## view.
static func _scene_notes(root: Node, environment: String) -> Array:
	var notes: Array = []
	if environment != "scene":
		notes.append("Neutral studio: a copy of the target without its lights, cameras and world environment, lit by a grey studio (key, fill and rim light that turn with the camera).")
		return notes
	var has_light: bool = false
	for light: Node in root.find_children("*", "Light3D", true, false):
		if (light as Node3D).is_visible_in_tree():
			has_light = true
			break
	if LookdevRender.preview_sun_on():
		notes.append("The editor's preview sun was left out, as the running game does not have it%s." % ("; the scene has no light of its own, so only its environment lights it" if not has_light else ""))
	if LookdevRender.preview_environment_on():
		notes.append("The scene has no WorldEnvironment: the capture uses the project's default environment (or none), as the running game does, not the editor's preview environment.")
	return notes


# --- output -------------------------------------------------------------------


## Writes the images as one labelled sheet or as separate files. Returns
## {"layout": {...}, "image_size", "images": [{"path", "absolute_path",
## "width", "height", "label"}], "saved"?} or an error.
static func _output(images: Array[Image], labels: PackedStringArray, layout: String, max_size: int, save_path: String, prefix: String) -> Variant:
	var written: Array = []
	var layout_info: Dictionary = {"kind": layout, "count": images.size()}
	if layout == "sheet":
		var cell: Vector2i = images[0].get_size()
		var columns: int = ImageSheet.columns_for(images.size())
		var sheet: Image = ImageSheet.sheet(images, labels, cell, columns)
		var fitted: Image = ImageSheet.fit(sheet, max_size)
		var scale: float = float(fitted.get_width()) / float(sheet.get_width())
		layout_info["columns"] = mini(columns, images.size())
		layout_info["rows"] = ceili(float(images.size()) / float(columns))
		layout_info["cell_size"] = [roundi(cell.x * scale), roundi(cell.y * scale)]
		layout_info["gap"] = snappedf(ImageSheet.GAP * scale, 0.01)
		layout_info["scale"] = snappedf(scale, 0.0001)
		var path: String = save_path if not save_path.is_empty() else ImageSheet.output_path(prefix)
		var info: Variant = await ImageSheet.write_png(fitted, path)
		if info is Errors.McpError:
			return info
		var entry: Dictionary = info
		entry["label"] = "sheet"
		written.append(entry)
	else:
		for i: int in images.size():
			var fitted: Image = ImageSheet.fit(images[i], max_size)
			var label: String = labels[i] if i < labels.size() else str(i)
			var path: String = ""
			if save_path.is_empty():
				path = ImageSheet.output_path(prefix, "_" + slug(label))
			else:
				path = "%s_%s.png" % [save_path.get_basename(), slug(label)]
			var info: Variant = await ImageSheet.write_png(fitted, path)
			if info is Errors.McpError:
				return info
			var entry: Dictionary = info
			entry["label"] = label
			written.append(entry)
	var first: Dictionary = written[0]
	var out: Dictionary = {"layout": layout_info, "image_size": [first["width"], first["height"]], "images": written}
	if not save_path.is_empty():
		var saved: Array = []
		for entry: Dictionary in written:
			saved.append(entry["path"])
		out["saved"] = saved
	return out


## The capture size of _common()'s result.
## The note a framed capture adds about what its bounds came from ("" for
## meshes and other geometry, the usual case).
static func framing_note_of(bounds: Dictionary) -> String:
	if str(bounds.get("source", "")) == "emitters":
		return "Framed to the particle emitters (no mesh or other geometry there): their emission shapes grown by how far a particle travels at its starting speed in its lifetime. Pass a view or camera distance to come closer or go further."
	return ""


static func size_of(common: Dictionary) -> Vector2i:
	var size: Vector2i = common["size"]
	return size


## A file name part from a label: lower case letters, digits and "_".
static func slug(label: String) -> String:
	var out: String = ""
	for character: String in label.to_lower():
		var code: int = character.unicode_at(0)
		var keep: bool = (code >= 97 and code <= 122) or (code >= 48 and code <= 57)
		if keep:
			out += character
		elif not out.ends_with("_"):
			out += "_"
	out = out.trim_prefix("_").trim_suffix("_")
	return out if not out.is_empty() else "image"


static func _merge(result: Dictionary, output: Dictionary) -> Dictionary:
	for key: Variant in output:
		result[key] = output[key]
	return result


# --- capture_view_set ---------------------------------------------------------


## Returns {"views": [{"name", "yaw", "pitch", "distance"}], "bounds",
## "target", "environment", "layout", "image_size", "images", "saved"?,
## "notes"}.
func capture_view_set(params: Dictionary) -> Variant:
	var views: Variant = LookdevView.parse_views(params.get("views"))
	if views is Errors.McpError:
		return views
	var orthogonal: Variant = Params.optional_bool(params, "orthogonal", false)
	if orthogonal is Errors.McpError:
		return orthogonal
	var overlays: Variant = Params.optional_bool(params, "overlays", false)
	if overlays is Errors.McpError:
		return overlays
	var common_value: Variant = await _common(params)
	if common_value is Errors.McpError:
		return common_value
	var common: Dictionary = common_value
	if overlays == true and common["environment"] == "neutral":
		return Errors.invalid_params("overlays shows the editor's gizmos and grid, which only exist with environment \"scene\".")
	var root: Node = common["root"]
	var target: Node3D = common["target"]
	var bounds: Dictionary = LookdevView.bounds(target if target != null else root)
	var overlays_on: bool = overlays == true
	var ortho: bool = orthogonal == true
	var renderer: LookdevRender = LookdevRender.new()
	var opened: Variant = renderer.open(root, target, size_of(common), str(common["environment"]), overlays_on)
	if opened is Errors.McpError:
		renderer.close()
		return opened
	var notes: Array = _scene_notes(root, str(common["environment"]))
	var images: Array[Image] = []
	var labels: PackedStringArray = []
	var described: Array = []
	var view_list: Array = views
	for view: Dictionary in view_list:
		var distance: float = renderer.place(LookdevView.center_of(bounds), LookdevView.radius_of(bounds), Params.num(view["yaw"]), Params.num(view["pitch"]), view["distance"], ortho)
		var captured: Variant = await renderer.capture()
		if captured is Errors.McpError:
			renderer.close()
			return captured
		images.append(captured)
		labels.append(str(view["name"]))
		described.append({"name": view["name"], "yaw": view["yaw"], "pitch": view["pitch"], "distance": snappedf(distance, 0.001)})
	renderer.close()
	var output: Variant = await _output(images, labels, str(common["layout"]), Params.whole(common["max_size"]), str(common["save_path"]), "views")
	if output is Errors.McpError:
		return output
	if not bounds["found"]:
		notes.append("%s has no visible geometry; the views are framed around its position." % common["target_label"])
	var framing_note: String = framing_note_of(bounds)
	if framing_note != "":
		notes.append(framing_note)
	var result: Dictionary = {
		"views": described,
		"bounds": LookdevView.bounds_json(bounds),
		"target": common["target_label"],
		"environment": common["environment"],
		"orthogonal": orthogonal,
		"notes": notes,
	}
	var output_info: Dictionary = output
	return _merge(result, output_info)


# --- capture_turntable --------------------------------------------------------


## Returns {"views": [{"name", "angle", "yaw", "pitch", "distance"}],
## "rotate", "turned"?, "bounds", "target", "environment", "layout",
## "image_size", "images", "saved"?, "notes"}.
func capture_turntable(params: Dictionary) -> Variant:
	var frames: Variant = Params.optional_int(params, "frames", 8, 1, MAX_TURNTABLE_FRAMES)
	if frames is Errors.McpError:
		return frames
	var pitch_raw: Variant = params.get("pitch", 20.0)
	if not (pitch_raw is float or pitch_raw is int) or Params.num(pitch_raw) < -89.0 or Params.num(pitch_raw) > 89.0:
		return Errors.invalid_params("pitch must be a number of degrees from -89 to 89.")
	var distance: Variant = params.get("distance")
	if distance != null and (not (distance is float or distance is int) or Params.num(distance) <= 0.0):
		return Errors.invalid_params("distance must be a positive number of metres.")
	var rotate: Variant = Params.optional_enum(params, "rotate", "camera", ROTATE_MODES)
	if rotate is Errors.McpError:
		return rotate
	var common_value: Variant = await _common(params)
	if common_value is Errors.McpError:
		return common_value
	var common: Dictionary = common_value
	var root: Node = common["root"]
	var target: Node3D = common["target"]
	var environment: String = common["environment"]
	var bounds: Dictionary = LookdevView.bounds(target if target != null else root)
	var center: Vector3 = bounds["center"]
	var pitch: float = Params.num(pitch_raw)
	var turn: Dictionary = {}
	if rotate == "light" and environment == "scene":
		turn = _turnable(root)
		if turn.is_empty():
			return Errors.invalid_params(
				"rotate \"light\" turns the scene's main light or its sky, and the scene has neither (no visible Light3D, no sky in a WorldEnvironment).",
				"Light the scene first (setup_light_rig or setup_lighting), or pass environment \"neutral\" to turn the studio's key light."
			)
	var renderer: LookdevRender = LookdevRender.new()
	var opened: Variant = renderer.open(root, target, size_of(common), environment, false)
	if opened is Errors.McpError:
		renderer.close()
		return opened
	var notes: Array = _scene_notes(root, environment)
	var images: Array[Image] = []
	var labels: PackedStringArray = []
	var described: Array = []
	var count: int = Params.whole(frames)
	var failure: Variant = null
	for i: int in count:
		var angle: float = 360.0 * i / count
		var yaw: float = angle if rotate == "camera" else 0.0
		if rotate == "light":
			if environment == "neutral":
				renderer.key_yaw = angle
			else:
				_turn(turn, center, angle)
			renderer.time_marker = angle / 180.0
		var used: float = renderer.place(center, LookdevView.radius_of(bounds), yaw, pitch, distance, false)
		var captured: Variant = await renderer.capture()
		if captured is Errors.McpError:
			failure = captured
			break
		images.append(captured)
		labels.append("%d deg" % roundi(angle))
		described.append({"name": "%d deg" % roundi(angle), "angle": snappedf(angle, 0.01), "yaw": yaw, "pitch": pitch, "distance": snappedf(used, 0.001)})
	if not turn.is_empty():
		_turn_back(turn)
	renderer.close()
	if failure != null:
		return failure
	var output: Variant = await _output(images, labels, str(common["layout"]), Params.whole(common["max_size"]), str(common["save_path"]), "turntable")
	if output is Errors.McpError:
		return output
	var turntable_note: String = framing_note_of(bounds)
	if turntable_note != "":
		notes.append(turntable_note)
	var result: Dictionary = {
		"views": described,
		"rotate": rotate,
		"bounds": LookdevView.bounds_json(bounds),
		"target": common["target_label"],
		"environment": environment,
		"notes": notes,
	}
	if rotate == "light":
		if environment == "neutral":
			result["turned"] = {"kind": "studio_key_light"}
		elif turn.get("kind") == "light":
			var light: Node = turn["node"]
			result["turned"] = {"kind": "light", "path": SceneAccess.node_path(root, light)}
		else:
			result["turned"] = {"kind": "sky"}
	var output_info: Dictionary = output
	return _merge(result, output_info)


## What a light turntable turns in the scene: {"kind": "light", "node",
## "transform"} for the first visible DirectionalLight3D (else the first
## visible Light3D), {"kind": "sky", "environment", "rotation"} for the sky
## of the world's environment, or {} when there is neither.
static func _turnable(root: Node) -> Dictionary:
	var first: Light3D = null
	for found: Node in [root] + root.find_children("*", "Light3D", true, false):
		if not found is Light3D or not (found as Node3D).is_visible_in_tree():
			continue
		if found is DirectionalLight3D:
			var sun: Node3D = found
			return {"kind": "light", "node": sun, "transform": sun.global_transform, "local": sun.transform}
		if first == null:
			first = found
	if first != null:
		return {"kind": "light", "node": first, "transform": first.global_transform, "local": first.transform}
	var world: World3D = EditorInterface.get_editor_viewport_3d(0).find_world_3d() if not LookdevRender.generated_mode() else null
	var environment: Environment = world.environment if world != null else null
	if environment != null and not LookdevRender.preview_environment_on() and environment.background_mode == Environment.BG_SKY and environment.sky != null:
		return {"kind": "sky", "environment": environment, "rotation": environment.sky_rotation}
	return {}


## Turns the light or sky angle degrees around the vertical axis through
## center, from where it was.
static func _turn(turn: Dictionary, center: Vector3, angle: float) -> void:
	var radians: float = deg_to_rad(angle)
	if turn["kind"] == "light":
		var light: Node3D = turn["node"]
		var original: Transform3D = turn["transform"]
		var spin: Transform3D = Transform3D(Basis(Vector3.UP, radians), Vector3.ZERO)
		var moved: Transform3D = Transform3D.IDENTITY.translated(center) * spin * Transform3D.IDENTITY.translated(-center) * original
		light.global_transform = moved
	else:
		var environment: Environment = turn["environment"]
		var rotation: Vector3 = turn["rotation"]
		environment.sky_rotation = rotation + Vector3(0.0, radians, 0.0)


static func _turn_back(turn: Dictionary) -> void:
	if turn["kind"] == "light":
		var light: Node3D = turn["node"]
		# The local transform as it was, bit for bit (setting the global one
		# again would round it through the parent's inverse).
		if is_instance_valid(light):
			light.transform = turn["local"]
	else:
		var environment: Environment = turn["environment"]
		environment.sky_rotation = turn["rotation"]


# --- capture_time_sequence ----------------------------------------------------


## The times of a sequence from times, or duration and frames, or the
## targets' natural length. Returns Array[float] or an error.
static func _times(params: Dictionary, natural: float) -> Variant:
	var out: Array[float] = []
	var raw: Variant = params.get("times")
	if raw != null:
		if params.get("duration") != null or params.get("frames") != null:
			return Errors.invalid_params("Pass times, or duration and frames, not both.")
		if not raw is Array:
			return Errors.invalid_params("times must be an array of seconds, for example [0, 0.1, 0.25, 0.5, 1].")
		var list: Array = raw
		if list.is_empty() or list.size() > MAX_TIMES:
			return Errors.invalid_params("times must hold 1 to %d values." % MAX_TIMES)
		for value: Variant in list:
			if not (value is float or value is int) or Params.num(value) < 0.0 or Params.num(value) > MAX_SECONDS:
				return Errors.invalid_params("times must hold seconds from 0 to %d; got %s." % [int(MAX_SECONDS), str(value)])
			out.append(Params.num(value))
		return out
	var frames: Variant = Params.optional_int(params, "frames", DEFAULT_TIME_FRAMES, 2, MAX_TIMES)
	if frames is Errors.McpError:
		return frames
	var duration_raw: Variant = params.get("duration")
	var duration: float = clampf(natural, 0.5, 10.0)
	if duration_raw != null:
		if not (duration_raw is float or duration_raw is int) or Params.num(duration_raw) <= 0.0 or Params.num(duration_raw) > MAX_SECONDS:
			return Errors.invalid_params("duration must be a number of seconds above 0 and at most %d." % int(MAX_SECONDS))
		duration = Params.num(duration_raw)
	var count: int = Params.whole(frames)
	for i: int in count:
		out.append(snappedf(duration * i / (count - 1), 0.0001))
	return out


static func _time_label(t: float) -> String:
	return "t %ss" % str(snappedf(t, 0.001))


## Returns {"frames": [{"time", "particles_alive"?, "actual_time"? (game)}],
## "targets": [{"path", "kind", "animation"?}], "camera", "source":
## "editor" | "game", "layout", "image_size", "images", "saved"?,
## "notes"}.
func capture_time_sequence(params: Dictionary) -> Variant:
	var game: Variant = Params.optional_bool(params, "game", false)
	if game is Errors.McpError:
		return game
	var animation: Variant = Params.optional_string(params, "animation", "")
	if animation is Errors.McpError:
		return animation
	# The times are checked before anything else (their default needs the
	# scene, so they are worked out again below).
	var checked_times: Variant = _times(params, 1.0)
	if checked_times is Errors.McpError:
		return checked_times
	if game == true:
		return await _game_time_sequence(params, str(animation))
	var camera_param: Variant = params.get("camera", "editor")
	var view: Variant = null
	if not _is_editor(camera_param):
		view = LookdevView.parse_view(camera_param, "camera")
		if view is Errors.McpError:
			return view
	var common_value: Variant = await _common(params, false, true)
	if common_value is Errors.McpError:
		return common_value
	var common: Dictionary = common_value
	var root: Node = common["root"]
	var target: Node3D = common["target"]
	var holder: Node = common["holder"]
	var targets: Array[Node] = []
	# Particles and players inside an instanced scene count too (an effect
	# saved as its own scene): their values are put back like the rest.
	for found: Node in EffectTime.collect(holder):
		if found == root or root.is_ancestor_of(found):
			targets.append(found)
	if targets.is_empty():
		return Errors.invalid_params(
			"%s holds no particle systems or AnimationPlayers to put at a time." % common["target_label"],
			"Pass the particle system, the AnimationPlayer or a node that holds them as target."
		)
	var animations: Dictionary = {}
	var described: Array = []
	var natural: float = 0.0
	for node: Node in targets:
		var entry: Dictionary = {"path": SceneAccess.node_path(root, node), "kind": node.get_class()}
		var name: String = ""
		if node is AnimationPlayer:
			var picked: Variant = EffectTime.animation_for(node as AnimationPlayer, str(animation), str(entry["path"]))
			if picked is Errors.McpError:
				return picked
			name = picked
			animations[node] = name
			entry["animation"] = name
		elif node is GPUParticles2D or node is CPUParticles2D:
			entry["note"] = "2D particles are not drawn in a 3D capture."
		natural = maxf(natural, EffectTime.natural_length(node, name))
		described.append(entry)
	var times: Variant = _times(params, natural)
	if times is Errors.McpError:
		return times
	var time_list: Array[float] = times
	# An AnimationPlayer has no place of its own: frame what it animates.
	var bounds: Dictionary = LookdevView.bounds(holder if holder is Node3D else root)
	var renderer: LookdevRender = LookdevRender.new()
	var opened: Variant = renderer.open(root, target, size_of(common), "scene", false)
	if opened is Errors.McpError:
		renderer.close()
		return opened
	var camera_info: Dictionary = {}
	if view == null:
		var editor_camera: Camera3D = EditorCamera.camera_3d()
		if editor_camera == null:
			renderer.close()
			return Errors.internal("The 3D editor viewport's camera was not found.")
		renderer.place_transform(editor_camera.global_transform, editor_camera.fov, editor_camera.projection == Camera3D.PROJECTION_ORTHOGONAL, editor_camera.size, editor_camera.near, editor_camera.far)
		camera_info = {"kind": "editor", "position": _vec(editor_camera.global_position), "rotation_degrees": _vec(editor_camera.global_rotation_degrees), "fov": editor_camera.fov}
	else:
		var picked_view: Dictionary = view
		var used: float = renderer.place(LookdevView.center_of(bounds), LookdevView.radius_of(bounds), Params.num(picked_view["yaw"]), Params.num(picked_view["pitch"]), picked_view["distance"], false)
		camera_info = {"kind": "view", "name": picked_view["name"], "yaw": picked_view["yaw"], "pitch": picked_view["pitch"], "distance": snappedf(used, 0.001)}
	var state: Array = EffectTime.snapshot(targets, animations)
	var images: Array[Image] = []
	var labels: PackedStringArray = []
	var frames: Array = []
	var failure: Variant = null
	for t: float in time_list:
		EffectTime.seek_all(targets, animations, t)
		renderer.time_marker = t
		var captured: Variant = await renderer.capture()
		if captured is Errors.McpError:
			failure = captured
			break
		images.append(captured)
		labels.append(_time_label(t))
		var frame: Dictionary = {"time": t}
		var alive: int = 0
		var has_particles: bool = false
		for node: Node in targets:
			if EffectTime.is_particles(node):
				has_particles = true
				alive += EffectTime.estimate_alive(node, t)
		if has_particles:
			frame["particles_alive"] = alive
		frames.append(frame)
	EffectTime.restore(state)
	renderer.close()
	if failure != null:
		return failure
	var output: Variant = await _output(images, labels, str(common["layout"]), Params.whole(common["max_size"]), str(common["save_path"]), "time")
	if output is Errors.McpError:
		return output
	var notes: Array = _scene_notes(root, "scene")
	var framed: bool = false
	if view != null:
		var framed_view: Dictionary = view
		framed = framed_view["distance"] == null
	if framed:
		var framing_note: String = framing_note_of(bounds)
		if framing_note != "":
			notes.append(framing_note)
	var result: Dictionary = {
		"frames": frames,
		"targets": described,
		"camera": camera_info,
		"source": "editor",
		"notes": notes,
	}
	if framed:
		result["framing"] = str(bounds.get("source", "geometry"))
	var output_info: Dictionary = output
	return _merge(result, output_info)


## True for the value "editor" (the editor's view camera); a view may also
## be a dictionary, which cannot be compared with a string.
static func _is_editor(value: Variant) -> bool:
	return value is String and value == "editor"


static func _vec(value: Vector3) -> Array:
	return [snappedf(value.x, 0.0001), snappedf(value.y, 0.0001), snappedf(value.z, 0.0001)]


## capture_time_sequence with game: true: the game restarts the effects and
## captures its frames at the times; they are composed here.
func _game_time_sequence(params: Dictionary, animation: String) -> Variant:
	if params.get("camera") != null and not _is_editor(params.get("camera")):
		return Errors.invalid_params("camera is not used with game: true: the game's own camera draws the frames.")
	var layout: Variant = Params.optional_enum(params, "layout", "sheet", LAYOUTS)
	if layout is Errors.McpError:
		return layout
	var max_size: Variant = Params.optional_int(params, "max_size", DEFAULT_MAX_SIZE, 16, 4096)
	if max_size is Errors.McpError:
		return max_size
	var size: Variant = LookdevView.parse_size(params.get("size"), DEFAULT_SIZE)
	if size is Errors.McpError:
		return size
	var save_path: Variant = ScreenshotCommands.save_path_param(params)
	if save_path is Errors.McpError:
		return save_path
	var target: Variant = Params.optional_string(params, "target", "")
	if target is Errors.McpError:
		return target
	var times: Variant = _times(params, 1.0)
	if times is Errors.McpError:
		return times
	var time_list: Array[float] = times
	var longest: float = 0.0
	for t: float in time_list:
		longest = maxf(longest, t)
	var frame_size: Vector2i = size
	var call_params: Dictionary = {"times": time_list, "max_size": maxi(frame_size.x, frame_size.y), "animation": animation, "target": target}
	var reply: Variant = await _session.call_game("lookdev_time_capture", call_params, int(longest * 1000.0) + GAME_CALL_MARGIN_MS)
	if reply is Errors.McpError:
		return reply
	var body: Dictionary = reply
	var images: Array[Image] = []
	var labels: PackedStringArray = []
	var frames: Array = []
	var cell: Vector2i = Vector2i.ZERO
	var game_frames: Array = body.get("frames", [])
	for item: Variant in game_frames:
		var frame: Dictionary = item
		var image: Image = Image.load_from_file(str(frame["absolute_path"]))
		if image == null or image.is_empty():
			return Errors.internal("Could not read the game's frame %s." % str(frame["path"]))
		if cell == Vector2i.ZERO:
			cell = image.get_size()
		images.append(ImageSheet.rgba(image))
		labels.append(_time_label(Params.num(frame["time"])))
		var out_frame: Dictionary = {"time": frame["time"], "actual_time": frame["actual_time"]}
		if frame.has("particles_alive"):
			out_frame["particles_alive"] = frame["particles_alive"]
		frames.append(out_frame)
	var output: Variant = await _output(images, labels, str(layout), Params.whole(max_size), str(save_path), "time_game")
	if output is Errors.McpError:
		return output
	var result: Dictionary = {
		"frames": frames,
		"targets": body.get("targets", []),
		"camera": {"kind": "game"},
		"source": "game",
		"game_folder": body.get("folder"),
		"notes": ["Frames were captured from the running game in real time after the effects restarted; actual_time is when each frame was drawn."],
	}
	var output_info: Dictionary = output
	return _merge(result, output_info)


# --- comparison and analysis support ------------------------------------------


static func _check_mark_name(raw: Variant) -> Variant:
	if not raw is String:
		return Errors.invalid_params("A mark name must be a string of letters, digits, \"_\" and \"-\" (1 to 64).")
	var name: String = raw
	var pattern: RegEx = RegEx.create_from_string("^[A-Za-z0-9_-]{1,64}$")
	if pattern.search(name) == null:
		return Errors.invalid_params("Mark name %s is not valid: use 1 to 64 letters, digits, \"_\" and \"-\"." % name)
	return name


## Captures one image as the given spec says: {"view"?: "editor" (the
## editor's view camera, default) or a view, "target"?, "size"?,
## "environment"?, "camera"?: a stored camera (marks)}. Returns {"image",
## "camera": <stored camera>, "spec"} or an error.
func _capture_one(spec: Dictionary) -> Variant:
	var view_raw: Variant = spec.get("view", "editor")
	var view: Variant = null
	if not _is_editor(view_raw) and not spec.has("camera"):
		view = LookdevView.parse_view(view_raw, "view")
		if view is Errors.McpError:
			return view
	var common_value: Variant = await _common(spec)
	if common_value is Errors.McpError:
		return common_value
	var common: Dictionary = common_value
	var root: Node = common["root"]
	var target: Node3D = common["target"]
	var renderer: LookdevRender = LookdevRender.new()
	var opened: Variant = renderer.open(root, target, size_of(common), str(common["environment"]), false)
	if opened is Errors.McpError:
		renderer.close()
		return opened
	var stored: Dictionary = {}
	if spec.has("camera"):
		stored = spec["camera"]
	elif view == null:
		var editor_camera: Camera3D = EditorCamera.camera_3d()
		if editor_camera == null:
			renderer.close()
			return Errors.internal("The 3D editor viewport's camera was not found.")
		stored = {
			"transform": editor_camera.global_transform,
			"fov": editor_camera.fov,
			"orthogonal": editor_camera.projection == Camera3D.PROJECTION_ORTHOGONAL,
			"size": editor_camera.size,
			"near": editor_camera.near,
			"far": editor_camera.far,
		}
	if stored.is_empty():
		var picked: Dictionary = view
		var bounds: Dictionary = LookdevView.bounds(target if target != null else root)
		renderer.place(LookdevView.center_of(bounds), LookdevView.radius_of(bounds), Params.num(picked["yaw"]), Params.num(picked["pitch"]), picked["distance"], false)
		if renderer.camera != null:
			stored = {
				"transform": renderer.camera.global_transform,
				"fov": renderer.camera.fov,
				"orthogonal": false,
				"size": renderer.camera.size,
				"near": renderer.camera.near,
				"far": renderer.camera.far,
			}
		else:
			stored = {"transform": Transform3D(Basis.from_euler(Vector3(deg_to_rad(-Params.num(picked["pitch"])), deg_to_rad(Params.num(picked["yaw"])), 0.0)), Vector3.ZERO), "fov": LookdevView.FOV, "orthogonal": false, "size": 1.0, "near": 0.05, "far": LookdevView.FAR}
	else:
		var stored_transform: Transform3D = stored["transform"]
		var stored_ortho: bool = stored.get("orthogonal") == true
		renderer.place_transform(stored_transform, Params.num(stored["fov"]), stored_ortho, Params.num(stored["size"]), Params.num(stored["near"]), Params.num(stored["far"]))
	var captured: Variant = await renderer.capture()
	renderer.close()
	if captured is Errors.McpError:
		return captured
	var size: Vector2i = common["size"]
	return {"image": captured, "camera": stored, "spec": {"target": common["target_label"], "environment": common["environment"], "size": [size.x, size.y]}}


## Writes image's RGBA8 pixels to a new file in TMP_DIR. Returns its
## absolute path or an error.
func _write_raw(image: Image, stem: String) -> Variant:
	var made: Error = DirAccess.make_dir_recursive_absolute(TMP_DIR)
	if made != OK:
		return Errors.internal("Could not create %s: %s." % [TMP_DIR, error_string(made)])
	_counter += 1
	var path: String = "%s/lookdev_%s_%d_%d.rgba" % [TMP_DIR, stem, Time.get_ticks_usec(), _counter]
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return Errors.internal("Could not write %s: %s." % [path, error_string(FileAccess.get_open_error())])
	file.store_buffer(ImageSheet.rgba(image).get_data())
	file.close()
	return ProjectSettings.globalize_path(path)


## Returns {"raw" (absolute path of RGBA8 pixels in .godot/mcp_max/tmp/),
## "width", "height", "path" (the image as a PNG), "source": "file" |
## "capture" | "mark", "camera"? (captures)}. Takes one of: path (an
## image), mark (a mark's stored image), capture (a spec as in
## _capture_one, or {"from_mark": name} to capture again with a mark's
## camera and settings).
func lookdev_image_raw(params: Dictionary) -> Variant:
	var image: Image = null
	var out: Dictionary = {}
	if params.get("path") != null:
		var raw_path: Variant = Params.required_string(params, "path")
		if raw_path is Errors.McpError:
			return raw_path
		var checked: Variant = ScreenshotCommands.image_path(str(raw_path), "image")
		if checked is Errors.McpError:
			return checked
		var loaded: Variant = ScreenshotCommands._load(str(checked), "image")
		if loaded is Errors.McpError:
			return loaded
		image = loaded
		out = {"path": checked, "source": "file"}
	elif params.get("mark") != null:
		var name: Variant = _check_mark_name(params.get("mark"))
		if name is Errors.McpError:
			return name
		var stored: Variant = _read_mark(str(name))
		if stored is Errors.McpError:
			return stored
		var mark: Dictionary = stored
		image = mark["image"]
		out = {"path": mark["path"], "source": "mark", "mark": name}
	elif params.get("capture") is Dictionary:
		var given_capture: Dictionary = params["capture"]
		# A stored camera comes only from a mark, never from the client.
		var spec: Dictionary = given_capture.duplicate(true)
		spec.erase("camera")
		var from_mark: Variant = spec.get("from_mark")
		if from_mark != null:
			var name: Variant = _check_mark_name(from_mark)
			if name is Errors.McpError:
				return name
			var stored: Variant = _read_mark(str(name))
			if stored is Errors.McpError:
				return stored
			var mark: Dictionary = stored
			spec = mark["spec"]
		var captured: Variant = await _capture_one(spec)
		if captured is Errors.McpError:
			return captured
		var shot: Dictionary = captured
		image = shot["image"]
		var written: Variant = await ImageSheet.write_png(image, ImageSheet.output_path("capture"))
		if written is Errors.McpError:
			return written
		var written_info: Dictionary = written
		out = {"path": written_info["path"], "source": "capture"}
	else:
		return Errors.invalid_params("Pass path (an image), mark (a mark's name) or capture ({\"view\"?: ...}).")
	var raw: Variant = _write_raw(image, "image")
	if raw is Errors.McpError:
		return raw
	out["raw"] = raw
	out["width"] = image.get_width()
	out["height"] = image.get_height()
	return out


## Stores a capture as the "before" image of a later comparison: the PNG and
## the camera and settings it was taken with (so the "after" capture can use
## the same ones even when the editor's view has moved). Returns {"mark",
## "path", "width", "height", "camera"} or an error.
func lookdev_mark(params: Dictionary) -> Variant:
	var name: Variant = _check_mark_name(params.get("mark"))
	if name is Errors.McpError:
		return name
	var spec: Dictionary = {}
	var given: Variant = params.get("capture")
	if given is Dictionary:
		var given_spec: Dictionary = given
		spec = given_spec.duplicate(true)
		spec.erase("camera")
	var captured: Variant = await _capture_one(spec)
	if captured is Errors.McpError:
		return captured
	var shot: Dictionary = captured
	var image: Image = shot["image"]
	var camera: Dictionary = shot["camera"]
	var path: String = "%s/%s.png" % [MARK_DIR, name]
	var written: Variant = await ImageSheet.write_png(image, path)
	if written is Errors.McpError:
		return written
	# The spec is JSON input as it came; the camera is stored as numbers.
	var stored_spec: Dictionary = spec.duplicate(true)
	stored_spec["camera"] = _camera_to_json(camera)
	var file: FileAccess = FileAccess.open("%s/%s.json" % [MARK_DIR, name], FileAccess.WRITE)
	if file == null:
		return Errors.internal("Could not write the mark %s: %s." % [name, error_string(FileAccess.get_open_error())])
	file.store_string(JSON.stringify(stored_spec))
	file.close()
	var transform: Transform3D = camera["transform"]
	var written_info: Dictionary = written
	return {
		"mark": name,
		"path": path,
		"absolute_path": written_info["absolute_path"],
		"width": image.get_width(),
		"height": image.get_height(),
		"camera": {"position": _vec(transform.origin), "rotation_degrees": _vec(transform.basis.get_euler() * (180.0 / PI)), "fov": camera["fov"]},
	}


## {"image", "path", "spec"} of a stored mark, or an error.
static func _read_mark(name: String) -> Variant:
	var path: String = "%s/%s.png" % [MARK_DIR, name]
	var meta_path: String = "%s/%s.json" % [MARK_DIR, name]
	if not FileAccess.file_exists(path) or not FileAccess.file_exists(meta_path):
		var known: Array = []
		var files: PackedStringArray = DirAccess.get_files_at(MARK_DIR) if DirAccess.dir_exists_absolute(MARK_DIR) else PackedStringArray()
		for file_name: String in files:
			if file_name.get_extension() == "png":
				known.append(file_name.get_basename())
		return Errors.not_found(
			"No mark named %s." % name,
			"Make one first with capture_comparison {\"mark\": \"%s\"}." % name,
			{"marks": known}
		)
	var image: Image = Image.load_from_file(ProjectSettings.globalize_path(path))
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(meta_path))
	var spec: Dictionary = {}
	if parsed is Dictionary:
		spec = parsed
	var camera: Variant = _camera_from_json(spec.get("camera"))
	if image == null or image.is_empty() or camera == null:
		return Errors.internal("The mark %s could not be read." % name, "Make it again with capture_comparison {\"mark\": \"%s\"}." % name)
	spec["camera"] = camera
	return {"image": ImageSheet.rgba(image), "path": path, "spec": spec}


## A stored camera as JSON: the transform as 12 numbers (basis columns x,
## y, z, then origin).
static func _camera_to_json(camera: Dictionary) -> Dictionary:
	var transform: Transform3D = camera["transform"]
	var numbers: Array = []
	for axis: Vector3 in [transform.basis.x, transform.basis.y, transform.basis.z, transform.origin]:
		numbers.append_array([axis.x, axis.y, axis.z])
	return {
		"transform": numbers,
		"fov": camera["fov"],
		"orthogonal": camera["orthogonal"],
		"size": camera["size"],
		"near": camera["near"],
		"far": camera["far"],
	}


## The stored camera of _camera_to_json(), or null when it is not one.
static func _camera_from_json(raw: Variant) -> Variant:
	if not raw is Dictionary:
		return null
	var data: Dictionary = raw
	var numbers_raw: Variant = data.get("transform")
	if not numbers_raw is Array:
		return null
	var numbers: Array = numbers_raw
	if numbers.size() != 12:
		return null
	for key: String in ["fov", "size", "near", "far"]:
		if not (data.get(key) is float or data.get(key) is int):
			return null
	var v: Array[Vector3] = []
	for i: int in 4:
		v.append(Vector3(Params.num(numbers[i * 3]), Params.num(numbers[i * 3 + 1]), Params.num(numbers[i * 3 + 2])))
	return {
		"transform": Transform3D(Basis(v[0], v[1], v[2]), v[3]),
		"fov": Params.num(data["fov"]),
		"orthogonal": data.get("orthogonal") == true,
		"size": Params.num(data["size"]),
		"near": Params.num(data["near"]),
		"far": Params.num(data["far"]),
	}


## Composes images the server sends as raw RGBA8 files in TMP_DIR (deleted
## here): layout "row" (side by side, labelled) or "split" (the left half of
## the first and the right half of the second). Writes the PNG to save_path
## or the look-dev folder. Returns {"path", "absolute_path", "width",
## "height"} or an error.
func lookdev_compose(params: Dictionary) -> Variant:
	var list: Variant = params.get("images")
	var list_size: int = 0
	if list is Array:
		var as_array: Array = list
		list_size = as_array.size()
	if list_size < 1 or list_size > 8:
		return Errors.invalid_params("images must be an array of 1 to 8 {raw, width, height}.")
	var layout: Variant = Params.optional_enum(params, "layout", "row", PackedStringArray(["row", "split"]))
	if layout is Errors.McpError:
		return layout
	var max_size: Variant = Params.optional_int(params, "max_size", DEFAULT_MAX_SIZE, 16, 4096)
	if max_size is Errors.McpError:
		return max_size
	var save_path: Variant = ScreenshotCommands.save_path_param(params)
	if save_path is Errors.McpError:
		return save_path
	var labels: Variant = Params.optional_string_array(params, "labels", PackedStringArray(), 8)
	if labels is Errors.McpError:
		return labels
	var images: Array[Image] = []
	var tmp_abs: String = ProjectSettings.globalize_path(TMP_DIR)
	var raws: Array = list
	for item: Variant in raws:
		if not item is Dictionary:
			return Errors.invalid_params("Each image must be {raw, width, height}.")
		var entry: Dictionary = item
		var raw_path: String = str(entry.get("raw", "")).simplify_path()
		if not raw_path.begins_with(tmp_abs + "/") or raw_path.contains(".."):
			return Errors.invalid_params("raw must be a file in %s." % tmp_abs)
		var width: int = Params.whole(entry.get("width"))
		var height: int = Params.whole(entry.get("height"))
		var bytes: PackedByteArray = FileAccess.get_file_as_bytes(raw_path)
		DirAccess.remove_absolute(raw_path)
		if width < 1 or height < 1 or width > 8192 or height > 8192 or bytes.size() != width * height * 4:
			return Errors.invalid_params("%s does not hold width * height * 4 bytes." % raw_path.get_file())
		images.append(Image.create_from_data(width, height, false, Image.FORMAT_RGBA8, bytes))
	var label_list: PackedStringArray = labels
	var composed: Image = null
	if layout == "split":
		if images.size() != 2:
			return Errors.invalid_params("layout split takes exactly two images.")
		composed = ImageSheet.split(images[0], images[1], label_list)
	else:
		var cell: Vector2i = images[0].get_size()
		composed = ImageSheet.sheet(images, label_list, cell, images.size())
	var fitted: Image = ImageSheet.fit(composed, Params.whole(max_size))
	var prefix: String = slug(str(params.get("prefix", "comparison")))
	var path: String = str(save_path) if not str(save_path).is_empty() else ImageSheet.output_path(prefix)
	return await ImageSheet.write_png(fitted, path)
