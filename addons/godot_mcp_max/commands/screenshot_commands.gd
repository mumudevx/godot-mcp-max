@tool
extends RefCounted
## Editor screenshots and the plugin side of compare_screenshots.
##
## get_editor_screenshot reads the pixels the editor last drew: the root
## window's texture for the whole editor, the 3D viewport's SubViewport for
## "3d", and the part of the window the 2D view covers for "2d". A headless
## editor draws nothing (the dummy renderer returns no image), so it is
## refused with code headless_editor.
##
## The image is scaled down to max_size (longest side) and written as a PNG,
## to save_path or to .godot/mcp_max/screenshots/ (the newest KEEP_SCREENSHOTS
## files are kept there). The server reads the PNG and returns it as image
## content.
##
## compare_screenshots runs in the server, which has no image decoder: the
## plugin decodes both images (PNG, JPG, WebP), scales the second one to the
## size of the first when they differ, and writes their raw RGBA8 pixels to
## .godot/mcp_max/tmp/ (screenshot_pixels). The server reads and deletes those
## files and may hand back a raw diff image to encode as PNG (write_png).

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")
const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")

const HEADLESS_EDITOR: String = Errors.HEADLESS_EDITOR
const SCREENSHOT_DIR: String = "res://.godot/mcp_max/screenshots"
const TMP_DIR: String = "res://.godot/mcp_max/tmp"
## Folders inside .godot/ whose images compare_screenshots may read: editor
## and game screenshots, capture_frames and record_frames output, and the
## look-dev tools' images.
const READABLE_DIRS: PackedStringArray = [
	"res://.godot/mcp_max/screenshots", "res://.godot/mcp_max/captures", "res://.godot/mcp_max/recordings",
	"res://.godot/mcp_max/lookdev",
]
const KEEP_SCREENSHOTS: int = 20
## How long a capture waits for the editor to draw a frame.
const DRAW_WAIT_MS: int = 5000
const DEFAULT_MAX_SIZE: int = 1280
const MAX_SIZE: int = 4096
const TARGETS: PackedStringArray = ["editor", "3d", "2d"]
const IMAGE_EXTENSIONS: PackedStringArray = ["png", "jpg", "jpeg", "webp"]
const MAX_IMAGE_PIXELS: int = 8192 * 8192
## Test hook: with GODOT_MCP_MAX_TEST=1 and this variable set to
## "generated", get_editor_screenshot uses a generated image instead of the
## editor's pixels, so the whole pipeline can be exercised headless.
const TEST_IMAGE_ENV: String = "GODOT_MCP_MAX_TEST_SCREENSHOT"
const TEST_ENV: String = "GODOT_MCP_MAX_TEST"

var _counter: int = 0


func register(router: CommandRouter) -> void:
	router.register("get_editor_screenshot", get_editor_screenshot)
	router.register("screenshot_pixels", screenshot_pixels)
	router.register("write_png", write_png)


# --- get_editor_screenshot -------------------------------------------------------


## Returns {"path", "absolute_path", "width", "height", "original_width",
## "original_height", "target"}.
func get_editor_screenshot(params: Dictionary) -> Variant:
	var target: Variant = Params.optional_enum(params, "target", "editor", TARGETS)
	if target is Errors.McpError:
		return target
	var max_size: Variant = Params.optional_int(params, "max_size", DEFAULT_MAX_SIZE, 1, MAX_SIZE)
	if max_size is Errors.McpError:
		return max_size
	var save_path: Variant = save_path_param(params)
	if save_path is Errors.McpError:
		return save_path
	var image: Image = null
	if OS.get_environment(TEST_ENV) == "1" and OS.get_environment(TEST_IMAGE_ENV) == "generated":
		image = generated_image(640, 360)
	else:
		if DisplayServer.get_name() == "headless":
			return headless_error()
		var captured: Variant = await capture(str(target))
		if captured is Errors.McpError:
			return captured
		image = captured
	var result: Variant = await finish(image, Params.whole(max_size), str(save_path))
	if result is Dictionary:
		var out: Dictionary = result
		out["target"] = target
	return result


static func headless_error() -> Errors.McpError:
	return Errors.make(
		HEADLESS_EDITOR,
		"Editor screenshots need a windowed editor; this editor runs headless (--headless), so it draws nothing to capture.",
		"Open the project in a normal Godot editor window and call the tool again.",
		{"display_server": DisplayServer.get_name()}
	)


## The editor's pixels for target, or an error.
static func capture(target: String) -> Variant:
	var previous: String = EditorUi.current_main_screen()
	var screen: String = ""
	if target == "3d":
		screen = "3D"
	elif target == "2d":
		screen = "2D"
	if not screen.is_empty() and previous != screen:
		EditorInterface.set_main_screen_editor(screen)
		var tree: SceneTree = Engine.get_main_loop() as SceneTree
		for i: int in 3:
			await tree.process_frame
	if not await wait_for_draw():
		return Errors.timeout("The editor did not draw a frame within %d ms." % DRAW_WAIT_MS, "The editor window may be minimised or hidden; show it and retry.")
	var image: Image = null
	match target:
		"3d":
			var sub: SubViewport = EditorInterface.get_editor_viewport_3d(0)
			image = sub.get_texture().get_image() if sub != null else null
		"2d":
			var window: Image = EditorInterface.get_base_control().get_viewport().get_texture().get_image()
			var view: Control = EditorUi.canvas_view_control()
			if window != null and view != null:
				var rect: Rect2i = Rect2i(view.get_global_rect()).intersection(Rect2i(Vector2i.ZERO, window.get_size()))
				image = window.get_region(rect) if rect.has_area() else null
		_:
			image = EditorInterface.get_base_control().get_viewport().get_texture().get_image()
	if not screen.is_empty() and previous != screen and not previous.is_empty():
		EditorInterface.set_main_screen_editor(previous)
	if image == null or image.is_empty():
		return Errors.internal("The editor returned no image for %s." % target, "The editor window may be minimised; show it and retry.")
	return image


## Makes the editor draw a frame and waits until it is drawn. An idle editor
## in low-processor mode draws nothing until something changes, so waiting
## for frame_post_draw alone could wait forever; every frame asks for a
## redraw of the base control until a frame is drawn. Returns false after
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


## A test image: a colour gradient with a white square, deterministic.
static func generated_image(width: int, height: int) -> Image:
	var image: Image = Image.create_empty(width, height, false, Image.FORMAT_RGBA8)
	for y: int in height:
		for x: int in width:
			image.set_pixel(x, y, Color(float(x) / width, float(y) / height, 0.25, 1.0))
	image.fill_rect(Rect2i(roundi(width / 4.0), roundi(height / 4.0), roundi(width / 8.0), roundi(height / 8.0)), Color.WHITE)
	return image


## Scales image to max_size, writes it as PNG and prunes old screenshots.
## prefix starts the file name in the screenshot folder ("editor", "game").
static func finish(image: Image, max_size: int, save_path: String, prefix: String = "editor") -> Variant:
	var original: Vector2i = image.get_size()
	if image.get_format() != Image.FORMAT_RGBA8:
		image.convert(Image.FORMAT_RGBA8)
	var longest: int = maxi(original.x, original.y)
	if longest > max_size:
		var scale: float = float(max_size) / float(longest)
		image.resize(maxi(1, roundi(original.x * scale)), maxi(1, roundi(original.y * scale)), Image.INTERPOLATE_LANCZOS)
	var path: String = save_path
	var in_project: bool = not path.is_empty()
	if path.is_empty():
		var made: Error = DirAccess.make_dir_recursive_absolute(SCREENSHOT_DIR)
		if made != OK:
			return Errors.internal("Could not create %s: %s." % [SCREENSHOT_DIR, error_string(made)])
		path = "%s/%s_%d_%03d.png" % [SCREENSHOT_DIR, prefix, int(Time.get_unix_time_from_system() * 1000.0), _next_counter()]
	else:
		var dir_error: Error = DirAccess.make_dir_recursive_absolute(path.get_base_dir())
		if dir_error != OK:
			return Errors.internal("Could not create %s: %s." % [path.get_base_dir(), error_string(dir_error)])
	var err: Error = image.save_png(path)
	if err != OK:
		return Errors.internal("Could not write %s: %s." % [path, error_string(err)])
	if in_project:
		await EditorFiles.file_written(path)
	else:
		prune(SCREENSHOT_DIR, KEEP_SCREENSHOTS)
	return {
		"path": path,
		"absolute_path": ProjectSettings.globalize_path(path),
		"width": image.get_width(),
		"height": image.get_height(),
		"original_width": original.x,
		"original_height": original.y,
	}


static var _static_counter: int = 0


static func _next_counter() -> int:
	_static_counter = (_static_counter + 1) % 1000
	return _static_counter


## Deletes all but the newest keep PNG files in dir. Names are
## <prefix>_<unix ms>_<counter>.png; newest by the part after the prefix.
static func prune(dir: String, keep: int) -> void:
	var keyed: Array = []
	for name: String in DirAccess.get_files_at(dir):
		if name.get_extension().to_lower() == "png":
			keyed.append([name.substr(name.find("_") + 1), name])
	keyed.sort_custom(func(a: Array, b: Array) -> bool: return str(a[0]) < str(b[0]))
	for i: int in maxi(0, keyed.size() - keep):
		var name: String = keyed[i][1]
		DirAccess.remove_absolute(ProjectSettings.globalize_path(dir.path_join(name)))


## The optional save_path: a writable res:// path ending in .png, or "".
static func save_path_param(params: Dictionary) -> Variant:
	var raw: Variant = Params.optional_string(params, "save_path", "")
	if raw is Errors.McpError:
		return raw
	var text: String = raw
	if text.is_empty():
		return ""
	var checked: Variant = Paths.check_writable(text)
	if checked is Errors.McpError:
		return checked
	var path: String = checked
	if path.get_extension().to_lower() != "png":
		return Errors.invalid_params("save_path must end in .png; got %s." % path)
	if Paths.dir_exists(path):
		return Errors.invalid_params("%s is a folder." % path, "Name a .png file.")
	return path


# --- compare support -------------------------------------------------------------


## An image path for compare_screenshots: a res:// file, or a file in one
## of READABLE_DIRS. Returns the res:// path or an error.
static func image_path(input: String, key: String) -> Variant:
	var normalized: Variant = Paths.normalize(input)
	if normalized is Errors.McpError:
		return normalized
	var path: String = normalized
	if Paths.is_inside(path, Paths.PROJECT_DATA_DIR):
		var readable: bool = false
		for dir: String in READABLE_DIRS:
			readable = readable or Paths.is_inside(path, dir)
		if not readable:
			return Errors.invalid_params(
				"%s: %s is inside .godot/; only images in %s can be read from there." % [key, path, ", ".join(READABLE_DIRS)]
			)
	if not IMAGE_EXTENSIONS.has(path.get_extension().to_lower()):
		return Errors.invalid_params("%s must be a PNG, JPG or WebP image; got %s." % [key, path])
	if not FileAccess.file_exists(path):
		return Paths.not_found(path, "image")
	return path


static func _load(path: String, key: String) -> Variant:
	var image: Image = Image.new()
	var err: Error = image.load(ProjectSettings.globalize_path(path))
	if err != OK or image.is_empty():
		return Errors.invalid_params("%s: %s could not be read as an image (%s)." % [key, path, error_string(err)])
	if image.get_width() * image.get_height() > MAX_IMAGE_PIXELS:
		return Errors.invalid_params("%s: %s is larger than %d pixels." % [key, path, MAX_IMAGE_PIXELS])
	if image.is_compressed():
		image.decompress()
	image.convert(Image.FORMAT_RGBA8)
	return image


## Returns {"width", "height", "a_raw", "b_raw" (absolute paths of RGBA8
## pixel files), "same_size", "a": {"path", "width", "height"}, "b": {...}}.
func screenshot_pixels(params: Dictionary) -> Variant:
	var paths: Array[String] = []
	for key: String in ["a", "b"]:
		var raw: Variant = Params.required_string(params, key)
		if raw is Errors.McpError:
			return raw
		var checked: Variant = image_path(str(raw), key)
		if checked is Errors.McpError:
			return checked
		paths.append(checked)
	var loaded_a: Variant = _load(paths[0], "a")
	if loaded_a is Errors.McpError:
		return loaded_a
	var loaded_b: Variant = _load(paths[1], "b")
	if loaded_b is Errors.McpError:
		return loaded_b
	var image_a: Image = loaded_a
	var image_b: Image = loaded_b
	var size_b: Vector2i = image_b.get_size()
	var same: bool = image_a.get_size() == size_b
	if not same:
		image_b.resize(image_a.get_width(), image_a.get_height(), Image.INTERPOLATE_BILINEAR)
	var made: Error = DirAccess.make_dir_recursive_absolute(TMP_DIR)
	if made != OK:
		return Errors.internal("Could not create %s: %s." % [TMP_DIR, error_string(made)])
	_counter += 1
	var stem: String = "%s/compare_%d_%d" % [TMP_DIR, Time.get_ticks_usec(), _counter]
	var a_raw: String = stem + "_a.rgba"
	var b_raw: String = stem + "_b.rgba"
	for pair: Array in [[a_raw, image_a], [b_raw, image_b]]:
		var file: FileAccess = FileAccess.open(str(pair[0]), FileAccess.WRITE)
		if file == null:
			return Errors.internal("Could not write %s: %s." % [str(pair[0]), error_string(FileAccess.get_open_error())])
		var pixels: Image = pair[1]
		file.store_buffer(pixels.get_data())
		file.close()
	return {
		"width": image_a.get_width(),
		"height": image_a.get_height(),
		"same_size": same,
		"a_raw": ProjectSettings.globalize_path(a_raw),
		"b_raw": ProjectSettings.globalize_path(b_raw),
		"a": {"path": paths[0], "width": image_a.get_width(), "height": image_a.get_height()},
		"b": {"path": paths[1], "width": size_b.x, "height": size_b.y},
	}


## Encodes a raw RGBA8 file the server wrote into .godot/mcp_max/tmp/ as a
## PNG at dest (a writable res:// path or a file in the screenshot folder)
## and deletes the raw file. Returns {"path"}.
func write_png(params: Dictionary) -> Variant:
	var raw_param: Variant = Params.required_string(params, "raw")
	if raw_param is Errors.McpError:
		return raw_param
	var dest_param: Variant = Params.required_string(params, "dest")
	if dest_param is Errors.McpError:
		return dest_param
	var width: Variant = Params.optional_int(params, "width", 0, 1, 8192)
	if width is Errors.McpError:
		return width
	var height: Variant = Params.optional_int(params, "height", 0, 1, 8192)
	if height is Errors.McpError:
		return height
	var tmp_abs: String = ProjectSettings.globalize_path(TMP_DIR)
	var raw_path: String = str(raw_param).simplify_path()
	if not raw_path.begins_with(tmp_abs + "/") or raw_path.contains(".."):
		return Errors.invalid_params("raw must be a file in %s." % tmp_abs)
	var dest: Variant = diff_path(str(dest_param))
	if dest is Errors.McpError:
		return dest
	var bytes: PackedByteArray = FileAccess.get_file_as_bytes(raw_path)
	DirAccess.remove_absolute(raw_path)
	if bytes.size() != Params.whole(width) * Params.whole(height) * 4:
		return Errors.invalid_params("raw holds %d bytes, not width * height * 4." % bytes.size())
	var image: Image = Image.create_from_data(Params.whole(width), Params.whole(height), false, Image.FORMAT_RGBA8, bytes)
	var dest_path: String = dest
	var dir_error: Error = DirAccess.make_dir_recursive_absolute(dest_path.get_base_dir())
	if dir_error != OK:
		return Errors.internal("Could not create %s: %s." % [dest_path.get_base_dir(), error_string(dir_error)])
	var err: Error = image.save_png(dest_path)
	if err != OK:
		return Errors.internal("Could not write %s: %s." % [dest_path, error_string(err)])
	if not Paths.is_inside(dest_path, Paths.PROJECT_DATA_DIR):
		await EditorFiles.file_written(dest_path)
	return {"path": dest_path}


## Where a diff image may go: a writable res:// .png path, or a .png in the
## screenshot folder. Returns the res:// path or an error.
static func diff_path(input: String) -> Variant:
	var normalized: Variant = Paths.normalize(input)
	if normalized is Errors.McpError:
		return normalized
	var path: String = normalized
	if path.get_extension().to_lower() != "png":
		return Errors.invalid_params("diff_path must end in .png; got %s." % path)
	if Paths.is_inside(path, SCREENSHOT_DIR):
		return path
	var checked: Variant = Paths.check_writable(path)
	if checked is Errors.McpError:
		return checked
	if Paths.dir_exists(path):
		return Errors.invalid_params("%s is a folder." % path, "Name a .png file.")
	return checked
