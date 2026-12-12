@tool
extends RefCounted
## Renders views of the edited 3D scene off screen for the look-dev capture
## tools, without touching the editor's own view.
##
## A capture is a SubViewport of its own size with its own Camera3D. With
## environment "scene" the viewport shares the World3D of the edited scene
## (the one the editor's 3D views draw), so it shows the scene's meshes,
## lights, environment, particles and shaders as they are. It differs from
## the editor's view in what the game would not show either (verified on
## Godot 4.7.2, windowed editor, compared pixel by pixel with the running
## game):
## - Editor overlays (gizmos, grid, axes, selection box, light and camera
##   icons) live on the editor's own visual layers 25 to 28; the capture
##   camera's cull mask holds layers 1 to 20 only, so they are not drawn
##   (overlays: true adds them back).
## - The editor's preview sun and preview environment (Node3DEditor's
##   own DirectionalLight3D and WorldEnvironment, used while the scene has
##   none) are not part of the game. The preview sun is hidden for the
##   frame the capture is drawn in and shown again right after; the preview
##   environment is replaced for the capture camera by the project's default
##   environment (rendering/environment/defaults/default_environment) or,
##   when there is none, by a new Environment, which draws exactly what a
##   game without an environment draws (same pixels as the game).
## With environment "neutral" the viewport has a World3D of its own: a plain
## grey studio (an Environment with grey ambient light and a filmic
## tonemap, and a key, fill and rim light that turn with the camera) holding
## a copy of the target (or of the scene) without its lights, cameras and
## world environments. Nothing is added to the edited scene in either mode:
## the viewport hangs off the editor's base control as an internal node.
##
## The viewport is drawn for a capture only (UPDATE_ONCE), in the editor's
## next frame; effects that build up over several frames (TAA, volumetric
## fog with temporal reprojection, SDFGI) get settle_frames frames first, so
## a capture does not show them half converged (a single frame of a scene
## with volumetric fog was visibly lighter than the next ones). A headless editor has no renderer that draws, so capture()
## is refused there (headless_error()). With GODOT_MCP_MAX_TEST=1 and
## GODOT_MCP_MAX_TEST_SCREENSHOT=generated a generated image that depends
## on the camera stands in for the render, so the rest of the tools can be
## tested headless.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const LookdevView := preload("res://addons/godot_mcp_max/core/lookdev_view.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")

const NEUTRAL: String = "neutral"
const SCENE: String = "scene"
## Layers 1 to 20: what a game camera sees by default, without the editor's
## overlay layers.
const SCENE_LAYERS: int = 0xFFFFF
const DRAW_WAIT_MS: int = 5000
const TEST_ENV: String = "GODOT_MCP_MAX_TEST"
const TEST_IMAGE_ENV: String = "GODOT_MCP_MAX_TEST_SCREENSHOT"
const STUDIO_BACKGROUND: Color = Color(0.32, 0.32, 0.33, 1.0)
## Studio lights relative to the camera: [yaw, pitch, energy, colour] with
## yaw and pitch of the light's direction as seen from the camera.
const STUDIO_KEY: Array = [-40.0, -35.0, 1.6, Color(1.0, 0.97, 0.92)]
const STUDIO_FILL: Array = [50.0, -10.0, 0.45, Color(0.9, 0.95, 1.0)]
const STUDIO_RIM: Array = [170.0, -30.0, 0.9, Color(1.0, 1.0, 1.0)]

## Frames to draw before the one that is kept; see settle_frames_for().
const TAA_FRAMES: int = 8
const TEMPORAL_FRAMES: int = 24

var viewport: SubViewport = null
## Frames drawn per capture.
var settle_frames: int = 1
var camera: Camera3D = null
var mode: String = SCENE
var overlays: bool = false
var size: Vector2i = Vector2i(512, 512)
## Neutral mode: the copy of the target and the studio lights (key, fill,
## rim) under a rig that follows the camera.
var _copy: Node = null
var _light_rig: Node3D = null
var key_light: DirectionalLight3D = null
## Extra yaw of the key light around the camera (degrees), for turntables
## that turn the light.
var key_yaw: float = 0.0
## Scene mode: the editor's preview sun, while it is hidden.
var _preview_sun: DirectionalLight3D = null
var _generated: bool = false
## The yaw and pitch the camera was last placed at, for generated images.
var _view_angles: Vector2 = Vector2.ZERO
var time_marker: float = 0.0


static func generated_mode() -> bool:
	return OS.get_environment(TEST_ENV) == "1" and OS.get_environment(TEST_IMAGE_ENV) == "generated"


## null when captures can be made, else the error to return.
static func check_available() -> Variant:
	if generated_mode():
		return null
	if DisplayServer.get_name() == "headless":
		return headless_error()
	if EditorInterface.get_editor_viewport_3d(0) == null:
		return Errors.internal("The 3D editor viewport was not found.")
	return null


static func headless_error() -> Errors.McpError:
	return Errors.make(
		Errors.HEADLESS_EDITOR,
		"Look-dev captures render the scene, and this editor runs headless (--headless): it has no renderer that draws.",
		"Open the project in a normal Godot editor window and call the tool again. Tools that do not render (validate_shader, analyze_image with an image path, capture_comparison with image paths) work headless.",
		{"display_server": DisplayServer.get_name()}
	)


## Sets up the viewport for captures of root (target: the node a neutral
## studio copies; null for the whole scene). Returns null or an error.
func open(root: Node, target: Node, p_size: Vector2i, p_mode: String, p_overlays: bool) -> Variant:
	mode = p_mode
	overlays = p_overlays
	size = p_size
	_generated = generated_mode()
	if _generated:
		return null
	viewport = SubViewport.new()
	viewport.name = "GodotMcpMaxLookdev"
	viewport.size = size
	viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	viewport.msaa_3d = ProjectSettings.get_setting("rendering/anti_aliasing/quality/msaa_3d", Viewport.MSAA_DISABLED)
	viewport.screen_space_aa = ProjectSettings.get_setting("rendering/anti_aliasing/quality/screen_space_aa", Viewport.SCREEN_SPACE_AA_DISABLED)
	viewport.use_debanding = ProjectSettings.get_setting("rendering/anti_aliasing/quality/use_debanding", false)
	viewport.use_taa = ProjectSettings.get_setting("rendering/anti_aliasing/quality/use_taa", false)
	camera = Camera3D.new()
	camera.cull_mask = SCENE_LAYERS if not overlays else 0xFFFFFFFF
	viewport.add_child(camera)
	if mode == NEUTRAL:
		viewport.own_world_3d = true
		camera.environment = studio_environment()
		_light_rig = Node3D.new()
		viewport.add_child(_light_rig)
		key_light = _studio_light(STUDIO_KEY, true)
		_studio_light(STUDIO_FILL, false)
		_studio_light(STUDIO_RIM, false)
		_copy = studio_copy(target if target != null else root)
		viewport.add_child(_copy)
	else:
		viewport.world_3d = EditorInterface.get_editor_viewport_3d(0).find_world_3d()
		camera.environment = _game_environment(viewport.world_3d)
	EditorInterface.get_base_control().add_child(viewport, false, Node.INTERNAL_MODE_BACK)
	camera.current = true
	var drawn_environment: Environment = camera.environment
	if drawn_environment == null and viewport.world_3d != null:
		drawn_environment = viewport.world_3d.environment
	settle_frames = settle_frames_for(drawn_environment, viewport.use_taa)
	return null


## Frames a capture draws: 1, more with effects that converge over frames.
static func settle_frames_for(environment: Environment, taa: bool) -> int:
	var frames: int = 1
	if taa:
		frames = TAA_FRAMES
	if environment != null:
		var temporal_fog: bool = environment.volumetric_fog_enabled and environment.volumetric_fog_temporal_reprojection_enabled
		if temporal_fog or environment.sdfgi_enabled:
			frames = maxi(frames, TEMPORAL_FRAMES)
	return frames


## Frees the viewport. Always call it, also after an error.
func close() -> void:
	_show_preview_sun()
	if viewport != null and is_instance_valid(viewport):
		viewport.get_parent().remove_child(viewport)
		viewport.queue_free()
	viewport = null
	camera = null


## Places the camera for a view of a sphere. Returns the distance used.
func place(center: Vector3, radius: float, yaw: float, pitch: float, distance: Variant, orthogonal: bool) -> float:
	_view_angles = Vector2(yaw, pitch)
	var aspect: float = float(size.x) / float(size.y)
	if _generated:
		return Params.num(distance) if distance != null else LookdevView.fit_distance(radius, aspect)
	var used: float = LookdevView.place(camera, center, radius, yaw, pitch, distance, orthogonal, aspect)
	if _light_rig != null:
		_light_rig.global_transform = camera.global_transform
		_aim_studio_lights()
	return used


## Places the camera at a transform (the editor's view, or a mark's).
func place_transform(transform: Transform3D, fov: float, orthogonal: bool, ortho_size: float, near: float, far: float) -> void:
	var euler: Vector3 = transform.basis.get_euler()
	_view_angles = Vector2(rad_to_deg(euler.y), rad_to_deg(-euler.x))
	if _generated:
		return
	camera.global_transform = transform
	camera.fov = fov
	camera.near = near
	camera.far = far
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL if orthogonal else Camera3D.PROJECTION_PERSPECTIVE
	if orthogonal:
		camera.size = ortho_size
	if _light_rig != null:
		_light_rig.global_transform = camera.global_transform
		_aim_studio_lights()


## Draws the viewport once and returns its image (RGBA8), or an error.
func capture() -> Variant:
	if _generated:
		return generated_image(size, _view_angles, time_marker)
	# Transform changes reach the renderer when the scene tree flushes them,
	# once per frame: a camera, light or node moved during this frame would
	# still be drawn where it was. One frame lets them through.
	if camera != null:
		camera.force_update_transform()
	await (Engine.get_main_loop() as SceneTree).process_frame
	if mode == SCENE:
		_hide_preview_sun()
	var drawn: bool = true
	if settle_frames > 1:
		viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		for _frame: int in settle_frames - 1:
			drawn = await wait_for_draw()
			if not drawn:
				break
	if drawn:
		viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
		drawn = await wait_for_draw()
	viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	_show_preview_sun()
	if not drawn:
		return Errors.timeout(
			"The editor did not draw a frame within %d ms." % DRAW_WAIT_MS,
			"The editor window may be minimised or fully covered by other windows (macOS then stops drawing it); show it and retry."
		)
	var image: Image = viewport.get_texture().get_image()
	if image == null or image.is_empty():
		return Errors.internal("The capture viewport returned no image.", "The editor window may be minimised; show it and retry.")
	if image.get_format() != Image.FORMAT_RGBA8:
		image.convert(Image.FORMAT_RGBA8)
	return image


## Waits until the editor has drawn a frame, asking it to draw (an idle
## editor in low-processor mode draws only on request). False after
## DRAW_WAIT_MS.
static func wait_for_draw() -> bool:
	var drawn: Array[bool] = [false]
	var mark: Callable = func() -> void: drawn[0] = true
	RenderingServer.frame_post_draw.connect(mark, CONNECT_ONE_SHOT)
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	var deadline: int = Time.get_ticks_msec() + DRAW_WAIT_MS
	while not drawn[0] and Time.get_ticks_msec() < deadline:
		EditorInterface.get_base_control().queue_redraw()
		await tree.process_frame
	if not drawn[0]:
		RenderingServer.frame_post_draw.disconnect(mark)
	return drawn[0]


# --- scene mode ---------------------------------------------------------------


## The Node3DEditor's preview WorldEnvironment and DirectionalLight3D:
## [environment node or null, sun or null].
static func preview_nodes() -> Array:
	var node: Node = EditorInterface.get_editor_viewport_3d(0)
	while node != null and node.get_class() != "Node3DEditor":
		node = node.get_parent()
	var environment_node: WorldEnvironment = null
	var sun: DirectionalLight3D = null
	if node != null:
		for child: Node in node.get_children(true):
			if child is WorldEnvironment and environment_node == null:
				environment_node = child
			elif child is DirectionalLight3D and sun == null:
				sun = child
	return [environment_node, sun]


## The environment a game would draw this world with when the editor's
## preview environment is what the world uses now: the project's default
## environment, or an empty Environment (null keeps the world's own).
static func _game_environment(world: World3D) -> Environment:
	var preview: WorldEnvironment = preview_nodes()[0]
	if preview == null or preview.environment == null or world.environment != preview.environment:
		return null
	var default_path: String = str(ProjectSettings.get_setting("rendering/environment/defaults/default_environment", ""))
	if not default_path.is_empty() and ResourceLoader.exists(default_path):
		var loaded: Resource = load(default_path)
		if loaded is Environment:
			return loaded
	return Environment.new()


## True when the editor's preview sun lights the scene now.
static func preview_sun_on() -> bool:
	var sun: DirectionalLight3D = preview_nodes()[1]
	return sun != null and sun.visible


## True when the editor's preview environment is what the scene's world
## uses now (the scene has no WorldEnvironment of its own).
static func preview_environment_on() -> bool:
	var preview: WorldEnvironment = preview_nodes()[0]
	var world: World3D = EditorInterface.get_editor_viewport_3d(0).find_world_3d()
	return preview != null and preview.environment != null and world != null and world.environment == preview.environment


func _hide_preview_sun() -> void:
	if overlays:
		return
	var sun: DirectionalLight3D = preview_nodes()[1]
	if sun != null and sun.visible:
		sun.visible = false
		_preview_sun = sun


func _show_preview_sun() -> void:
	if _preview_sun != null and is_instance_valid(_preview_sun):
		_preview_sun.visible = true
	_preview_sun = null


# --- neutral mode -------------------------------------------------------------


static func studio_environment() -> Environment:
	var environment: Environment = Environment.new()
	environment.background_mode = Environment.BG_COLOR
	environment.background_color = STUDIO_BACKGROUND
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color(0.55, 0.56, 0.6)
	environment.ambient_light_energy = 0.6
	environment.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	return environment


func _studio_light(data: Array, shadows: bool) -> DirectionalLight3D:
	var light: DirectionalLight3D = DirectionalLight3D.new()
	light.light_energy = data[2]
	light.light_color = data[3]
	light.shadow_enabled = shadows
	light.set_meta("studio", data)
	_light_rig.add_child(light)
	return light


## Turns the studio lights to their angles relative to the camera (the key
## light also by key_yaw).
func _aim_studio_lights() -> void:
	for child: Node in _light_rig.get_children():
		var light: DirectionalLight3D = child
		var data: Array = light.get_meta("studio")
		var yaw: float = data[0]
		if light == key_light:
			yaw += key_yaw
		var pitch: float = data[1]
		# The light shines along -Z of its basis; seen from the camera rig,
		# yaw 0 shines away from the camera (lighting what it sees).
		light.transform = Transform3D(Basis.from_euler(Vector3(deg_to_rad(pitch), deg_to_rad(yaw), 0.0)), Vector3.ZERO)


## A copy of node for the studio: no scripts, signals or groups, without
## lights, cameras and world environments, at node's place in the world.
static func studio_copy(node: Node) -> Node:
	var copy: Node = node.duplicate(0)
	var strip: Array[Node] = []
	for child: Node in copy.find_children("*", "", true, false):
		if child is Light3D or child is WorldEnvironment or child is Camera3D:
			strip.append(child)
	for child: Node in strip:
		child.get_parent().remove_child(child)
		child.free()
	var holder: Node3D = Node3D.new()
	holder.name = "Copy"
	if copy is Node3D and node is Node3D:
		(copy as Node3D).transform = Transform3D.IDENTITY
		holder.transform = (node as Node3D).global_transform
	holder.add_child(copy)
	return holder


# --- test images --------------------------------------------------------------


## A deterministic stand-in for a render: a background whose colour depends
## on the view's yaw and pitch, and a white square whose size depends on the
## time marker.
static func generated_image(p_size: Vector2i, angles: Vector2, time: float) -> Image:
	var image: Image = Image.create_empty(p_size.x, p_size.y, false, Image.FORMAT_RGBA8)
	var hue: float = fposmod(angles.x, 360.0) / 360.0
	image.fill(Color.from_hsv(hue, 0.6, 0.35 + 0.5 * (angles.y + 90.0) / 180.0))
	var side: int = clampi(roundi(minf(p_size.x, p_size.y) * (0.1 + 0.2 * clampf(time, 0.0, 2.0))), 1, mini(p_size.x, p_size.y))
	image.fill_rect(Rect2i(floori((p_size.x - side) * 0.5), floori((p_size.y - side) * 0.5), side, side), Color.WHITE)
	return image
