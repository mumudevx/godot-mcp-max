@tool
extends RefCounted
## Reads and moves the editor's 3D and 2D view cameras.
##
## 3D. The editor camera of a 3D viewport has no roll: its rotation is
## (-x_rot, -y_rot, 0) of the viewport's navigation cursor, and the camera
## sits `distance` behind the pivot (perspective), or (z_far - z_near) / 2
## behind it (orthogonal, where the view height is 2 * distance *
## tan(fov / 2)). Moving the view therefore means moving the cursor, which
## has no public API; it is moved with the same input the user gives (see
## core/editor_ui.gd): orbit drags, pan drags (orthogonal view, right mouse
## button), magnify gestures and the "focus origin" and "switch
## perspective/orthogonal" shortcuts. Because the cursor itself is moved,
## the view stays where it was put when the user orbits, pans or zooms
## afterwards.
##
## The size of one drag pixel depends on editor settings (sensitivity,
## inverted axes, which mouse button pans). Rather than reading those, each
## move is calibrated: a small drag is sent, its effect is measured on the
## camera, and the rest of the move is computed from that. The camera eases
## towards the cursor over a few frames (the inertia settings), so every
## measurement waits until the camera has settled.
##
## 2D. The view is an offset (the canvas point at the top-left corner) and a
## zoom factor. CanvasItemEditor.center_at() moves it; the zoom is set
## through the editor's zoom widget.

const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")

const FOCUS_ORIGIN: String = "spatial_editor/focus_origin"
const SWITCH_PROJECTION: String = "spatial_editor/switch_perspective_orthogonal"
## Largest pitch the editor allows (radians), and the matching degrees.
const MAX_PITCH: float = 1.57
const MAX_PITCH_DEGREES: float = 89.95
## Drag used to calibrate a move, in pixels.
const PROBE_PIXELS: float = 100.0
const SETTLE_MAX_MSEC: int = 3000
const SETTLE_STILL_FRAMES: int = 3
const SETTLE_EPSILON: float = 0.00001
## How close the final view must be to the requested one.
const POSITION_TOLERANCE: float = 0.01
const ANGLE_TOLERANCE_DEGREES: float = 0.05
## View distance limits of the editor (View3DController): at least z_near * 4
## and 0.01, at most z_far / 4 and 10000.
const MIN_DISTANCE: float = 0.01
const MAX_DISTANCE: float = 10000.0


# --- 3D: reading -------------------------------------------------------------


static func _num(value: Variant) -> float:
	if value is float:
		var f: float = value
		return f
	if value is int:
		var i: int = value
		return float(i)
	return 0.0


static func camera_3d(index: int = 0) -> Camera3D:
	var sub: SubViewport = EditorInterface.get_editor_viewport_3d(index)
	return sub.get_camera_3d() if sub != null else null


## {"position", "rotation_degrees", "fov", "projection", "size"?,
## "camera_position"?, "near", "far", "distance", "pivot"} of the 3D editor
## camera. distance and pivot
## are only known in an orthogonal view or right after a move (null
## otherwise), because a perspective camera does not show how far its pivot
## is.
static func read_3d(known_distance: Variant = null) -> Dictionary:
	var camera: Camera3D = camera_3d()
	var out: Dictionary = {
		"position": camera.global_position,
		"rotation_degrees": camera.global_rotation_degrees,
		"fov": camera.fov,
		"projection": "orthogonal" if camera.projection == Camera3D.PROJECTION_ORTHOGONAL else "perspective",
		"near": camera.near,
		"far": camera.far,
	}
	var distance: Variant = known_distance
	if camera.projection == Camera3D.PROJECTION_ORTHOGONAL:
		out["size"] = camera.size
		distance = camera.size / (2.0 * tan(deg_to_rad(camera.fov) / 2.0))
	out["distance"] = distance
	out["pivot"] = null
	if distance != null:
		out["pivot"] = _pivot(camera, _num(distance))
	if camera.projection == Camera3D.PROJECTION_ORTHOGONAL:
		# The camera node sits (far - near) / 2 behind the pivot; position
		# reports the eye point distance in front of the pivot instead, the
		# same point set_editor_camera takes, and camera_position the node.
		var pivot: Vector3 = out["pivot"]
		out["camera_position"] = camera.global_position
		out["position"] = pivot + camera.global_basis.z * _num(distance)
	return out


## The navigation pivot of the camera, given the pivot distance.
static func _pivot(camera: Camera3D, distance: float) -> Vector3:
	var back: Vector3 = camera.global_transform.basis.z
	if camera.projection == Camera3D.PROJECTION_ORTHOGONAL:
		return camera.global_position - back * ((camera.far - camera.near) / 2.0)
	return camera.global_position - back * distance


# --- 3D: moving --------------------------------------------------------------


## The editor's view distance limits for the current camera.
static func distance_limits() -> Vector2:
	var camera: Camera3D = camera_3d()
	return Vector2(maxf(camera.near * 4.0, MIN_DISTANCE), minf(camera.far / 4.0, MAX_DISTANCE))


## The pivot distance the last move_3d() left the view at.
static var last_distance: float = 0.0


## The pivot the last move_3d() aimed for.
static var last_pivot: Vector3 = Vector3.ZERO


## Moves the 3D view to cursor rotation (x_rot, y_rot) (radians: x_rot =
## -pitch, y_rot = -yaw), with its pivot distance in front of position
## (null position keeps the current pivot; null distance keeps the current
## distance), and the projection orthogonal or not. position is the eye
## point of the view: where the camera is in a perspective view. In an
## orthogonal view the camera node itself sits (far - near) / 2 behind the
## pivot, as the editor places it. Returns "" on success or a message saying
## what could not be done.
static func move_3d(position: Variant, x_rot: float, y_rot: float, distance: Variant, orthogonal: bool) -> String:
	var surface: Control = EditorUi.node_3d_surface()
	var camera: Camera3D = camera_3d()
	if surface == null or camera == null:
		return "The 3D viewport's input surface was not found."
	# 1. Orthogonal view: the right mouse button pans there without a
	#    modifier key, and the pivot and its distance can be read from the
	#    camera.
	if camera.projection != Camera3D.PROJECTION_ORTHOGONAL:
		if not EditorUi.run_3d_menu_shortcut(0, SWITCH_PROJECTION):
			return "The 3D viewport's View menu has no item for %s." % SWITCH_PROJECTION
		await settle()
		if camera.projection != Camera3D.PROJECTION_ORTHOGONAL:
			return "The 3D view did not switch to an orthogonal projection."
	var state: Dictionary = read_3d()
	var current: float = _num(state["distance"])
	var wanted: float = current if distance == null else _num(distance)
	var basis: Basis = Basis.IDENTITY.rotated(Vector3.RIGHT, -x_rot).rotated(Vector3.UP, -y_rot)
	var pivot: Vector3 = state["pivot"]
	if position is Vector3:
		var eye: Vector3 = position
		pivot = eye - basis.z * wanted
	last_pivot = pivot
	# 2. Pivot to the origin: a known starting point.
	if not EditorUi.run_3d_menu_shortcut(0, FOCUS_ORIGIN):
		return "The 3D viewport's View menu has no item for %s." % FOCUS_ORIGIN
	await settle()
	# 3. Pan on two level views, a quarter turn apart.
	var problem: String = await _orbit_to(surface, 0.0, y_rot)
	if not problem.is_empty():
		return problem
	problem = await _pan_towards(surface, pivot, true)
	if not problem.is_empty():
		return problem
	problem = await _orbit_to(surface, 0.0, y_rot + PI / 2.0)
	if not problem.is_empty():
		return problem
	problem = await _pan_towards(surface, pivot, false)
	if not problem.is_empty():
		return problem
	# 4. Final rotation, distance and projection.
	problem = await _orbit_to(surface, x_rot, y_rot)
	if not problem.is_empty():
		return problem
	if not is_equal_approx(current, wanted):
		EditorUi.magnify_3d(surface, current / wanted)
		await settle()
	last_distance = _num(read_3d()["distance"])
	if not orthogonal:
		EditorUi.run_3d_menu_shortcut(0, SWITCH_PROJECTION)
		await settle()
		if camera.projection == Camera3D.PROJECTION_ORTHOGONAL:
			return "The 3D view did not switch back to a perspective projection."
	return ""


## Makes the editor update its camera now (it applies some settings, such
## as the field of view, only then) by switching the projection there and
## back.
static func refresh() -> void:
	EditorUi.run_3d_menu_shortcut(0, SWITCH_PROJECTION)
	await settle()
	EditorUi.run_3d_menu_shortcut(0, SWITCH_PROJECTION)
	await settle()


## Orbits until the cursor has rotation (x_rot, y_rot), calibrating the drag
## first.
static func _orbit_to(surface: Control, x_rot: float, y_rot: float) -> String:
	var camera: Camera3D = camera_3d()
	var start: Vector2 = _cursor_rotation(camera)
	# Calibrate: a horizontal drag changes y_rot, a vertical one x_rot. The
	# vertical probe goes towards level so it is not clamped.
	EditorUi.drag_3d(surface, MOUSE_BUTTON_MASK_MIDDLE, Vector2(PROBE_PIXELS, 0.0))
	await settle()
	var after_x: Vector2 = _cursor_rotation(camera)
	var per_pixel_y: float = angle_difference(start.y, after_x.y) / PROBE_PIXELS
	var probe_y: float = -PROBE_PIXELS if after_x.x > 0.0 else PROBE_PIXELS
	EditorUi.drag_3d(surface, MOUSE_BUTTON_MASK_MIDDLE, Vector2(0.0, probe_y))
	await settle()
	var after_y: Vector2 = _cursor_rotation(camera)
	var per_pixel_x: float = (after_y.x - after_x.x) / probe_y
	if absf(per_pixel_y) < 1e-6 or absf(per_pixel_x) < 1e-6:
		return "Dragging with the middle mouse button does not orbit the 3D view (check the editor's 3D navigation settings: orbit mouse button and rotation lock)."
	var target_x: float = clampf(x_rot, -MAX_PITCH, MAX_PITCH)
	var relative: Vector2 = Vector2(
		angle_difference(after_y.y, y_rot) / per_pixel_y,
		(target_x - after_y.x) / per_pixel_x
	)
	EditorUi.drag_3d(surface, MOUSE_BUTTON_MASK_MIDDLE, relative)
	await settle()
	return ""


## The cursor rotation (x_rot, y_rot) the camera shows.
static func _cursor_rotation(camera: Camera3D) -> Vector2:
	var rotation: Vector3 = camera.global_rotation
	return Vector2(-rotation.x, -rotation.y)


## Pans (orthogonal view, right mouse button) to bring the pivot as close to
## target as the current view plane allows. With both_axes, pans along the
## view's right and up axes; otherwise along its right axis only.
static func _pan_towards(surface: Control, target: Vector3, both_axes: bool) -> String:
	var camera: Camera3D = camera_3d()
	var start: Vector3 = _ortho_pivot(camera)
	EditorUi.drag_3d(surface, MOUSE_BUTTON_MASK_RIGHT, Vector2(PROBE_PIXELS, 0.0))
	await settle()
	var after_x: Vector3 = _ortho_pivot(camera)
	var dx: Vector3 = (after_x - start) / PROBE_PIXELS
	if dx.length() < 1e-9:
		return "Dragging with the right mouse button does not pan the orthogonal 3D view (check the editor's 3D navigation settings)."
	var dy: Vector3 = Vector3.ZERO
	var base: Vector3 = after_x
	if both_axes:
		EditorUi.drag_3d(surface, MOUSE_BUTTON_MASK_RIGHT, Vector2(0.0, PROBE_PIXELS))
		await settle()
		base = _ortho_pivot(camera)
		dy = (base - after_x) / PROBE_PIXELS
		if dy.length() < 1e-9:
			return "Dragging vertically does not pan the orthogonal 3D view."
	var rest: Vector3 = target - base
	var relative: Vector2 = Vector2.ZERO
	if both_axes:
		# Least squares for rest = dx * a + dy * b.
		var a11: float = dx.dot(dx)
		var a12: float = dx.dot(dy)
		var a22: float = dy.dot(dy)
		var b1: float = dx.dot(rest)
		var b2: float = dy.dot(rest)
		var det: float = a11 * a22 - a12 * a12
		if absf(det) < 1e-18:
			return "The pan directions of the 3D view could not be measured."
		relative = Vector2((b1 * a22 - b2 * a12) / det, (a11 * b2 - a12 * b1) / det)
	else:
		relative = Vector2(dx.dot(rest) / dx.dot(dx), 0.0)
	EditorUi.drag_3d(surface, MOUSE_BUTTON_MASK_RIGHT, relative)
	await settle()
	return ""


static func _ortho_pivot(camera: Camera3D) -> Vector3:
	return camera.global_position - camera.global_transform.basis.z * ((camera.far - camera.near) / 2.0)


## Waits until the 3D camera and the 2D view stop moving (the editor eases
## them over several frames), at most SETTLE_MAX_MSEC.
static func settle() -> void:
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	var deadline: int = Time.get_ticks_msec() + SETTLE_MAX_MSEC
	var still: int = 0
	var last: Array = _snapshot()
	await tree.process_frame
	while Time.get_ticks_msec() < deadline:
		await tree.process_frame
		var now: Array = _snapshot()
		if _same_snapshot(last, now):
			still += 1
			if still >= SETTLE_STILL_FRAMES:
				return
		else:
			still = 0
		last = now


static func _snapshot() -> Array:
	var camera: Camera3D = camera_3d()
	var out: Array = []
	if camera != null:
		out.append(camera.global_transform)
		out.append(camera.size)
		out.append(camera.fov)
		out.append(camera.projection)
	var sub: SubViewport = EditorInterface.get_editor_viewport_2d()
	if sub != null:
		out.append(sub.global_canvas_transform)
	return out


static func _same_snapshot(a: Array, b: Array) -> bool:
	if a.size() != b.size():
		return false
	for i: int in a.size():
		var x: Variant = a[i]
		var y: Variant = b[i]
		if x is Transform3D and y is Transform3D:
			var tx: Transform3D = x
			var ty: Transform3D = y
			if tx.origin.distance_to(ty.origin) > SETTLE_EPSILON:
				return false
			if (tx.basis.x - ty.basis.x).length() > SETTLE_EPSILON or (tx.basis.z - ty.basis.z).length() > SETTLE_EPSILON:
				return false
		elif x is Transform2D and y is Transform2D:
			var ux: Transform2D = x
			var uy: Transform2D = y
			if ux.origin.distance_to(uy.origin) > SETTLE_EPSILON or absf(ux.x.x - uy.x.x) > SETTLE_EPSILON:
				return false
		elif x != y:
			return false
	return true


## The editor's field of view setting (the SpinBox of View > Settings), or
## null when it cannot be found. It is found inside the Node3DEditor as the
## SpinBox with the range the editor gives the field of view (1 to 179,
## step 0.1).
static func fov_spin_box() -> SpinBox:
	var viewport: Control = EditorUi.node_3d_viewport()
	if viewport == null:
		return null
	var node: Node = viewport
	while node != null and not node.is_class("Node3DEditor"):
		node = node.get_parent()
	if node == null:
		return null
	var stack: Array[Node] = [node]
	while not stack.is_empty():
		var current: Node = stack.pop_back()
		if current is SpinBox:
			var spin: SpinBox = current
			if spin.min_value <= 1.0 and is_equal_approx(spin.max_value, 179.0) and is_equal_approx(spin.step, 0.1):
				return spin
		stack.append_array(current.get_children(true))
	return null


# --- 2D ----------------------------------------------------------------------


## {"offset", "zoom"} of the 2D editor view.
static func read_2d() -> Dictionary:
	var sub: SubViewport = EditorInterface.get_editor_viewport_2d()
	var xform: Transform2D = sub.global_canvas_transform
	var zoom: float = xform.x.x
	var offset: Vector2 = -xform.origin / zoom if zoom != 0.0 else Vector2.ZERO
	return {"offset": offset, "zoom": zoom}


## Sets the 2D zoom (the editor clamps it to its own limits) and returns the
## zoom in effect.
static func set_zoom_2d(zoom: float) -> float:
	var widget: Control = EditorUi.zoom_widget()
	if widget != null and widget.has_signal("zoom_changed"):
		widget.emit_signal("zoom_changed", zoom)
		await settle()
	return _num(read_2d()["zoom"])


## Moves the 2D view so its top-left corner shows the canvas point offset
## (whole pixels: the editor rounds the offset).
static func set_offset_2d(offset: Vector2) -> bool:
	var editor: Control = EditorUi.canvas_item_editor()
	if editor == null or not editor.has_method("center_at"):
		return false
	# center_at(p) sets the offset to round(p - view_size / (2 * zoom)). The
	# view size is internal, so a first call uses an estimate and a second
	# call corrects by what is left.
	var zoom: float = read_2d()["zoom"]
	var point: Vector2 = offset + (_view_size() / (2.0 * zoom) if zoom != 0.0 else Vector2.ZERO)
	for i: int in 3:
		editor.call("center_at", point)
		await settle()
		var landed: Vector2 = read_2d()["offset"]
		var rest: Vector2 = offset.round() - landed
		if rest.length() < 0.5:
			break
		point += rest
	return true


static func _view_size() -> Vector2:
	var view: Control = EditorUi.canvas_view_control()
	if view != null and view.size.x > 0.0:
		return view.size
	return Vector2.ZERO
